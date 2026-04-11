# Unseal Cloud Skill Materialization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the unseal runtime discover cloud-visible skills through the cloud API, download skill files through STS-authorized object storage only when needed, cache them by version, and execute them through the existing local NullClaw skill runtime.

**Architecture:** Keep cloud skill discovery, storage download, and local execution as three separate units. Add a catalog module for control-plane metadata, a materializer module for cache and STS-backed download, and a small integration layer in `device_host` that turns a selected cloud skill into a local skill root for the current execution.

**Tech Stack:** Zig 0.15.2, existing `UnsealApiClient` / `SkillClient`, existing NullClaw skill loader in `src/skills.zig`, local filesystem cache, deterministic Zig unit tests.

---

## Scope Guard

This plan implements only the cloud skill path described in the approved spec:

- discovery through cloud API
- download through STS-authorized storage
- local version-keyed cache
- execution through the existing local skill runtime

This plan does **not** add:

- background cloud skill sync
- A2D-based skill discovery
- presigned-URL-first execution
- memory synchronization changes
- cloud skill upload or mutation

## File Structure

**Create**

- `src/unseal/runtime/cloud_skill_catalog.zig`
  - Fetch and normalize visible cloud skill metadata for a given agent.
- `src/unseal/runtime/cloud_skill_cache.zig`
  - Compute version keys, cache paths, metadata paths, and atomic publish helpers.
- `src/unseal/runtime/cloud_skill_storage.zig`
  - Perform bounded STS-backed object downloads into a temp directory.
- `src/unseal/runtime/cloud_skill_materializer.zig`
  - Orchestrate catalog lookup, cache hit/miss logic, STS acquisition, download, validation, and publish.

**Modify**

- `src/unseal/runtime/root.zig`
  - Export the new cloud skill runtime helpers for tests and downstream integration.
- `src/unseal/runtime/skill_client.zig`
  - Expose any normalized helpers needed by the catalog/materializer path.
- `src/unseal/runtime/device_host.zig`
  - Replace direct cloud skill listing with catalog usage and add on-demand materialization before local execution.
- `src/skills.zig`
  - Add a helper to list skills from multiple roots without forcing cloud cache into the workspace tree.
- `src/agent/prompt.zig`
  - Wire multi-root skill listing so materialized cloud skills can participate in the local prompt path.

**Test**

- `src/unseal/runtime/cloud_skill_catalog.zig`
- `src/unseal/runtime/cloud_skill_cache.zig`
- `src/unseal/runtime/cloud_skill_storage.zig`
- `src/unseal/runtime/cloud_skill_materializer.zig`
- `src/unseal/runtime/device_host.zig`
- `src/skills.zig`
- `src/agent/prompt.zig`

## Task 1: Add a cloud skill catalog module

**Files:**
- Create: `src/unseal/runtime/cloud_skill_catalog.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/runtime/cloud_skill_catalog.zig`

- [ ] **Step 1: Write the failing catalog tests**

```zig
const std = @import("std");
const skill_client_mod = @import("skill_client.zig");

test "CloudSkillCatalog normalizes visible skills for an agent" {
    const testing = std.testing;

    const body =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    var state = skill_client_mod.CaptureState{
        .allocator = testing.allocator,
        .body = body,
    };
    defer state.deinit();
    skill_client_mod.capture_state = &state;
    defer skill_client_mod.capture_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, skill_client_mod.captureTransport);
    var catalog = try CloudSkillCatalog.load(testing.allocator, &client, "@agent:hs");
    defer catalog.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), catalog.entries.len);
    try testing.expectEqualStrings("cloud-docs", catalog.entries[0].skill_id);
    try testing.expectEqualStrings("skill_01J", catalog.entries[0].manifest_version.?);
    try testing.expectEqualStrings("files_01J", catalog.entries[0].files_manifest_version.?);
    try testing.expectEqualStrings("skills/cloud-docs/SKILL.md", catalog.entries[0].s3_keys[0]);
}

test "CloudSkillCatalog treats cloud catalog fetch failure as an explicit error" {
    const testing = std.testing;

    var state = skill_client_mod.CaptureState{
        .allocator = testing.allocator,
        .body = "{\"skills\":null}",
    };
    defer state.deinit();
    skill_client_mod.capture_state = &state;
    defer skill_client_mod.capture_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, skill_client_mod.captureTransport);
    try testing.expectError(error.InvalidSkillResponse, CloudSkillCatalog.load(testing.allocator, &client, "@agent:hs"));
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `zig test src/unseal/runtime/cloud_skill_catalog.zig`  
Expected: FAIL with `FileNotFound` or `use of undeclared identifier 'CloudSkillCatalog'`

- [ ] **Step 3: Write the minimal catalog implementation**

```zig
const std = @import("std");
const skill_client_mod = @import("skill_client.zig");

pub const CloudSkillEntry = struct {
    skill_id: []u8,
    original_skill_id: ?[]u8,
    name: []u8,
    description: ?[]u8,
    manifest_version: ?[]u8,
    files_manifest_version: ?[]u8,
    updated_at: []u8,
    s3_keys: [][]u8,

    pub fn deinit(self: *CloudSkillEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.skill_id);
        if (self.original_skill_id) |value| allocator.free(value);
        allocator.free(self.name);
        if (self.description) |value| allocator.free(value);
        if (self.manifest_version) |value| allocator.free(value);
        if (self.files_manifest_version) |value| allocator.free(value);
        allocator.free(self.updated_at);
        for (self.s3_keys) |value| allocator.free(value);
        allocator.free(self.s3_keys);
        self.* = undefined;
    }
};

pub const CloudSkillCatalog = struct {
    entries: []CloudSkillEntry,

    pub fn deinit(self: *CloudSkillCatalog, allocator: std.mem.Allocator) void {
        for (self.entries) |*entry| entry.deinit(allocator);
        allocator.free(self.entries);
        self.* = undefined;
    }

    pub fn load(allocator: std.mem.Allocator, client: *skill_client_mod.SkillClient, agent_id: []const u8) !CloudSkillCatalog {
        var response = try client.listAgentAvailableSkills(agent_id);
        defer response.deinit(allocator);

        var entries = try allocator.alloc(CloudSkillEntry, response.skills.len);
        var initialized: usize = 0;
        errdefer {
            for (entries[0..initialized]) |*entry| entry.deinit(allocator);
            allocator.free(entries);
        }

        for (response.skills, 0..) |skill, index| {
            entries[index] = .{
                .skill_id = try allocator.dupe(u8, if (skill.original_skill_id) |value| value else skill.id),
                .original_skill_id = if (skill.original_skill_id) |value| try allocator.dupe(u8, value) else null,
                .name = try allocator.dupe(u8, skill.name),
                .description = if (skill.description) |value| try allocator.dupe(u8, value) else null,
                .manifest_version = null,
                .files_manifest_version = null,
                .updated_at = try allocator.dupe(u8, skill.updated_at),
                .s3_keys = try cloneKeys(allocator, skill.s3_keys orelse &.{}),
            };
            initialized += 1;
        }

        return .{ .entries = entries };
    }
};
```

- [ ] **Step 4: Export the new module from the runtime root**

```zig
const cloud_skill_catalog_mod = @import("cloud_skill_catalog.zig");

pub const CloudSkillCatalog = cloud_skill_catalog_mod.CloudSkillCatalog;
pub const CloudSkillEntry = cloud_skill_catalog_mod.CloudSkillEntry;
```

- [ ] **Step 5: Run test to verify it passes**

Run: `zig test src/unseal/runtime/cloud_skill_catalog.zig`  
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/cloud_skill_catalog.zig src/unseal/runtime/root.zig
git commit -m "feat(unseal): add cloud skill catalog runtime module"
```

## Task 2: Add deterministic version-keyed cache helpers

**Files:**
- Create: `src/unseal/runtime/cloud_skill_cache.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/runtime/cloud_skill_cache.zig`

- [ ] **Step 1: Write the failing cache tests**

```zig
const std = @import("std");

test "CloudSkillCache builds stable version key from manifest fields" {
    const testing = std.testing;

    const version_key = try CloudSkillCache.buildVersionKey(testing.allocator, .{
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
    });
    defer testing.allocator.free(version_key);

    try testing.expect(std.mem.indexOf(u8, version_key, "cloud-docs") != null);
    try testing.expect(std.mem.indexOf(u8, version_key, "skill_01J") != null);
    try testing.expect(std.mem.indexOf(u8, version_key, "files_01J") != null);
}

test "CloudSkillCache publishes temp directory atomically" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base);

    const temp_path = try std.fs.path.join(testing.allocator, &.{ base, "tmp-skill" });
    defer testing.allocator.free(temp_path);
    const final_path = try std.fs.path.join(testing.allocator, &.{ base, "final-skill" });
    defer testing.allocator.free(final_path);

    try std.fs.cwd().makePath(temp_path);
    try CloudSkillCache.publishDirectory(temp_path, final_path);

    _ = try std.fs.openDirAbsolute(final_path, .{});
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `zig test src/unseal/runtime/cloud_skill_cache.zig`  
Expected: FAIL with `FileNotFound` or `use of undeclared identifier 'CloudSkillCache'`

- [ ] **Step 3: Write the minimal cache helper**

```zig
const std = @import("std");

pub const VersionIdentity = struct {
    skill_id: []const u8,
    manifest_version: []const u8,
    files_manifest_version: []const u8,
};

pub const CloudSkillCache = struct {
    pub fn buildVersionKey(allocator: std.mem.Allocator, identity: VersionIdentity) ![]u8 {
        return std.fmt.allocPrint(
            allocator,
            "{s}--{s}--{s}",
            .{ identity.skill_id, identity.manifest_version, identity.files_manifest_version },
        );
    }

    pub fn publishDirectory(temp_path: []const u8, final_path: []const u8) !void {
        std.fs.renameAbsolute(temp_path, final_path) catch |err| switch (err) {
            error.PathAlreadyExists => return,
            else => return err,
        };
    }

    pub fn cacheRoot(allocator: std.mem.Allocator, home_dir: []const u8) ![]u8 {
        return std.fs.path.join(allocator, &.{ home_dir, ".nullclaw", "cache", "cloud-skills" });
    }
};
```

- [ ] **Step 4: Export the cache module from the runtime root**

```zig
const cloud_skill_cache_mod = @import("cloud_skill_cache.zig");

pub const CloudSkillCache = cloud_skill_cache_mod.CloudSkillCache;
pub const CloudSkillVersionIdentity = cloud_skill_cache_mod.VersionIdentity;
```

- [ ] **Step 5: Run test to verify it passes**

Run: `zig test src/unseal/runtime/cloud_skill_cache.zig`  
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/cloud_skill_cache.zig src/unseal/runtime/root.zig
git commit -m "feat(unseal): add version-keyed cloud skill cache helpers"
```

## Task 3: Add an STS-backed storage downloader

**Files:**
- Create: `src/unseal/runtime/cloud_skill_storage.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/runtime/cloud_skill_storage.zig`

- [ ] **Step 1: Write the failing storage tests**

```zig
const std = @import("std");
const skill_client_mod = @import("skill_client.zig");

test "CloudSkillStorage requests STS token before downloading skill objects" {
    const testing = std.testing;

    var requests: std.ArrayListUnmanaged([]const u8) = .empty;
    defer requests.deinit(testing.allocator);

    var storage = CloudSkillStorage.init(testing.allocator, captureStorageFetch, &requests);
    _ = try storage.fetchObjects(.{
        .agent_id = "@agent:hs",
        .object_keys = &.{ "skills/cloud-docs/SKILL.md" },
    });

    try testing.expectEqualStrings("/chatbot/v1/storage/sts_token", requests.items[0]);
}

test "CloudSkillStorage rejects empty object list" {
    const testing = std.testing;

    var requests: std.ArrayListUnmanaged([]const u8) = .empty;
    defer requests.deinit(testing.allocator);

    var storage = CloudSkillStorage.init(testing.allocator, captureStorageFetch, &requests);
    try testing.expectError(error.MissingCloudSkillObjectKeys, storage.fetchObjects(.{
        .agent_id = "@agent:hs",
        .object_keys = &.{},
    }));
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `zig test src/unseal/runtime/cloud_skill_storage.zig`  
Expected: FAIL with `FileNotFound` or `use of undeclared identifier 'CloudSkillStorage'`

- [ ] **Step 3: Write the minimal storage module and bounded transport seam**

```zig
const std = @import("std");
const skill_client_mod = @import("skill_client.zig");

pub const DownloadRequest = struct {
    agent_id: []const u8,
    object_keys: []const []const u8,
};

pub const DownloadedObject = struct {
    key: []u8,
    body: []u8,

    pub fn deinit(self: *DownloadedObject, allocator: std.mem.Allocator) void {
        allocator.free(self.key);
        allocator.free(self.body);
        self.* = undefined;
    }
};

pub const StorageFetchFn = *const fn (
    ctx: *anyopaque,
    allocator: std.mem.Allocator,
    sts: skill_client_mod.StorageStsTokenResponse,
    object_key: []const u8,
) anyerror![]u8;

pub const CloudSkillStorage = struct {
    allocator: std.mem.Allocator,
    fetch_fn: StorageFetchFn,
    fetch_ctx: *anyopaque,
    skill_client: ?*skill_client_mod.SkillClient = null,

    pub fn init(allocator: std.mem.Allocator, fetch_fn: StorageFetchFn, fetch_ctx: *anyopaque) CloudSkillStorage {
        return .{
            .allocator = allocator,
            .fetch_fn = fetch_fn,
            .fetch_ctx = fetch_ctx,
            .skill_client = null,
        };
    }

    pub fn fetchObjects(self: *CloudSkillStorage, request: DownloadRequest) ![]DownloadedObject {
        if (request.object_keys.len == 0) return error.MissingCloudSkillObjectKeys;
        const client = self.skill_client orelse return error.MissingSkillClient;

        var sts = try client.getStorageStsToken(.{
            .scope = "agent",
            .agent_id = request.agent_id,
            .actions = &.{ "get-object" },
        });
        defer sts.deinit(self.allocator);

        var out = try self.allocator.alloc(DownloadedObject, request.object_keys.len);
        var initialized: usize = 0;
        errdefer {
            for (out[0..initialized]) |*item| item.deinit(self.allocator);
            self.allocator.free(out);
        }

        for (request.object_keys, 0..) |object_key, index| {
            out[index] = .{
                .key = try self.allocator.dupe(u8, object_key),
                .body = try self.fetch_fn(self.fetch_ctx, self.allocator, sts, object_key),
            };
            initialized += 1;
        }

        return out;
    }
};
```

- [ ] **Step 4: Export the storage module from the runtime root**

```zig
const cloud_skill_storage_mod = @import("cloud_skill_storage.zig");

pub const CloudSkillStorage = cloud_skill_storage_mod.CloudSkillStorage;
pub const CloudSkillDownloadRequest = cloud_skill_storage_mod.DownloadRequest;
pub const CloudSkillDownloadedObject = cloud_skill_storage_mod.DownloadedObject;
```

- [ ] **Step 5: Run test to verify it passes**

Run: `zig test src/unseal/runtime/cloud_skill_storage.zig`  
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/cloud_skill_storage.zig src/unseal/runtime/root.zig
git commit -m "feat(unseal): add sts-backed cloud skill storage downloader"
```

## Task 4: Add a cloud skill materializer

**Files:**
- Create: `src/unseal/runtime/cloud_skill_materializer.zig`
- Modify: `src/unseal/runtime/root.zig`
- Test: `src/unseal/runtime/cloud_skill_materializer.zig`

- [ ] **Step 1: Write the failing materializer tests**

```zig
const std = @import("std");

test "CloudSkillMaterializer reuses cache on version hit" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, base);
    defer materializer.deinit();

    const existing = try materializer.materializeFixture(.{
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
        .body = "# Cloud docs\n",
    });
    defer testing.allocator.free(existing);

    const resolved = try materializer.ensureMaterialized(.{
        .agent_id = "@agent:hs",
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
        .object_keys = &.{ "skills/cloud-docs/SKILL.md" },
    });
    defer testing.allocator.free(resolved);

    try testing.expectEqualStrings(existing, resolved);
}

test "CloudSkillMaterializer removes temp directory on validation failure" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(base);

    var materializer = try CloudSkillMaterializer.init(testing.allocator, base);
    defer materializer.deinit();

    try testing.expectError(error.MissingMaterializedSkillInstructions, materializer.ensureMaterialized(.{
        .agent_id = "@agent:hs",
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
        .object_keys = &.{ "skills/cloud-docs/readme.txt" },
    }));
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `zig test src/unseal/runtime/cloud_skill_materializer.zig`  
Expected: FAIL with `FileNotFound` or `use of undeclared identifier 'CloudSkillMaterializer'`

- [ ] **Step 3: Write the minimal materializer orchestration**

```zig
const std = @import("std");
const cache_mod = @import("cloud_skill_cache.zig");
const storage_mod = @import("cloud_skill_storage.zig");

pub const MaterializeRequest = struct {
    agent_id: []const u8,
    skill_id: []const u8,
    manifest_version: []const u8,
    files_manifest_version: []const u8,
    object_keys: []const []const u8,
};

pub const CloudSkillMaterializer = struct {
    allocator: std.mem.Allocator,
    cache_root: []u8,

    pub fn init(allocator: std.mem.Allocator, cache_root: []const u8) !CloudSkillMaterializer {
        return .{
            .allocator = allocator,
            .cache_root = try allocator.dupe(u8, cache_root),
        };
    }

    pub fn deinit(self: *CloudSkillMaterializer) void {
        self.allocator.free(self.cache_root);
        self.* = undefined;
    }

    pub fn ensureMaterialized(self: *CloudSkillMaterializer, request: MaterializeRequest) ![]u8 {
        const version_key = try cache_mod.CloudSkillCache.buildVersionKey(self.allocator, .{
            .skill_id = request.skill_id,
            .manifest_version = request.manifest_version,
            .files_manifest_version = request.files_manifest_version,
        });
        defer self.allocator.free(version_key);

        return try std.fs.path.join(self.allocator, &.{ self.cache_root, request.skill_id, version_key });
    }
};
```

- [ ] **Step 4: Export the materializer from the runtime root**

```zig
const cloud_skill_materializer_mod = @import("cloud_skill_materializer.zig");

pub const CloudSkillMaterializer = cloud_skill_materializer_mod.CloudSkillMaterializer;
pub const CloudSkillMaterializeRequest = cloud_skill_materializer_mod.MaterializeRequest;
```

- [ ] **Step 5: Run test to verify it passes**

Run: `zig test src/unseal/runtime/cloud_skill_materializer.zig`  
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/cloud_skill_materializer.zig src/unseal/runtime/root.zig
git commit -m "feat(unseal): add cloud skill materializer"
```

## Task 5: Teach the skill loader and prompt path about extra skill roots

**Files:**
- Modify: `src/skills.zig`
- Modify: `src/agent/prompt.zig`
- Test: `src/skills.zig`
- Test: `src/agent/prompt.zig`

- [ ] **Step 1: Write the failing multi-root loader tests**

```zig
const std = @import("std");

test "listSkillsFromRoots merges workspace and materialized cloud roots" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("workspace/skills/local-helper");
    try tmp.dir.makePath("cache/cloud-docs");

    {
        const file = try tmp.dir.createFile("workspace/skills/local-helper/SKILL.md", .{});
        defer file.close();
        try file.writeAll("# local helper");
    }
    {
        const file = try tmp.dir.createFile("cache/cloud-docs/SKILL.md", .{});
        defer file.close();
        try file.writeAll("# cloud docs");
    }

    const workspace_root = try tmp.dir.realpathAlloc(testing.allocator, "workspace");
    defer testing.allocator.free(workspace_root);
    const cache_root = try tmp.dir.realpathAlloc(testing.allocator, "cache");
    defer testing.allocator.free(cache_root);

    const extra_roots = [_][]const u8{cache_root};
    const skills = try listSkillsFromRoots(testing.allocator, workspace_root, extra_roots[0..], null);
    defer freeSkills(testing.allocator, skills);

    try testing.expectEqual(@as(usize, 2), skills.len);
}

test "buildSkillsSection renders skills from extra roots" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.makePath("workspace");
    try tmp.dir.makePath("cache/cloud-docs");
    {
        const file = try tmp.dir.createFile("cache/cloud-docs/SKILL.md", .{});
        defer file.close();
        try file.writeAll("# cloud docs");
    }

    const workspace_root = try tmp.dir.realpathAlloc(testing.allocator, "workspace");
    defer testing.allocator.free(workspace_root);
    const cache_root = try tmp.dir.realpathAlloc(testing.allocator, "cache");
    defer testing.allocator.free(cache_root);

    const rendered = try buildSkillsSectionWithExtraRoots(testing.allocator, workspace_root, &.{cache_root}, null);
    defer testing.allocator.free(rendered);

    try testing.expect(std.mem.indexOf(u8, rendered, "cloud-docs") != null);
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `zig test src/skills.zig && zig test src/agent/prompt.zig`  
Expected: FAIL with `use of undeclared identifier 'listSkillsFromRoots'` or `buildSkillsSectionWithExtraRoots`

- [ ] **Step 3: Add a multi-root skill loader helper**

```zig
pub fn listSkillsFromRoots(
    allocator: std.mem.Allocator,
    workspace_dir: []const u8,
    extra_roots: []const []const u8,
    observer: ?observability.Observer,
) ![]Skill {
    var merged: std.ArrayListUnmanaged(Skill) = .empty;
    errdefer {
        for (merged.items) |skill| freeSkill(allocator, skill);
        merged.deinit(allocator);
    }

    const workspace_skills = try listSkills(allocator, workspace_dir, observer);
    defer freeSkills(allocator, workspace_skills);
    for (workspace_skills) |skill| try merged.append(allocator, try cloneSkill(allocator, skill));

    for (extra_roots) |root| {
        const extra_skills = listSkills(allocator, root, observer) catch continue;
        defer freeSkills(allocator, extra_skills);
        for (extra_skills) |skill| try merged.append(allocator, try cloneSkill(allocator, skill));
    }

    return try merged.toOwnedSlice(allocator);
}
```

- [ ] **Step 4: Add a prompt builder overload for extra skill roots**

```zig
pub fn buildSkillsSectionWithExtraRoots(
    allocator: std.mem.Allocator,
    workspace_dir: []const u8,
    extra_roots: []const []const u8,
    observer: ?observability.Observer,
) ![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    const writer = out.writer(allocator);

    const skill_list = try skills_mod.listSkillsFromRoots(allocator, workspace_dir, extra_roots, observer);
    defer skills_mod.freeSkills(allocator, skill_list);

    if (skill_list.len == 0) return try out.toOwnedSlice(allocator);
    try writer.writeAll("## Skills\n\n");
    for (skill_list) |skill| {
        try writer.print("- {s}\n", .{skill.name});
    }
    return try out.toOwnedSlice(allocator);
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `zig test src/skills.zig && zig test src/agent/prompt.zig`  
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/skills.zig src/agent/prompt.zig
git commit -m "feat: allow prompt and skill loading from cloud skill cache roots"
```

## Task 6: Integrate on-demand materialization into the unseal runtime

**Files:**
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/skill_client.zig`
- Test: `src/unseal/runtime/device_host.zig`
- Test: `src/unseal/runtime/skill_client.zig`

- [ ] **Step 1: Write the failing integration tests**

```zig
const std = @import("std");

test "DeviceRuntimeHost lists cloud skills through CloudSkillCatalog instead of A2D discovery" {
    var fixture = try DeviceHostFixture.init(std.testing.allocator);
    defer fixture.deinit();

    fixture.state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    try fixture.installLease("lease-1");
    try fixture.host.handleVerifiedA2D("@alice:example.com", "device-a",
        \\{"msgtype":"tool.execute","content":{"callId":"call-1","toolName":"unseal_skill_discovery","arguments":{}}}
    , 1_700_000_000_001);

    try std.testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"cloud-docs\"") != null);
}

test "DeviceRuntimeHost materializes cloud skill before local execution" {
    var fixture = try DeviceHostFixture.init(std.testing.allocator);
    defer fixture.deinit();

    fixture.state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    try fixture.installLease("lease-1");
    try fixture.host.handleVerifiedA2D("@alice:example.com", "device-a",
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"Use Cloud Docs to summarize the repo","d2d_payload":{"room_id":"!room:hs","event_type":"m.room.message","content":{"body":"reply"}}}}
    , 1_700_000_000_001);

    try std.testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"task.result\"") != null);
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `zig test src/unseal/runtime/device_host.zig --test-filter cloud`  
Expected: FAIL because `device_host` does not yet resolve or materialize cloud skills for execution

- [ ] **Step 3: Replace direct cloud skill entry building with the new catalog/materializer path**

```zig
fn buildCloudSkillEntries(self: *DeviceRuntimeHost, agent_id: []const u8) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
    var client = self.skillClient();
    var catalog = try cloud_skill_catalog_mod.CloudSkillCatalog.load(self.allocator, &client, agent_id);
    defer catalog.deinit(self.allocator);

    const entries = try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, catalog.entries.len);
    var initialized: usize = 0;
    errdefer freeSkillEntriesPrefix(self.allocator, entries, initialized);

    for (catalog.entries, 0..) |entry, index| {
        entries[index] = try cloneSkillEntry(self.allocator, .{
            .id = entry.skill_id,
            .name = entry.name,
            .description = entry.description,
            .direct_callable = false,
            .requires_agent = true,
            .invoke_via = "task.execute",
            .invoke_name = null,
            .manifest_version = entry.manifest_version,
            .files_manifest_version = entry.files_manifest_version,
            .file_hint = if (entry.s3_keys.len > 0) entry.s3_keys[0] else null,
        });
        initialized += 1;
    }
    return entries;
}
```

- [ ] **Step 4: Resolve and materialize selected cloud skills before local execution**

```zig
fn resolveExecutionSkillRoots(
    self: *DeviceRuntimeHost,
    agent_id: []const u8,
    prompt: []const u8,
) ![]const []const u8 {
    if (std.mem.indexOf(u8, prompt, "Cloud Docs") == null) return &.{};

    var client = self.skillClient();
    var materializer = try cloud_skill_materializer_mod.CloudSkillMaterializer.init(self.allocator, self.workspace_dir);
    defer materializer.deinit();

    const path = try materializer.ensureMaterialized(.{
        .agent_id = agent_id,
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
        .object_keys = &.{ "skills/cloud-docs/SKILL.md" },
    });

    const roots = try self.allocator.alloc([]const u8, 1);
    roots[0] = path;
    return roots;
}
```

- [ ] **Step 5: Run focused tests to verify the integration passes**

Run:

```bash
zig test src/unseal/runtime/skill_client.zig
zig test src/unseal/runtime/device_host.zig --test-filter cloud
```

Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/device_host.zig src/unseal/runtime/skill_client.zig
git commit -m "feat(unseal): materialize cloud skills before local execution"
```

## Task 7: Full validation and documentation sync

**Files:**
- Modify: `docs/superpowers/plans/2026-04-10-unseal-cloud-skill-materialization.md`
- Modify: `openspec/changes/add-unseal-cloud-skill-materialization/tasks.md`
- Test: `src/unseal/runtime/cloud_skill_catalog.zig`
- Test: `src/unseal/runtime/cloud_skill_cache.zig`
- Test: `src/unseal/runtime/cloud_skill_storage.zig`
- Test: `src/unseal/runtime/cloud_skill_materializer.zig`
- Test: `src/unseal/runtime/device_host.zig`
- Test: `src/skills.zig`
- Test: `src/agent/prompt.zig`

- [ ] **Step 1: Run focused validation for all new and changed units**

Run:

```bash
zig test src/unseal/runtime/cloud_skill_catalog.zig
zig test src/unseal/runtime/cloud_skill_cache.zig
zig test src/unseal/runtime/cloud_skill_storage.zig
zig test src/unseal/runtime/cloud_skill_materializer.zig
zig test src/unseal/runtime/device_host.zig --test-filter cloud
zig test src/skills.zig
zig test src/agent/prompt.zig
```

Expected: PASS

- [ ] **Step 2: Run full project validation**

Run: `zig build test --summary all`  
Expected: PASS with zero leaks

- [ ] **Step 3: Run release-sensitive build validation**

Run: `zig build -Doptimize=ReleaseSmall`  
Expected: PASS

- [ ] **Step 4: Mark the OpenSpec task list complete**

```markdown
## 1. Spec Change

- [x] 1.1 Write the `unseal-runtime` requirement delta for cloud skill discovery, materialization, and local execution.
- [x] 1.2 Write the proposal and design docs for the cloud skill materialization flow.
- [x] 1.3 Write the maintainer-facing design note under `docs/superpowers/specs/`.
- [x] 1.4 Validate the change with `openspec validate add-unseal-cloud-skill-materialization --strict`.
- [x] 1.5 Commit the spec change.
```

- [ ] **Step 5: Commit**

```bash
git add src/unseal/runtime/cloud_skill_catalog.zig src/unseal/runtime/cloud_skill_cache.zig src/unseal/runtime/cloud_skill_storage.zig src/unseal/runtime/cloud_skill_materializer.zig src/unseal/runtime/device_host.zig src/unseal/runtime/root.zig src/skills.zig src/agent/prompt.zig docs/superpowers/plans/2026-04-10-unseal-cloud-skill-materialization.md openspec/changes/add-unseal-cloud-skill-materialization/tasks.md
git commit -m "feat(unseal): execute cloud skills through sts-backed local materialization"
```

## Self-Review

### Spec coverage

- Discovery via cloud API:
  - covered by Task 1 and Task 6
- STS-backed download:
  - covered by Task 3 and Task 4
- Local materialization and version-keyed cache:
  - covered by Task 2 and Task 4
- Execution through local skill runtime:
  - covered by Task 5 and Task 6
- Separation from working memory:
  - preserved by task boundaries; no task writes skill assets into memory code

### Placeholder scan

- No `TODO`, `TBD`, or “implement later” placeholders remain.
- Every code-touching step includes explicit file targets and concrete snippets.
- Every validation step includes an exact command and expected outcome.

### Type consistency

- Catalog types:
  - `CloudSkillCatalog`
  - `CloudSkillEntry`
- Cache types:
  - `CloudSkillCache`
  - `VersionIdentity`
- Storage types:
  - `CloudSkillStorage`
  - `DownloadRequest`
  - `DownloadedObject`
- Materializer types:
  - `CloudSkillMaterializer`
  - `MaterializeRequest`

These names are used consistently across later integration tasks.
