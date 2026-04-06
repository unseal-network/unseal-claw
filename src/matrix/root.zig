//! Matrix module — client, store, and protocol types.

const build_options = @import("build_options");

pub const client = @import("client.zig");
pub const events = @import("events.zig");
pub const store = if (build_options.enable_sqlite) @import("store.zig") else struct {};
