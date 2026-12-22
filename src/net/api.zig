//! Cliente REST do Stoat (bloqueante — usado só pela thread de trabalho).
const std = @import("std");
const Io = std.Io;
const http = std.http;
const model = @import("model.zig");
const ws = @import("ws.zig");

pub const max_response = 8 * 1024 * 1024;
pub const user_agent = "toca/0.1 (+https://github.com/ghisoof/toca)";

pub const Response = struct {
    status: http.Status,
    body: []u8,
};

pub const Error = error{
    InsecureUrl,
    BadUrl,
    HttpError,
    Unauthorized,
    RateLimited,
    TooLarge,
} || std.mem.Allocator.Error;

pub const Client = struct {
    gpa: std.mem.Allocator,
    io: Io,
    http: http.Client,
    /// ex.: "https://stoat.chat/api" (sem barra no fim)
    base: []const u8,
    token: ?[]const u8 = null,
    token_header: []const u8 = "X-Session-Token",
    /// cabeçalho X-MFA-Ticket da próxima chamada (endSessions liga e desliga)
    mfa_ticket: ?[]const u8 = null,
    /// a resposta traz segredo (token de bot): o corpo é zerado antes de liberar
    wipe_body: bool = false,
    /// chamado durante o envio do corpo (uploads), em blocos de 64 KB
    progress: ?Progress = null,

    pub const Progress = struct {
        ctx: *anyopaque,
        f: *const fn (ctx: *anyopaque, sent: usize, total: usize) void,
    };

    pub fn init(gpa: std.mem.Allocator, io: Io, base: []const u8) Client {
        return .{
            .gpa = gpa,
            .io = io,
            .http = .{ .allocator = gpa, .io = io },
            .base = std.mem.trimEnd(u8, base, "/"),
        };
    }

    pub fn deinit(self: *Client) void {
        self.http.deinit();
    }

    /// Configura proxies a partir de HTTPS_PROXY/HTTP_PROXY.
    pub fn useEnvProxies(self: *Client, arena: std.mem.Allocator, env: *const std.process.Environ.Map) void {
        self.http.initDefaultProxies(arena, env) catch {};
    }

    /// Adiciona uma CA extra (instâncias self-hosted com CA própria).
    pub fn addCaFile(self: *Client, path: []const u8) !void {
        const now = Io.Clock.real.now(self.io);
        try self.http.ca_bundle.rescan(self.gpa, self.io, now);
        try self.http.ca_bundle.addCertsFromFilePathAbsolute(self.gpa, self.io, now, path);
        self.http.now = now;
    }

    pub fn request(self: *Client, method: http.Method, full_url: []const u8, body: ?[]const u8, content_type: []const u8) !Response {
        return self.requestOnce(method, full_url, body, content_type) catch |err| {
            // Conexão do pool que o servidor já fechou (keep-alive ocioso).
            // Repete uma vez numa conexão nova (a velha foi marcada para fechar
            // em requestOnce). POST/PATCH só se a falha foi ao escrever: aí o
            // pedido não chegou inteiro; uma falha ao ler pode ser depois de o
            // servidor ter processado, e repetir duplicaria a mensagem.
            const idempotent = method == .GET or method == .HEAD or method == .PUT or method == .DELETE;
            const write_err = err == error.WriteFailed or err == error.BrokenPipe;
            if (!isStaleConnection(err) or !(idempotent or write_err)) return err;
            std.log.debug("conexão reaproveitada caiu ({s}); repetindo", .{@errorName(err)});
            return self.requestOnce(method, full_url, body, content_type);
        };
    }

    fn isStaleConnection(err: anyerror) bool {
        return err == error.WriteFailed or err == error.ReadFailed or err == error.HttpConnectionClosing or
            err == error.ConnectionResetByPeer or err == error.BrokenPipe or err == error.EndOfStream;
    }

    fn requestOnce(self: *Client, method: http.Method, full_url: []const u8, body: ?[]const u8, content_type: []const u8) !Response {
        var ubuf: [4096]u8 = undefined;
        const hurl = try ws.httpUrlFor(&ubuf, full_url, true);
        const uri = std.Uri.parse(hurl) catch return error.BadUrl;
        var hdrs: [3]http.Header = undefined;
        var nh: usize = 0;
        if (self.token) |t| {
            hdrs[nh] = .{ .name = self.token_header, .value = t };
            nh += 1;
        }
        // ticket de MFA (só na chamada que o pede: encerrar sessões)
        if (self.mfa_ticket) |t| {
            hdrs[nh] = .{ .name = "X-MFA-Ticket", .value = t };
            nh += 1;
        }
        var req = try self.http.request(method, uri, .{
            .redirect_behavior = .not_allowed, // nunca reenviar o token para outro host
            .headers = .{
                .user_agent = .{ .override = user_agent },
                .accept_encoding = .omit,
                .content_type = if (body != null) .{ .override = content_type } else .default,
            },
            // obs.: o std 0.17 não envia `privileged_headers`; como redirecionamentos
            // estão desligados, mandar o token em extra_headers é equivalente.
            .extra_headers = hdrs[0..nh],
        });
        defer req.deinit();
        // Erro no meio do envio deixa o leitor em `.ready`, e o std devolveria a
        // conexão quebrada ao pool como boa — todo upload seguinte falharia nela.
        errdefer if (req.connection) |conn| {
            conn.closing = true;
        };
        if (body) |b| {
            req.transfer_encoding = .{ .content_length = b.len };
            var bw = try req.sendBodyUnflushed(&.{});
            var off: usize = 0;
            while (off < b.len) {
                const n = @min(b.len - off, 64 * 1024);
                try bw.writer.writeAll(b[off..][0..n]);
                try bw.writer.flush();
                off += n;
                if (self.progress) |p| p.f(p.ctx, off, b.len);
            }
            try bw.end();
            try req.connection.?.flush();
        } else {
            try req.sendBodiless();
        }
        var redirect_buf: [0]u8 = .{};
        var res = try req.receiveHead(&redirect_buf);
        const st = res.head.status;
        // 204/304 não têm corpo: ler "até o fim" travaria até o servidor fechar
        if (st == .no_content or st == .not_modified or (res.head.content_length orelse 1) == 0) {
            // e o deinit do std tentaria descartar um "corpo" lendo até o EOF
            req.reader.state = .ready;
            return .{ .status = st, .body = try self.gpa.alloc(u8, 0) };
        }
        if (res.head.content_length) |cl| if (cl > max_response) return error.TooLarge;
        var transfer: [64]u8 = undefined;
        const rd = res.reader(&transfer);
        const data = rd.allocRemaining(self.gpa, .limited(max_response)) catch |e| switch (e) {
            error.StreamTooLong => return error.TooLarge,
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.HttpError,
        };
        return .{ .status = res.head.status, .body = data };
    }

    fn url(self: *Client, buf: []u8, comptime fmt: []const u8, args: anytype) ![]const u8 {
        var w: Io.Writer = .fixed(buf);
        try w.writeAll(self.base);
        try w.print(fmt, args);
        return w.buffered();
    }

    /// Faz a requisição e parseia JSON. Erros HTTP viram erro com o corpo
    /// guardado em `last_error` (para mostrar ao usuário).
    pub fn json(self: *Client, comptime T: type, arena: std.mem.Allocator, method: http.Method, path_url: []const u8, body: ?[]const u8) !T {
        var res = try self.request(method, path_url, body, "application/json");
        // limite de requisições: espera o retry_after (até 15 s) e tenta uma vez
        // mais (editar perfil, por exemplo, tem limite curto no servidor)
        if (@backingInt(res.status) == 429) {
            const wait = retryAfterMs(res.body);
            if (wait > 0 and wait <= 15_000) {
                self.gpa.free(res.body);
                const ms = wait + 50;
                const ts: std.c.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * 1_000_000) };
                _ = std.c.nanosleep(&ts, null);
                res = try self.request(method, path_url, body, "application/json");
            }
        }
        defer {
            if (self.wipe_body) std.crypto.secureZero(u8, res.body);
            self.gpa.free(res.body);
        }
        try checkStatus(res, arena);
        if (T == void) return;
        return std.json.parseFromSliceLeaky(T, arena, res.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch error.HttpError;
    }

    /// `{"retry_after": ms}` do 429 (0 se não veio).
    fn retryAfterMs(body: []const u8) u64 {
        var buf: [512]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&buf);
        const R = struct { retry_after: u64 = 0 };
        const r = std.json.parseFromSliceLeaky(R, fba.allocator(), body[0..@min(body.len, 256)], .{ .ignore_unknown_fields = true }) catch return 0;
        return r.retry_after;
    }

    pub threadlocal var last_error: [256]u8 = undefined;
    pub threadlocal var last_error_len: usize = 0;

    fn checkStatus(res: Response, arena: std.mem.Allocator) !void {
        const code = @backingInt(res.status);
        if (code >= 200 and code < 300) return;
        last_error_len = 0;
        if (std.json.parseFromSliceLeaky(model.ApiError, arena, res.body, .{ .ignore_unknown_fields = true })) |e| {
            const msg = std.fmt.bufPrint(&last_error, "{s}", .{e.type}) catch "";
            last_error_len = msg.len;
        } else |_| {
            const msg = std.fmt.bufPrint(&last_error, "HTTP {d}", .{code}) catch "";
            last_error_len = msg.len;
        }
        return switch (code) {
            401 => error.Unauthorized,
            429 => error.RateLimited,
            else => error.HttpError,
        };
    }

    pub fn lastError() []const u8 {
        return last_error[0..last_error_len];
    }

    // ------------------------------------------------------------ endpoints

    pub fn rootConfig(self: *Client, arena: std.mem.Allocator) !model.RootConfig {
        var b: [1024]u8 = undefined;
        return self.json(model.RootConfig, arena, .GET, try self.url(&b, "/", .{}), null);
    }

    pub fn login(self: *Client, arena: std.mem.Allocator, email: []const u8, password: []const u8, friendly: []const u8) !model.LoginResponse {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{
            .email = email,
            .password = password,
            .friendly_name = friendly,
        }, .{});
        return self.json(model.LoginResponse, arena, .POST, try self.url(&b, "/auth/session/login", .{}), body);
    }

    pub fn loginMfa(self: *Client, arena: std.mem.Allocator, ticket: []const u8, code: []const u8, recovery: bool, friendly: []const u8) !model.LoginResponse {
        var b: [1024]u8 = undefined;
        const body = if (recovery)
            try std.json.Stringify.valueAlloc(arena, .{
                .mfa_ticket = ticket,
                .mfa_response = .{ .recovery_code = code },
                .friendly_name = friendly,
            }, .{})
        else
            try std.json.Stringify.valueAlloc(arena, .{
                .mfa_ticket = ticket,
                .mfa_response = .{ .totp_code = code },
                .friendly_name = friendly,
            }, .{});
        return self.json(model.LoginResponse, arena, .POST, try self.url(&b, "/auth/session/login", .{}), body);
    }

    pub fn logout(self: *Client, arena: std.mem.Allocator) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .POST, try self.url(&b, "/auth/session/logout", .{}), null);
    }

    pub fn fetchSelf(self: *Client, arena: std.mem.Allocator) !model.User {
        var b: [1024]u8 = undefined;
        return self.json(model.User, arena, .GET, try self.url(&b, "/users/@me", .{}), null);
    }

    pub fn fetchMessages(self: *Client, arena: std.mem.Allocator, channel: []const u8, before: ?[]const u8, limit: u32) !model.MessagesWithUsers {
        var b: [1024]u8 = undefined;
        const u = if (before) |bf|
            try self.url(&b, "/channels/{s}/messages?limit={d}&include_users=true&sort=Latest&before={s}", .{ channel, limit, bf })
        else
            try self.url(&b, "/channels/{s}/messages?limit={d}&include_users=true&sort=Latest", .{ channel, limit });
        return self.json(model.MessagesWithUsers, arena, .GET, u, null);
    }

    /// Fixa (`on`) ou desafixa uma mensagem (ManageMessages; em DM qualquer um).
    pub fn pin(self: *Client, arena: std.mem.Allocator, channel: []const u8, id: []const u8, on: bool) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, if (on) .POST else .DELETE, try self.url(&b, "/channels/{s}/messages/{s}/pin", .{ channel, id }), null);
    }

    /// Busca no canal (`query`, texto completo do Mongo, 1..64) ou as fixadas
    /// (`pinned`; o servidor não aceita os dois juntos).
    pub fn search(self: *Client, arena: std.mem.Allocator, channel: []const u8, query: ?[]const u8, pinned: bool) !model.MessagesWithUsers {
        var b: [1024]u8 = undefined;
        const body = if (pinned)
            try std.json.Stringify.valueAlloc(arena, .{ .pinned = true, .limit = 100, .sort = "Latest", .include_users = true }, .{})
        else
            try std.json.Stringify.valueAlloc(arena, .{ .query = query orelse "", .limit = 100, .sort = "Relevance", .include_users = true }, .{});
        return self.json(model.MessagesWithUsers, arena, .POST, try self.url(&b, "/channels/{s}/search", .{channel}), body);
    }

    /// Página de busca por texto, da mais nova para a mais velha (para
    /// paginar com `before`; a busca do canal usa "Relevance").
    pub fn searchPage(self: *Client, arena: std.mem.Allocator, channel: []const u8, query: []const u8, before: ?[]const u8) !model.MessagesWithUsers {
        var b: [1024]u8 = undefined;
        const body = if (before) |bf|
            try std.json.Stringify.valueAlloc(arena, .{ .query = query, .limit = 100, .before = bf, .sort = "Latest", .include_users = true }, .{})
        else
            try std.json.Stringify.valueAlloc(arena, .{ .query = query, .limit = 100, .sort = "Latest", .include_users = true }, .{});
        return self.json(model.MessagesWithUsers, arena, .POST, try self.url(&b, "/channels/{s}/search", .{channel}), body);
    }

    pub const Reply = struct { id: []const u8, mention: bool };

    pub fn sendMessage(self: *Client, arena: std.mem.Allocator, channel: []const u8, content: []const u8, nonce: []const u8, replies: []const Reply, attachments: []const []const u8) !model.WireMessage {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{
            .content = content,
            .nonce = nonce,
            .replies = replies,
            .attachments = attachments,
        }, .{});
        return self.json(model.WireMessage, arena, .POST, try self.url(&b, "/channels/{s}/messages", .{channel}), body);
    }

    pub fn editMessage(self: *Client, arena: std.mem.Allocator, channel: []const u8, id: []const u8, content: []const u8) !void {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .content = content }, .{});
        _ = try self.json(std.json.Value, arena, .PATCH, try self.url(&b, "/channels/{s}/messages/{s}", .{ channel, id }), body);
    }

    pub fn deleteMessage(self: *Client, arena: std.mem.Allocator, channel: []const u8, id: []const u8) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .DELETE, try self.url(&b, "/channels/{s}/messages/{s}", .{ channel, id }), null);
    }

    pub fn react(self: *Client, arena: std.mem.Allocator, channel: []const u8, id: []const u8, emoji: []const u8, add: bool) !void {
        var b: [1024]u8 = undefined;
        var eb: [256]u8 = undefined;
        const enc = percentEncode(&eb, emoji) orelse return error.BadUrl;
        return self.json(void, arena, if (add) .PUT else .DELETE, try self.url(&b, "/channels/{s}/messages/{s}/reactions/{s}", .{ channel, id, enc }), null);
    }

    pub fn ack(self: *Client, arena: std.mem.Allocator, channel: []const u8, id: []const u8) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .PUT, try self.url(&b, "/channels/{s}/ack/{s}", .{ channel, id }), null);
    }

    /// Lista de membros com os offline (o for-web também pede tudo em
    /// servidores de até ~1000 pessoas). Num servidor enorme a resposta passa
    /// do limite: aí cai para só os online.
    /// `online_only`: servidor grande (a lista com offline passa de MBs e o
    /// backend demora segundos para montar).
    pub fn fetchMembers(self: *Client, arena: std.mem.Allocator, server: []const u8, online_only: bool) !model.AllMembers {
        var b: [1024]u8 = undefined;
        if (online_only) return self.json(model.AllMembers, arena, .GET, try self.url(&b, "/servers/{s}/members?exclude_offline=true", .{server}), null);
        return self.json(model.AllMembers, arena, .GET, try self.url(&b, "/servers/{s}/members?exclude_offline=false", .{server}), null) catch |e| switch (e) {
            error.TooLarge => self.json(model.AllMembers, arena, .GET, try self.url(&b, "/servers/{s}/members?exclude_offline=true", .{server}), null),
            else => e,
        };
    }

    /// Um membro só (os que não vieram no Ready / exclude_offline).
    pub fn fetchMember(self: *Client, arena: std.mem.Allocator, server: []const u8, user: []const u8) !model.Member {
        var b: [1024]u8 = undefined;
        return self.json(model.Member, arena, .GET, try self.url(&b, "/servers/{s}/members/{s}", .{ server, user }), null);
    }

    pub fn fetchUser(self: *Client, arena: std.mem.Allocator, user: []const u8) !model.User {
        var b: [1024]u8 = undefined;
        return self.json(model.User, arena, .GET, try self.url(&b, "/users/{s}", .{user}), null);
    }

    /// Uma chave das configurações sincronizadas (`/sync/settings/fetch`).
    /// Devolve o texto guardado (JSON do for-web) ou null se não existe.
    pub fn fetchSetting(self: *Client, arena: std.mem.Allocator, key: []const u8) !?[]const u8 {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .keys = &[_][]const u8{key} }, .{});
        const v = try self.json(std.json.Value, arena, .POST, try self.url(&b, "/sync/settings/fetch", .{}), body);
        if (v != .object) return null;
        const e = v.object.get(key) orelse return null;
        if (e != .array or e.array.items.len != 2 or e.array.items[1] != .string) return null;
        return e.array.items[1].string;
    }

    /// Várias chaves de uma vez: devolve o texto de cada uma (null = não existe).
    pub fn fetchSettings(self: *Client, arena: std.mem.Allocator, comptime keys: []const []const u8) ![keys.len]?[]const u8 {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .keys = keys }, .{});
        const v = try self.json(std.json.Value, arena, .POST, try self.url(&b, "/sync/settings/fetch", .{}), body);
        var out: [keys.len]?[]const u8 = @splat(null);
        if (v != .object) return out;
        inline for (keys, 0..) |k, i| if (v.object.get(k)) |e| {
            if (e == .array and e.array.items.len == 2 and e.array.items[1] == .string) out[i] = e.array.items[1].string;
        };
        return out;
    }

    /// Grava várias chaves num pedido só (`null` = não mexe).
    pub fn setSettings(self: *Client, arena: std.mem.Allocator, keys: []const []const u8, values: []const ?[]const u8, timestamp_ms: i64) !void {
        var b: [1024]u8 = undefined;
        var out: std.Io.Writer.Allocating = .init(arena);
        var w: std.json.Stringify = .{ .writer = &out.writer };
        try w.beginObject();
        for (keys, values) |k, v| if (v) |val| {
            try w.objectField(k);
            try w.write(val);
        };
        try w.endObject();
        return self.json(void, arena, .POST, try self.url(&b, "/sync/settings/set?timestamp={d}", .{timestamp_ms}), out.written());
    }

    /// Grava uma chave das configurações sincronizadas (o servidor avisa as
    /// outras sessões com `UserSettingsUpdate`).
    pub fn setSetting(self: *Client, arena: std.mem.Allocator, key: []const u8, value: []const u8, timestamp_ms: i64) !void {
        var b: [1024]u8 = undefined;
        var out: std.Io.Writer.Allocating = .init(arena);
        var w: std.json.Stringify = .{ .writer = &out.writer };
        try w.beginObject();
        try w.objectField(key);
        try w.write(value);
        try w.endObject();
        const body = out.written();
        return self.json(void, arena, .POST, try self.url(&b, "/sync/settings/set?timestamp={d}", .{timestamp_ms}), body);
    }

    /// Último lido e menções pendentes de cada canal (o for-web chama isto
    /// logo depois do Ready: `ChannelUnreadCollection.sync`).
    pub fn syncUnreads(self: *Client, arena: std.mem.Allocator) ![]const model.ChannelUnread {
        var b: [1024]u8 = undefined;
        return self.json([]const model.ChannelUnread, arena, .GET, try self.url(&b, "/sync/unreads", .{}), null);
    }

    pub fn fetchProfile(self: *Client, arena: std.mem.Allocator, user: []const u8) !model.UserProfile {
        var b: [1024]u8 = undefined;
        return self.json(model.UserProfile, arena, .GET, try self.url(&b, "/users/{s}/profile", .{user}), null);
    }

    pub fn fetchInvite(self: *Client, arena: std.mem.Allocator, code: []const u8) !@import("discover.zig").InvitePreview {
        var b: [1024]u8 = undefined;
        return self.json(@import("discover.zig").InvitePreview, arena, .GET, try self.url(&b, "/invites/{s}", .{code}), null);
    }

    pub fn joinInvite(self: *Client, arena: std.mem.Allocator, code: []const u8) !@import("discover.zig").InviteJoin {
        var b: [1024]u8 = undefined;
        return self.json(@import("discover.zig").InviteJoin, arena, .POST, try self.url(&b, "/invites/{s}", .{code}), null);
    }

    pub fn fetchBotInvite(self: *Client, arena: std.mem.Allocator, bot: []const u8) !@import("discover.zig").PublicBot {
        var b: [1024]u8 = undefined;
        return self.json(@import("discover.zig").PublicBot, arena, .GET, try self.url(&b, "/bots/{s}/invite", .{bot}), null);
    }

    /// Adiciona um bot a um servidor (precisa de permissão no servidor).
    pub fn inviteBot(self: *Client, arena: std.mem.Allocator, bot: []const u8, server: []const u8) !void {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .server = server }, .{});
        _ = try self.json(void, arena, .POST, try self.url(&b, "/bots/{s}/invite", .{bot}), body);
    }

    pub fn joinCall(self: *Client, arena: std.mem.Allocator, channel: []const u8, node: ?[]const u8) !model.VoiceToken {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .node = node, .force_disconnect = true }, .{});
        return self.json(model.VoiceToken, arena, .POST, try self.url(&b, "/channels/{s}/join_call", .{channel}), body);
    }

    // ------------------------------------------------------------ moderação e servidor
    // (rotas em stoatchat crates/delta/src/routes/servers e invites)

    /// Expulsar: DELETE /servers/{s}/members/{u}
    pub fn kickMember(self: *Client, arena: std.mem.Allocator, server: []const u8, user: []const u8) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .DELETE, try self.url(&b, "/servers/{s}/members/{s}", .{ server, user }), null);
    }

    /// Banir: PUT /servers/{s}/bans/{u} {reason?, delete_message_seconds}
    pub fn banMember(self: *Client, arena: std.mem.Allocator, server: []const u8, user: []const u8, reason: ?[]const u8, delete_secs: u32) !void {
        var b: [1024]u8 = undefined;
        const r = if (reason) |x| (if (x.len > 0) x[0..@min(x.len, 1024)] else null) else null;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .reason = r, .delete_message_seconds = delete_secs }, .{ .emit_null_optional_fields = false });
        _ = try self.json(std.json.Value, arena, .PUT, try self.url(&b, "/servers/{s}/bans/{s}", .{ server, user }), body);
    }

    /// Castigo até `until_iso` (null = tira o castigo).
    pub fn timeoutMember(self: *Client, arena: std.mem.Allocator, server: []const u8, user: []const u8, until_iso: ?[]const u8) !void {
        var b: [1024]u8 = undefined;
        const body = if (until_iso) |t|
            try std.json.Stringify.valueAlloc(arena, .{ .timeout = t }, .{})
        else
            try std.json.Stringify.valueAlloc(arena, .{ .remove = [_][]const u8{"Timeout"} }, .{});
        _ = try self.json(std.json.Value, arena, .PATCH, try self.url(&b, "/servers/{s}/members/{s}", .{ server, user }), body);
    }

    /// Sair do servidor (para o dono, o mesmo DELETE apagaria — não chamamos).
    pub fn leaveServer(self: *Client, arena: std.mem.Allocator, server: []const u8, silent: bool) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .DELETE, try self.url(&b, "/servers/{s}?leave_silently={}", .{ server, silent }), null);
    }

    pub fn unban(self: *Client, arena: std.mem.Allocator, server: []const u8, user: []const u8) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .DELETE, try self.url(&b, "/servers/{s}/bans/{s}", .{ server, user }), null);
    }

    pub fn fetchBans(self: *Client, arena: std.mem.Allocator, server: []const u8) !model.BanList {
        var b: [1024]u8 = undefined;
        return self.json(model.BanList, arena, .GET, try self.url(&b, "/servers/{s}/bans", .{server}), null);
    }

    pub fn fetchInvites(self: *Client, arena: std.mem.Allocator, server: []const u8) ![]const model.ServerInvite {
        var b: [1024]u8 = undefined;
        return self.json([]const model.ServerInvite, arena, .GET, try self.url(&b, "/servers/{s}/invites", .{server}), null);
    }

    pub fn deleteInvite(self: *Client, arena: std.mem.Allocator, code: []const u8) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .DELETE, try self.url(&b, "/invites/{s}", .{code}), null);
    }

    /// Cria convite para um canal: devolve o código.
    pub fn createInvite(self: *Client, arena: std.mem.Allocator, channel: []const u8) ![]const u8 {
        var b: [1024]u8 = undefined;
        const r = try self.json(struct { _id: []const u8 }, arena, .POST, try self.url(&b, "/channels/{s}/invites", .{channel}), null);
        return r._id;
    }

    /// Marca o servidor inteiro como lido.
    pub fn ackServer(self: *Client, arena: std.mem.Allocator, server: []const u8) !void {
        var b: [1024]u8 = undefined;
        return self.json(void, arena, .PUT, try self.url(&b, "/servers/{s}/ack", .{server}), null);
    }

    pub fn setStatus(self: *Client, arena: std.mem.Allocator, presence: []const u8, text: ?[]const u8) !void {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .status = .{ .presence = presence, .text = text } }, .{});
        _ = try self.json(std.json.Value, arena, .PATCH, try self.url(&b, "/users/@me", .{}), body);
    }

    /// PATCH /users/@me com o corpo pronto (display_name, avatar, profile, remove…).
    pub fn editMe(self: *Client, arena: std.mem.Allocator, body: []const u8) !void {
        var b: [1024]u8 = undefined;
        _ = try self.json(std.json.Value, arena, .PATCH, try self.url(&b, "/users/@me", .{}), body);
    }

    pub const SessionInfo = struct { _id: []const u8, name: []const u8 = "" };

    pub fn sessions(self: *Client, arena: std.mem.Allocator) ![]const SessionInfo {
        var b: [1024]u8 = undefined;
        return self.json([]const SessionInfo, arena, .GET, try self.url(&b, "/auth/session/all", .{}), null);
    }

    pub fn renameSession(self: *Client, arena: std.mem.Allocator, id: []const u8, name: []const u8) !void {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .friendly_name = name }, .{});
        _ = try self.json(std.json.Value, arena, .PATCH, try self.url(&b, "/auth/session/{s}", .{id}), body);
    }

    /// Ticket de MFA pela senha (PUT /auth/mfa/ticket) — vale para uma ação.
    pub fn mfaTicket(self: *Client, arena: std.mem.Allocator, password: []const u8) ![]u8 {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .password = password }, .{});
        defer std.crypto.secureZero(u8, body);
        const r = try self.json(struct { token: []u8 }, arena, .PUT, try self.url(&b, "/auth/mfa/ticket", .{}), body);
        return r.token;
    }

    /// Ticket de MFA para apagar bot/servidor: com 2FA ligado a conta só
    /// aceita o código TOTP (ou de recuperação); sem 2FA, a senha.
    pub fn mfaTicketAuto(self: *Client, arena: std.mem.Allocator, secret: []const u8) ![]u8 {
        var b: [1024]u8 = undefined;
        const methods = self.json([]const []const u8, arena, .GET, try self.url(&b, "/auth/mfa/methods", .{}), null) catch &.{};
        var totp = false;
        for (methods) |m| if (std.mem.eql(u8, m, "Totp")) {
            totp = true;
        };
        if (!totp) return self.mfaTicket(arena, secret);
        const digits = blk: {
            if (secret.len != 6) break :blk false;
            for (secret) |ch| if (!std.ascii.isDigit(ch)) break :blk false;
            break :blk true;
        };
        const body = if (digits)
            try std.json.Stringify.valueAlloc(arena, .{ .totp_code = secret }, .{})
        else
            try std.json.Stringify.valueAlloc(arena, .{ .recovery_code = secret }, .{});
        defer std.crypto.secureZero(u8, body);
        const r = try self.json(struct { token: []u8 }, arena, .PUT, try self.url(&b, "/auth/mfa/ticket", .{}), body);
        return r.token;
    }

    /// Meus bots, com o usuário de cada um (o corpo tem os tokens: é zerado).
    pub fn ownedBots(self: *Client, arena: std.mem.Allocator) !model.OwnedBots {
        var b: [1024]u8 = undefined;
        self.wipe_body = true;
        defer self.wipe_body = false;
        return self.json(model.OwnedBots, arena, .GET, try self.url(&b, "/bots/@me", .{}), null);
    }

    /// Chamada de gestão que não guarda a resposta (ela pode trazer o token
    /// do bot). `ticket`: X-MFA-Ticket só nesta chamada.
    pub fn callQuiet(self: *Client, arena: std.mem.Allocator, method: http.Method, path: []const u8, body: ?[]const u8, ticket: ?[]const u8) !void {
        var b: [1024]u8 = undefined;
        self.wipe_body = true;
        self.mfa_ticket = ticket;
        defer {
            self.wipe_body = false;
            self.mfa_ticket = null;
        }
        return self.json(void, arena, method, try self.url(&b, "{s}", .{path}), body);
    }

    /// Encerra uma sessão (`id`) ou todas menos esta (null). Precisa do ticket.
    pub fn endSessions(self: *Client, arena: std.mem.Allocator, id: ?[]const u8, ticket: []const u8) !void {
        var b: [1024]u8 = undefined;
        self.mfa_ticket = ticket;
        defer self.mfa_ticket = null;
        const u = if (id) |x| try self.url(&b, "/auth/session/{s}", .{x}) else try self.url(&b, "/auth/session/all?revoke_self=false", .{});
        return self.json(void, arena, .DELETE, u, null);
    }

    /// Chamada genérica de gestão (o caminho já com os ids; o corpo pronto).
    pub fn call(self: *Client, arena: std.mem.Allocator, method: http.Method, path: []const u8, body: ?[]const u8) !std.json.Value {
        var b: [1024]u8 = undefined;
        if (method == .DELETE or method == .GET) {
            if (method == .DELETE) {
                try self.json(void, arena, method, try self.url(&b, "{s}", .{path}), body);
                return .null;
            }
        }
        return self.json(std.json.Value, arena, method, try self.url(&b, "{s}", .{path}), body);
    }

    pub const RelOp = enum { request, accept, remove, block, unblock };

    /// Amizade e bloqueio (rotas em routes/users). `target`: id do usuário, ou
    /// "nome#1234" no pedido de amizade.
    pub fn relate(self: *Client, arena: std.mem.Allocator, op: RelOp, target: []const u8) !void {
        var b: [1024]u8 = undefined;
        switch (op) {
            .request => {
                const body = try std.json.Stringify.valueAlloc(arena, .{ .username = target }, .{});
                _ = try self.json(std.json.Value, arena, .POST, try self.url(&b, "/users/friend", .{}), body);
            },
            .accept => _ = try self.json(std.json.Value, arena, .PUT, try self.url(&b, "/users/{s}/friend", .{target}), null),
            .remove => _ = try self.json(std.json.Value, arena, .DELETE, try self.url(&b, "/users/{s}/friend", .{target}), null),
            .block => _ = try self.json(std.json.Value, arena, .PUT, try self.url(&b, "/users/{s}/block", .{target}), null),
            .unblock => _ = try self.json(std.json.Value, arena, .DELETE, try self.url(&b, "/users/{s}/block", .{target}), null),
        }
    }

    /// Cria um grupo com amigos (POST /channels/create).
    pub fn createGroup(self: *Client, arena: std.mem.Allocator, name: []const u8, users: []const []const u8) !model.Channel {
        var b: [1024]u8 = undefined;
        const body = try std.json.Stringify.valueAlloc(arena, .{ .name = name, .users = users }, .{});
        return self.json(model.Channel, arena, .POST, try self.url(&b, "/channels/create", .{}), body);
    }

    pub fn openDm(self: *Client, arena: std.mem.Allocator, user: []const u8) !model.Channel {
        var b: [1024]u8 = undefined;
        return self.json(model.Channel, arena, .GET, try self.url(&b, "/users/{s}/dm", .{user}), null);
    }

    /// Envia um arquivo para o Autumn (multipart) e devolve o id.
    pub fn upload(self: *Client, arena: std.mem.Allocator, autumn_base: []const u8, filename: []const u8, data: []const u8) ![]const u8 {
        return self.uploadTag(arena, autumn_base, "attachments", filename, data);
    }

    /// Upload numa tag do Autumn (attachments, avatars, icons, banners, emojis…).
    pub fn uploadTag(self: *Client, arena: std.mem.Allocator, autumn_base: []const u8, tag: []const u8, filename: []const u8, data: []const u8) ![]const u8 {
        var boundary_raw: [12]u8 = undefined;
        self.io.random(&boundary_raw);
        var boundary: [16]u8 = undefined;
        _ = std.base64.url_safe_no_pad.Encoder.encode(&boundary, &boundary_raw);
        // nome de arquivo sem aspas/quebras (evita injeção no cabeçalho multipart)
        var safe_name: [128]u8 = undefined;
        var sn: usize = 0;
        for (filename) |ch| {
            if (sn == safe_name.len) break;
            safe_name[sn] = if (ch < 0x20 or ch == '"' or ch == '\\') '_' else ch;
            sn += 1;
        }
        var aw: Io.Writer.Allocating = .init(arena);
        const w = &aw.writer;
        try w.print("--{s}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"{s}\"\r\nContent-Type: application/octet-stream\r\n\r\n", .{ &boundary, safe_name[0..sn] });
        try w.writeAll(data);
        try w.print("\r\n--{s}--\r\n", .{&boundary});
        var ct_buf: [96]u8 = undefined;
        const ct = try std.fmt.bufPrint(&ct_buf, "multipart/form-data; boundary={s}", .{&boundary});
        var ub: [1024]u8 = undefined;
        const u = try std.fmt.bufPrint(&ub, "{s}/{s}", .{ std.mem.trimEnd(u8, autumn_base, "/"), tag });
        const res = try self.request(.POST, u, aw.written(), ct);
        defer self.gpa.free(res.body);
        try checkStatus(res, arena);
        const Id = struct { id: []const u8 };
        const parsed = std.json.parseFromSliceLeaky(Id, arena, res.body, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return error.HttpError;
        return parsed.id;
    }
};

/// Codifica um segmento de URL (emoji unicode em reações).
pub fn percentEncode(buf: []u8, s: []const u8) ?[]const u8 {
    var n: usize = 0;
    const hex = "0123456789ABCDEF";
    for (s) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == '~') {
            if (n + 1 > buf.len) return null;
            buf[n] = ch;
            n += 1;
        } else {
            if (n + 3 > buf.len) return null;
            buf[n] = '%';
            buf[n + 1] = hex[ch >> 4];
            buf[n + 2] = hex[ch & 15];
            n += 3;
        }
    }
    return buf[0..n];
}

test "percent encode" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("%F0%9F%91%8D", percentEncode(&b, "👍").?);
    try std.testing.expectEqualStrings("01ABC", percentEncode(&b, "01ABC").?);
}

/// Erros conhecidos do `join_call` do Stoat em texto legível.
pub fn voiceErrorText(api_type: []const u8) ?[]const u8 {
    const map = [_]struct { []const u8, []const u8 }{
        .{ "LiveKitUnavailable", "servidor de voz indisponível nesta instância" },
        .{ "NotAVoiceChannel", "este canal não é de voz" },
        .{ "AlreadyConnected", "você já está nesta chamada em outro dispositivo" },
        .{ "UnknownNode", "nó de voz desconhecido" },
        .{ "MissingPermission", "sem permissão para entrar neste canal de voz" },
        .{ "NotFound", "canal de voz não encontrado" },
    };
    for (map) |m| if (std.mem.startsWith(u8, api_type, m[0])) return m[1];
    return null;
}

test "texto de erro de voz" {
    try std.testing.expectEqualStrings("este canal não é de voz", voiceErrorText("NotAVoiceChannel").?);
    try std.testing.expect(voiceErrorText("Outro") == null);
}
