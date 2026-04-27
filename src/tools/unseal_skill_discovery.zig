const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;

pub const SkillCatalogEntry = struct {
    id: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    direct_callable: bool = false,
    requires_agent: bool = true,
    invoke_via: ?[]const u8 = null,
    invoke_name: ?[]const u8 = null,
    manifest_version: ?[]const u8 = null,
    files_manifest_version: ?[]const u8 = null,
    file_hint: ?[]const u8 = null,
};

pub const UnsealSkillDiscoveryTool = struct {
    cloud_skills: []const SkillCatalogEntry = &.{},
    local_skills: []const SkillCatalogEntry = &.{},

    pub const tool_name = "unseal_skill_discovery";
    pub const tool_description = "List visible cloud and local skills in one discovery catalog, without reading skill bodies.";
    pub const tool_params = "{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}";

    pub const vtable = root.ToolVTable(@This());

    pub fn tool(self: *UnsealSkillDiscoveryTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *UnsealSkillDiscoveryTool, allocator: std.mem.Allocator, _: JsonObjectMap) !ToolResult {
        const json = try buildDiscoveryJson(allocator, self.cloud_skills, self.local_skills);
        return ToolResult{ .success = true, .output = json };
    }

    fn buildDiscoveryJson(
        allocator: std.mem.Allocator,
        cloud_skills: []const SkillCatalogEntry,
        local_skills: []const SkillCatalogEntry,
    ) ![]u8 {
        var writer_buf: std.Io.Writer.Allocating = .init(allocator);
        errdefer writer_buf.deinit();
        const writer = &writer_buf.writer;

        try writer.writeByte('{');
        try writer.writeAll("\"skills\":");
        try writeMergedSkillCatalog(writer, cloud_skills, local_skills);
        try writer.writeByte('}');

        return writer_buf.toOwnedSlice();
    }

    fn writeMergedSkillCatalog(
        writer: anytype,
        cloud_skills: []const SkillCatalogEntry,
        local_skills: []const SkillCatalogEntry,
    ) !void {
        try writer.writeByte('[');
        var first = true;
        first = try writeSkillArray(writer, cloud_skills, "cloud", first);
        _ = try writeSkillArray(writer, local_skills, "local", first);
        try writer.writeByte(']');
    }

    fn writeSkillArray(
        writer: anytype,
        skills: []const SkillCatalogEntry,
        origin: []const u8,
        first: bool,
    ) !bool {
        var is_first = first;
        for (skills) |skill| {
            if (!is_first) try writer.writeByte(',');
            is_first = false;
            try writer.writeByte('{');
            try writer.print(
                "\"id\":{f},\"name\":{f},\"origin\":{f}",
                .{ std.json.fmt(skill.id, .{}), std.json.fmt(skill.name, .{}), std.json.fmt(origin, .{}) },
            );
            if (skill.description) |description| {
                try writer.print(",\"description\":{f}", .{std.json.fmt(description, .{})});
            }
            try writer.print(",\"direct_callable\":{}", .{skill.direct_callable});
            try writer.print(",\"requires_agent\":{}", .{skill.requires_agent});
            if (skill.invoke_via) |invoke_via| {
                try writer.print(",\"invoke_via\":{f}", .{std.json.fmt(invoke_via, .{})});
            }
            if (skill.invoke_name) |invoke_name| {
                try writer.print(",\"invoke_name\":{f}", .{std.json.fmt(invoke_name, .{})});
            }
            if (skill.manifest_version) |manifest_version| {
                try writer.print(",\"manifest_version\":{f}", .{std.json.fmt(manifest_version, .{})});
            }
            if (skill.files_manifest_version) |files_manifest_version| {
                try writer.print(",\"files_manifest_version\":{f}", .{std.json.fmt(files_manifest_version, .{})});
            }
            if (skill.file_hint) |file_hint| {
                try writer.print(",\"file_hint\":{f}", .{std.json.fmt(file_hint, .{})});
            }
            try writer.writeByte('}');
        }
        return is_first;
    }
};

const testing = std.testing;

test "unseal_skill_discovery tool metadata" {
    var tool = UnsealSkillDiscoveryTool{};
    const t = tool.tool();
    try testing.expectEqualStrings("unseal_skill_discovery", t.name());
    try testing.expect(t.description().len > 0);
    try testing.expectEqualStrings("{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}", t.parametersJson());
}

test "unseal_skill_discovery returns merged skill catalog with origin markers and file hints" {
    const cloud_skills = [_]SkillCatalogEntry{
        .{ .id = "cloud-docs", .name = "Cloud Docs", .file_hint = "cloud/docs.md" },
    };
    const local_skills = [_]SkillCatalogEntry{
        .{ .id = "local-planner", .name = "Local Planner", .file_hint = "skills/planner.md" },
    };

    var tool = UnsealSkillDiscoveryTool{
        .cloud_skills = &cloud_skills,
        .local_skills = &local_skills,
    };

    const empty_parsed = try root.parseTestArgs("{}");
    defer empty_parsed.deinit();

    const result = try tool.execute(testing.allocator, empty_parsed.value.object);
    defer testing.allocator.free(result.output);
    try testing.expect(result.success);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, result.output, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    const skills = obj.get("skills").?.array.items;

    try testing.expectEqual(@as(usize, 2), skills.len);
    try testing.expectEqualStrings("cloud", skills[0].object.get("origin").?.string);
    try testing.expectEqualStrings("cloud-docs", skills[0].object.get("id").?.string);
    try testing.expectEqualStrings("cloud/docs.md", skills[0].object.get("file_hint").?.string);
    try testing.expectEqualStrings("local", skills[1].object.get("origin").?.string);
    try testing.expectEqualStrings("local-planner", skills[1].object.get("id").?.string);
    try testing.expectEqualStrings("skills/planner.md", skills[1].object.get("file_hint").?.string);
}
