const std = @import("std");

const envelope_mod = @import("envelope.zig");
const client_mod = @import("../matrix/client.zig");
const daemon_mod = @import("../matrix/daemon.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");
const runtime_host_mod = @import("../runtime/device_host.zig");

pub const A2DIngress = struct {
    allocator: std.mem.Allocator,
    runtime_host: *runtime_host_mod.DeviceRuntimeHost,

    pub fn init(
        allocator: std.mem.Allocator,
        matrix_client: *client_mod.MatrixClient,
        key_manager: *key_manager_mod.KeyManager,
        local_user_id: []const u8,
        lease_dir: []const u8,
        workspace_dir: []const u8,
    ) !*A2DIngress {
        const self = try allocator.create(A2DIngress);
        errdefer allocator.destroy(self);

        const runtime_host = try runtime_host_mod.DeviceRuntimeHost.init(
            allocator,
            matrix_client,
            key_manager,
            local_user_id,
            lease_dir,
            workspace_dir,
        );
        errdefer runtime_host.deinit();

        self.* = .{
            .allocator = allocator,
            .runtime_host = runtime_host,
        };
        return self;
    }

    pub fn deinit(self: *A2DIngress) void {
        self.runtime_host.deinit();
        self.allocator.destroy(self);
    }

    pub fn eventHandler(self: *A2DIngress) daemon_mod.EventHandler {
        return .{
            .ptr = self,
            .vtable = &.{
                .handleA2DEvent = handleA2DEvent,
                .handleD2DEvent = handleD2DEvent,
            },
        };
    }

    fn handleA2DEvent(
        ptr: *anyopaque,
        allocator: std.mem.Allocator,
        sender: []const u8,
        sender_device: []const u8,
        content_json: []const u8,
    ) !void {
        const self: *A2DIngress = @ptrCast(@alignCast(ptr));
        var command = try envelope_mod.parseCommand(allocator, content_json);
        defer command.deinit(allocator);
        try self.runtime_host.dispatchVerifiedCommand(
            sender,
            sender_device,
            command,
            std.time.milliTimestamp(),
        );
    }

    fn handleD2DEvent(
        ptr: *anyopaque,
        allocator: std.mem.Allocator,
        sender: []const u8,
        content_json: []const u8,
    ) !void {
        _ = ptr;
        _ = allocator;
        _ = sender;
        _ = content_json;
    }
};

const store_mod = @import("../matrix/store.zig");

const TempStoreFixture = struct {
    allocator: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    root: []u8,
    db_path: []u8,

    fn init(allocator: std.mem.Allocator) !TempStoreFixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        const root = try tmp.dir.realpathAlloc(allocator, ".");
        errdefer allocator.free(root);

        const db_path = try std.fs.path.join(allocator, &.{ root, "matrix.db" });
        errdefer allocator.free(db_path);

        return .{
            .allocator = allocator,
            .tmp = tmp,
            .root = root,
            .db_path = db_path,
        };
    }

    fn deinit(self: *TempStoreFixture) void {
        self.allocator.free(self.db_path);
        self.allocator.free(self.root);
        self.tmp.cleanup();
    }
};

const TestTransportState = struct {
    allocator: std.mem.Allocator,
    last_url: ?[]u8 = null,

    fn deinit(self: *TestTransportState) void {
        if (self.last_url) |value| self.allocator.free(value);
    }
};

var test_transport_state: ?*TestTransportState = null;

fn testTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.MissingTestTransportState;
    if (state.last_url) |value| allocator.free(value);
    state.last_url = try allocator.dupe(u8, req.url);

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents/") != null and
        std.mem.indexOf(u8, req.url, "/working-memory") != null)
    {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"workingMemory\":\"remember cloud\"}"),
        };
    }

    return .{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

test "A2DIngress forwards verified plaintext A2D to DeviceRuntimeHost" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    const lease_dir = try std.fs.path.join(allocator, &.{ fixture.root, "runtime-leases" });
    defer allocator.free(lease_dir);
    const workspace_dir = try std.fs.path.join(allocator, &.{ fixture.root, "workspace" });
    defer allocator.free(workspace_dir);

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        testTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    var ingress = try A2DIngress.init(
        allocator,
        &matrix,
        &key_manager,
        "@me:hs.example",
        lease_dir,
        workspace_dir,
    );
    defer ingress.deinit();

    try ingress.eventHandler().handleA2DEvent(allocator, "@agent:hs.example", "AGENTDEV",
        \\{"v":1,"msgtype":"context.assign","id":"assign-1","agent_id":"@agent:hs.example","ts":1,"attempt":1,"content":{"agent":{"id":"@agent:hs.example","apiKey":"sk-live","provider":"custom-provider","model":"gpt-4","baseUrl":"https://api.example.com"},"soul":"runtime soul","expires_at":"2100-01-01T00:00:00Z"}}
    );

    var lease = (try ingress.runtime_host.lease_store.loadActiveForSender(
        allocator,
        "@agent:hs.example",
        "AGENTDEV",
        std.time.milliTimestamp(),
    )).?;
    defer lease.deinit(allocator);

    try std.testing.expectEqualStrings("@agent:hs.example", lease.agent_id);
    try std.testing.expectEqualStrings("remember cloud", ingress.runtime_host.agent_memory_cache.get("@agent:hs.example").?);
    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/chatbot/v1/agents/%40agent%3Ahs.example/working-memory") != null);
}
