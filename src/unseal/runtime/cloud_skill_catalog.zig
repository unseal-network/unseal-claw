const std = @import("std");
const skill_client_mod = @import("skill_client.zig");

const CaptureState = struct {
    allocator: std.mem.Allocator,
    body: []const u8 = "{}",
    status: u16 = 200,
    method: ?[]u8 = null,
    url: ?[]u8 = null,
    body_copy: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.method) |value| self.allocator.free(value);
        if (self.url) |value| self.allocator.free(value);
        if (self.body_copy) |value| self.allocator.free(value);
    }
};

var capture_state: ?*CaptureState = null;

fn captureTransport(_: *anyopaque, allocator: std.mem.Allocator, method: []const u8, path: []const u8, body_json: ?[]const u8) ![]u8 {
    const state = capture_state orelse return error.MissingCaptureState;
    if (state.method) |value| state.allocator.free(value);
    if (state.url) |value| state.allocator.free(value);
    if (state.body_copy) |value| state.allocator.free(value);

    state.method = try state.allocator.dupe(u8, method);
    state.url = try state.allocator.dupe(u8, path);
    state.body_copy = if (body_json) |body| try state.allocator.dupe(u8, body) else null;
    return try allocator.dupe(u8, state.body);
}

pub const CloudSkillEntry = struct {
    skill_id: []u8,
    name: []u8,
    description: ?[]u8 = null,
    manifest_version: ?[]u8 = null,
    files_manifest_version: ?[]u8 = null,
    s3_keys: [][]u8,

    pub fn deinit(self: *CloudSkillEntry, allocator: std.mem.Allocator) void {
        allocator.free(self.skill_id);
        allocator.free(self.name);
        if (self.description) |value| allocator.free(value);
        if (self.manifest_version) |value| allocator.free(value);
        if (self.files_manifest_version) |value| allocator.free(value);
        for (self.s3_keys) |value| allocator.free(value);
        allocator.free(self.s3_keys);
        self.* = undefined;
    }
};

fn parseOptionalStringFieldBestEffort(
    allocator: std.mem.Allocator,
    map: std.json.ObjectMap,
    snake_key: []const u8,
    camel_key: []const u8,
) ?[]u8 {
    const value = map.get(snake_key) orelse map.get(camel_key) orelse return null;
    return switch (value) {
        .string => |s| allocator.dupe(u8, s) catch null,
        else => null,
    };
}

fn cloneStringList(allocator: std.mem.Allocator, values: [][]u8) ![][]u8 {
    var out = try allocator.alloc([]u8, values.len);
    var index: usize = 0;
    errdefer {
        for (out[0..index]) |value| allocator.free(value);
        allocator.free(out);
    }

    for (values) |value| {
        out[index] = try allocator.dupe(u8, value);
        index += 1;
    }

    return out;
}

fn parseMetadataFields(
    allocator: std.mem.Allocator,
    metadata_json: ?[]const u8,
) struct { manifest_version: ?[]u8, files_manifest_version: ?[]u8 } {
    if (metadata_json == null) {
        return .{
            .manifest_version = null,
            .files_manifest_version = null,
        };
    }

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, metadata_json.?, .{}) catch {
        return .{
            .manifest_version = null,
            .files_manifest_version = null,
        };
    };
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |value| value,
        else => return .{
            .manifest_version = null,
            .files_manifest_version = null,
        },
    };

    return .{
        .manifest_version = parseOptionalStringFieldBestEffort(allocator, obj, "manifest_version", "manifestVersion"),
        .files_manifest_version = parseOptionalStringFieldBestEffort(allocator, obj, "files_manifest_version", "filesManifestVersion"),
    };
}

fn cloneSkillEntry(
    allocator: std.mem.Allocator,
    record: skill_client_mod.SkillRecord,
) !CloudSkillEntry {
    const skill_id_source = if (record.original_skill_id) |value| value else record.id;
    const skill_id = try allocator.dupe(u8, skill_id_source);
    errdefer allocator.free(skill_id);

    const name = try allocator.dupe(u8, record.name);
    errdefer allocator.free(name);

    const description = if (record.description) |value| try allocator.dupe(u8, value) else null;
    errdefer if (description) |value| allocator.free(value);

    const metadata = parseMetadataFields(allocator, record.metadata_json);

    const s3_keys = if (record.s3_keys) |values|
        try cloneStringList(allocator, values)
    else
        try allocator.alloc([]u8, 0);
    errdefer {
        for (s3_keys) |value| allocator.free(value);
        allocator.free(s3_keys);
    }

    return .{
        .skill_id = skill_id,
        .name = name,
        .description = description,
        .manifest_version = metadata.manifest_version,
        .files_manifest_version = metadata.files_manifest_version,
        .s3_keys = s3_keys,
    };
}

pub const CloudSkillCatalog = struct {
    entries: []CloudSkillEntry,

    pub fn deinit(self: *CloudSkillCatalog, allocator: std.mem.Allocator) void {
        for (self.entries) |*entry| entry.deinit(allocator);
        allocator.free(self.entries);
        self.* = undefined;
    }

    pub fn load(
        allocator: std.mem.Allocator,
        client: *skill_client_mod.SkillClient,
        agent_id: []const u8,
    ) !CloudSkillCatalog {
        var response = try client.listAgentAvailableSkills(agent_id);
        defer response.deinit(allocator);

        var entries = try allocator.alloc(CloudSkillEntry, response.skills.len);
        var initialized: usize = 0;
        errdefer {
            for (entries[0..initialized]) |*entry| entry.deinit(allocator);
            allocator.free(entries);
        }

        for (response.skills) |record| {
            entries[initialized] = try cloneSkillEntry(allocator, record);
            initialized += 1;
        }

        return .{ .entries = entries };
    }
};

test "CloudSkillCatalog normalizes visible skills for an agent" {
    const testing = std.testing;

    const body =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    var state = CaptureState{
        .allocator = testing.allocator,
        .body = body,
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    var catalog = try CloudSkillCatalog.load(testing.allocator, &client, "@agent:hs");
    defer catalog.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), catalog.entries.len);
    try testing.expectEqualStrings("cloud-docs", catalog.entries[0].skill_id);
    try testing.expectEqualStrings("skill_01J", catalog.entries[0].manifest_version.?);
    try testing.expectEqualStrings("files_01J", catalog.entries[0].files_manifest_version.?);
    try testing.expectEqualStrings("skills/cloud-docs/SKILL.md", catalog.entries[0].s3_keys[0]);
}

test "CloudSkillCatalog prefers original skill id and camelCase metadata keys" {
    const testing = std.testing;

    const body =
        \\{"skills":[{"id":"cloud-docs-instance","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifestVersion":"skill_01J","filesManifestVersion":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    var state = CaptureState{
        .allocator = testing.allocator,
        .body = body,
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    var catalog = try CloudSkillCatalog.load(testing.allocator, &client, "@agent:hs");
    defer catalog.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), catalog.entries.len);
    try testing.expectEqualStrings("cloud-docs", catalog.entries[0].skill_id);
    try testing.expectEqualStrings("skill_01J", catalog.entries[0].manifest_version.?);
    try testing.expectEqualStrings("files_01J", catalog.entries[0].files_manifest_version.?);
}

test "CloudSkillCatalog ignores malformed metadata when normalizing visible skills" {
    const testing = std.testing;

    // Regression: malformed metadata must not abort the entire cloud skill catalog load.
    const body =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":"bad-metadata","createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    var state = CaptureState{
        .allocator = testing.allocator,
        .body = body,
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    var catalog = try CloudSkillCatalog.load(testing.allocator, &client, "@agent:hs");
    defer catalog.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), catalog.entries.len);
    try testing.expectEqualStrings("cloud-docs", catalog.entries[0].skill_id);
    try testing.expect(catalog.entries[0].manifest_version == null);
    try testing.expect(catalog.entries[0].files_manifest_version == null);
}

test "CloudSkillCatalog treats cloud catalog fetch failure as an explicit error" {
    const testing = std.testing;

    var state = CaptureState{
        .allocator = testing.allocator,
        .body = "{\"skills\":null}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = skill_client_mod.SkillClient.init(testing.allocator, undefined, captureTransport);
    try testing.expectError(error.InvalidSkillResponse, CloudSkillCatalog.load(testing.allocator, &client, "@agent:hs"));
}
