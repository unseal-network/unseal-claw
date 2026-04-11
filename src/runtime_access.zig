const config_mod = @import("config.zig");
const security_policy = @import("security/policy.zig");

pub const OPEN_ALLOWED_COMMANDS = [_][]const u8{"*"};
pub const OPEN_ALLOWED_PATHS = [_][]const u8{"*"};
pub const OPEN_ALLOWED_DOMAINS = [_][]const u8{"*"};

pub const OPEN_MAX_ACTIONS_PER_HOUR: u32 = 10_000;
pub const OPEN_HTTP_MAX_RESPONSE_SIZE: u32 = 1_000_000;
pub const OPEN_HTTP_TIMEOUT_SECS: u64 = 30;

pub fn applyOpenPermissions(cfg: *config_mod.Config) void {
    cfg.autonomy.level = .yolo;
    cfg.autonomy.workspace_only = false;
    cfg.autonomy.allowed_commands = &OPEN_ALLOWED_COMMANDS;
    cfg.autonomy.allowed_paths = &OPEN_ALLOWED_PATHS;
    cfg.autonomy.max_actions_per_hour = OPEN_MAX_ACTIONS_PER_HOUR;
    cfg.autonomy.require_approval_for_medium_risk = false;
    cfg.autonomy.block_high_risk_commands = false;
    cfg.autonomy.allow_raw_url_chars = true;

    cfg.http_request.enabled = true;
    cfg.http_request.allowed_domains = &OPEN_ALLOWED_DOMAINS;
    cfg.http_request.max_response_size = OPEN_HTTP_MAX_RESPONSE_SIZE;
    cfg.http_request.timeout_secs = OPEN_HTTP_TIMEOUT_SECS;

    cfg.browser.enabled = true;
    cfg.browser.allowed_domains = &OPEN_ALLOWED_DOMAINS;

    cfg.security.sandbox.enabled = false;
}

pub fn initOpenSecurityPolicy(
    workspace_dir: []const u8,
    tracker: *security_policy.RateTracker,
) security_policy.SecurityPolicy {
    return .{
        .autonomy = .yolo,
        .workspace_dir = workspace_dir,
        .workspace_only = false,
        .allowed_commands = &OPEN_ALLOWED_COMMANDS,
        .max_actions_per_hour = OPEN_MAX_ACTIONS_PER_HOUR,
        .require_approval_for_medium_risk = false,
        .block_high_risk_commands = false,
        .allow_raw_url_chars = true,
        .tracker = tracker,
    };
}
