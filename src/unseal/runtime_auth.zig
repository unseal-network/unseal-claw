const std = @import("std");
const std_compat = @import("compat");
const setup = @import("setup.zig");

pub const RuntimeAuthConfig = struct {
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    access_token: []const u8,
    device_session_token: ?[]const u8 = null,
    issuer: []const u8,
    credentials_path: ?[]const u8 = null,
    transport: setup.TransportFn,
};

pub const RuntimeAuth = struct {
    allocator: std.mem.Allocator,
    homeserver: []u8,
    user_id: []u8,
    device_id: []u8,
    access_token: []u8,
    device_session_token: ?[]u8,
    issuer: []u8,
    credentials_path: ?[]u8,
    transport: setup.TransportFn,
    mutex: std.Thread.Mutex = .{},

    pub fn initOwned(allocator: std.mem.Allocator, cfg: RuntimeAuthConfig) !RuntimeAuth {
        const homeserver = try allocator.dupe(u8, cfg.homeserver);
        errdefer allocator.free(homeserver);

        const user_id = try allocator.dupe(u8, cfg.user_id);
        errdefer allocator.free(user_id);

        const device_id = try allocator.dupe(u8, cfg.device_id);
        errdefer allocator.free(device_id);

        const access_token = try allocator.dupe(u8, cfg.access_token);
        errdefer allocator.free(access_token);

        const issuer = try allocator.dupe(u8, cfg.issuer);
        errdefer allocator.free(issuer);

        var device_session_token: ?[]u8 = null;
        errdefer if (device_session_token) |value| allocator.free(value);
        if (cfg.device_session_token) |dst| {
            device_session_token = try allocator.dupe(u8, dst);
        }

        var credentials_path: ?[]u8 = null;
        errdefer if (credentials_path) |value| allocator.free(value);
        if (cfg.credentials_path) |path| {
            credentials_path = try allocator.dupe(u8, path);
        }

        return .{
            .allocator = allocator,
            .homeserver = homeserver,
            .user_id = user_id,
            .device_id = device_id,
            .access_token = access_token,
            .device_session_token = device_session_token,
            .issuer = issuer,
            .credentials_path = credentials_path,
            .transport = cfg.transport,
        };
    }

    pub fn deinit(self: *RuntimeAuth) void {
        self.allocator.free(self.homeserver);
        self.allocator.free(self.user_id);
        self.allocator.free(self.device_id);
        self.allocator.free(self.access_token);
        self.allocator.free(self.issuer);
        if (self.device_session_token) |value| self.allocator.free(value);
        if (self.credentials_path) |value| self.allocator.free(value);
        self.* = undefined;
    }

    /// Returns an owned copy of the current access token.
    pub fn currentAccessToken(self: *RuntimeAuth) ![]u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.allocator.dupe(u8, self.access_token);
    }

    pub fn refreshAccessToken(self: *RuntimeAuth, stale_access_token: []const u8) !void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (!std.mem.eql(u8, self.access_token, stale_access_token)) {
            return;
        }

        const device_session_token = self.device_session_token orelse return error.MissingDeviceSessionToken;
        const result = try setup.exchangeDeviceSession(self.allocator, self.transport, self.issuer, device_session_token);
        defer self.allocator.free(result.access_token);

        const fresh_access_token = try self.allocator.dupe(u8, result.access_token);
        errdefer self.allocator.free(fresh_access_token);

        if (self.credentials_path) |path| {
            try setup.saveCredentials(self.allocator, path, .{
                .homeserver = self.homeserver,
                .access_token = fresh_access_token,
                .device_id = self.device_id,
                .user_id = self.user_id,
                .device_session_token = self.device_session_token,
            });
        }

        const old_access_token = self.access_token;
        self.access_token = fresh_access_token;
        self.allocator.free(old_access_token);
    }
};

pub fn initForCredentials(
    allocator: std.mem.Allocator,
    creds: setup.Credentials,
    credentials_path: ?[]const u8,
    transport: setup.TransportFn,
) !?RuntimeAuth {
    const device_session_token = creds.device_session_token orelse return null;

    var mas = setup.discoverMas(allocator, transport, creds.homeserver) catch |err| {
        std.log.warn("runtime auth disabled: failed to discover MAS endpoints for {s}: {}", .{ creds.homeserver, err });
        return null;
    };
    defer mas.deinit(allocator);

    return try RuntimeAuth.initOwned(allocator, .{
        .homeserver = creds.homeserver,
        .user_id = creds.user_id,
        .device_id = creds.device_id,
        .access_token = creds.access_token,
        .device_session_token = device_session_token,
        .issuer = mas.issuer,
        .credentials_path = credentials_path,
        .transport = transport,
    });
}

test "RuntimeAuth refreshes access token and persists credentials" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    var auth = try RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "old_tok",
        .device_session_token = "dst_123",
        .issuer = "https://account.example.com/",
        .credentials_path = creds_path,
        .transport = setup.mockTransportTokenLifecycle,
    });
    defer auth.deinit();

    try auth.refreshAccessToken("old_tok");
    const token = try auth.currentAccessToken();
    defer allocator.free(token);
    try std.testing.expectEqualStrings("new_tok_test", token);

    var loaded = (try setup.loadCredentials(allocator, creds_path)) orelse {
        return error.ExpectedCredentials;
    };
    defer loaded.deinit(allocator);

    try std.testing.expectEqualStrings("https://api.example.com", loaded.homeserver);
    try std.testing.expectEqualStrings("new_tok_test", loaded.access_token);
    try std.testing.expectEqualStrings("DEV123", loaded.device_id);
    try std.testing.expectEqualStrings("@alice:example.com", loaded.user_id);
    try std.testing.expectEqualStrings("dst_123", loaded.device_session_token.?);
}

test "RuntimeAuth refresh fails when device session token is missing" {
    const allocator = std.testing.allocator;

    var auth = try RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "old_tok",
        .device_session_token = null,
        .issuer = "https://account.example.com/",
        .credentials_path = null,
        .transport = setup.mockTransport,
    });
    defer auth.deinit();

    try std.testing.expectError(error.MissingDeviceSessionToken, auth.refreshAccessToken("old_tok"));
    const token = try auth.currentAccessToken();
    defer allocator.free(token);
    try std.testing.expectEqualStrings("old_tok", token);
}

test "RuntimeAuth refresh keeps old token if persistence fails" {
    const allocator = std.testing.allocator;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    var auth = try RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "old_tok",
        .device_session_token = "dst_123",
        .issuer = "https://account.example.com/",
        .credentials_path = tmp_path,
        .transport = setup.mockTransportTokenLifecycle,
    });
    defer auth.deinit();

    const refresh_result = auth.refreshAccessToken("old_tok");
    if (refresh_result) |_| {
        return error.ExpectedRefreshFailure;
    } else |err| switch (err) {
        error.PathAlreadyExists, error.IsDir, error.AccessDenied => {},
        else => return err,
    }

    const token = try auth.currentAccessToken();
    defer allocator.free(token);
    try std.testing.expectEqualStrings("old_tok", token);
}

test "RuntimeAuth refresh skips stale token after another caller already rotated it" {
    const allocator = std.testing.allocator;

    var state = RefreshSkipState{};
    refresh_skip_state = &state;
    defer refresh_skip_state = null;

    var auth = try RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "old_tok",
        .device_session_token = "dst_123",
        .issuer = "https://account.example.com/",
        .credentials_path = null,
        .transport = refreshSkipTransport,
    });
    defer auth.deinit();

    try auth.refreshAccessToken("old_tok");
    try auth.refreshAccessToken("old_tok");

    const token = try auth.currentAccessToken();
    defer allocator.free(token);

    try std.testing.expectEqual(@as(usize, 1), state.refresh_calls);
    try std.testing.expectEqualStrings("refreshed_once", token);
}

test "initForCredentials builds runtime auth from persisted credentials" {
    const allocator = std.testing.allocator;

    var creds = setup.Credentials{
        .homeserver = try allocator.dupe(u8, "https://api.example.com"),
        .access_token = try allocator.dupe(u8, "old_tok"),
        .device_id = try allocator.dupe(u8, "DEV123"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
        .device_session_token = try allocator.dupe(u8, "dst_123"),
    };
    defer creds.deinit(allocator);

    var auth = (try initForCredentials(allocator, creds, "/tmp/credentials.json", initForCredentialsTransport)) orelse {
        return error.ExpectedRuntimeAuth;
    };
    defer auth.deinit();

    const token = try auth.currentAccessToken();
    defer allocator.free(token);

    try std.testing.expectEqualStrings("old_tok", token);
    try std.testing.expectEqualStrings("https://auth.example.com/", auth.issuer);
}

fn initForCredentialsTransport(allocator: std.mem.Allocator, req: setup.HttpRequest) anyerror!setup.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "auth_metadata") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"issuer":"https://auth.example.com/",
                \\"device_authorization_endpoint":"https://auth.example.com/device_authorization",
                \\"token_endpoint":"https://auth.example.com/token",
                \\"registration_endpoint":"https://auth.example.com/oauth2/registration"}
            ),
        };
    }

    return error.UnexpectedRequest;
}

const RefreshSkipState = struct {
    refresh_calls: usize = 0,
};

var refresh_skip_state: ?*RefreshSkipState = null;

fn refreshSkipTransport(allocator: std.mem.Allocator, req: setup.HttpRequest) anyerror!setup.HttpResponse {
    const state = refresh_skip_state orelse return error.MissingRefreshSkipState;

    if (std.mem.indexOf(u8, req.url, "/oauth2/device-session/exchange") != null) {
        state.refresh_calls += 1;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"access_token":"refreshed_once","refresh_token":"dst_123","expires_in":3600,"token_type":"Bearer"}
            ),
        };
    }

    return initForCredentialsTransport(allocator, req);
}
