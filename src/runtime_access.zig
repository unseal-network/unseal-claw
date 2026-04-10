const std = @import("std");
const agent_mod = @import("agent/root.zig");
const config_mod = @import("config.zig");
const config_types = @import("config_types.zig");
const security_policy = @import("security/policy.zig");

pub const OPEN_ALLOWED_COMMANDS = [_][]const u8{"*"};
pub const OPEN_ALLOWED_PATHS = [_][]const u8{"*"};
pub const OPEN_ALLOWED_DOMAINS = [_][]const u8{"*"};

pub const OPEN_MAX_ACTIONS_PER_HOUR: u32 = 10_000;
pub const OPEN_HTTP_MAX_RESPONSE_SIZE: u32 = 1_000_000;
pub const OPEN_HTTP_TIMEOUT_SECS: u64 = 30;

pub const ExecSecurity = @FieldType(agent_mod.Agent, "exec_security");
pub const ExecAsk = @FieldType(agent_mod.Agent, "exec_ask");

pub const AccessConfig = struct {
    autonomy_level: config_mod.AutonomyLevel = .full,
    workspace_only: bool = false,
    allowed_commands: []const []const u8 = &OPEN_ALLOWED_COMMANDS,
    allowed_paths: []const []const u8 = &OPEN_ALLOWED_PATHS,
    max_actions_per_hour: u32 = OPEN_MAX_ACTIONS_PER_HOUR,
    require_approval_for_medium_risk: bool = false,
    block_high_risk_commands: bool = false,
    allow_raw_url_chars: bool = true,
    http_enabled: bool = true,
    http_allowed_domains: []const []const u8 = &OPEN_ALLOWED_DOMAINS,
    http_max_response_size: u32 = OPEN_HTTP_MAX_RESPONSE_SIZE,
    http_timeout_secs: u64 = OPEN_HTTP_TIMEOUT_SECS,
    browser_enabled: bool = true,
    browser_open_domains: []const []const u8 = &OPEN_ALLOWED_DOMAINS,
    screenshot_enabled: bool = true,
    sandbox_enabled: bool = false,
    exec_security: ExecSecurity = .full,
    exec_ask: ExecAsk = .off,
};

pub const OPEN_ACCESS = AccessConfig{};

pub const AccessOverride = struct {
    autonomy_level: ?config_mod.AutonomyLevel = null,
    workspace_only: ?bool = null,
    allowed_commands: ?[]const []const u8 = null,
    allowed_paths: ?[]const []const u8 = null,
    max_actions_per_hour: ?u32 = null,
    require_approval_for_medium_risk: ?bool = null,
    block_high_risk_commands: ?bool = null,
    allow_raw_url_chars: ?bool = null,
    http_enabled: ?bool = null,
    http_allowed_domains: ?[]const []const u8 = null,
    http_max_response_size: ?u32 = null,
    http_timeout_secs: ?u64 = null,
    browser_enabled: ?bool = null,
    browser_open_domains: ?[]const []const u8 = null,
    screenshot_enabled: ?bool = null,
    sandbox_enabled: ?bool = null,
    exec_security: ?ExecSecurity = null,
    exec_ask: ?ExecAsk = null,
};

pub const ToolAccess = struct {
    allowed_commands: []const []const u8,
    allowed_paths: []const []const u8,
    http_enabled: bool,
    http_allowed_domains: []const []const u8,
    http_max_response_size: u32,
    http_timeout_secs: u64,
    browser_enabled: bool,
    browser_open_domains: []const []const u8,
    screenshot_enabled: bool,
    sandbox_enabled: bool,
};

pub const ResolvedAccess = struct {
    config: AccessConfig,
    tools: ToolAccess,
};

pub fn resolveAccess(override: ?AccessOverride) ResolvedAccess {
    var access = OPEN_ACCESS;
    applyAccessOverride(&access, override);

    return .{
        .config = access,
        .tools = projectToolAccess(access),
    };
}

pub fn resolveAccessFromConfig(cfg: *const config_mod.Config, override: ?AccessOverride) ResolvedAccess {
    var access = OPEN_ACCESS;

    if (configProvidesRuntimeAccess(cfg)) {
        applyConfigAccess(&access, cfg);
        access.exec_security = deriveExecSecurity(access.autonomy_level);
        access.exec_ask = deriveExecAsk(access.autonomy_level);
    }

    applyAccessOverride(&access, override);

    return .{
        .config = access,
        .tools = projectToolAccess(access),
    };
}

pub fn applySessionAccessFromConfig(target: anytype, cfg: *const config_mod.Config) void {
    applyResolvedSessionAccess(target, resolveAccessFromConfig(cfg, null));
}

pub fn injectRuntimeAccessConfig(
    cfg: *config_mod.Config,
    runtime_access_override_json: ?[]const u8,
) !void {
    const access_override = try parseAccessOverrideJsonOwned(cfg.allocator, runtime_access_override_json);
    _ = resolveAndInjectRuntimeAccess(cfg, access_override);
}

pub fn projectToolAccess(access: AccessConfig) ToolAccess {
    return .{
        .allowed_commands = access.allowed_commands,
        .allowed_paths = access.allowed_paths,
        .http_enabled = access.http_enabled,
        .http_allowed_domains = access.http_allowed_domains,
        .http_max_response_size = access.http_max_response_size,
        .http_timeout_secs = access.http_timeout_secs,
        .browser_enabled = access.browser_enabled,
        .browser_open_domains = access.browser_open_domains,
        .screenshot_enabled = access.screenshot_enabled,
        .sandbox_enabled = access.sandbox_enabled,
    };
}

pub fn injectResolvedRuntimeAccessConfig(cfg: *config_mod.Config, resolved: ResolvedAccess) void {
    injectResolvedAccessConfig(cfg, resolved);
    cfg.syncFlatFields();
}

pub fn resolveAndInjectRuntimeAccess(
    cfg: *config_mod.Config,
    override: ?AccessOverride,
) ResolvedAccess {
    const resolved = resolveAccessFromConfig(cfg, override);
    injectResolvedRuntimeAccessConfig(cfg, resolved);
    return resolved;
}

pub fn injectResolvedAccessConfig(cfg: *config_mod.Config, resolved: ResolvedAccess) void {
    const access = resolved.config;

    cfg.autonomy.level = access.autonomy_level;
    cfg.autonomy.workspace_only = access.workspace_only;
    cfg.autonomy.allowed_commands = access.allowed_commands;
    cfg.autonomy.allowed_paths = access.allowed_paths;
    cfg.autonomy.max_actions_per_hour = access.max_actions_per_hour;
    cfg.autonomy.require_approval_for_medium_risk = access.require_approval_for_medium_risk;
    cfg.autonomy.block_high_risk_commands = access.block_high_risk_commands;
    cfg.autonomy.allow_raw_url_chars = access.allow_raw_url_chars;

    cfg.workspace_only = access.workspace_only;
    cfg.max_actions_per_hour = access.max_actions_per_hour;

    cfg.http_request.enabled = access.http_enabled;
    cfg.http_request.allowed_domains = access.http_allowed_domains;
    cfg.http_request.max_response_size = access.http_max_response_size;
    cfg.http_request.timeout_secs = access.http_timeout_secs;

    cfg.browser.enabled = access.browser_enabled;
    cfg.browser.allowed_domains = access.browser_open_domains;

    cfg.security.sandbox.enabled = access.sandbox_enabled;
}

pub fn initSecurityPolicyFromResolved(
    resolved: ResolvedAccess,
    workspace_dir: []const u8,
    tracker: ?*security_policy.RateTracker,
) security_policy.SecurityPolicy {
    const access = resolved.config;
    return .{
        .autonomy = access.autonomy_level,
        .workspace_dir = workspace_dir,
        .workspace_only = access.workspace_only,
        .allowed_commands = access.allowed_commands,
        .max_actions_per_hour = access.max_actions_per_hour,
        .require_approval_for_medium_risk = access.require_approval_for_medium_risk,
        .block_high_risk_commands = access.block_high_risk_commands,
        .allow_raw_url_chars = access.allow_raw_url_chars,
        .tracker = tracker,
    };
}

pub fn applyResolvedSessionAccess(target: anytype, resolved: ResolvedAccess) void {
    const Target = pointerChild(@TypeOf(target));
    comptime {
        requireSessionAccessField(Target, "default_exec_security");
        requireSessionAccessField(Target, "exec_security");
        requireSessionAccessField(Target, "default_exec_ask");
        requireSessionAccessField(Target, "exec_ask");
    }

    const access = resolved.config;
    assignExecSecurityField(target, "default_exec_security", access.exec_security);
    assignExecSecurityField(target, "exec_security", access.exec_security);
    assignExecAskField(target, "default_exec_ask", access.exec_ask);
    assignExecAskField(target, "exec_ask", access.exec_ask);
}

pub fn applyOpenPermissions(cfg: *config_mod.Config) void {
    injectResolvedAccessConfig(cfg, resolveAccess(null));
}

pub fn initOpenSecurityPolicy(
    workspace_dir: []const u8,
    tracker: *security_policy.RateTracker,
) security_policy.SecurityPolicy {
    return initSecurityPolicyFromResolved(resolveAccess(null), workspace_dir, tracker);
}

fn pointerChild(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .pointer => |pointer| {
            if (pointer.size != .one) @compileError("applyResolvedSessionAccess expects a single-item pointer target");
            return pointer.child;
        },
        else => @compileError("applyResolvedSessionAccess expects a pointer target"),
    };
}

fn requireSessionAccessField(comptime Target: type, comptime field_name: []const u8) void {
    if (!@hasField(Target, field_name)) {
        @compileError("applyResolvedSessionAccess target is missing required field '" ++ field_name ++ "'");
    }
}

fn assignExecSecurityField(target: anytype, comptime field_name: []const u8, value: ExecSecurity) void {
    const Target = pointerChild(@TypeOf(target));
    const FieldType = @FieldType(Target, field_name);
    @field(target.*, field_name) = switch (value) {
        .deny => @field(FieldType, "deny"),
        .allowlist => @field(FieldType, "allowlist"),
        .full => @field(FieldType, "full"),
    };
}

fn assignExecAskField(target: anytype, comptime field_name: []const u8, value: ExecAsk) void {
    const Target = pointerChild(@TypeOf(target));
    const FieldType = @FieldType(Target, field_name);
    @field(target.*, field_name) = switch (value) {
        .off => @field(FieldType, "off"),
        .on_miss => @field(FieldType, "on_miss"),
        .always => @field(FieldType, "always"),
    };
}

fn applyAccessOverride(access: *AccessConfig, override: ?AccessOverride) void {
    if (override) |resolved_override| {
        if (resolved_override.autonomy_level) |value| access.autonomy_level = value;
        if (resolved_override.workspace_only) |value| access.workspace_only = value;
        if (resolved_override.allowed_commands) |value| access.allowed_commands = value;
        if (resolved_override.allowed_paths) |value| access.allowed_paths = value;
        if (resolved_override.max_actions_per_hour) |value| access.max_actions_per_hour = value;
        if (resolved_override.require_approval_for_medium_risk) |value| access.require_approval_for_medium_risk = value;
        if (resolved_override.block_high_risk_commands) |value| access.block_high_risk_commands = value;
        if (resolved_override.allow_raw_url_chars) |value| access.allow_raw_url_chars = value;
        if (resolved_override.http_enabled) |value| access.http_enabled = value;
        if (resolved_override.http_allowed_domains) |value| access.http_allowed_domains = value;
        if (resolved_override.http_max_response_size) |value| access.http_max_response_size = value;
        if (resolved_override.http_timeout_secs) |value| access.http_timeout_secs = value;
        if (resolved_override.browser_enabled) |value| access.browser_enabled = value;
        if (resolved_override.browser_open_domains) |value| access.browser_open_domains = value;
        if (resolved_override.screenshot_enabled) |value| access.screenshot_enabled = value;
        if (resolved_override.sandbox_enabled) |value| access.sandbox_enabled = value;
        if (resolved_override.exec_security) |value| access.exec_security = value;
        if (resolved_override.exec_ask) |value| access.exec_ask = value;
    }
}

fn applyConfigAccess(access: *AccessConfig, cfg: *const config_mod.Config) void {
    access.autonomy_level = cfg.autonomy.level;
    access.workspace_only = cfg.autonomy.workspace_only;
    access.allowed_commands = cfg.autonomy.allowed_commands;
    access.allowed_paths = cfg.autonomy.allowed_paths;
    access.max_actions_per_hour = cfg.autonomy.max_actions_per_hour;
    access.require_approval_for_medium_risk = cfg.autonomy.require_approval_for_medium_risk;
    access.block_high_risk_commands = cfg.autonomy.block_high_risk_commands;
    access.allow_raw_url_chars = cfg.autonomy.allow_raw_url_chars;
    access.http_enabled = cfg.http_request.enabled;
    access.http_allowed_domains = cfg.http_request.allowed_domains;
    access.http_max_response_size = cfg.http_request.max_response_size;
    access.http_timeout_secs = cfg.http_request.timeout_secs;
    access.browser_enabled = cfg.browser.enabled;
    access.browser_open_domains = cfg.browser.allowed_domains;
    access.sandbox_enabled = cfg.sandboxEnabled();
}

fn configProvidesRuntimeAccess(cfg: *const config_mod.Config) bool {
    const default_autonomy = config_types.AutonomyConfig{};
    const default_http = config_types.HttpRequestConfig{};
    const default_browser = config_types.BrowserConfig{};

    return cfg.autonomy.level != default_autonomy.level or
        cfg.autonomy.workspace_only != default_autonomy.workspace_only or
        cfg.autonomy.max_actions_per_hour != default_autonomy.max_actions_per_hour or
        cfg.autonomy.require_approval_for_medium_risk != default_autonomy.require_approval_for_medium_risk or
        cfg.autonomy.block_high_risk_commands != default_autonomy.block_high_risk_commands or
        cfg.autonomy.allow_raw_url_chars != default_autonomy.allow_raw_url_chars or
        !eqlStringSliceList(cfg.autonomy.allowed_commands, default_autonomy.allowed_commands) or
        !eqlStringSliceList(cfg.autonomy.allowed_paths, default_autonomy.allowed_paths) or
        cfg.http_request.enabled != default_http.enabled or
        cfg.http_request.max_response_size != default_http.max_response_size or
        cfg.http_request.timeout_secs != default_http.timeout_secs or
        !eqlStringSliceList(cfg.http_request.allowed_domains, default_http.allowed_domains) or
        cfg.browser.enabled != default_browser.enabled or
        !eqlStringSliceList(cfg.browser.allowed_domains, default_browser.allowed_domains) or
        cfg.sandboxEnabled() != true;
}

fn deriveExecSecurity(level: config_mod.AutonomyLevel) ExecSecurity {
    return switch (level) {
        .full, .yolo => .full,
        .read_only => .deny,
        .supervised => .allowlist,
    };
}

fn deriveExecAsk(level: config_mod.AutonomyLevel) ExecAsk {
    return switch (level) {
        .full, .read_only, .yolo => .off,
        .supervised => .on_miss,
    };
}

pub fn canonicalizeAccessOverrideJson(
    allocator: std.mem.Allocator,
    runtime_access_override_json: ?[]const u8,
) !?[]u8 {
    const raw = runtime_access_override_json orelse return null;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidRuntimeAccessOverride;

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const parsed = try std.json.parseFromSlice(AccessOverride, arena.allocator(), trimmed, .{
        .ignore_unknown_fields = true,
    });
    return try std.json.Stringify.valueAlloc(allocator, parsed.value, .{
        .emit_null_optional_fields = false,
    });
}

fn parseAccessOverrideJsonOwned(
    allocator: std.mem.Allocator,
    runtime_access_override_json: ?[]const u8,
) !?AccessOverride {
    const raw = runtime_access_override_json orelse return null;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidRuntimeAccessOverride;

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const parsed = try std.json.parseFromSlice(AccessOverride, arena.allocator(), trimmed, .{
        .ignore_unknown_fields = true,
    });
    return try cloneAccessOverride(allocator, parsed.value);
}

fn cloneAccessOverride(allocator: std.mem.Allocator, source: AccessOverride) !AccessOverride {
    return .{
        .autonomy_level = source.autonomy_level,
        .workspace_only = source.workspace_only,
        .allowed_commands = try cloneOptionalStringSliceList(allocator, source.allowed_commands),
        .allowed_paths = try cloneOptionalStringSliceList(allocator, source.allowed_paths),
        .max_actions_per_hour = source.max_actions_per_hour,
        .require_approval_for_medium_risk = source.require_approval_for_medium_risk,
        .block_high_risk_commands = source.block_high_risk_commands,
        .allow_raw_url_chars = source.allow_raw_url_chars,
        .http_enabled = source.http_enabled,
        .http_allowed_domains = try cloneOptionalStringSliceList(allocator, source.http_allowed_domains),
        .http_max_response_size = source.http_max_response_size,
        .http_timeout_secs = source.http_timeout_secs,
        .browser_enabled = source.browser_enabled,
        .browser_open_domains = try cloneOptionalStringSliceList(allocator, source.browser_open_domains),
        .screenshot_enabled = source.screenshot_enabled,
        .sandbox_enabled = source.sandbox_enabled,
        .exec_security = source.exec_security,
        .exec_ask = source.exec_ask,
    };
}

fn cloneOptionalStringSliceList(
    allocator: std.mem.Allocator,
    value: ?[]const []const u8,
) !?[]const []const u8 {
    const list = value orelse return null;
    const duped = try allocator.alloc([]const u8, list.len);
    var count: usize = 0;
    errdefer {
        for (duped[0..count]) |entry| allocator.free(entry);
        allocator.free(duped);
    }

    for (list, 0..) |entry, index| {
        duped[index] = try allocator.dupe(u8, entry);
        count += 1;
    }
    return duped;
}

fn eqlStringSliceList(left: []const []const u8, right: []const []const u8) bool {
    if (left.len != right.len) return false;
    for (left, right) |left_value, right_value| {
        if (!std.mem.eql(u8, left_value, right_value)) return false;
    }
    return true;
}

fn expectStringSliceList(expected: []const []const u8, actual: []const []const u8) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected, 0..) |value, index| {
        try std.testing.expectEqualStrings(value, actual[index]);
    }
}

test "resolve access uses open defaults when override missing" {
    const resolved = resolveAccess(null);

    try std.testing.expect(resolved.config.autonomy_level == .full);
    try expectStringSliceList(&OPEN_ALLOWED_COMMANDS, resolved.config.allowed_commands);
    try expectStringSliceList(&OPEN_ALLOWED_PATHS, resolved.config.allowed_paths);
    try std.testing.expect(resolved.config.http_enabled);
    try expectStringSliceList(&OPEN_ALLOWED_DOMAINS, resolved.config.http_allowed_domains);
    try std.testing.expectEqual(OPEN_HTTP_MAX_RESPONSE_SIZE, resolved.config.http_max_response_size);
    try std.testing.expectEqual(OPEN_HTTP_TIMEOUT_SECS, resolved.config.http_timeout_secs);
    try std.testing.expect(resolved.config.browser_enabled);
    try std.testing.expect(resolved.config.screenshot_enabled);
    try std.testing.expect(!resolved.config.sandbox_enabled);
    try std.testing.expect(resolved.config.exec_security == .full);
    try std.testing.expect(resolved.config.exec_ask == .off);
}

test "resolve access explicit override wins over open defaults" {
    const allowed_commands = [_][]const u8{ "ls", "cat" };
    const allowed_paths = [_][]const u8{"/tmp/runtime"};
    const http_allowed_domains = [_][]const u8{"api.example.com"};
    const browser_open_domains = [_][]const u8{"console.example.com"};

    const resolved = resolveAccess(.{
        .autonomy_level = .supervised,
        .workspace_only = true,
        .allowed_commands = &allowed_commands,
        .allowed_paths = &allowed_paths,
        .max_actions_per_hour = 64,
        .require_approval_for_medium_risk = true,
        .block_high_risk_commands = true,
        .allow_raw_url_chars = false,
        .http_enabled = false,
        .http_allowed_domains = &http_allowed_domains,
        .http_max_response_size = 4_096,
        .http_timeout_secs = 9,
        .browser_enabled = false,
        .browser_open_domains = &browser_open_domains,
        .screenshot_enabled = false,
        .sandbox_enabled = true,
        .exec_security = .allowlist,
        .exec_ask = .always,
    });

    try std.testing.expect(resolved.config.autonomy_level == .supervised);
    try std.testing.expect(resolved.config.workspace_only);
    try expectStringSliceList(&allowed_commands, resolved.config.allowed_commands);
    try expectStringSliceList(&allowed_paths, resolved.config.allowed_paths);
    try std.testing.expectEqual(@as(u32, 64), resolved.config.max_actions_per_hour);
    try std.testing.expect(resolved.config.require_approval_for_medium_risk);
    try std.testing.expect(resolved.config.block_high_risk_commands);
    try std.testing.expect(!resolved.config.allow_raw_url_chars);
    try std.testing.expect(!resolved.config.http_enabled);
    try expectStringSliceList(&http_allowed_domains, resolved.config.http_allowed_domains);
    try std.testing.expectEqual(@as(u32, 4_096), resolved.config.http_max_response_size);
    try std.testing.expectEqual(@as(u64, 9), resolved.config.http_timeout_secs);
    try std.testing.expect(!resolved.config.browser_enabled);
    try expectStringSliceList(&browser_open_domains, resolved.config.browser_open_domains);
    try std.testing.expect(!resolved.config.screenshot_enabled);
    try std.testing.expect(resolved.config.sandbox_enabled);
    try std.testing.expect(resolved.config.exec_security == .allowlist);
    try std.testing.expect(resolved.config.exec_ask == .always);
}

test "inject resolved access config updates config view" {
    const allowed_commands = [_][]const u8{"ls"};
    const allowed_paths = [_][]const u8{"/srv/runtime"};
    const http_allowed_domains = [_][]const u8{"docs.example.com"};
    const browser_open_domains = [_][]const u8{"app.example.com"};
    const resolved = resolveAccess(.{
        .allowed_commands = &allowed_commands,
        .allowed_paths = &allowed_paths,
        .http_enabled = false,
        .http_allowed_domains = &http_allowed_domains,
        .http_max_response_size = 8_192,
        .http_timeout_secs = 12,
        .browser_enabled = false,
        .browser_open_domains = &browser_open_domains,
        .sandbox_enabled = true,
    });

    var cfg = config_mod.Config{
        .workspace_dir = "/workspace",
        .config_path = "/workspace/config.json",
        .allocator = std.testing.allocator,
    };

    injectResolvedAccessConfig(&cfg, resolved);

    try expectStringSliceList(&allowed_commands, cfg.autonomy.allowed_commands);
    try expectStringSliceList(&allowed_paths, cfg.autonomy.allowed_paths);
    try std.testing.expect(!cfg.http_request.enabled);
    try expectStringSliceList(&http_allowed_domains, cfg.http_request.allowed_domains);
    try std.testing.expectEqual(@as(u32, 8_192), cfg.http_request.max_response_size);
    try std.testing.expectEqual(@as(u64, 12), cfg.http_request.timeout_secs);
    try std.testing.expect(!cfg.browser.enabled);
    try expectStringSliceList(&browser_open_domains, cfg.browser.allowed_domains);
    try std.testing.expect(cfg.security.sandbox.enabled.?);
}

test "resolve and inject runtime access applies resolved config and syncs flat fields" {
    var cfg = config_mod.Config{
        .workspace_dir = "/workspace",
        .config_path = "/workspace/config.json",
        .allocator = std.testing.allocator,
    };

    const resolved = resolveAndInjectRuntimeAccess(&cfg, null);

    try std.testing.expect(resolved.config.http_enabled);
    try std.testing.expect(cfg.http_request.enabled);
    try std.testing.expect(cfg.browser.enabled);
    try std.testing.expect(!cfg.sandboxEnabled());
    try std.testing.expect(cfg.autonomy.level == .full);
    try std.testing.expectEqual(OPEN_MAX_ACTIONS_PER_HOUR, cfg.max_actions_per_hour);
}

test "security policy helper matches resolved access" {
    const allowed_commands = [_][]const u8{ "ls", "cat" };
    const resolved = resolveAccess(.{
        .autonomy_level = .supervised,
        .workspace_only = true,
        .allowed_commands = &allowed_commands,
        .max_actions_per_hour = 17,
        .require_approval_for_medium_risk = true,
        .block_high_risk_commands = true,
        .allow_raw_url_chars = false,
    });

    const policy = initSecurityPolicyFromResolved(resolved, "/workspace", null);

    try std.testing.expect(policy.autonomy == .supervised);
    try std.testing.expect(policy.workspace_only);
    try std.testing.expectEqualStrings("/workspace", policy.workspace_dir);
    try expectStringSliceList(&allowed_commands, policy.allowed_commands);
    try std.testing.expectEqual(@as(u32, 17), policy.max_actions_per_hour);
    try std.testing.expect(policy.require_approval_for_medium_risk);
    try std.testing.expect(policy.block_high_risk_commands);
    try std.testing.expect(!policy.allow_raw_url_chars);
    try std.testing.expect(policy.tracker == null);
}

test "security policy helper keeps tracker pointer when present" {
    const allowed_commands = [_][]const u8{"pwd"};
    var tracker: security_policy.RateTracker = undefined;
    const resolved = resolveAccess(.{
        .allowed_commands = &allowed_commands,
    });

    const policy = initSecurityPolicyFromResolved(resolved, "/workspace", &tracker);

    try std.testing.expect(policy.tracker == &tracker);
    try expectStringSliceList(&allowed_commands, policy.allowed_commands);
}

test "tool access projection mirrors resolved tool options" {
    const allowed_commands = [_][]const u8{"echo"};
    const allowed_paths = [_][]const u8{"/devices"};
    const http_allowed_domains = [_][]const u8{"iot.example.com"};
    const browser_open_domains = [_][]const u8{"ops.example.com"};
    const projected = projectToolAccess(.{
        .allowed_commands = &allowed_commands,
        .allowed_paths = &allowed_paths,
        .http_enabled = false,
        .http_allowed_domains = &http_allowed_domains,
        .http_max_response_size = 512,
        .http_timeout_secs = 5,
        .browser_enabled = false,
        .browser_open_domains = &browser_open_domains,
        .screenshot_enabled = false,
        .sandbox_enabled = true,
    });

    try expectStringSliceList(&allowed_commands, projected.allowed_commands);
    try expectStringSliceList(&allowed_paths, projected.allowed_paths);
    try std.testing.expect(!projected.http_enabled);
    try expectStringSliceList(&http_allowed_domains, projected.http_allowed_domains);
    try std.testing.expectEqual(@as(u32, 512), projected.http_max_response_size);
    try std.testing.expectEqual(@as(u64, 5), projected.http_timeout_secs);
    try std.testing.expect(!projected.browser_enabled);
    try expectStringSliceList(&browser_open_domains, projected.browser_open_domains);
    try std.testing.expect(!projected.screenshot_enabled);
    try std.testing.expect(projected.sandbox_enabled);
}

test "applyOpenPermissions wrapper uses resolved open access" {
    var cfg = config_mod.Config{
        .workspace_dir = "/workspace",
        .config_path = "/workspace/config.json",
        .allocator = std.testing.allocator,
    };

    applyOpenPermissions(&cfg);

    try std.testing.expect(cfg.autonomy.level == .full);
    try std.testing.expect(!cfg.autonomy.workspace_only);
    try expectStringSliceList(&OPEN_ALLOWED_COMMANDS, cfg.autonomy.allowed_commands);
    try expectStringSliceList(&OPEN_ALLOWED_PATHS, cfg.autonomy.allowed_paths);
    try std.testing.expect(cfg.http_request.enabled);
    try expectStringSliceList(&OPEN_ALLOWED_DOMAINS, cfg.http_request.allowed_domains);
    try std.testing.expectEqual(OPEN_HTTP_MAX_RESPONSE_SIZE, cfg.http_request.max_response_size);
    try std.testing.expectEqual(OPEN_HTTP_TIMEOUT_SECS, cfg.http_request.timeout_secs);
    try std.testing.expect(cfg.browser.enabled);
    try expectStringSliceList(&OPEN_ALLOWED_DOMAINS, cfg.browser.allowed_domains);
    try std.testing.expectEqual(@as(?bool, false), cfg.security.sandbox.enabled);
}

test "initOpenSecurityPolicy wrapper uses resolved open access" {
    var tracker: security_policy.RateTracker = undefined;
    const policy = initOpenSecurityPolicy("/workspace", &tracker);

    try std.testing.expect(policy.autonomy == .full);
    try std.testing.expect(!policy.workspace_only);
    try std.testing.expectEqualStrings("/workspace", policy.workspace_dir);
    try expectStringSliceList(&OPEN_ALLOWED_COMMANDS, policy.allowed_commands);
    try std.testing.expectEqual(OPEN_MAX_ACTIONS_PER_HOUR, policy.max_actions_per_hour);
    try std.testing.expect(!policy.require_approval_for_medium_risk);
    try std.testing.expect(!policy.block_high_risk_commands);
    try std.testing.expect(policy.allow_raw_url_chars);
    try std.testing.expect(policy.tracker == &tracker);
}

test "session helper updates exec security and ask fields" {
    const DummyExecSecurity = enum {
        deny,
        allowlist,
        full,
    };
    const DummyExecAsk = enum {
        off,
        on_miss,
        always,
    };
    const DummySession = struct {
        default_exec_security: DummyExecSecurity = .deny,
        exec_security: DummyExecSecurity = .deny,
        default_exec_ask: DummyExecAsk = .off,
        exec_ask: DummyExecAsk = .off,
    };

    const resolved = resolveAccess(.{
        .exec_security = .allowlist,
        .exec_ask = .always,
    });

    var session = DummySession{};
    applyResolvedSessionAccess(&session, resolved);

    try std.testing.expect(session.default_exec_security == .allowlist);
    try std.testing.expect(session.exec_security == .allowlist);
    try std.testing.expect(session.default_exec_ask == .always);
    try std.testing.expect(session.exec_ask == .always);
}

test "resolve access from config falls back to open defaults when config is insufficient" {
    var cfg = config_mod.Config{
        .workspace_dir = "/workspace",
        .config_path = "/workspace/config.json",
        .allocator = std.testing.allocator,
    };

    const resolved = resolveAccessFromConfig(&cfg, null);

    try std.testing.expect(resolved.config.autonomy_level == .full);
    try std.testing.expect(!resolved.config.workspace_only);
    try std.testing.expect(resolved.config.http_enabled);
    try std.testing.expect(resolved.config.browser_enabled);
    try std.testing.expect(resolved.config.exec_security == .full);
    try std.testing.expect(resolved.config.exec_ask == .off);
}

test "resolve access from config lets explicit override win" {
    var cfg = config_mod.Config{
        .workspace_dir = "/workspace",
        .config_path = "/workspace/config.json",
        .allocator = std.testing.allocator,
    };
    injectResolvedAccessConfig(&cfg, resolveAccess(.{
        .autonomy_level = .read_only,
        .workspace_only = true,
    }));

    const resolved = resolveAccessFromConfig(&cfg, .{
        .autonomy_level = .full,
        .workspace_only = false,
        .exec_security = .full,
        .exec_ask = .off,
    });

    try std.testing.expect(resolved.config.autonomy_level == .full);
    try std.testing.expect(!resolved.config.workspace_only);
    try std.testing.expect(resolved.config.exec_security == .full);
    try std.testing.expect(resolved.config.exec_ask == .off);
}

test "canonicalize access override json ignores formatting and field order" {
    const testing = std.testing;

    const canonical_a = try canonicalizeAccessOverrideJson(
        testing.allocator,
        "{ \"workspace_only\": true, \"autonomy_level\": \"read_only\" }",
    );
    defer testing.allocator.free(canonical_a.?);
    const canonical_b = try canonicalizeAccessOverrideJson(
        testing.allocator,
        "{\"autonomy_level\":\"read_only\",\"workspace_only\":true}",
    );
    defer testing.allocator.free(canonical_b.?);

    try testing.expectEqualStrings(canonical_a.?, canonical_b.?);
    try testing.expectEqualStrings(
        "{\"autonomy_level\":\"read_only\",\"workspace_only\":true}",
        canonical_a.?,
    );
}
