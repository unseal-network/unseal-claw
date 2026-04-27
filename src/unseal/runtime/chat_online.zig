const std = @import("std");
const std_compat = @import("compat");

const api_unseal_mod = @import("../matrix/api_unseal.zig");
const read_mod = @import("read.zig");
const send_mod = @import("send.zig");
const chat_models_mod = @import("chat_models.zig");
const ops_models_mod = @import("ops_models.zig");
const setup_mod = @import("../setup.zig");

const DEFAULT_REPLY_POLL_ATTEMPTS: usize = 300;
const DEFAULT_REPLY_POLL_INTERVAL_MS: u64 = 500;
const DEFAULT_REPLY_SYNC_TIMEOUT_MS: u32 = 2_500;
const DEFAULT_HISTORY_LIMIT: u32 = 200;

pub const OnlineChatExecutor = struct {
    allocator: std.mem.Allocator,
    reply_poll_attempts: usize = DEFAULT_REPLY_POLL_ATTEMPTS,
    reply_poll_interval_ms: u64 = DEFAULT_REPLY_POLL_INTERVAL_MS,
    reply_sync_timeout_ms: u32 = DEFAULT_REPLY_SYNC_TIMEOUT_MS,
    history_limit: u32 = DEFAULT_HISTORY_LIMIT,

    pub fn init(allocator: std.mem.Allocator) OnlineChatExecutor {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *OnlineChatExecutor) void {
        self.* = undefined;
    }

    pub fn executeSingleTurn(
        self: *OnlineChatExecutor,
        credentials_path: []const u8,
        agent_selector: []const u8,
        prompt: []const u8,
    ) !chat_models_mod.SingleTurnResult {
        var backend = DefaultBackend{};
        return self.executeSingleTurnWithBackend(&backend, credentials_path, agent_selector, prompt);
    }

    pub fn executeSingleTurnWithBackend(
        self: *OnlineChatExecutor,
        backend: anytype,
        credentials_path: []const u8,
        agent_selector: []const u8,
        prompt: []const u8,
    ) !chat_models_mod.SingleTurnResult {
        var creds = try backend.loadCredentials(self.allocator, credentials_path);
        defer creds.deinit(self.allocator);

        const passive_polling = if (@hasDecl(@TypeOf(backend.*), "shouldUsePassivePolling"))
            try backend.shouldUsePassivePolling(self.allocator, creds, credentials_path)
        else
            false;

        var session = try backend.startSession(self.allocator, creds, credentials_path);
        defer session.deinit();

        const target_user_id = try backend.resolveAgentUserId(self.allocator, &session, agent_selector);
        defer self.allocator.free(target_user_id);

        const send_started_at_ms = std_compat.time.milliTimestamp();
        var send_result = try backend.sendDirectMessage(
            self.allocator,
            &session,
            creds.user_id,
            target_user_id,
            prompt,
        );
        defer send_result.deinit(self.allocator);

        const sent_event_id = send_result.event_id orelse return error.MissingSendEventId;
        {
            const baseline_history = try backend.readHistory(
                self.allocator,
                &session,
                send_result.destination,
                self.history_limit,
            );
            defer freeHistory(self.allocator, baseline_history);

            if (findAssistantReply(self.allocator, baseline_history, target_user_id, sent_event_id, send_started_at_ms)) |reply| {
                const assistant_output = reply.body orelse unreachable;
                return try buildSingleTurnResult(
                    self.allocator,
                    agent_selector,
                    target_user_id,
                    send_result,
                    reply,
                    assistant_output,
                    baseline_history.len,
                );
            }
        }

        const max_attempts = if (passive_polling) self.reply_poll_attempts else @min(self.reply_poll_attempts, @as(usize, 20));

        var attempt: usize = 0;
        while (attempt < max_attempts) : (attempt += 1) {
            if (!passive_polling) {
                try backend.syncOnce(self.allocator, &session, self.reply_sync_timeout_ms);
            }

            const history = try backend.readHistory(
                self.allocator,
                &session,
                send_result.destination,
                self.history_limit,
            );
            defer freeHistory(self.allocator, history);

            if (findAssistantReply(self.allocator, history, target_user_id, sent_event_id, send_started_at_ms)) |reply| {
                const assistant_output = reply.body orelse continue;
                return try buildSingleTurnResult(
                    self.allocator,
                    agent_selector,
                    target_user_id,
                    send_result,
                    reply,
                    assistant_output,
                    history.len,
                );
            }

            std.Thread.sleep(self.reply_poll_interval_ms * std.time.ns_per_ms);
        }

        return error.NoAssistantReply;
    }
};

const DefaultBackend = struct {
    fn loadCredentials(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        credentials_path: []const u8,
    ) !setup_mod.Credentials {
        _ = self;
        return (try setup_mod.loadCredentials(allocator, credentials_path)) orelse return error.MissingCredentials;
    }

    fn startSession(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        creds: setup_mod.Credentials,
        credentials_path: []const u8,
    ) !setup_mod.MatrixRuntimeSession {
        _ = self;
        return try setup_mod.startMatrixRuntimeSession(
            allocator,
            setup_mod.stdTransport,
            creds.homeserver,
            creds.access_token,
            creds.device_id,
            creds.user_id,
            credentials_path,
        );
    }

    fn shouldUsePassivePolling(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        creds: setup_mod.Credentials,
        credentials_path: []const u8,
    ) !bool {
        _ = self;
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
        if (readiness.state != .ready) return false;
        return try setup_mod.syncLoopOwnerRunning(
            allocator,
            creds.homeserver,
            creds.user_id,
            creds.device_id,
            credentials_path,
        );
    }

    fn resolveAgentUserId(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        session: *setup_mod.MatrixRuntimeSession,
        agent_selector: []const u8,
    ) ![]u8 {
        _ = self;
        var api = api_unseal_mod.UnsealApiClient.init(allocator, session.client());
        const agents_json = try api.listAgents();
        defer allocator.free(agents_json);
        return try api_unseal_mod.selectAgentUserId(allocator, agents_json, agent_selector);
    }

    fn sendDirectMessage(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        session: *setup_mod.MatrixRuntimeSession,
        sender_user_id: []const u8,
        target_user_id: []const u8,
        message: []const u8,
    ) !ops_models_mod.SendResult {
        _ = self;
        return try send_mod.sendDirectMessage(
            allocator,
            session.store(),
            session.client(),
            session.keyManager(),
            sender_user_id,
            target_user_id,
            message,
            &.{},
            null,
        );
    }

    fn syncOnce(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        session: *setup_mod.MatrixRuntimeSession,
        timeout_ms: u32,
    ) !void {
        _ = self;
        try session.daemon().syncOnceWithTimeout(allocator, timeout_ms);
    }

    fn readHistory(
        self: *DefaultBackend,
        allocator: std.mem.Allocator,
        session: *setup_mod.MatrixRuntimeSession,
        room_id: []const u8,
        limit: u32,
    ) ![]ops_models_mod.HistoryEvent {
        _ = self;
        return try read_mod.readNormalizedRoomHistory(session.store(), allocator, room_id, limit);
    }
};

fn freeHistory(allocator: std.mem.Allocator, history: []ops_models_mod.HistoryEvent) void {
    for (history) |*event| event.deinit(allocator);
    allocator.free(history);
}

fn findAssistantReply(
    allocator: std.mem.Allocator,
    history: []const ops_models_mod.HistoryEvent,
    target_user_id: []const u8,
    sent_event_id: []const u8,
    after_ms: i64,
) ?ops_models_mod.HistoryEvent {
    var sent_event_order: ?i64 = null;
    for (history) |event| {
        if (std.mem.eql(u8, event.event_id, sent_event_id)) {
            sent_event_order = event.event_order;
            break;
        }
    }

    if (sent_event_order) |event_order| {
        return findAssistantReplyAfterOrder(allocator, history, target_user_id, sent_event_id, event_order);
    }

    return findAssistantReplyAfterTimestamp(allocator, history, target_user_id, sent_event_id, after_ms);
}

fn findAssistantReplyAfterOrder(
    allocator: std.mem.Allocator,
    history: []const ops_models_mod.HistoryEvent,
    target_user_id: []const u8,
    sent_event_id: []const u8,
    event_order: i64,
) ?ops_models_mod.HistoryEvent {
    var search_after_order = event_order;
    while (true) {
        var first_assistant_event: ?ops_models_mod.HistoryEvent = null;
        for (history) |event| {
            if (!std.mem.eql(u8, event.sender, target_user_id)) continue;
            if (std.mem.eql(u8, event.event_id, sent_event_id)) continue;
            if (event.event_order <= search_after_order) continue;

            if (first_assistant_event == null or event.event_order < first_assistant_event.?.event_order) {
                first_assistant_event = event;
            }
        }

        const first_event = first_assistant_event orelse return null;
        if (first_event.body == null) {
            search_after_order = first_event.event_order;
            continue;
        }

        if (!isInterimAssistantReply(first_event)) {
            return first_event;
        }

        return findReplacementForPlaceholder(allocator, history, target_user_id, first_event);
    }
}

fn findAssistantReplyAfterTimestamp(
    allocator: std.mem.Allocator,
    history: []const ops_models_mod.HistoryEvent,
    target_user_id: []const u8,
    sent_event_id: []const u8,
    after_ms: i64,
) ?ops_models_mod.HistoryEvent {
    var search_after_ts = after_ms;
    // Regression: on the first pass, same-ms assistant replies must remain eligible
    // even when the locally sent event is not yet present in history.
    var search_after_order: i64 = std.math.minInt(i64);
    while (true) {
        var first_assistant_event: ?ops_models_mod.HistoryEvent = null;
        for (history) |event| {
            if (!std.mem.eql(u8, event.sender, target_user_id)) continue;
            if (std.mem.eql(u8, event.event_id, sent_event_id)) continue;
            if (event.origin_server_ts < search_after_ts) continue;
            if (event.origin_server_ts == search_after_ts and event.event_order <= search_after_order) continue;

            if (first_assistant_event == null or event.origin_server_ts < first_assistant_event.?.origin_server_ts or
                (event.origin_server_ts == first_assistant_event.?.origin_server_ts and event.event_order < first_assistant_event.?.event_order))
            {
                first_assistant_event = event;
            }
        }

        const first_event = first_assistant_event orelse return null;
        if (first_event.body == null) {
            search_after_ts = first_event.origin_server_ts;
            search_after_order = first_event.event_order;
            continue;
        }

        if (!isInterimAssistantReply(first_event)) {
            return first_event;
        }

        return findReplacementForPlaceholder(allocator, history, target_user_id, first_event);
    }
}

fn findReplacementForPlaceholder(
    allocator: std.mem.Allocator,
    history: []const ops_models_mod.HistoryEvent,
    target_user_id: []const u8,
    placeholder: ops_models_mod.HistoryEvent,
) ?ops_models_mod.HistoryEvent {
    const placeholder_metadata = parseEventRelationMetadata(allocator, placeholder);
    defer placeholder_metadata.deinit(allocator);

    var replacement: ?ops_models_mod.HistoryEvent = null;
    for (history) |event| {
        if (!std.mem.eql(u8, event.sender, target_user_id)) continue;
        if (event.event_order <= placeholder.event_order) continue;
        if (event.body == null) continue;
        if (isInterimAssistantReply(event)) continue;

        const metadata = parseEventRelationMetadata(allocator, event);
        defer metadata.deinit(allocator);
        const matches_placeholder_event = if (metadata.replaces_event_id) |event_id|
            std.mem.eql(u8, event_id, placeholder.event_id)
        else
            false;
        const matches_stream_id = if (placeholder_metadata.stream_id) |stream_id|
            if (metadata.replace_stream_id) |replacement_stream_id|
                std.mem.eql(u8, replacement_stream_id, stream_id)
            else
                false
        else
            false;

        if (!matches_placeholder_event and !matches_stream_id) continue;
        if (replacement == null or event.event_order < replacement.?.event_order) {
            replacement = event;
        }
    }

    return replacement;
}

fn isInterimAssistantReply(event: ops_models_mod.HistoryEvent) bool {
    const body = event.body orelse return false;
    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    return std.mem.eql(u8, trimmed, "Thinking...");
}

const EventRelationMetadata = struct {
    stream_id: ?[]u8 = null,
    replace_stream_id: ?[]u8 = null,
    replaces_event_id: ?[]u8 = null,

    fn deinit(self: EventRelationMetadata, allocator: std.mem.Allocator) void {
        if (self.stream_id) |value| allocator.free(value);
        if (self.replace_stream_id) |value| allocator.free(value);
        if (self.replaces_event_id) |value| allocator.free(value);
    }
};

fn parseEventRelationMetadata(allocator: std.mem.Allocator, event: ops_models_mod.HistoryEvent) EventRelationMetadata {
    var metadata: EventRelationMetadata = .{};
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, event.normalized_content_json, .{}) catch return metadata;
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |object| object,
        else => return metadata,
    };
    const content = if (root.get("content")) |content_value|
        switch (content_value) {
            .object => |object| object,
            else => root,
        }
    else
        root;

    if (content.get("stream.id")) |value| {
        const stream_id = tryDupJsonString(allocator, value) catch {
            metadata.deinit(allocator);
            return .{};
        };
        if (stream_id) |owned_stream_id| metadata.stream_id = owned_stream_id;
    }
    if (content.get("stream")) |stream_value| {
        if (stream_value == .object) {
            if (stream_value.object.get("id")) |value| {
                const stream_id = tryDupJsonString(allocator, value) catch {
                    metadata.deinit(allocator);
                    return .{};
                };
                if (stream_id) |owned_stream_id| {
                    if (metadata.stream_id) |existing| allocator.free(existing);
                    metadata.stream_id = owned_stream_id;
                }
            }
        }
    }
    if (content.get("replace_stream_id")) |value| {
        const replace_stream_id = tryDupJsonString(allocator, value) catch {
            metadata.deinit(allocator);
            return .{};
        };
        if (replace_stream_id) |owned_replace_stream_id| metadata.replace_stream_id = owned_replace_stream_id;
    }
    if (content.get("m.relates_to")) |relates_value| {
        const relates = switch (relates_value) {
            .object => |object| object,
            else => return metadata,
        };
        if (relates.get("rel_type")) |rel_type_value| {
            const rel_type = switch (rel_type_value) {
                .string => |string| string,
                else => null,
            };
            if (rel_type != null and std.mem.eql(u8, rel_type.?, "m.replace")) {
                if (relates.get("event_id")) |event_id_value| {
                    const replaces_event_id = tryDupJsonString(allocator, event_id_value) catch {
                        metadata.deinit(allocator);
                        return .{};
                    };
                    if (replaces_event_id) |owned_replaces_event_id| metadata.replaces_event_id = owned_replaces_event_id;
                }
            }
        }
    }

    return metadata;
}

fn tryDupJsonString(allocator: std.mem.Allocator, value: std.json.Value) !?[]u8 {
    return switch (value) {
        .string => |string| try allocator.dupe(u8, string),
        else => null,
    };
}

fn extractPreferredAssistantBody(
    allocator: std.mem.Allocator,
    reply: ops_models_mod.HistoryEvent,
) ![]u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, reply.normalized_content_json, .{}) catch {
        return try allocator.dupe(u8, reply.body orelse "");
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |object| object,
        else => return try allocator.dupe(u8, reply.body orelse ""),
    };
    const content = if (root.get("content")) |content_value|
        switch (content_value) {
            .object => |object| object,
            else => root,
        }
    else
        root;

    if (content.get("m.new_content")) |new_content_value| {
        switch (new_content_value) {
            .object => |object| {
                if (object.get("body")) |body_value| {
                    if (try tryDupJsonString(allocator, body_value)) |body| return body;
                }
            },
            else => {},
        }
    }

    return try allocator.dupe(u8, reply.body orelse "");
}

fn dupOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    return if (value) |actual| try allocator.dupe(u8, actual) else null;
}

fn buildSingleTurnResult(
    allocator: std.mem.Allocator,
    agent_selector: []const u8,
    target_user_id: []const u8,
    send_result: ops_models_mod.SendResult,
    reply: ops_models_mod.HistoryEvent,
    assistant_output: []const u8,
    room_history_count: usize,
) !chat_models_mod.SingleTurnResult {
    _ = assistant_output;
    const dm_room_id = try allocator.dupe(u8, send_result.destination);
    errdefer allocator.free(dm_room_id);
    const resolved_agent_id = try allocator.dupe(u8, target_user_id);
    errdefer allocator.free(resolved_agent_id);
    const runtime_identity = try std.fmt.allocPrint(allocator, "online:{s}", .{send_result.destination});
    errdefer allocator.free(runtime_identity);
    const assistant_output_copy = try extractPreferredAssistantBody(allocator, reply);
    errdefer allocator.free(assistant_output_copy);

    const sent_event_id = try dupOptional(allocator, send_result.event_id);
    errdefer if (sent_event_id) |value| allocator.free(value);
    const transaction_id = try dupOptional(allocator, send_result.transaction_id);
    errdefer if (transaction_id) |value| allocator.free(value);
    const target_user_id_value = send_result.target_user_id orelse target_user_id;
    const target_user_id_copy = try allocator.dupe(u8, target_user_id_value);
    errdefer allocator.free(target_user_id_copy);
    const reply_event_id = try allocator.dupe(u8, reply.event_id);
    errdefer allocator.free(reply_event_id);
    const reply_sender = try allocator.dupe(u8, reply.sender);
    errdefer allocator.free(reply_sender);
    const reply_message_type = try dupOptional(allocator, reply.message_type);
    errdefer if (reply_message_type) |value| allocator.free(value);

    return .{
        .mode = .online,
        .agent_selector = try allocator.dupe(u8, agent_selector),
        .resolved_agent_id = resolved_agent_id,
        .runtime_identity = runtime_identity,
        .assistant_output = assistant_output_copy,
        .session_turn_index = 1,
        .room_history_count = room_history_count,
        .dm_room_id = dm_room_id,
        .route_kind = send_result.route_kind,
        .direct_message_resolution = send_result.direct_message_resolution,
        .target_user_id = target_user_id_copy,
        .sent_event_id = sent_event_id,
        .transaction_id = transaction_id,
        .reply_event_id = reply_event_id,
        .reply_sender = reply_sender,
        .reply_message_type = reply_message_type,
        .reply_origin_server_ts = reply.origin_server_ts,
    };
}

test "online chat single turn waits for reply from local room history" {
    const allocator = std.testing.allocator;

    const FakeBackend = struct {
        allocator: std.mem.Allocator,

        const Session = struct {
            allocator: std.mem.Allocator,
            tmp: std.testing.TmpDir,
            store: @import("../matrix/store.zig").MatrixStore,
            reply_inserted: bool = false,
            room_id: []u8,
            target_user_id: []u8,
            user_id: []u8,

            fn deinit(self: *@This()) void {
                self.store.close();
                self.allocator.free(self.room_id);
                self.allocator.free(self.target_user_id);
                self.allocator.free(self.user_id);
                self.tmp.cleanup();
            }
        };

        fn loadCredentials(
            self: *@This(),
            alloc: std.mem.Allocator,
            credentials_path: []const u8,
        ) !setup_mod.Credentials {
            _ = self;
            _ = credentials_path;
            return .{
                .homeserver = try alloc.dupe(u8, "https://example.com"),
                .access_token = try alloc.dupe(u8, "tok_abc"),
                .device_id = try alloc.dupe(u8, "DEVTEST"),
                .user_id = try alloc.dupe(u8, "@local:example.com"),
            };
        }

        fn startSession(
            self: *@This(),
            alloc: std.mem.Allocator,
            creds: setup_mod.Credentials,
            credentials_path: []const u8,
        ) !Session {
            _ = self;
            _ = creds;
            _ = credentials_path;
            var tmp = std.testing.tmpDir(.{});
            const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(alloc, ".");
            errdefer alloc.free(root_dir);
            const db_path = try std.fs.path.join(alloc, &.{ root_dir, "matrix.db" });
            errdefer alloc.free(db_path);
            var store = try @import("../matrix/store.zig").MatrixStore.open(alloc, db_path);
            errdefer store.close();

            const room_id = try alloc.dupe(u8, "!dm:example.com");
            errdefer alloc.free(room_id);
            const target_user_id = try alloc.dupe(u8, "@agent:example.com");
            errdefer alloc.free(target_user_id);
            const user_id = try alloc.dupe(u8, "@local:example.com");
            errdefer alloc.free(user_id);
            const now_ms = std_compat.time.milliTimestamp();

            try store.upsertRoom(room_id, null, null);
            try store.upsertRoomMember(room_id, user_id, "join", null);
            try store.upsertRoomMember(room_id, target_user_id, "join", null);
            try store.insertRoomEvent(
                "$old-target",
                room_id,
                target_user_id,
                "m.room.message",
                "{\"body\":\"older message\",\"msgtype\":\"m.text\"}",
                "{\"body\":\"older message\",\"msgtype\":\"m.text\"}",
                now_ms - 5_000,
            );

            alloc.free(db_path);
            alloc.free(root_dir);

            return .{
                .allocator = allocator,
                .tmp = tmp,
                .store = store,
                .room_id = room_id,
                .target_user_id = target_user_id,
                .user_id = user_id,
            };
        }

        fn resolveAgentUserId(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            agent_selector: []const u8,
        ) ![]u8 {
            _ = self;
            _ = session;
            _ = agent_selector;
            return alloc.dupe(u8, "@agent:example.com");
        }

        fn sendDirectMessage(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            sender_user_id: []const u8,
            target_user_id: []const u8,
            message: []const u8,
        ) !ops_models_mod.SendResult {
            _ = self;
            _ = message;
            try session.store.upsertRoom(session.room_id, null, null);
            try session.store.upsertRoomMember(session.room_id, sender_user_id, "join", null);
            try session.store.upsertRoomMember(session.room_id, target_user_id, "join", null);

            return .{
                .destination = try alloc.dupe(u8, session.room_id),
                .event_type = try alloc.dupe(u8, "m.room.message"),
                .route_kind = .direct_message,
                .direct_message_resolution = .existing,
                .direct_message_route = .{
                    .resolution = .existing,
                    .last_confirmed_at_ms = std_compat.time.milliTimestamp(),
                },
                .target_user_id = try alloc.dupe(u8, target_user_id),
                .event_id = try alloc.dupe(u8, "$sent-event"),
                .transaction_id = try alloc.dupe(u8, "ops-room-test"),
            };
        }

        fn syncOnce(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            timeout_ms: u32,
        ) !void {
            _ = alloc;
            _ = self;
            _ = timeout_ms;
            if (session.reply_inserted) return;
            session.reply_inserted = true;
            const reply_ms = std_compat.time.milliTimestamp();
            try session.store.insertRoomEvent(
                "$reply-event",
                session.room_id,
                session.target_user_id,
                "m.room.message",
                "{\"body\":\"assistant reply\",\"msgtype\":\"m.text\"}",
                "{\"body\":\"assistant reply\",\"msgtype\":\"m.text\"}",
                reply_ms,
            );
        }

        fn readHistory(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            room_id: []const u8,
            limit: u32,
        ) ![]ops_models_mod.HistoryEvent {
            _ = self;
            _ = room_id;
            return try read_mod.readNormalizedRoomHistory(&session.store, alloc, session.room_id, limit);
        }
    };

    var backend = FakeBackend{ .allocator = allocator };
    var executor = OnlineChatExecutor.init(allocator);
    defer executor.deinit();

    var result = try executor.executeSingleTurnWithBackend(
        &backend,
        "/tmp/credentials.json",
        "Cloud Agent",
        "hello online runtime",
    );
    defer result.deinit(allocator);

    try std.testing.expectEqual(chat_models_mod.ChatMode.online, result.mode);
    try std.testing.expectEqualStrings("Cloud Agent", result.agent_selector);
    try std.testing.expectEqualStrings("@agent:example.com", result.resolved_agent_id);
    try std.testing.expectEqualStrings("!dm:example.com", result.dm_room_id.?);
    try std.testing.expectEqualStrings("@agent:example.com", result.target_user_id.?);
    try std.testing.expectEqualStrings("$reply-event", result.reply_event_id.?);
    try std.testing.expectEqualStrings("@agent:example.com", result.reply_sender.?);
    try std.testing.expectEqualStrings("m.text", result.reply_message_type.?);
    try std.testing.expectEqualStrings("assistant reply", result.assistant_output);
    try std.testing.expectEqual(ops_models_mod.SendRouteKind.direct_message, result.route_kind);
    try std.testing.expectEqual(ops_models_mod.DirectMessageResolution.existing, result.direct_message_resolution.?);
    try std.testing.expect(std.mem.startsWith(u8, result.runtime_identity, "online:!dm:example.com"));
    try std.testing.expectEqual(@as(usize, 1), result.session_turn_index);
    try std.testing.expectEqual(@as(usize, 2), result.room_history_count);
}

test "online chat prefers reply closest to locally persisted sent event" {
    const allocator = std.testing.allocator;

    const FakeBackend = struct {
        allocator: std.mem.Allocator,

        const Session = struct {
            allocator: std.mem.Allocator,
            tmp: std.testing.TmpDir,
            store: @import("../matrix/store.zig").MatrixStore,
            reply_inserted: bool = false,
            room_id: []u8,
            target_user_id: []u8,
            user_id: []u8,

            fn deinit(self: *@This()) void {
                self.store.close();
                self.allocator.free(self.room_id);
                self.allocator.free(self.target_user_id);
                self.allocator.free(self.user_id);
                self.tmp.cleanup();
            }
        };

        fn loadCredentials(
            self: *@This(),
            alloc: std.mem.Allocator,
            credentials_path: []const u8,
        ) !setup_mod.Credentials {
            _ = self;
            _ = credentials_path;
            return .{
                .homeserver = try alloc.dupe(u8, "https://example.com"),
                .access_token = try alloc.dupe(u8, "tok_abc"),
                .device_id = try alloc.dupe(u8, "DEVTEST"),
                .user_id = try alloc.dupe(u8, "@local:example.com"),
            };
        }

        fn startSession(
            self: *@This(),
            alloc: std.mem.Allocator,
            creds: setup_mod.Credentials,
            credentials_path: []const u8,
        ) !Session {
            _ = self;
            _ = creds;
            _ = credentials_path;
            var tmp = std.testing.tmpDir(.{});
            const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(alloc, ".");
            errdefer alloc.free(root_dir);
            const db_path = try std.fs.path.join(alloc, &.{ root_dir, "matrix.db" });
            errdefer alloc.free(db_path);
            var store = try @import("../matrix/store.zig").MatrixStore.open(alloc, db_path);
            errdefer store.close();

            const room_id = try alloc.dupe(u8, "!dm:example.com");
            errdefer alloc.free(room_id);
            const target_user_id = try alloc.dupe(u8, "@agent:example.com");
            errdefer alloc.free(target_user_id);
            const user_id = try alloc.dupe(u8, "@local:example.com");
            errdefer alloc.free(user_id);

            try store.upsertRoom(room_id, null, null);
            try store.upsertRoomMember(room_id, user_id, "join", null);
            try store.upsertRoomMember(room_id, target_user_id, "join", null);

            alloc.free(db_path);
            alloc.free(root_dir);

            return .{
                .allocator = alloc,
                .tmp = tmp,
                .store = store,
                .room_id = room_id,
                .target_user_id = target_user_id,
                .user_id = user_id,
            };
        }

        fn resolveAgentUserId(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            agent_selector: []const u8,
        ) ![]u8 {
            _ = self;
            _ = session;
            _ = agent_selector;
            return alloc.dupe(u8, "@agent:example.com");
        }

        fn sendDirectMessage(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            sender_user_id: []const u8,
            target_user_id: []const u8,
            message: []const u8,
        ) !ops_models_mod.SendResult {
            _ = self;
            _ = message;
            try session.store.insertRoomEvent(
                "$sent-event",
                session.room_id,
                sender_user_id,
                "m.room.message",
                "{\"body\":\"hello online runtime\",\"msgtype\":\"m.text\"}",
                "{\"body\":\"hello online runtime\",\"msgtype\":\"m.text\"}",
                std_compat.time.milliTimestamp(),
            );
            return .{
                .destination = try alloc.dupe(u8, session.room_id),
                .event_type = try alloc.dupe(u8, "m.room.message"),
                .route_kind = .direct_message,
                .direct_message_resolution = .existing,
                .direct_message_route = .{
                    .resolution = .existing,
                    .last_confirmed_at_ms = std_compat.time.milliTimestamp(),
                },
                .target_user_id = try alloc.dupe(u8, target_user_id),
                .event_id = try alloc.dupe(u8, "$sent-event"),
                .transaction_id = try alloc.dupe(u8, "ops-room-test"),
            };
        }

        fn syncOnce(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            timeout_ms: u32,
        ) !void {
            _ = alloc;
            _ = self;
            _ = timeout_ms;
            if (session.reply_inserted) return;
            session.reply_inserted = true;
            const reply_ms = std_compat.time.milliTimestamp() + 10;
            try session.store.insertRoomEvent(
                "$actual-reply",
                session.room_id,
                session.target_user_id,
                "m.room.message",
                "{\"body\":\"actual reply\",\"msgtype\":\"m.text\"}",
                "{\"body\":\"actual reply\",\"msgtype\":\"m.text\"}",
                reply_ms,
            );
            try session.store.insertRoomEvent(
                "$later-noise",
                session.room_id,
                session.target_user_id,
                "m.room.message",
                "{\"body\":\"later noise\",\"msgtype\":\"m.text\"}",
                "{\"body\":\"later noise\",\"msgtype\":\"m.text\"}",
                reply_ms + 10,
            );
        }

        fn readHistory(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            room_id: []const u8,
            limit: u32,
        ) ![]ops_models_mod.HistoryEvent {
            _ = self;
            _ = room_id;
            return try read_mod.readNormalizedRoomHistory(&session.store, alloc, session.room_id, limit);
        }
    };

    var backend = FakeBackend{ .allocator = allocator };
    var executor = OnlineChatExecutor.init(allocator);
    defer executor.deinit();

    var result = try executor.executeSingleTurnWithBackend(
        &backend,
        "/tmp/credentials.json",
        "Cloud Agent",
        "hello online runtime",
    );
    defer result.deinit(allocator);

    try std.testing.expectEqualStrings("actual reply", result.assistant_output);
    try std.testing.expectEqualStrings("$actual-reply", result.reply_event_id.?);
}

test "online chat accepts same-ms reply after locally persisted sent event" {
    const allocator = std.testing.allocator;

    const sent_ts: i64 = 10_000;

    const history = [_]ops_models_mod.HistoryEvent{
        .{
            .event_order = 12,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$later-noise"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = sent_ts + 5,
            .body = @constCast("later noise"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"later noise\"}"),
            .normalized_content_json = @constCast("{\"body\":\"later noise\"}"),
        },
        .{
            .event_order = 10,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$sent-event"),
            .sender = @constCast("@local:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = sent_ts,
            .body = @constCast("hello"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"hello\"}"),
            .normalized_content_json = @constCast("{\"body\":\"hello\"}"),
        },
        .{
            .event_order = 11,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$same-ms-reply"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = sent_ts,
            .body = @constCast("same ms reply"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"same ms reply\"}"),
            .normalized_content_json = @constCast("{\"body\":\"same ms reply\"}"),
        },
    };

    const reply = findAssistantReply(
        allocator,
        &history,
        "@agent:example.com",
        "$sent-event",
        sent_ts,
    ) orelse return error.ExpectedReply;

    try std.testing.expectEqualStrings("$same-ms-reply", reply.event_id);
    try std.testing.expectEqualStrings("same ms reply", reply.body.?);
}

test "online chat accepts same-ms reply when sent event is not yet in local history" {
    const allocator = std.testing.allocator;

    const sent_ts: i64 = 10_000;

    const history = [_]ops_models_mod.HistoryEvent{
        .{
            .event_order = 1,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$old-target"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = sent_ts - 5,
            .body = @constCast("older message"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"older message\"}"),
            .normalized_content_json = @constCast("{\"body\":\"older message\"}"),
        },
        .{
            .event_order = 2,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$same-ms-reply"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = sent_ts,
            .body = @constCast("same ms reply"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"same ms reply\"}"),
            .normalized_content_json = @constCast("{\"body\":\"same ms reply\"}"),
        },
    };

    const reply = findAssistantReply(
        allocator,
        &history,
        "@agent:example.com",
        "$sent-event",
        sent_ts,
    ) orelse return error.ExpectedReply;

    try std.testing.expectEqualStrings("$same-ms-reply", reply.event_id);
    try std.testing.expectEqualStrings("same ms reply", reply.body.?);
}

test "online chat ignores interim thinking placeholder replies" {
    const allocator = std.testing.allocator;
    const history = [_]ops_models_mod.HistoryEvent{
        .{
            .event_order = 10,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$sent-event"),
            .sender = @constCast("@local:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_000,
            .body = @constCast("hello"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"hello\"}"),
            .normalized_content_json = @constCast("{\"body\":\"hello\"}"),
        },
        .{
            .event_order = 11,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$thinking"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_001,
            .body = @constCast("Thinking..."),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"Thinking...\"}"),
            .normalized_content_json = @constCast("{\"body\":\"Thinking...\"}"),
        },
        .{
            .event_order = 12,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$final"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_002,
            .body = @constCast("final answer"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"final answer\",\"m.relates_to\":{\"rel_type\":\"m.replace\",\"event_id\":\"$thinking\"}}"),
            .normalized_content_json = @constCast("{\"body\":\"final answer\",\"m.relates_to\":{\"rel_type\":\"m.replace\",\"event_id\":\"$thinking\"}}"),
        },
    };

    const reply = findAssistantReply(
        allocator,
        &history,
        "@agent:example.com",
        "$sent-event",
        10_000,
    ) orelse return error.ExpectedReply;

    try std.testing.expectEqualStrings("$final", reply.event_id);
    try std.testing.expectEqualStrings("final answer", reply.body.?);
}

test "online chat skips null-body assistant events before returning a later reply" {
    const allocator = std.testing.allocator;
    const history = [_]ops_models_mod.HistoryEvent{
        .{
            .event_order = 10,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$sent-event"),
            .sender = @constCast("@local:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_000,
            .body = @constCast("hello"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"hello\"}"),
            .normalized_content_json = @constCast("{\"body\":\"hello\"}"),
        },
        .{
            .event_order = 11,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$empty"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_001,
            .body = null,
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"msgtype\":\"m.text\"}"),
            .normalized_content_json = @constCast("{\"msgtype\":\"m.text\"}"),
        },
        .{
            .event_order = 12,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$final"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_002,
            .body = @constCast("final answer"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"final answer\"}"),
            .normalized_content_json = @constCast("{\"body\":\"final answer\"}"),
        },
    };

    const reply = findAssistantReply(
        allocator,
        &history,
        "@agent:example.com",
        "$sent-event",
        10_000,
    ) orelse return error.ExpectedReply;

    try std.testing.expectEqualStrings("$final", reply.event_id);
    try std.testing.expectEqualStrings("final answer", reply.body.?);
}

test "online chat waits for replacement instead of taking later noise after thinking placeholder" {
    const allocator = std.testing.allocator;
    const history = [_]ops_models_mod.HistoryEvent{
        .{
            .event_order = 10,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$sent-event"),
            .sender = @constCast("@local:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_000,
            .body = @constCast("hello"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"hello\"}"),
            .normalized_content_json = @constCast("{\"body\":\"hello\"}"),
        },
        .{
            .event_order = 11,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$thinking"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_001,
            .body = @constCast("Thinking..."),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"Thinking...\",\"stream.id\":\"stream-1\"}"),
            .normalized_content_json = @constCast("{\"body\":\"Thinking...\",\"stream.id\":\"stream-1\"}"),
        },
        .{
            .event_order = 12,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$noise"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_002,
            .body = @constCast("other noise"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"other noise\"}"),
            .normalized_content_json = @constCast("{\"body\":\"other noise\"}"),
        },
    };

    try std.testing.expect(findAssistantReply(
        allocator,
        &history,
        "@agent:example.com",
        "$sent-event",
        10_000,
    ) == null);
}

// Regression: parseEventRelationMetadata must not return slices into freed JSON parser memory.
test "parseEventRelationMetadata returns owned relation metadata" {
    const allocator = std.testing.allocator;
    const event = ops_models_mod.HistoryEvent{
        .event_order = 1,
        .room_id = @constCast("!dm:example.com"),
        .event_id = @constCast("$final"),
        .sender = @constCast("@agent:example.com"),
        .event_type = @constCast("m.room.message"),
        .origin_server_ts = 10_002,
        .body = @constCast("final answer"),
        .message_type = @constCast("m.text"),
        .is_encrypted = false,
        .is_decrypted = true,
        .raw_content_json = @constCast("{\"body\":\"final answer\",\"replace_stream_id\":\"stream-1\",\"m.relates_to\":{\"rel_type\":\"m.replace\",\"event_id\":\"$thinking\"},\"stream\":{\"id\":\"stream-1\"}}"),
        .normalized_content_json = @constCast("{\"body\":\"final answer\",\"replace_stream_id\":\"stream-1\",\"m.relates_to\":{\"rel_type\":\"m.replace\",\"event_id\":\"$thinking\"},\"stream\":{\"id\":\"stream-1\"}}"),
    };

    const metadata = parseEventRelationMetadata(allocator, event);
    defer metadata.deinit(allocator);

    try std.testing.expect(metadata.stream_id != null);
    try std.testing.expect(metadata.replace_stream_id != null);
    try std.testing.expect(metadata.replaces_event_id != null);
    try std.testing.expectEqualStrings("stream-1", metadata.stream_id.?);
    try std.testing.expectEqualStrings("stream-1", metadata.replace_stream_id.?);
    try std.testing.expectEqualStrings("$thinking", metadata.replaces_event_id.?);
}

test "online chat prefers replacement tied to thinking stream id" {
    const allocator = std.testing.allocator;
    const history = [_]ops_models_mod.HistoryEvent{
        .{
            .event_order = 10,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$sent-event"),
            .sender = @constCast("@local:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_000,
            .body = @constCast("hello"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"hello\"}"),
            .normalized_content_json = @constCast("{\"body\":\"hello\"}"),
        },
        .{
            .event_order = 11,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$thinking"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_001,
            .body = @constCast("Thinking..."),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"Thinking...\",\"stream.id\":\"stream-1\"}"),
            .normalized_content_json = @constCast("{\"body\":\"Thinking...\",\"stream.id\":\"stream-1\"}"),
        },
        .{
            .event_order = 12,
            .room_id = @constCast("!dm:example.com"),
            .event_id = @constCast("$final"),
            .sender = @constCast("@agent:example.com"),
            .event_type = @constCast("m.room.message"),
            .origin_server_ts = 10_002,
            .body = @constCast("final answer"),
            .message_type = @constCast("m.text"),
            .is_encrypted = false,
            .is_decrypted = true,
            .raw_content_json = @constCast("{\"body\":\"final answer\",\"replace_stream_id\":\"stream-1\",\"m.relates_to\":{\"rel_type\":\"m.replace\",\"event_id\":\"$thinking\"}}"),
            .normalized_content_json = @constCast("{\"body\":\"final answer\",\"replace_stream_id\":\"stream-1\",\"m.relates_to\":{\"rel_type\":\"m.replace\",\"event_id\":\"$thinking\"}}"),
        },
    };

    const reply = findAssistantReply(
        allocator,
        &history,
        "@agent:example.com",
        "$sent-event",
        10_000,
    ) orelse return error.ExpectedReply;

    try std.testing.expectEqualStrings("$final", reply.event_id);
    try std.testing.expectEqualStrings("final answer", reply.body.?);
}

test "online chat single turn result prefers m.new_content body over edit fallback body" {
    const allocator = std.testing.allocator;

    const send_result = ops_models_mod.SendResult{
        .destination = @constCast("!dm:example.com"),
        .event_type = @constCast("m.room.message"),
        .event_id = @constCast("$sent"),
        .transaction_id = @constCast("txn-1"),
        .route_kind = .direct_message,
        .direct_message_resolution = .existing,
        .direct_message_route = null,
        .target_user_id = @constCast("@agent:example.com"),
    };
    const reply = ops_models_mod.HistoryEvent{
        .event_order = 12,
        .room_id = @constCast("!dm:example.com"),
        .event_id = @constCast("$reply"),
        .sender = @constCast("@agent:example.com"),
        .event_type = @constCast("m.room.message"),
        .origin_server_ts = 10_002,
        .body = @constCast("* fallback body"),
        .message_type = @constCast("m.text"),
        .is_encrypted = false,
        .is_decrypted = true,
        .raw_content_json = @constCast("{\"body\":\"* fallback body\",\"m.new_content\":{\"body\":\"clean body\"}}"),
        .normalized_content_json = @constCast("{\"content\":{\"body\":\"* fallback body\",\"m.new_content\":{\"body\":\"clean body\"}}}"),
    };

    var result = try buildSingleTurnResult(
        allocator,
        "@agent:example.com",
        "@agent:example.com",
        send_result,
        reply,
        reply.body.?,
        3,
    );
    defer result.deinit(allocator);

    try std.testing.expectEqualStrings("clean body", result.assistant_output);
}

test "online chat accepts reply already present in baseline history after send" {
    const allocator = std.testing.allocator;

    const FakeBackend = struct {
        allocator: std.mem.Allocator,

        const Session = struct {
            allocator: std.mem.Allocator,
            tmp: std.testing.TmpDir,
            store: @import("../matrix/store.zig").MatrixStore,
            baseline_seeded: bool = false,
            room_id: []u8,
            target_user_id: []u8,

            fn deinit(self: *@This()) void {
                self.store.close();
                self.allocator.free(self.room_id);
                self.allocator.free(self.target_user_id);
                self.tmp.cleanup();
            }
        };

        fn loadCredentials(
            self: *@This(),
            alloc: std.mem.Allocator,
            credentials_path: []const u8,
        ) !setup_mod.Credentials {
            _ = self;
            _ = credentials_path;
            return .{
                .homeserver = try alloc.dupe(u8, "https://example.com"),
                .access_token = try alloc.dupe(u8, "tok_abc"),
                .device_id = try alloc.dupe(u8, "DEVTEST"),
                .user_id = try alloc.dupe(u8, "@local:example.com"),
            };
        }

        fn startSession(
            self: *@This(),
            alloc: std.mem.Allocator,
            creds: setup_mod.Credentials,
            credentials_path: []const u8,
        ) !Session {
            _ = self;
            _ = creds;
            _ = credentials_path;
            var tmp = std.testing.tmpDir(.{});
            const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(alloc, ".");
            errdefer alloc.free(root_dir);
            const db_path = try std.fs.path.join(alloc, &.{ root_dir, "matrix.db" });
            errdefer alloc.free(db_path);
            var store = try @import("../matrix/store.zig").MatrixStore.open(alloc, db_path);
            errdefer store.close();

            const room_id = try alloc.dupe(u8, "!dm:example.com");
            errdefer alloc.free(room_id);
            const target_user_id = try alloc.dupe(u8, "@agent:example.com");
            errdefer alloc.free(target_user_id);

            try store.upsertRoom(room_id, null, null);

            alloc.free(db_path);
            alloc.free(root_dir);

            return .{
                .allocator = alloc,
                .tmp = tmp,
                .store = store,
                .room_id = room_id,
                .target_user_id = target_user_id,
            };
        }

        fn resolveAgentUserId(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            agent_selector: []const u8,
        ) ![]u8 {
            _ = self;
            _ = session;
            _ = agent_selector;
            return try alloc.dupe(u8, "@agent:example.com");
        }

        fn sendDirectMessage(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            sender_user_id: []const u8,
            target_user_id: []const u8,
            message: []const u8,
        ) !ops_models_mod.SendResult {
            _ = self;
            _ = sender_user_id;
            _ = target_user_id;
            _ = message;
            return .{
                .destination = try alloc.dupe(u8, session.room_id),
                .event_type = try alloc.dupe(u8, "m.room.message"),
                .route_kind = .direct_message,
                .direct_message_resolution = .existing,
                .direct_message_route = .{
                    .resolution = .existing,
                    .last_confirmed_at_ms = std_compat.time.milliTimestamp(),
                },
                .target_user_id = try alloc.dupe(u8, session.target_user_id),
                .event_id = try alloc.dupe(u8, "$sent-event"),
                .transaction_id = try alloc.dupe(u8, "ops-room-test"),
            };
        }

        fn syncOnce(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            timeout_ms: u32,
        ) !void {
            _ = self;
            _ = alloc;
            _ = session;
            _ = timeout_ms;
            return error.ShouldNotSyncForBaselineReply;
        }

        fn readHistory(
            self: *@This(),
            alloc: std.mem.Allocator,
            session: *Session,
            room_id: []const u8,
            limit: u32,
        ) ![]ops_models_mod.HistoryEvent {
            _ = self;
            _ = room_id;
            if (!session.baseline_seeded) {
                session.baseline_seeded = true;
                try session.store.insertRoomEvent(
                    "$reply-event",
                    session.room_id,
                    session.target_user_id,
                    "m.room.message",
                    "{\"body\":\"baseline reply\",\"msgtype\":\"m.text\"}",
                    "{\"body\":\"baseline reply\",\"msgtype\":\"m.text\"}",
                    std_compat.time.milliTimestamp() + 1_000,
                );
            }
            return try read_mod.readNormalizedRoomHistory(&session.store, alloc, session.room_id, limit);
        }
    };

    var backend = FakeBackend{ .allocator = allocator };
    var executor = OnlineChatExecutor.init(allocator);
    defer executor.deinit();

    var result = try executor.executeSingleTurnWithBackend(
        &backend,
        "/tmp/credentials.json",
        "Cloud Agent",
        "hello online runtime",
    );
    defer result.deinit(allocator);

    try std.testing.expectEqualStrings("baseline reply", result.assistant_output);
    try std.testing.expectEqualStrings("$reply-event", result.reply_event_id.?);
}
