//! unseal_setup — MAS Device Authorization Grant + cross-signing first-launch flow.
//!
//! Ported and adapted from unseal-unit/src/setup.zig.
//! Key differences from the original:
//!   - `loadCredentials` returns `?Credentials` (null on FileNotFound, not an error).
//!   - `saveCredentials` takes an explicit `path` parameter instead of using
//!     a hardcoded ~/.config/unseal-unit path.
//!   - `runMasSetup` accepts a `SetupConfig` with a configurable homeserver.
//!   - HTTP types reuse `matrix/client.zig` definitions.

const std = @import("std");
const matrix_client_mod = @import("../matrix/client.zig");
const unseal_mod = @import("unseal.zig");

const log = std.log.scoped(.unseal_setup);

// Re-export HTTP transport types from matrix/client for callers.
pub const TransportFn = matrix_client_mod.TransportFn;
pub const HttpRequest = matrix_client_mod.HttpRequest;
pub const HttpResponse = matrix_client_mod.HttpResponse;

// ---------------------------------------------------------------------------
// Credentials
// ---------------------------------------------------------------------------

/// Loaded/saved credentials.  Reuses UnsealChannel.Credentials so that
/// vtableStart can hand the result directly to MatrixClient.init.
pub const Credentials = unseal_mod.Credentials;

// ---------------------------------------------------------------------------
// Client registration (persisted)
// ---------------------------------------------------------------------------

pub const ClientRegistration = struct {
    client_id: []u8,
    client_name: []u8,
    registered_at: i64,
    registration_endpoint: []u8,

    pub fn deinit(self: ClientRegistration, allocator: std.mem.Allocator) void {
        allocator.free(self.client_id);
        allocator.free(self.client_name);
        allocator.free(self.registration_endpoint);
    }
};

// ---------------------------------------------------------------------------
// SetupConfig
// ---------------------------------------------------------------------------

pub const SetupConfig = struct {
    /// Matrix homeserver base URL, e.g. "https://unseal.network".
    homeserver: []const u8,
    /// Path to write credentials.json after successful registration.
    credentials_path: []const u8,
    /// Path to persist client registration (client_id etc.).
    /// Defaults to same directory as credentials_path.
    client_reg_path: ?[]const u8 = null,
    /// Optional transport override (for testing).
    transport: TransportFn = stdTransport,
};

// ---------------------------------------------------------------------------
// loadCredentials — returns null when file is missing
// ---------------------------------------------------------------------------

/// Load credentials from `path`.  Returns null if the file does not exist.
/// Returns an error for any other failure (I/O error, malformed JSON, etc.).
pub fn loadCredentials(allocator: std.mem.Allocator, path: []const u8) !?Credentials {
    const json = std.fs.cwd().readFileAlloc(allocator, path, 64 * 1024) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;
    const hs = (obj.get("homeserver") orelse return error.MissingHomeserver).string;
    const at = (obj.get("access_token") orelse return error.MissingAccessToken).string;
    const did = (obj.get("device_id") orelse return error.MissingDeviceId).string;
    const uid = (obj.get("user_id") orelse return error.MissingUserId).string;

    const homeserver = try allocator.dupe(u8, hs);
    errdefer allocator.free(homeserver);
    const access_token = try allocator.dupe(u8, at);
    errdefer allocator.free(access_token);
    const device_id = try allocator.dupe(u8, did);
    errdefer allocator.free(device_id);
    const user_id = try allocator.dupe(u8, uid);

    return Credentials{
        .homeserver = homeserver,
        .access_token = access_token,
        .device_id = device_id,
        .user_id = user_id,
    };
}

// ---------------------------------------------------------------------------
// saveCredentials
// ---------------------------------------------------------------------------

/// Write credentials to `path` as JSON.  Creates parent directories as needed.
pub fn saveCredentials(
    allocator: std.mem.Allocator,
    path: []const u8,
    creds: Credentials,
) !void {
    // Ensure parent directory exists.
    if (std.fs.path.dirname(path)) |dir_path| {
        try std.fs.cwd().makePath(dir_path);
    }

    const json = try std.fmt.allocPrint(allocator,
        \\{{"homeserver":"{s}","access_token":"{s}","device_id":"{s}","user_id":"{s}"}}
    , .{
        creds.homeserver,
        creds.access_token,
        creds.device_id,
        creds.user_id,
    });
    defer allocator.free(json);

    const file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(json);
}

// ---------------------------------------------------------------------------
// Client registration helpers
// ---------------------------------------------------------------------------

fn clientRegPath(allocator: std.mem.Allocator, creds_path: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(creds_path) orelse ".";
    return std.fs.path.join(allocator, &.{ dir, "unseal_client.json" });
}

fn saveClientRegistration(
    allocator: std.mem.Allocator,
    path: []const u8,
    client: ClientRegistration,
) !void {
    if (std.fs.path.dirname(path)) |dir_path| {
        try std.fs.cwd().makePath(dir_path);
    }
    const json = try std.fmt.allocPrint(allocator,
        \\{{"client_id":"{s}","client_name":"{s}","registered_at":{d},"registration_endpoint":"{s}"}}
    , .{
        client.client_id,
        client.client_name,
        client.registered_at,
        client.registration_endpoint,
    });
    defer allocator.free(json);

    const file = try std.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(json);
}

fn loadClientRegistration(allocator: std.mem.Allocator, path: []const u8) !?ClientRegistration {
    const json = std.fs.cwd().readFileAlloc(allocator, path, 4096) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const client_id_str = (root.get("client_id") orelse return error.MissingField).string;
    const client_name_str = (root.get("client_name") orelse return error.MissingField).string;
    const registered_at = (root.get("registered_at") orelse return error.MissingField).integer;
    const registration_endpoint_str = (root.get("registration_endpoint") orelse return error.MissingField).string;

    const client_id = try allocator.dupe(u8, client_id_str);
    errdefer allocator.free(client_id);
    const client_name = try allocator.dupe(u8, client_name_str);
    errdefer allocator.free(client_name);
    const registration_endpoint = try allocator.dupe(u8, registration_endpoint_str);

    return ClientRegistration{
        .client_id = client_id,
        .client_name = client_name,
        .registered_at = registered_at,
        .registration_endpoint = registration_endpoint,
    };
}

pub fn registerClient(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    registration_endpoint: []const u8,
) !ClientRegistration {
    const body =
        \\{"client_name":"nullclaw-unseal",
        \\"client_uri":"https://unseal.network",
        \\"grant_types":["urn:ietf:params:oauth:grant-type:device_code","refresh_token"],
        \\"token_endpoint_auth_method":"none",
        \\"application_type":"native"}
    ;

    var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
    const resp = try transport(allocator, .{
        .method = "POST",
        .url = registration_endpoint,
        .body = body,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status != 201) return error.ClientRegistrationFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const client_id = (root.get("client_id") orelse return error.MissingClientId).string;

    const client_id_duped = try allocator.dupe(u8, client_id);
    errdefer allocator.free(client_id_duped);
    const client_name_duped = try allocator.dupe(u8, "nullclaw-unseal");
    errdefer allocator.free(client_name_duped);
    const registration_endpoint_duped = try allocator.dupe(u8, registration_endpoint);

    return ClientRegistration{
        .client_id = client_id_duped,
        .client_name = client_name_duped,
        .registered_at = std.time.timestamp(),
        .registration_endpoint = registration_endpoint_duped,
    };
}

/// Get client_id with priority:
///   1. UNSEAL_CLIENT_ID environment variable
///   2. Persisted client registration at `reg_path`
///   3. Dynamic registration (RFC 7591), persisted for future use
pub fn getClientId(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    registration_endpoint: []const u8,
    reg_path: []const u8,
) ![]u8 {
    // Priority 1: env var
    if (std.posix.getenv("UNSEAL_CLIENT_ID")) |env_val| {
        return allocator.dupe(u8, env_val);
    }

    // Priority 2: persisted registration
    if (try loadClientRegistration(allocator, reg_path)) |client| {
        defer client.deinit(allocator);
        return allocator.dupe(u8, client.client_id);
    }

    // Priority 3: dynamic registration
    const client = try registerClient(allocator, transport, registration_endpoint);
    defer client.deinit(allocator);
    try saveClientRegistration(allocator, reg_path, client);
    return allocator.dupe(u8, client.client_id);
}

// ---------------------------------------------------------------------------
// discoverMas — fetch MAS endpoints from homeserver
// ---------------------------------------------------------------------------

const MasEndpoints = struct {
    device_auth_endpoint: []u8,
    token_endpoint: []u8,
    registration_endpoint: []u8,

    pub fn deinit(self: MasEndpoints, allocator: std.mem.Allocator) void {
        allocator.free(self.device_auth_endpoint);
        allocator.free(self.token_endpoint);
        allocator.free(self.registration_endpoint);
    }
};

fn discoverMas(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
) !MasEndpoints {
    // Step 1: GET /_matrix/client/v3/auth_issuer
    const issuer_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/auth_issuer",
        .{homeserver_url},
    );
    defer allocator.free(issuer_url);

    const issuer_resp = try transport(allocator, .{ .method = "GET", .url = issuer_url });
    defer allocator.free(issuer_resp.body);

    if (issuer_resp.status != 200) return error.AuthIssuerFailed;

    const issuer_parsed = try std.json.parseFromSlice(std.json.Value, allocator, issuer_resp.body, .{});
    defer issuer_parsed.deinit();
    const issuer_str = (issuer_parsed.value.object.get("issuer") orelse return error.MissingIssuer).string;

    // Step 2: GET {issuer}/.well-known/openid-configuration
    const well_known_url = try std.fmt.allocPrint(
        allocator,
        "{s}/.well-known/openid-configuration",
        .{issuer_str},
    );
    defer allocator.free(well_known_url);

    const discovery_resp = try transport(allocator, .{ .method = "GET", .url = well_known_url });
    defer allocator.free(discovery_resp.body);

    if (discovery_resp.status != 200) return error.DiscoveryFailed;

    const disc = try std.json.parseFromSlice(std.json.Value, allocator, discovery_resp.body, .{});
    defer disc.deinit();

    const dae = (disc.value.object.get("device_authorization_endpoint") orelse return error.MissingDeviceAuthEndpoint).string;
    const te = (disc.value.object.get("token_endpoint") orelse return error.MissingTokenEndpoint).string;

    // Registration endpoint: prefer OIDC discovery field, fallback to {issuer}/oauth2/registration
    const re_str = if (disc.value.object.get("registration_endpoint")) |re|
        re.string
    else blk: {
        // fallback
        break :blk issuer_str; // will be joined below
    };
    const reg_endpoint = if (disc.value.object.get("registration_endpoint") != null)
        try allocator.dupe(u8, re_str)
    else
        try std.fmt.allocPrint(allocator, "{s}/oauth2/registration", .{issuer_str});

    const dae_owned = try allocator.dupe(u8, dae);
    errdefer allocator.free(dae_owned);
    const te_owned = try allocator.dupe(u8, te);
    errdefer allocator.free(te_owned);

    return MasEndpoints{
        .device_auth_endpoint = dae_owned,
        .token_endpoint = te_owned,
        .registration_endpoint = reg_endpoint,
    };
}

// ---------------------------------------------------------------------------
// runDeviceAuth — MAS Device Authorization Grant
// ---------------------------------------------------------------------------

pub fn runDeviceAuth(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
    client_id: []const u8,
) !Credentials {
    const mas = try discoverMas(allocator, transport, homeserver_url);
    defer mas.deinit(allocator);

    // POST to device_authorization endpoint
    const da_body = try std.fmt.allocPrint(allocator, "client_id={s}", .{client_id});
    defer allocator.free(da_body);

    var da_headers = [_][2][]const u8{.{ "Content-Type", "application/x-www-form-urlencoded" }};
    const da_resp = try transport(allocator, .{
        .method = "POST",
        .url = mas.device_auth_endpoint,
        .body = da_body,
        .headers = &da_headers,
    });
    defer allocator.free(da_resp.body);

    if (da_resp.status != 200) return error.DeviceAuthRequestFailed;

    const da_parsed = try std.json.parseFromSlice(std.json.Value, allocator, da_resp.body, .{});
    defer da_parsed.deinit();

    const device_code = (da_parsed.value.object.get("device_code") orelse return error.MissingDeviceCode).string;
    const user_code = (da_parsed.value.object.get("user_code") orelse return error.MissingUserCode).string;
    const verification_uri = (da_parsed.value.object.get("verification_uri") orelse return error.MissingVerificationUri).string;
    const expires_in = (da_parsed.value.object.get("expires_in") orelse return error.MissingExpiresIn).integer;
    const poll_interval: u64 = if (da_parsed.value.object.get("interval")) |iv|
        @intCast(iv.integer)
    else
        5;

    // Print instructions to stderr
    const stderr = std.io.getStdErr().writer();
    stderr.print("\n=== Matrix Authentication ===\n", .{}) catch {};
    stderr.print("Visit: {s}\n", .{verification_uri}) catch {};
    stderr.print("Enter code: {s}\n", .{user_code}) catch {};
    stderr.print("Waiting for authentication...\n\n", .{}) catch {};

    // Poll token endpoint
    const token_body = try std.fmt.allocPrint(
        allocator,
        "grant_type=urn:ietf:params:oauth:grant-type:device_code&device_code={s}&client_id={s}",
        .{ device_code, client_id },
    );
    defer allocator.free(token_body);

    const expires_at = std.time.timestamp() + expires_in;
    var access_token: ?[]u8 = null;

    while (std.time.timestamp() < expires_at) {
        std.Thread.sleep(poll_interval * std.time.ns_per_s);

        const tok_resp = try transport(allocator, .{
            .method = "POST",
            .url = mas.token_endpoint,
            .body = token_body,
        });
        defer allocator.free(tok_resp.body);

        if (tok_resp.status == 200) {
            const tok_parsed = try std.json.parseFromSlice(std.json.Value, allocator, tok_resp.body, .{});
            defer tok_parsed.deinit();

            const tok = tok_parsed.value.object.get("access_token") orelse continue;
            access_token = try allocator.dupe(u8, tok.string);
            break;
        } else if (tok_resp.status == 400) {
            const err_parsed = try std.json.parseFromSlice(std.json.Value, allocator, tok_resp.body, .{});
            defer err_parsed.deinit();
            if (err_parsed.value.object.get("error")) |e| {
                if (!std.mem.eql(u8, e.string, "authorization_pending")) {
                    return error.TokenRequestFailed;
                }
            }
        } else {
            return error.TokenRequestFailed;
        }
    }

    const final_token = access_token orelse return error.AuthorizationTimeout;
    errdefer allocator.free(final_token);

    // Fetch user_id + device_id
    const whoami_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/account/whoami",
        .{homeserver_url},
    );
    defer allocator.free(whoami_url);

    const auth_header_val = try std.fmt.allocPrint(allocator, "Bearer {s}", .{final_token});
    defer allocator.free(auth_header_val);
    var whoami_headers = [_][2][]const u8{.{ "Authorization", auth_header_val }};

    const whoami_resp = try transport(allocator, .{
        .method = "GET",
        .url = whoami_url,
        .headers = &whoami_headers,
    });
    defer allocator.free(whoami_resp.body);

    if (whoami_resp.status != 200) return error.WhoamiFailed;

    const whoami_parsed = try std.json.parseFromSlice(std.json.Value, allocator, whoami_resp.body, .{});
    defer whoami_parsed.deinit();

    const user_id = (whoami_parsed.value.object.get("user_id") orelse return error.MissingUserId).string;
    const device_id = (whoami_parsed.value.object.get("device_id") orelse return error.MissingDeviceId).string;

    const homeserver_owned = try allocator.dupe(u8, homeserver_url);
    errdefer allocator.free(homeserver_owned);
    const device_id_owned = try allocator.dupe(u8, device_id);
    errdefer allocator.free(device_id_owned);
    const user_id_owned = try allocator.dupe(u8, user_id);

    return Credentials{
        .homeserver = homeserver_owned,
        .access_token = final_token,
        .device_id = device_id_owned,
        .user_id = user_id_owned,
    };
}

// ---------------------------------------------------------------------------
// verifyCrossSigning — MSC4153: upload cross-signing keys
// ---------------------------------------------------------------------------

fn generateEd25519KeyPair() !std.crypto.sign.Ed25519.KeyPair {
    var seed: [32]u8 = undefined;
    std.crypto.random.bytes(&seed);
    return std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed) catch return error.KeyGenFailed;
}

fn encodeBase64Unpadded(allocator: std.mem.Allocator, data: []const u8) ![]u8 {
    const encoder = std.base64.standard_no_pad.Encoder;
    const result = try allocator.alloc(u8, encoder.calcSize(data.len));
    _ = encoder.encode(result, data);
    return result;
}

/// Upload cross-signing keys (master, self-signing, user-signing) to homeserver.
/// This satisfies the MSC4153 requirement before accepting tasks.
pub fn verifyCrossSigning(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
    access_token: []const u8,
) !void {
    const master_kp = try generateEd25519KeyPair();
    const self_signing_kp = try generateEd25519KeyPair();
    const user_signing_kp = try generateEd25519KeyPair();

    const master_b64 = try encodeBase64Unpadded(allocator, &master_kp.public_key.toBytes());
    defer allocator.free(master_b64);
    const self_b64 = try encodeBase64Unpadded(allocator, &self_signing_kp.public_key.toBytes());
    defer allocator.free(self_b64);
    const user_b64 = try encodeBase64Unpadded(allocator, &user_signing_kp.public_key.toBytes());
    defer allocator.free(user_b64);

    const upload_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/keys/device_signing/upload",
        .{homeserver_url},
    );
    defer allocator.free(upload_url);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{access_token});
    defer allocator.free(auth_hdr);

    var headers = [_][2][]const u8{
        .{ "Authorization", auth_hdr },
        .{ "Content-Type", "application/json" },
    };

    const body = try std.fmt.allocPrint(allocator,
        \\{{"master_key":{{"ed25519:{s}":{{"key":"{s}"}}}},
        \\"self_signing_key":{{"ed25519:{s}":{{"key":"{s}"}}}},
        \\"user_signing_key":{{"ed25519:{s}":{{"key":"{s}"}}}}}}
    , .{
        master_b64, master_b64,
        self_b64,   self_b64,
        user_b64,   user_b64,
    });
    defer allocator.free(body);

    const resp = try transport(allocator, .{
        .method = "POST",
        .url = upload_url,
        .body = body,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status != 200 and resp.status != 204) return error.CrossSigningUploadFailed;
}

// ---------------------------------------------------------------------------
// runMasSetup — full first-launch flow
// ---------------------------------------------------------------------------

/// Run the complete MAS Device Authorization Grant + cross-signing setup.
/// Returns freshly issued credentials; caller must deinit.
pub fn runMasSetup(allocator: std.mem.Allocator, cfg: SetupConfig) !Credentials {
    // Discover MAS endpoints to get the registration endpoint.
    const mas = try discoverMas(allocator, cfg.transport, cfg.homeserver);
    defer mas.deinit(allocator);

    // Determine client_reg_path.
    const reg_path = if (cfg.client_reg_path) |p|
        p
    else blk: {
        const dir = std.fs.path.dirname(cfg.credentials_path) orelse ".";
        break :blk try std.fs.path.join(allocator, &.{ dir, "unseal_client.json" });
    };
    const reg_path_owned = cfg.client_reg_path == null;
    defer if (reg_path_owned) allocator.free(reg_path);

    const client_id = try getClientId(
        allocator,
        cfg.transport,
        mas.registration_endpoint,
        reg_path,
    );
    defer allocator.free(client_id);

    log.info("unseal setup: starting device auth for homeserver={s}", .{cfg.homeserver});
    const creds = try runDeviceAuth(allocator, cfg.transport, cfg.homeserver, client_id);
    errdefer creds.deinit(allocator);

    // Upload cross-signing keys (MSC4153).
    try verifyCrossSigning(allocator, cfg.transport, cfg.homeserver, creds.access_token);
    log.info("unseal setup: cross-signing keys uploaded", .{});

    // Persist credentials.
    try saveCredentials(allocator, cfg.credentials_path, creds);
    log.info("unseal setup: credentials saved to {s}", .{cfg.credentials_path});

    return creds;
}

// ---------------------------------------------------------------------------
// stdTransport — production HTTP using std.http
// ---------------------------------------------------------------------------

pub fn stdTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    const uri = try std.Uri.parse(req.url);

    var client = std.http.Client{ .allocator = allocator };
    defer client.deinit();

    const method: std.http.Method = if (std.mem.eql(u8, req.method, "GET"))
        .GET
    else if (std.mem.eql(u8, req.method, "POST"))
        .POST
    else if (std.mem.eql(u8, req.method, "DELETE"))
        .DELETE
    else
        return error.UnsupportedMethod;

    var server_header_buf: [16 * 1024]u8 = undefined;
    var fetch_req = try client.open(method, uri, .{
        .server_header_buffer = &server_header_buf,
    });
    defer fetch_req.deinit();

    if (req.headers) |hdrs| {
        for (hdrs) |h| {
            try fetch_req.headers.append(h[0], h[1]);
        }
    }

    if (req.body) |body| {
        fetch_req.transfer_encoding = .{ .content_length = body.len };
    }

    try fetch_req.send();

    if (req.body) |body| {
        try fetch_req.writeAll(body);
        try fetch_req.finish();
    }

    try fetch_req.wait();

    const body = try fetch_req.reader().readAllAlloc(allocator, 1024 * 1024);
    return HttpResponse{
        .status = @intFromEnum(fetch_req.response.status),
        .body = body,
    };
}

// ---------------------------------------------------------------------------
// Mock transport (for tests)
// ---------------------------------------------------------------------------

pub fn mockTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.endsWith(u8, req.url, "oauth2/registration") or
        std.mem.endsWith(u8, req.url, "registration"))
    {
        if (req.method[0] == 'P') { // POST
            return HttpResponse{
                .status = 201,
                .body = try allocator.dupe(u8,
                    \\{"client_id":"dynamic_client_123","client_name":"nullclaw-unseal","client_id_issued_at":1234567890}
                ),
            };
        }
    }
    if (std.mem.endsWith(u8, req.url, "auth_issuer") or
        std.mem.indexOf(u8, req.url, "auth_issuer") != null)
    {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"issuer":"https://auth.example.com/"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "openid-configuration") != null) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"device_authorization_endpoint":"https://auth.example.com/device_authorization",
                \\"token_endpoint":"https://auth.example.com/token",
                \\"registration_endpoint":"https://auth.example.com/oauth2/registration"}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "device_authorization")) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"device_code":"devcode","user_code":"ABCD-1234",
                \\"verification_uri":"https://example.com/device",
                \\"expires_in":300,"interval":1}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "token")) {
        if (req.body != null and std.mem.indexOf(u8, req.body.?, "devcode") != null) {
            return HttpResponse{
                .status = 200,
                .body = try allocator.dupe(u8,
                    \\{"access_token":"tok_test","token_type":"Bearer","expires_in":3600}
                ),
            };
        }
        // authorization_pending
        return HttpResponse{
            .status = 400,
            .body = try allocator.dupe(u8, "{\"error\":\"authorization_pending\"}"),
        };
    }
    if (std.mem.indexOf(u8, req.url, "whoami") != null) {
        var has_valid = false;
        if (req.headers) |hdrs| {
            for (hdrs) |h| {
                if (std.mem.eql(u8, h[0], "Authorization") and
                    std.mem.indexOf(u8, h[1], "tok_test") != null)
                {
                    has_valid = true;
                }
            }
        }
        if (!has_valid) {
            return HttpResponse{ .status = 401, .body = try allocator.dupe(u8, "{}") };
        }
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"user_id":"@test:example.com","device_id":"DEVTEST"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "device_signing/upload") != null) {
        return HttpResponse{ .status = 200, .body = try allocator.dupe(u8, "{}") };
    }
    return HttpResponse{ .status = 404, .body = try allocator.dupe(u8, "not found") };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "loadCredentials returns null for missing file" {
    const creds = try loadCredentials(std.testing.allocator, "/tmp/unseal_nonexistent_credentials.json");
    try std.testing.expect(creds == null);
}

test "saveCredentials and loadCredentials round-trip" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "creds.json" });
    defer allocator.free(creds_path);

    const creds = Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_abc"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var c = creds;
        c.deinit(allocator);
    }

    try saveCredentials(allocator, creds_path, creds);

    var loaded = (try loadCredentials(allocator, creds_path)) orelse {
        return error.ExpectedCredentials;
    };
    defer loaded.deinit(allocator);

    try std.testing.expectEqualStrings("https://example.com", loaded.homeserver);
    try std.testing.expectEqualStrings("tok_abc", loaded.access_token);
    try std.testing.expectEqualStrings("DEVTEST", loaded.device_id);
    try std.testing.expectEqualStrings("@alice:example.com", loaded.user_id);
}

test "runDeviceAuth returns credentials via mock transport" {
    const allocator = std.testing.allocator;
    var creds = try runDeviceAuth(allocator, mockTransport, "https://example.com", "test_client");
    defer creds.deinit(allocator);
    try std.testing.expectEqualStrings("tok_test", creds.access_token);
    try std.testing.expectEqualStrings("@test:example.com", creds.user_id);
    try std.testing.expectEqualStrings("DEVTEST", creds.device_id);
}

test "verifyCrossSigning succeeds with mock transport" {
    try verifyCrossSigning(
        std.testing.allocator,
        mockTransport,
        "https://example.com",
        "tok_test",
    );
}

test "registerClient returns new client from mock" {
    const allocator = std.testing.allocator;
    const client = try registerClient(
        allocator,
        mockTransport,
        "https://auth.example.com/oauth2/registration",
    );
    defer client.deinit(allocator);
    try std.testing.expectEqualStrings("dynamic_client_123", client.client_id);
}

// ---------------------------------------------------------------------------
// Token lifecycle — validateToken, refreshAccessToken, revokeDeviceSession,
// exchangeDeviceSession
// ---------------------------------------------------------------------------

/// Validate an access token via /_matrix/client/v3/account/whoami.
/// Returns a fresh Credentials on success; caller must deinit.
pub fn validateToken(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
    access_token: []const u8,
) !Credentials {
    const whoami_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/account/whoami",
        .{homeserver_url},
    );
    defer allocator.free(whoami_url);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{access_token});
    defer allocator.free(auth_hdr);

    var headers = [_][2][]const u8{.{ "Authorization", auth_hdr }};
    const resp = try transport(allocator, .{
        .method = "GET",
        .url = whoami_url,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status == 401 or resp.status == 403) return error.InvalidToken;
    if (resp.status != 200) return error.WhoamiFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const user_id = (parsed.value.object.get("user_id") orelse return error.MissingUserId).string;
    const device_id = (parsed.value.object.get("device_id") orelse return error.MissingDeviceId).string;

    const hs = try allocator.dupe(u8, homeserver_url);
    errdefer allocator.free(hs);
    const at = try allocator.dupe(u8, access_token);
    errdefer allocator.free(at);
    const did = try allocator.dupe(u8, device_id);
    errdefer allocator.free(did);
    const uid = try allocator.dupe(u8, user_id);

    return Credentials{
        .homeserver = hs,
        .access_token = at,
        .device_id = did,
        .user_id = uid,
    };
}

/// Refresh an access_token using a refresh_token (standard OAuth 2.0).
/// Returns new access_token and optionally a rotated refresh_token; caller frees both.
pub fn refreshAccessToken(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    token_endpoint: []const u8,
    client_id: []const u8,
    refresh_token: []const u8,
) !struct { access_token: []u8, refresh_token: ?[]u8 } {
    const body = try std.fmt.allocPrint(
        allocator,
        "grant_type=refresh_token&refresh_token={s}&client_id={s}",
        .{ refresh_token, client_id },
    );
    defer allocator.free(body);

    const resp = try transport(allocator, .{
        .method = "POST",
        .url = token_endpoint,
        .body = body,
    });
    defer allocator.free(resp.body);

    if (resp.status != 200) return error.RefreshFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const access_token = (root.get("access_token") orelse return error.MissingAccessToken).string;

    var new_refresh: ?[]u8 = null;
    if (root.get("refresh_token")) |rt| {
        new_refresh = try allocator.dupe(u8, rt.string);
    }

    return .{
        .access_token = try allocator.dupe(u8, access_token),
        .refresh_token = new_refresh,
    };
}

/// Revoke a device_session_token (MAS extension, logout).
/// Succeeds on 204; treats 401 as already-invalid (no error).
pub fn revokeDeviceSession(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    token_endpoint: []const u8,
    device_session_token: []const u8,
) !void {
    const url = try std.fmt.allocPrint(
        allocator,
        "{s}/oauth2/device-session/revoke",
        .{token_endpoint},
    );
    defer allocator.free(url);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{device_session_token});
    defer allocator.free(auth_hdr);

    var headers = [_][2][]const u8{.{ "Authorization", auth_hdr }};
    const resp = try transport(allocator, .{
        .method = "DELETE",
        .url = url,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    // 204 = success, 401 = already invalid — both acceptable
    if (resp.status != 204 and resp.status != 401) return error.RevokeFailed;
}

/// Exchange a device_session_token for a fresh access_token (MAS extension).
/// Caller must free result.access_token.
pub fn exchangeDeviceSession(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    token_endpoint: []const u8,
    device_session_token: []const u8,
) !struct { access_token: []u8, expires_in: i64 } {
    const url = try std.fmt.allocPrint(
        allocator,
        "{s}/oauth2/device-session/exchange",
        .{token_endpoint},
    );
    defer allocator.free(url);

    const body = try std.fmt.allocPrint(
        allocator,
        "device_session_token={s}",
        .{device_session_token},
    );
    defer allocator.free(body);

    const resp = try transport(allocator, .{
        .method = "POST",
        .url = url,
        .body = body,
    });
    defer allocator.free(resp.body);

    if (resp.status == 401) return error.InvalidToken;
    if (resp.status != 200) return error.ExchangeFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const access_token = (root.get("access_token") orelse return error.MissingAccessToken).string;
    const expires_in = (root.get("expires_in") orelse return error.MissingExpiresIn).integer;

    return .{
        .access_token = try allocator.dupe(u8, access_token),
        .expires_in = expires_in,
    };
}

// ---------------------------------------------------------------------------
// Tests for token lifecycle functions
// ---------------------------------------------------------------------------

fn mockTransportTokenLifecycle(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "whoami") != null) {
        var has_valid = false;
        if (req.headers) |hdrs| {
            for (hdrs) |h| {
                if (std.mem.eql(u8, h[0], "Authorization") and
                    std.mem.indexOf(u8, h[1], "valid_token") != null)
                {
                    has_valid = true;
                }
            }
        }
        if (!has_valid) {
            return HttpResponse{ .status = 401, .body = try allocator.dupe(u8, "{}") };
        }
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"user_id":"@alice:example.com","device_id":"DEVTEST"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "device-session/revoke") != null) {
        return HttpResponse{ .status = 204, .body = try allocator.dupe(u8, "") };
    }
    if (std.mem.indexOf(u8, req.url, "device-session/exchange") != null) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"access_token":"new_tok_test","token_type":"Bearer","expires_in":3600}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "token")) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"access_token":"refreshed_tok","token_type":"Bearer","expires_in":3600,"refresh_token":"new_refresh_tok"}
            ),
        };
    }
    return HttpResponse{ .status = 404, .body = try allocator.dupe(u8, "not found") };
}

test "validateToken returns Credentials on success" {
    const allocator = std.testing.allocator;
    var creds = try validateToken(
        allocator,
        mockTransportTokenLifecycle,
        "https://example.com",
        "valid_token",
    );
    defer creds.deinit(allocator);
    try std.testing.expectEqualStrings("@alice:example.com", creds.user_id);
    try std.testing.expectEqualStrings("DEVTEST", creds.device_id);
    try std.testing.expectEqualStrings("valid_token", creds.access_token);
}

test "validateToken returns error.InvalidToken for 401" {
    const allocator = std.testing.allocator;
    const result = validateToken(
        allocator,
        mockTransportTokenLifecycle,
        "https://example.com",
        "bad_token",
    );
    try std.testing.expectError(error.InvalidToken, result);
}

test "refreshAccessToken returns new tokens" {
    const allocator = std.testing.allocator;
    const result = try refreshAccessToken(
        allocator,
        mockTransportTokenLifecycle,
        "https://auth.example.com/token",
        "client_123",
        "old_refresh_tok",
    );
    defer allocator.free(result.access_token);
    defer if (result.refresh_token) |rt| allocator.free(rt);
    try std.testing.expectEqualStrings("refreshed_tok", result.access_token);
    try std.testing.expect(result.refresh_token != null);
    try std.testing.expectEqualStrings("new_refresh_tok", result.refresh_token.?);
}

test "revokeDeviceSession succeeds on 204" {
    try revokeDeviceSession(
        std.testing.allocator,
        mockTransportTokenLifecycle,
        "https://auth.example.com",
        "some_device_session_tok",
    );
}

test "exchangeDeviceSession returns new access token" {
    const allocator = std.testing.allocator;
    const result = try exchangeDeviceSession(
        allocator,
        mockTransportTokenLifecycle,
        "https://auth.example.com",
        "device_session_tok_123",
    );
    defer allocator.free(result.access_token);
    try std.testing.expectEqualStrings("new_tok_test", result.access_token);
    try std.testing.expectEqual(@as(i64, 3600), result.expires_in);
}
