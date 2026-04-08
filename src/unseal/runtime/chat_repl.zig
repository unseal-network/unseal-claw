const std = @import("std");

const chat_local_mod = @import("chat_local.zig");
const chat_models_mod = @import("chat_models.zig");

const PROMPT = "> ";

fn flushIfSupported(writer: anytype) !void {
    const WriterType = @TypeOf(writer);
    const DeclType = switch (@typeInfo(WriterType)) {
        .pointer => |pointer| pointer.child,
        else => WriterType,
    };
    if (@hasDecl(DeclType, "flush")) {
        try writer.flush();
    }
}

fn isExitCommand(line: []const u8) bool {
    const trimmed = std.mem.trim(u8, line, " \t\r\n");
    return std.mem.eql(u8, trimmed, "/exit");
}

fn readLineAlloc(allocator: std.mem.Allocator, reader: anytype) !?[]u8 {
    var line: std.ArrayListUnmanaged(u8) = .empty;
    errdefer line.deinit(allocator);

    var byte: [1]u8 = undefined;
    while (true) {
        const n = try reader.read(&byte);
        if (n == 0) {
            if (line.items.len == 0) return null;
            break;
        }

        if (byte[0] == '\n') break;
        if (byte[0] == '\r') continue;
        try line.append(allocator, byte[0]);
    }

    return try line.toOwnedSlice(allocator);
}

pub const TurnRecord = struct {
    prompt: []u8,
    assistant_output: []u8,

    pub fn deinit(self: *TurnRecord, allocator: std.mem.Allocator) void {
        allocator.free(self.prompt);
        allocator.free(self.assistant_output);
        self.* = undefined;
    }
};

pub const LocalReplSession = struct {
    allocator: std.mem.Allocator,
    executor: chat_local_mod.LocalChatExecutor,
    credentials_path: []const u8,
    agent_selector: []const u8,
    requester: chat_local_mod.ContextRequesterFn,
    transcript: std.ArrayListUnmanaged(TurnRecord) = .empty,

    pub fn init(
        allocator: std.mem.Allocator,
        credentials_path: []const u8,
        agent_selector: []const u8,
        requester: chat_local_mod.ContextRequesterFn,
    ) LocalReplSession {
        return .{
            .allocator = allocator,
            .executor = chat_local_mod.LocalChatExecutor.init(allocator),
            .credentials_path = credentials_path,
            .agent_selector = agent_selector,
            .requester = requester,
        };
    }

    pub fn deinit(self: *LocalReplSession) void {
        for (self.transcript.items) |*turn| turn.deinit(self.allocator);
        self.transcript.deinit(self.allocator);
        self.executor.deinit();
        self.* = undefined;
    }

    pub fn executeTurn(self: *LocalReplSession, prompt: []const u8) !chat_models_mod.SingleTurnResult {
        const result = try self.executor.executeSingleTurn(
            self.credentials_path,
            self.agent_selector,
            prompt,
            self.requester,
        );
        errdefer {
            var result_copy = result;
            result_copy.deinit(self.allocator);
        }

        const prompt_copy = try self.allocator.dupe(u8, prompt);
        errdefer self.allocator.free(prompt_copy);
        const assistant_output_copy = try self.allocator.dupe(u8, result.assistant_output);
        errdefer self.allocator.free(assistant_output_copy);
        try self.transcript.append(self.allocator, .{
            .prompt = prompt_copy,
            .assistant_output = assistant_output_copy,
        });

        return result;
    }
};

pub fn run(
    allocator: std.mem.Allocator,
    reader: anytype,
    writer: anytype,
    session: anytype,
) !void {
    while (true) {
        try writer.writeAll(PROMPT);
        try flushIfSupported(writer);

        const line_opt = try readLineAlloc(allocator, reader);
        if (line_opt == null) return;
        const line = line_opt.?;
        defer allocator.free(line);

        const trimmed = std.mem.trim(u8, line, " \t\r\n");
        if (trimmed.len == 0) continue;
        if (isExitCommand(trimmed)) return;

        var result = try session.executeTurn(trimmed);
        defer result.deinit(allocator);
        try writer.print("assistant: {s}\n", .{result.assistant_output});
        try flushIfSupported(writer);
    }
}

test "repl exits on /exit" {
    const testing = std.testing;

    const FakeSession = struct {
        turn_count: usize = 0,

        fn executeTurn(self: *@This(), prompt: []const u8) !chat_models_mod.SingleTurnResult {
            self.turn_count += 1;
            return .{
                .mode = .local,
                .agent_selector = try std.testing.allocator.dupe(u8, "Cloud Agent"),
                .resolved_agent_id = try std.testing.allocator.dupe(u8, "@agent:example.com"),
                .runtime_identity = try std.testing.allocator.dupe(u8, "local:agent"),
                .assistant_output = try std.testing.allocator.dupe(u8, prompt),
                .session_turn_index = self.turn_count,
                .room_history_count = self.turn_count,
            };
        }
    };

    var input = std.io.fixedBufferStream("hello\n/exit\n");
    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(testing.allocator);

    var session = FakeSession{};
    try run(testing.allocator, input.reader(), stdout_buf.writer(testing.allocator), &session);

    try testing.expectEqual(@as(usize, 1), session.turn_count);
    try testing.expect(std.mem.containsAtLeast(u8, stdout_buf.items, 1, "assistant: hello"));
}
