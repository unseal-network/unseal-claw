const std = @import("std");
const std_compat = @import("compat");
const builtin = @import("builtin");
const c = @cImport({
    @cInclude("stdlib.h");
});

const api_unseal_mod = @import("matrix/api_unseal.zig");
const runtime_root = @import("runtime/root.zig");
const chat_repl_mod = @import("runtime/chat_repl.zig");
const setup_mod = @import("setup.zig");
const ops_models_mod = @import("runtime/ops_models.zig");
const read_mod = @import("runtime/read.zig");
const ingress_mod = @import("runtime/ingress.zig");
const olm_mod = @import("crypto/olm.zig");

fn ensureLocalRuntimeReady(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    creds: setup_mod.Credentials,
) !void {
    var store = try setup_mod.openMatrixStoreForCredentials(
        allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        credentials_path,
    );
    defer store.close();

    const readiness = try read_mod.readMatrixRuntimeReadiness(&store, allocator);
    defer readiness.deinit(allocator);

    if (readiness.state != .ready) return error.RuntimeNotReady;
}

fn waitForRefreshedLease(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    agent_selector: []const u8,
) !void {
    const lease_dir = try runtime_root.leaseDirForCredentialsPath(allocator, credentials_path);
    defer allocator.free(lease_dir);

    var lease_store = try runtime_root.LeaseStore.init(allocator, lease_dir);
    defer lease_store.deinit();

    var attempt: usize = 0;
    while (attempt < 20) : (attempt += 1) {
        var active_lease = try lease_store.loadActiveForSelector(allocator, agent_selector, std_compat.time.milliTimestamp());
        if (active_lease) |*lease| {
            defer lease.deinit(allocator);
            return;
        }
        std.Thread.sleep(250 * std.time.ns_per_ms);
    }

    return error.NoActiveRuntimeLease;
}

fn requestContextViaImmediateIngress(
    runner: *LocalChatExecutor,
    agent_selector: []const u8,
    credentials_path: []const u8,
    creds: setup_mod.Credentials,
    transport: setup_mod.TransportFn,
) !void {
    const owner_running = try setup_mod.syncLoopOwnerRunning(
        runner.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        credentials_path,
    );

    if (owner_running) {
        try ensureLocalRuntimeReady(runner.allocator, credentials_path, creds);
    }

    var runtime = try ingress_mod.IngressRuntime.initFromLogin(
        runner.allocator,
        creds.homeserver,
        credentials_path,
        transport,
        creds.access_token,
        creds.device_id,
        creds.user_id,
    );
    defer runtime.deinit();

    if (!owner_running) {
        try runtime.start();
    }
    try runtime.requestContextFromSelectedAgent(agent_selector, "chat-local-refresh");
    try waitForRefreshedLease(runner.allocator, credentials_path, agent_selector);
}

const requester_impl = if (builtin.is_test)
    struct {
        fn requestContextViaIngress(
            _: *LocalChatExecutor,
            _: []const u8,
            _: []const u8,
            _: setup_mod.Credentials,
        ) !void {
            return error.UnsupportedOperation;
        }
    }
else
    struct {
        fn requestContextViaIngress(
            runner: *LocalChatExecutor,
            agent_selector: []const u8,
            credentials_path: []const u8,
            creds: setup_mod.Credentials,
        ) !void {
            return requestContextViaImmediateIngress(
                runner,
                agent_selector,
                credentials_path,
                creds,
                setup_mod.stdTransport,
            );
        }
    };

pub const ChatMode = runtime_root.ChatMode;
pub const OutputMode = runtime_root.ChatOutputMode;
pub const SingleTurnResult = runtime_root.ChatSingleTurnResult;
pub const ContextRequesterFn = runtime_root.ChatContextRequesterFn;
pub const LocalChatExecutor = runtime_root.LocalChatExecutor;
pub const OnlineChatExecutor = runtime_root.OnlineChatExecutor;

pub const ParsedCli = struct {
    mode: ChatMode = .local,
    agent_selector: []const u8,
    message: ?[]const u8 = null,
    repl: bool = false,
    output_mode: OutputMode = .text,
};

const TestIngressTransportState = struct {
    allocator: std.mem.Allocator,
    query_keys_calls: usize = 0,
    claim_keys_calls: usize = 0,
    send_to_device_calls: usize = 0,
    sync_calls: usize = 0,
    list_agents_calls: usize = 0,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,

    fn init(allocator: std.mem.Allocator) TestIngressTransportState {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *TestIngressTransportState) void {
        if (self.query_response_body) |value| self.allocator.free(value);
        if (self.claim_response_body) |value| self.allocator.free(value);
    }
};

var test_ingress_transport_state: ?*TestIngressTransportState = null;

fn seedIngressRemoteKeys(
    allocator: std.mem.Allocator,
    state: *TestIngressTransportState,
    user_id: []const u8,
    device_id: []const u8,
) !void {
    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);

    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);

    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.print(
            "{{\"device_keys\":{{{f}:{{{f}:{{\"user_id\":{f},\"device_id\":{f},\"keys\":{{\"curve25519:{s}\":{f},\"ed25519:{s}\":\"sign-kimi\"}}}}}}}}}}",
            .{
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_id, .{}),
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_id, .{}),
                device_id,
                std.json.fmt(remote_curve25519, .{}),
                device_id,
            },
        );
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.print(
            "{{\"one_time_keys\":{{{f}:{{{f}:{{\"signed_curve25519:AAAA\":{{\"key\":{f}}}}}}}}}}}",
            .{
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_id, .{}),
                std.json.fmt(remote_one_time_key, .{}),
            },
        );
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);
}

fn testIngressTransport(
    allocator: std.mem.Allocator,
    req: setup_mod.HttpRequest,
) !setup_mod.HttpResponse {
    const state = test_ingress_transport_state orelse return error.TestUnexpectedResult;

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents") != null) {
        state.list_agents_calls += 1;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\[{"id":"agent-kimi","user_id":"@kimi:keepsecret.io","display_name":"Kimi"}]
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") != null) {
        state.query_keys_calls += 1;
        const response_body = state.query_response_body orelse return error.TestUnexpectedResult;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/claim") != null) {
        state.claim_keys_calls += 1;
        const response_body = state.claim_response_body orelse return error.TestUnexpectedResult;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/sendToDevice/") != null) {
        state.send_to_device_calls += 1;
        return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
    }

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/sync") != null) {
        state.sync_calls += 1;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"next_batch":"s1","to_device":{"events":[]},"rooms":{"join":{}},"device_lists":{"changed":[]}}
            ),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

const USAGE =
    \\Usage:
    \\  unseal chat --agent <selector> [--message <text>] [--mode local|online] [--repl] [--json]
    \\  unseal chat --agent <selector> [--repl]
    \\
    \\Modes:
    \\  local   Default. Runs the selected cloud agent locally on this device.
    \\  online  Sends a single-turn request through Matrix DM.
    \\
    \\Examples:
    \\  unseal chat --agent "Cloud Agent" --message "hello"
    \\  unseal chat --agent "Cloud Agent"
    \\  unseal chat --agent "Cloud Agent" --repl
    \\  unseal chat --mode online --agent "Cloud Agent" --message "hello" --json
    \\
;

pub fn parseCli(args: []const []const u8) !ParsedCli {
    var mode: ChatMode = .local;
    var agent_selector: ?[]const u8 = null;
    var message: ?[]const u8 = null;
    var repl = false;
    var output_mode: OutputMode = .text;

    var i: usize = 0;
    while (i < args.len) {
        const arg = args[i];
        i += 1;

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return error.ShowUsage;
        }
        if (std.mem.eql(u8, arg, "--json")) {
            output_mode = .json;
            continue;
        }
        if (std.mem.eql(u8, arg, "--repl")) {
            repl = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--mode")) {
            if (i >= args.len) return error.InvalidArguments;
            const value = args[i];
            i += 1;
            if (std.mem.eql(u8, value, "local")) {
                mode = .local;
            } else if (std.mem.eql(u8, value, "online")) {
                mode = .online;
            } else {
                return error.InvalidArguments;
            }
            continue;
        }
        if (std.mem.eql(u8, arg, "--agent") or std.mem.eql(u8, arg, "--aget")) {
            if (agent_selector != null or i >= args.len) return error.InvalidArguments;
            agent_selector = args[i];
            i += 1;
            continue;
        }
        if (std.mem.eql(u8, arg, "--message")) {
            if (message != null or i >= args.len) return error.InvalidArguments;
            message = args[i];
            i += 1;
            continue;
        }
        return error.InvalidArguments;
    }

    if (agent_selector == null) return error.InvalidArguments;
    if (message == null) repl = true;
    if (mode == .online and repl) return error.UnsupportedOperation;

    return .{
        .mode = mode,
        .agent_selector = agent_selector.?,
        .message = message,
        .repl = repl,
        .output_mode = output_mode,
    };
}

pub fn writeUsage(writer: anytype) !void {
    try writer.writeAll(USAGE);
}

fn writeJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn writeFieldPrefix(writer: anytype, first: *bool, name: []const u8) !void {
    if (!first.*) try writer.writeByte(',');
    first.* = false;
    try writer.print("\"{s}\":", .{name});
}

fn writeOptionalJsonStringField(
    writer: anytype,
    first: *bool,
    name: []const u8,
    value: ?[]const u8,
) !void {
    if (value) |actual| {
        try writeFieldPrefix(writer, first, name);
        try writeJsonString(writer, actual);
    }
}

fn writeOptionalJsonIntField(
    writer: anytype,
    first: *bool,
    name: []const u8,
    value: ?i64,
) !void {
    if (value) |actual| {
        try writeFieldPrefix(writer, first, name);
        try writer.print("{}", .{actual});
    }
}

fn writeOptionalRouteKindField(
    writer: anytype,
    first: *bool,
    name: []const u8,
    value: ?runtime_root.SendRouteKind,
) !void {
    if (value) |actual| {
        try writeFieldPrefix(writer, first, name);
        try writeJsonString(writer, switch (actual) {
            .room => "room",
            .direct_message => "direct_message",
        });
    }
}

fn writeOptionalDmResolutionField(
    writer: anytype,
    first: *bool,
    name: []const u8,
    value: ?runtime_root.DirectMessageResolution,
) !void {
    if (value) |actual| {
        try writeFieldPrefix(writer, first, name);
        try writeJsonString(writer, switch (actual) {
            .existing => "existing",
            .created => "created",
        });
    }
}

fn writeSingleTurnResult(writer: anytype, result: SingleTurnResult) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"mode\":");
    try writeJsonString(writer, switch (result.mode) {
        .local => "local",
        .online => "online",
    });
    try writer.writeAll(",\"agent_selector\":");
    try writeJsonString(writer, result.agent_selector);
    try writer.writeAll(",\"resolved_agent_id\":");
    try writeJsonString(writer, result.resolved_agent_id);
    try writer.writeAll(",\"runtime_identity\":");
    try writeJsonString(writer, result.runtime_identity);
    try writer.writeAll(",\"assistant_output\":");
    try writeJsonString(writer, result.assistant_output);
    try writer.writeAll(",\"session_turn_index\":");
    try writer.print("{}", .{result.session_turn_index});
    try writer.writeAll(",\"room_history_count\":");
    try writer.print("{}", .{result.room_history_count});
    var first_extra = false;
    try writeOptionalJsonStringField(writer, &first_extra, "dm_room_id", result.dm_room_id);
    try writeOptionalRouteKindField(writer, &first_extra, "route_kind", result.route_kind);
    try writeOptionalDmResolutionField(writer, &first_extra, "direct_message_resolution", result.direct_message_resolution);
    try writeOptionalJsonStringField(writer, &first_extra, "target_user_id", result.target_user_id);
    try writeOptionalJsonStringField(writer, &first_extra, "sent_event_id", result.sent_event_id);
    try writeOptionalJsonStringField(writer, &first_extra, "transaction_id", result.transaction_id);
    try writeOptionalJsonStringField(writer, &first_extra, "reply_event_id", result.reply_event_id);
    try writeOptionalJsonStringField(writer, &first_extra, "reply_sender", result.reply_sender);
    try writeOptionalJsonStringField(writer, &first_extra, "reply_message_type", result.reply_message_type);
    try writeOptionalJsonIntField(writer, &first_extra, "reply_origin_server_ts", result.reply_origin_server_ts);
    try writer.writeByte('}');
    try writer.writeByte('\n');
}

fn credentialsPath(allocator: std.mem.Allocator) ![]u8 {
    const home = std.process.getEnvVarOwned(allocator, "HOME") catch |err| switch (err) {
        error.EnvironmentVariableNotFound => return error.MissingHome,
        else => return err,
    };
    defer allocator.free(home);
    return try std.fs.path.join(allocator, &.{ home, ".config", "nullclaw", "credentials.json" });
}

fn looksLikeMatrixUserId(selector: []const u8) bool {
    return selector.len > 0 and selector[0] == '@' and std.mem.indexOfScalar(u8, selector, ':') != null;
}

fn localSelectorResolutionTransport() setup_mod.TransportFn {
    if (builtin.is_test and test_ingress_transport_state != null) return testIngressTransport;
    return setup_mod.stdTransport;
}

fn resolveLocalAgentSelectorWithTransport(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    agent_selector: []const u8,
    transport: setup_mod.TransportFn,
) ![]u8 {
    if (looksLikeMatrixUserId(agent_selector)) {
        return allocator.dupe(u8, agent_selector);
    }

    const lease_dir = try runtime_root.leaseDirForCredentialsPath(allocator, credentials_path);
    defer allocator.free(lease_dir);
    var lease_store = try runtime_root.LeaseStore.init(allocator, lease_dir);
    defer lease_store.deinit();
    if (try lease_store.loadActiveForSelector(allocator, agent_selector, std_compat.time.milliTimestamp())) |lease| {
        var existing_lease = lease;
        defer existing_lease.deinit(allocator);
        return allocator.dupe(u8, agent_selector);
    }

    var creds = (try setup_mod.loadCredentials(allocator, credentials_path)) orelse return error.MissingCredentials;
    defer creds.deinit(allocator);

    var session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        transport,
        creds.homeserver,
        creds.access_token,
        creds.device_id,
        creds.user_id,
        credentials_path,
    );
    defer session.deinit();

    var api = api_unseal_mod.UnsealApiClient.init(allocator, session.client());
    const agents_json = try api.listAgents();
    defer allocator.free(agents_json);
    return try api_unseal_mod.selectAgentUserId(allocator, agents_json, agent_selector);
}

fn resolveLocalAgentSelector(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    agent_selector: []const u8,
) ![]u8 {
    return resolveLocalAgentSelectorWithTransport(
        allocator,
        credentials_path,
        agent_selector,
        localSelectorResolutionTransport(),
    );
}

fn renderSingleTurn(
    allocator: std.mem.Allocator,
    parsed: ParsedCli,
    stdout: anytype,
) !void {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    const local_agent_selector = if (parsed.mode == .local)
        try resolveLocalAgentSelector(allocator, creds_path, parsed.agent_selector)
    else
        try allocator.dupe(u8, parsed.agent_selector);
    defer allocator.free(local_agent_selector);

    var result = switch (parsed.mode) {
        .local => blk: {
            var runner = LocalChatExecutor.init(allocator);
            defer runner.deinit();
            break :blk try runner.executeSingleTurn(
                creds_path,
                local_agent_selector,
                parsed.message.?,
                requester_impl.requestContextViaIngress,
            );
        },
        .online => blk: {
            var runner = OnlineChatExecutor.init(allocator);
            defer runner.deinit();
            break :blk try runner.executeSingleTurn(
                creds_path,
                parsed.agent_selector,
                parsed.message.?,
            );
        },
    };
    defer result.deinit(allocator);
    if (parsed.mode == .local and !std.mem.eql(u8, result.agent_selector, parsed.agent_selector)) {
        allocator.free(result.agent_selector);
        result.agent_selector = try allocator.dupe(u8, parsed.agent_selector);
    }

    switch (parsed.output_mode) {
        .text => {
            try stdout.writeAll(result.assistant_output);
            try stdout.writeByte('\n');
        },
        .json => try writeSingleTurnResult(stdout, result),
    }
}

fn renderLocalRepl(
    allocator: std.mem.Allocator,
    parsed: ParsedCli,
    stdin: anytype,
    stdout: anytype,
) !void {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);
    const local_agent_selector = try resolveLocalAgentSelector(allocator, creds_path, parsed.agent_selector);
    defer allocator.free(local_agent_selector);

    var session = chat_repl_mod.LocalReplSession.init(
        allocator,
        creds_path,
        local_agent_selector,
        requester_impl.requestContextViaIngress,
    );
    defer session.deinit();

    try chat_repl_mod.run(allocator, stdin, stdout, &session);
}

pub fn runWithIo(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdin: anytype,
    stdout: anytype,
    stderr: anytype,
) !void {
    _ = stderr;

    if (args.len == 0) {
        try writeUsage(stdout);
        return;
    }

    const parsed = parseCli(args) catch |err| switch (err) {
        error.ShowUsage => {
            try writeUsage(stdout);
            return;
        },
        else => return err,
    };

    if (parsed.mode == .online and parsed.repl) return error.UnsupportedOperation;
    if (parsed.repl or parsed.message == null) {
        if (parsed.mode == .online) return error.UnsupportedOperation;
        return try renderLocalRepl(allocator, parsed, stdin, stdout);
    }

    try renderSingleTurn(allocator, parsed, stdout);
}

pub fn run(
    allocator: std.mem.Allocator,
    args: []const []const u8,
    stdout: anytype,
    stderr: anytype,
) !void {
    try runWithIo(allocator, args, std.fs.File.stdin(), stdout, stderr);
}

fn makeCredentialsFixture(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
) !void {
    var creds = setup_mod.Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_abc"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
    };
    defer creds.deinit(allocator);
    try setup_mod.saveCredentials(allocator, credentials_path, creds);
}

fn makeRuntimeLeaseFixture(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    agent_id: []const u8,
) !void {
    const lease_dir = try runtime_root.leaseDirForCredentialsPath(allocator, credentials_path);
    defer allocator.free(lease_dir);
    try std_compat.fs.cwd().makePath(lease_dir);

    var lease_store = try runtime_root.LeaseStore.init(allocator, lease_dir);
    defer lease_store.deinit();

    var lease = runtime_root.RuntimeLease{
        .sender_user_id = try allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try allocator.dupe(u8, "DEVTEST"),
        .agent_id = try allocator.dupe(u8, agent_id),
        .provider = try allocator.dupe(u8, "openai"),
        .model = try allocator.dupe(u8, "gpt-4.1"),
        .api_key = try allocator.dupe(u8, "test-key"),
        .base_url = try allocator.dupe(u8, "https://api.example.com"),
        .soul = try allocator.dupe(u8, "helpful"),
        .sts = try allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = std_compat.time.milliTimestamp(),
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
        .content_hash = try allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(allocator);

    _ = try lease_store.save(lease);
}

test "parse chat cli defaults to local mode" {
    const parsed = try parseCli(&.{
        "--agent",   "Cloud Agent",
        "--message", "hello",
    });

    try std.testing.expectEqual(ChatMode.local, parsed.mode);
    try std.testing.expectEqualStrings("Cloud Agent", parsed.agent_selector);
    try std.testing.expectEqualStrings("hello", parsed.message.?);
    try std.testing.expect(!parsed.repl);
    try std.testing.expectEqual(OutputMode.text, parsed.output_mode);
}

test "parse chat cli enables repl when message is omitted" {
    const parsed = try parseCli(&.{
        "--agent", "Cloud Agent",
    });

    try std.testing.expectEqual(ChatMode.local, parsed.mode);
    try std.testing.expect(parsed.repl);
    try std.testing.expect(parsed.message == null);
}

test "parse chat cli enables explicit repl flag" {
    const parsed = try parseCli(&.{
        "--agent", "Cloud Agent",
        "--repl",
    });

    try std.testing.expectEqual(ChatMode.local, parsed.mode);
    try std.testing.expect(parsed.repl);
    try std.testing.expect(parsed.message == null);
}

test "parse chat cli accepts --aget alias for agent selector" {
    const parsed = try parseCli(&.{
        "--aget",    "Cloud Agent",
        "--message", "hello",
    });

    try std.testing.expectEqual(ChatMode.local, parsed.mode);
    try std.testing.expectEqualStrings("Cloud Agent", parsed.agent_selector);
    try std.testing.expectEqualStrings("hello", parsed.message.?);
    try std.testing.expect(!parsed.repl);
    try std.testing.expectEqual(OutputMode.text, parsed.output_mode);
}

test "parse chat cli rejects online repl" {
    try std.testing.expectError(error.UnsupportedOperation, parseCli(&.{
        "--mode",  "online",
        "--agent", "Cloud Agent",
        "--repl",
    }));
}

test "resolveLocalAgentSelectorWithTransport keeps an existing lease selector without network" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);
    try makeRuntimeLeaseFixture(testing.allocator, creds_path, "agent-a");

    const resolved = try resolveLocalAgentSelectorWithTransport(
        testing.allocator,
        creds_path,
        "agent-a",
        testIngressTransport,
    );
    defer testing.allocator.free(resolved);

    try testing.expectEqualStrings("agent-a", resolved);
}

test "resolveLocalAgentSelectorWithTransport resolves display selector to agent user id" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);

    var state = TestIngressTransportState.init(testing.allocator);
    defer state.deinit();
    test_ingress_transport_state = &state;
    defer test_ingress_transport_state = null;

    const resolved = try resolveLocalAgentSelectorWithTransport(
        testing.allocator,
        creds_path,
        "Kimi",
        testIngressTransport,
    );
    defer testing.allocator.free(resolved);

    try testing.expectEqualStrings("@kimi:keepsecret.io", resolved);
    try testing.expectEqual(@as(usize, 1), state.list_agents_calls);
}

test "run local chat text prints assistant output only" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);
    try makeRuntimeLeaseFixture(testing.allocator, creds_path, "agent-a");

    var expected_runner = LocalChatExecutor.init(testing.allocator);
    defer expected_runner.deinit();
    var expected_result = try expected_runner.executeSingleTurn(
        creds_path,
        "agent-a",
        "hello local runtime",
        requester_impl.requestContextViaIngress,
    );
    defer expected_result.deinit(testing.allocator);
    const expected = try std.fmt.allocPrint(testing.allocator, "{s}\n", .{expected_result.assistant_output});
    defer testing.allocator.free(expected);

    const previous_home = std.process.getEnvVarOwned(testing.allocator, "HOME") catch null;
    defer {
        if (previous_home) |value| {
            const restore_z = testing.allocator.dupeZ(u8, value) catch unreachable;
            defer testing.allocator.free(restore_z);
            _ = c.setenv("HOME", restore_z.ptr, 1);
            testing.allocator.free(value);
        } else {
            _ = c.unsetenv("HOME");
        }
    }
    const home_z = try testing.allocator.dupeZ(u8, root_dir);
    defer testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(testing.allocator);

    try run(
        testing.allocator,
        &.{ "--agent", "agent-a", "--message", "hello local runtime" },
        stdout_buf.writer(testing.allocator),
        stderr_buf.writer(testing.allocator),
    );

    try testing.expectEqualStrings(expected, stdout_buf.items);
    try testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "run local chat json includes assistant output and metadata" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);
    try makeRuntimeLeaseFixture(testing.allocator, creds_path, "agent-a");

    var expected_runner = LocalChatExecutor.init(testing.allocator);
    defer expected_runner.deinit();
    var expected_result = try expected_runner.executeSingleTurn(
        creds_path,
        "agent-a",
        "hello json runtime",
        requester_impl.requestContextViaIngress,
    );
    defer expected_result.deinit(testing.allocator);

    const expected_json = try std.fmt.allocPrint(
        testing.allocator,
        "{{\"mode\":\"local\",\"agent_selector\":{f},\"resolved_agent_id\":{f},\"runtime_identity\":{f},\"assistant_output\":{f},\"session_turn_index\":{},\"room_history_count\":{}}}\n",
        .{
            std.json.fmt(expected_result.agent_selector, .{}),
            std.json.fmt(expected_result.resolved_agent_id, .{}),
            std.json.fmt(expected_result.runtime_identity, .{}),
            std.json.fmt(expected_result.assistant_output, .{}),
            expected_result.session_turn_index,
            expected_result.room_history_count,
        },
    );
    defer testing.allocator.free(expected_json);

    const previous_home = std.process.getEnvVarOwned(testing.allocator, "HOME") catch null;
    defer {
        if (previous_home) |value| {
            const restore_z = testing.allocator.dupeZ(u8, value) catch unreachable;
            defer testing.allocator.free(restore_z);
            _ = c.setenv("HOME", restore_z.ptr, 1);
            testing.allocator.free(value);
        } else {
            _ = c.unsetenv("HOME");
        }
    }
    const home_z = try testing.allocator.dupeZ(u8, root_dir);
    defer testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(testing.allocator);

    try run(
        testing.allocator,
        &.{ "--agent", "agent-a", "--message", "hello json runtime", "--json" },
        stdout_buf.writer(testing.allocator),
        stderr_buf.writer(testing.allocator),
    );

    try testing.expectEqualStrings(expected_json, stdout_buf.items);
    try testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "run local chat repl enters interactive mode on missing message" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);
    try makeRuntimeLeaseFixture(testing.allocator, creds_path, "agent-a");

    const previous_home = std.process.getEnvVarOwned(testing.allocator, "HOME") catch null;
    defer {
        if (previous_home) |value| {
            const restore_z = testing.allocator.dupeZ(u8, value) catch unreachable;
            defer testing.allocator.free(restore_z);
            _ = c.setenv("HOME", restore_z.ptr, 1);
            testing.allocator.free(value);
        } else {
            _ = c.unsetenv("HOME");
        }
    }
    const home_z = try testing.allocator.dupeZ(u8, root_dir);
    defer testing.allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));

    var input = std.io.fixedBufferStream("hello repl runtime\n/exit\n");
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);
    var stderr_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stderr_buf.deinit(testing.allocator);

    try runWithIo(
        testing.allocator,
        &.{ "--agent", "agent-a" },
        input.reader(),
        stdout_buf.writer(testing.allocator),
        stderr_buf.writer(testing.allocator),
    );

    try testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "assistant:"));
    try testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "hello repl runtime"));
    try testing.expectEqual(@as(usize, 0), stderr_buf.items.len);
}

test "run online chat json includes dm and reply metadata" {
    const testing = std.testing;
    var result = SingleTurnResult{
        .mode = .online,
        .agent_selector = try testing.allocator.dupe(u8, "Cloud Agent"),
        .resolved_agent_id = try testing.allocator.dupe(u8, "@agent:example.com"),
        .runtime_identity = try testing.allocator.dupe(u8, "online:!dm:example.com"),
        .assistant_output = try testing.allocator.dupe(u8, "assistant reply"),
        .session_turn_index = 1,
        .room_history_count = 2,
        .dm_room_id = try testing.allocator.dupe(u8, "!dm:example.com"),
        .route_kind = .direct_message,
        .direct_message_resolution = .existing,
        .target_user_id = try testing.allocator.dupe(u8, "@agent:example.com"),
        .sent_event_id = try testing.allocator.dupe(u8, "$sent-event"),
        .transaction_id = try testing.allocator.dupe(u8, "ops-room-test"),
        .reply_event_id = try testing.allocator.dupe(u8, "$reply-event"),
        .reply_sender = try testing.allocator.dupe(u8, "@agent:example.com"),
        .reply_message_type = try testing.allocator.dupe(u8, "m.text"),
        .reply_origin_server_ts = 12345,
    };
    defer result.deinit(testing.allocator);

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);
    try writeSingleTurnResult(stdout_buf.writer(testing.allocator), result);

    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"mode\":\"online\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"dm_room_id\":\"!dm:example.com\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"route_kind\":\"direct_message\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"reply_event_id\":\"$reply-event\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"assistant_output\":\"assistant reply\"") != null);
    // Regression: single-turn output must not surface the legacy repaired DM resolution.
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"repaired\"") == null);
}

const DelayedLeaseWriteArgs = struct {
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
    agent_selector: []const u8,
};

fn writeLeaseAfterDelay(args: DelayedLeaseWriteArgs) void {
    std.Thread.sleep(100 * std.time.ns_per_ms);

    const lease_dir = runtime_root.leaseDirForCredentialsPath(args.allocator, args.credentials_path) catch return;
    defer args.allocator.free(lease_dir);
    std_compat.fs.cwd().makePath(lease_dir) catch return;

    var lease_store = runtime_root.LeaseStore.init(args.allocator, lease_dir) catch return;
    defer lease_store.deinit();

    var lease = runtime_root.RuntimeLease{
        .sender_user_id = args.allocator.dupe(u8, "@kimi:keepsecret.io") catch return,
        .sender_device_id = args.allocator.dupe(u8, "BOT_KIMI") catch return,
        .agent_id = args.allocator.dupe(u8, args.agent_selector) catch return,
        .provider = args.allocator.dupe(u8, "openai") catch return,
        .model = args.allocator.dupe(u8, "gpt-4.1") catch return,
        .api_key = args.allocator.dupe(u8, "test-key") catch return,
        .base_url = args.allocator.dupe(u8, "https://api.example.com") catch return,
        .soul = args.allocator.dupe(u8, "runtime soul") catch return,
        .sts = args.allocator.dupe(u8, "{\"role\":\"device\"}") catch return,
        .assigned_at_ms = std_compat.time.milliTimestamp(),
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
        .content_hash = args.allocator.dupe(u8, "placeholder") catch return,
    };
    defer lease.deinit(args.allocator);
    _ = lease_store.save(lease) catch {};
}

test "local ingress refresh falls back to a short lived sync loop when no owner lock exists" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);

    var creds = (try setup_mod.loadCredentials(testing.allocator, creds_path)) orelse return error.TestUnexpectedResult;
    defer creds.deinit(testing.allocator);

    var runner = LocalChatExecutor.init(testing.allocator);
    defer runner.deinit();

    const delayed_args = DelayedLeaseWriteArgs{
        .allocator = testing.allocator,
        .credentials_path = creds_path,
        .agent_selector = "@kimi:keepsecret.io",
    };
    const lease_thread = try std.Thread.spawn(.{}, writeLeaseAfterDelay, .{delayed_args});
    defer lease_thread.join();

    var state = TestIngressTransportState.init(testing.allocator);
    defer state.deinit();
    try seedIngressRemoteKeys(testing.allocator, &state, "@kimi:keepsecret.io", "KIMIDEV");
    test_ingress_transport_state = &state;
    defer test_ingress_transport_state = null;

    try requestContextViaImmediateIngress(
        &runner,
        "@kimi:keepsecret.io",
        creds_path,
        creds,
        testIngressTransport,
    );

    // Matrix user-id selectors are already fully resolved and bypass cloud
    // agent discovery; display-name selectors exercise listAgents().
    try testing.expectEqual(@as(usize, 0), state.list_agents_calls);
    try testing.expect(state.query_keys_calls >= 1);
    try testing.expect(state.claim_keys_calls >= 1);
    try testing.expectEqual(@as(usize, 2), state.send_to_device_calls);
    try testing.expect(state.sync_calls >= 1);
}

test "local ingress refresh reuses the active sync owner when a live lock exists" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);

    var creds = (try setup_mod.loadCredentials(testing.allocator, creds_path)) orelse return error.TestUnexpectedResult;
    defer creds.deinit(testing.allocator);

    var store = try setup_mod.openMatrixStoreForCredentials(
        testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer store.close();
    try store.recordRuntimeStartup();
    try store.recordSyncSuccess();

    const lock_path = try setup_mod.syncLoopLockPath(
        testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer {
        std.fs.deleteFileAbsolute(lock_path) catch {};
        testing.allocator.free(lock_path);
    }
    {
        var file = try std.fs.createFileAbsolute(lock_path, .{ .truncate = true });
        defer file.close();
        const payload = try std.fmt.allocPrint(
            testing.allocator,
            "{{\"pid\":{},\"started_at_ms\":{}}}",
            .{ std.c.getpid(), std_compat.time.milliTimestamp() },
        );
        defer testing.allocator.free(payload);
        try file.writeAll(payload);
    }

    const delayed_args = DelayedLeaseWriteArgs{
        .allocator = testing.allocator,
        .credentials_path = creds_path,
        .agent_selector = "@kimi:keepsecret.io",
    };
    const lease_thread = try std.Thread.spawn(.{}, writeLeaseAfterDelay, .{delayed_args});
    defer lease_thread.join();

    var runner = LocalChatExecutor.init(testing.allocator);
    defer runner.deinit();

    var state = TestIngressTransportState.init(testing.allocator);
    defer state.deinit();
    try seedIngressRemoteKeys(testing.allocator, &state, "@kimi:keepsecret.io", "KIMIDEV");
    test_ingress_transport_state = &state;
    defer test_ingress_transport_state = null;

    try requestContextViaImmediateIngress(
        &runner,
        "@kimi:keepsecret.io",
        creds_path,
        creds,
        testIngressTransport,
    );

    const lease_dir = try runtime_root.leaseDirForCredentialsPath(testing.allocator, creds_path);
    defer testing.allocator.free(lease_dir);
    var lease_store = try runtime_root.LeaseStore.init(testing.allocator, lease_dir);
    defer lease_store.deinit();
    var lease = (try lease_store.loadActiveForSelector(
        testing.allocator,
        "@kimi:keepsecret.io",
        std_compat.time.milliTimestamp(),
    )) orelse return error.TestUnexpectedResult;
    defer lease.deinit(testing.allocator);
    try testing.expectEqualStrings("@kimi:keepsecret.io", lease.agent_id);
    // Matrix user-id selectors are already fully resolved and bypass cloud
    // agent discovery; display-name selectors exercise listAgents().
    try testing.expectEqual(@as(usize, 0), state.list_agents_calls);
    try testing.expect(state.query_keys_calls >= 1);
    try testing.expect(state.claim_keys_calls >= 1);
    try testing.expectEqual(@as(usize, 2), state.send_to_device_calls);
    try testing.expectEqual(@as(usize, 0), state.sync_calls);
}

test "local ingress refresh ignores stale lock with dead pid" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);
    try makeCredentialsFixture(testing.allocator, creds_path);

    var creds = (try setup_mod.loadCredentials(testing.allocator, creds_path)) orelse return error.TestUnexpectedResult;
    defer creds.deinit(testing.allocator);

    const lock_path = try setup_mod.syncLoopLockPath(
        testing.allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer {
        std.fs.deleteFileAbsolute(lock_path) catch {};
        testing.allocator.free(lock_path);
    }
    {
        const lock_dir = std.fs.path.dirname(lock_path) orelse return error.TestUnexpectedResult;
        try std_compat.fs.cwd().makePath(lock_dir);
        var file = try std.fs.createFileAbsolute(lock_path, .{ .truncate = true });
        defer file.close();
        try file.writeAll("{\"pid\":999999,\"started_at_ms\":1234}");
    }

    const delayed_args = DelayedLeaseWriteArgs{
        .allocator = testing.allocator,
        .credentials_path = creds_path,
        .agent_selector = "@kimi:keepsecret.io",
    };
    const lease_thread = try std.Thread.spawn(.{}, writeLeaseAfterDelay, .{delayed_args});
    defer lease_thread.join();

    var runner = LocalChatExecutor.init(testing.allocator);
    defer runner.deinit();

    var state = TestIngressTransportState.init(testing.allocator);
    defer state.deinit();
    try seedIngressRemoteKeys(testing.allocator, &state, "@kimi:keepsecret.io", "KIMIDEV");
    test_ingress_transport_state = &state;
    defer test_ingress_transport_state = null;

    try requestContextViaImmediateIngress(
        &runner,
        "@kimi:keepsecret.io",
        creds_path,
        creds,
        testIngressTransport,
    );

    try testing.expect(state.sync_calls >= 1);
    const maybe_file = std.fs.openFileAbsolute(lock_path, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (maybe_file) |file| {
        file.close();
        return error.TestUnexpectedResult;
    }
}
