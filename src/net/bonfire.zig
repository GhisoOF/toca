//! Thread do Bonfire (WebSocket de eventos do Stoat).
//! Uma única thread faz conexão, leitura e escrita — o TLS nunca é tocado
//! por duas threads ao mesmo tempo. Mensagens de saída entram por `outbox`
//! e a thread é acordada pelo `Waker`.
const std = @import("std");
const Io = std.Io;
const ws_mod = @import("ws.zig");
const model = @import("model.zig");
const ev = @import("../events.zig");
const Queue = @import("../util/queue.zig").Queue;

pub const Sink = struct {
    ctx: *anyopaque,
    postFn: *const fn (ctx: *anyopaque, e: *ev.Event) void,
    pub fn post(s: Sink, e: *ev.Event) void {
        s.postFn(s.ctx, e);
    }
};

pub const Bonfire = struct {
    gpa: std.mem.Allocator,
    io: Io,
    sink: Sink,
    http: std.http.Client,
    ws_url: []u8 = &.{},
    token: []u8 = &.{},
    outbox: Queue([]u8),
    waker: ws_mod.Waker,
    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    ping_interval_ms: i64 = 15_000,
    dead_after_ms: i64 = 60_000,

    pub fn init(self: *Bonfire, gpa: std.mem.Allocator, io: Io, sink: Sink) !void {
        self.* = .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .http = .{ .allocator = gpa, .io = io },
            .outbox = .init(gpa, io),
            .waker = try .init(),
        };
    }

    pub fn start(self: *Bonfire, ws_url: []const u8, token: []const u8) !void {
        self.ws_url = try self.gpa.dupe(u8, ws_url);
        self.token = try self.gpa.dupe(u8, token);
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    pub fn shutdown(self: *Bonfire) void {
        self.stop.store(true, .release);
        self.waker.wake();
        if (self.thread) |t| t.join();
        self.thread = null;
        while (self.outbox.tryPop()) |m| self.gpa.free(m);
        self.outbox.deinit();
        self.waker.deinit();
        self.http.deinit();
        std.crypto.secureZero(u8, self.token);
        self.gpa.free(self.token);
        self.gpa.free(self.ws_url);
    }

    /// Enfileira um JSON para envio (copiado).
    pub fn send(self: *Bonfire, json: []const u8) void {
        const copy = self.gpa.dupe(u8, json) catch return;
        self.outbox.push(copy) catch {
            self.gpa.free(copy);
            return;
        };
        self.waker.wake();
    }

    pub fn beginTyping(self: *Bonfire, channel: []const u8) void {
        var b: [128]u8 = undefined;
        const s = std.fmt.bufPrint(&b, "{{\"type\":\"BeginTyping\",\"channel\":\"{s}\"}}", .{channel}) catch return;
        if (!isId(channel)) return;
        self.send(s);
    }
    pub fn endTyping(self: *Bonfire, channel: []const u8) void {
        var b: [128]u8 = undefined;
        if (!isId(channel)) return;
        const s = std.fmt.bufPrint(&b, "{{\"type\":\"EndTyping\",\"channel\":\"{s}\"}}", .{channel}) catch return;
        self.send(s);
    }

    fn postState(self: *Bonfire, st: ev.ConnState, info: []const u8) void {
        const e = ev.Event.create(self.gpa) catch return;
        e.kind = .{ .conn = .{ .state = st, .info = e.alloc().dupe(u8, info) catch "" } };
        self.sink.post(e);
    }

    fn now(self: *Bonfire) i64 {
        return Io.Clock.awake.now(self.io).toMilliseconds();
    }

    fn run(self: *Bonfire) void {
        var backoff: u64 = 1000;
        while (!self.stop.load(.acquire)) {
            self.postState(.connecting, "");
            const r = self.session();
            if (self.stop.load(.acquire)) break;
            if (r) |_| {
                backoff = 1000;
            } else |err| switch (err) {
                error.InvalidSession => {
                    const e = ev.Event.create(self.gpa) catch return;
                    e.kind = .{ .session_invalid = {} };
                    self.sink.post(e);
                    return;
                },
                else => {
                    var b: [96]u8 = undefined;
                    self.postState(.reconnecting, std.fmt.bufPrint(&b, "{s}", .{@errorName(err)}) catch "erro");
                },
            }
            // espera com backoff exponencial (interrompível)
            const deadline = self.now() + @as(i64, @intCast(backoff));
            while (!self.stop.load(.acquire) and self.now() < deadline) {
                _ = ws_mod.waitReadable(-1, &self.waker, 250);
            }
            backoff = @min(backoff * 2, 30_000);
        }
        self.postState(.offline, "");
    }

    fn session(self: *Bonfire) !void {
        var ubuf: [1024]u8 = undefined;
        const sep: []const u8 = if (std.mem.findScalar(u8, self.ws_url, '?') == null) "?" else "&";
        const url = try std.fmt.bufPrint(&ubuf, "{s}{s}version=1&format=json", .{ self.ws_url, sep });
        var sock = try ws_mod.Ws.connect(self.gpa, self.io, &self.http, url, .{});
        defer sock.deinit();
        self.postState(.authenticating, "");
        {
            // token só vai no corpo da mensagem, nunca na URL
            var auth: std.ArrayList(u8) = .empty;
            defer {
                std.crypto.secureZero(u8, auth.items);
                auth.deinit(self.gpa);
            }
            try auth.print(self.gpa, "{{\"type\":\"Authenticate\",\"token\":{f}}}", .{std.json.fmt(self.token, .{})});
            try sock.sendText(auth.items);
        }
        var last_rx = self.now();
        var last_ping = self.now();
        const fd = sock.fd();
        while (!self.stop.load(.acquire)) {
            // saída
            while (self.outbox.tryPop()) |m| {
                defer self.gpa.free(m);
                try sock.sendText(m);
            }
            const t = self.now();
            if (t - last_ping >= self.ping_interval_ms) {
                var pb: [64]u8 = undefined;
                try sock.sendText(try std.fmt.bufPrint(&pb, "{{\"type\":\"Ping\",\"data\":{d}}}", .{t}));
                last_ping = t;
            }
            if (t - last_rx > self.dead_after_ms) return error.Timeout;
            if (!sock.hasBuffered() and !ws_mod.waitReadable(fd, &self.waker, 1000)) continue;
            const msg = try sock.read();
            last_rx = self.now();
            if (msg.op != .text) continue;
            try self.handle(msg.data);
        }
    }

    fn handle(self: *Bonfire, data: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), data, .{}) catch return;
        try self.dispatch(v, 0);
    }

    fn dispatch(self: *Bonfire, v: std.json.Value, depth: u8) !void {
        if (v != .object) return;
        const tv = v.object.get("type") orelse return;
        if (tv != .string) return;
        const t = tv.string;
        if (std.mem.eql(u8, t, "Bulk")) {
            if (depth > 0) return;
            const arr = v.object.get("v") orelse return;
            if (arr != .array) return;
            for (arr.array.items) |item| try self.dispatch(item, depth + 1);
            return;
        }
        if (std.mem.eql(u8, t, "Pong") or std.mem.eql(u8, t, "Ping")) return;
        if (std.mem.eql(u8, t, "Authenticated")) {
            self.postState(.authenticating, "autenticado");
            return;
        }
        if (std.mem.eql(u8, t, "Error")) {
            const d = v.object.get("error") orelse v.object.get("data");
            const s = if (d) |x| (if (x == .string) x.string else "") else "";
            if (std.mem.eql(u8, s, "InvalidSession") or std.mem.eql(u8, s, "NotAuthenticated"))
                return error.InvalidSession;
            return;
        }
        const e = try ev.Event.create(self.gpa);
        var posted = false;
        defer if (!posted) e.destroy(self.gpa);
        const a = e.alloc();
        e.kind = (try toKind(a, t, v)) orelse return;
        if (e.kind == .ready) self.postState(.ready, "");
        posted = true;
        self.sink.post(e);
    }
};

fn isId(s: []const u8) bool {
    if (s.len == 0 or s.len > 32) return false;
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch)) return false;
    return true;
}

fn P(comptime T: type, a: std.mem.Allocator, v: std.json.Value) !T {
    return std.json.parseFromValueLeaky(T, a, v, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

fn field(v: std.json.Value, k: []const u8) std.json.Value {
    return v.object.get(k) orelse .null;
}

fn strField(a: std.mem.Allocator, v: std.json.Value, k: []const u8) ![]const u8 {
    const f = field(v, k);
    if (f != .string) return error.MissingField;
    return a.dupe(u8, f.string);
}

fn clearList(a: std.mem.Allocator, v: std.json.Value) ![]const []const u8 {
    const f = field(v, "clear");
    if (f != .array) return &.{};
    return P([]const []const u8, a, f) catch &.{};
}

/// Converte um evento JSON do Bonfire num `ev.Kind`. Eventos desconhecidos
/// (ou malformados) são ignorados.
pub fn toKind(a: std.mem.Allocator, t: []const u8, v: std.json.Value) !?ev.Kind {
    const eq = std.mem.eql;
    return toKindInner(a, t, v, eq) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    };
}

fn toKindInner(a: std.mem.Allocator, t: []const u8, v: std.json.Value, comptime eq: anytype) !?ev.Kind {
    if (eq(u8, t, "Ready")) {
        var r = try P(model.Ready, a, v);
        const flat = try a.alloc(model.StoredServer, r.servers.len);
        for (r.servers, 0..) |s, i| flat[i] = try model.flattenServer(a, s);
        r.flat_servers = flat;
        r.servers = &.{};
        return .{ .ready = r };
    }
    if (eq(u8, t, "Message")) return .{ .message = try model.flattenMessage(a, try P(model.WireMessage, a, v)) };
    if (eq(u8, t, "MessageUpdate")) {
        const D = struct { content: ?[]const u8 = null, edited: ?[]const u8 = null, embeds: ?[]const model.Embed = null, pinned: ?bool = null };
        const d = try P(D, a, field(v, "data"));
        var pinned = d.pinned;
        for (try clearList(a, v)) |cl| if (eq(u8, cl, "Pinned")) {
            pinned = false;
        };
        return .{ .message_update = .{ .id = try strField(a, v, "id"), .channel = try strField(a, v, "channel"), .content = d.content, .edited = d.edited, .embeds = d.embeds, .pinned = pinned } };
    }
    if (eq(u8, t, "MessageAppend")) {
        const D = struct { embeds: ?[]const model.Embed = null };
        const d = try P(D, a, field(v, "append"));
        return .{ .message_append = .{ .id = try strField(a, v, "id"), .channel = try strField(a, v, "channel"), .embeds = d.embeds } };
    }
    if (eq(u8, t, "MessageDelete")) return .{ .message_delete = .{ .id = try strField(a, v, "id"), .channel = try strField(a, v, "channel") } };
    if (eq(u8, t, "BulkMessageDelete")) return .{ .bulk_delete = .{ .channel = try strField(a, v, "channel"), .ids = try P([]const []const u8, a, field(v, "ids")) } };
    if (eq(u8, t, "MessageReact") or eq(u8, t, "MessageUnreact")) return .{ .react = .{
        .id = try strField(a, v, "id"),
        .channel = try strField(a, v, "channel_id"),
        .user = try strField(a, v, "user_id"),
        .emoji = try strField(a, v, "emoji_id"),
        .add = eq(u8, t, "MessageReact"),
    } };
    if (eq(u8, t, "MessageRemoveReaction")) return .{ .reaction_clear = .{ .id = try strField(a, v, "id"), .channel = try strField(a, v, "channel_id"), .emoji = try strField(a, v, "emoji_id") } };
    if (eq(u8, t, "ChannelCreate")) return .{ .channel_create = try P(model.Channel, a, v) };
    if (eq(u8, t, "ChannelUpdate")) return .{ .channel_update = .{ .id = try strField(a, v, "id"), .data = try P(ev.PartialChannel, a, field(v, "data")), .clear = try clearList(a, v) } };
    if (eq(u8, t, "ChannelDelete")) return .{ .channel_delete = try strField(a, v, "id") };
    if (eq(u8, t, "ChannelGroupJoin") or eq(u8, t, "ChannelGroupLeave")) return .{ .group_member = .{ .id = try strField(a, v, "id"), .user = try strField(a, v, "user"), .join = eq(u8, t, "ChannelGroupJoin") } };
    if (eq(u8, t, "ChannelStartTyping") or eq(u8, t, "ChannelStopTyping")) return .{ .typing = .{ .channel = try strField(a, v, "id"), .user = try strField(a, v, "user"), .start = eq(u8, t, "ChannelStartTyping") } };
    if (eq(u8, t, "ChannelAck")) return .{ .channel_ack = .{ .channel = try strField(a, v, "id"), .message_id = try strField(a, v, "message_id") } };
    if (eq(u8, t, "ServerCreate")) {
        const s = try P(model.Server, a, field(v, "server"));
        const chans = P([]const model.Channel, a, field(v, "channels")) catch &.{};
        const emojis = P([]const model.Emoji, a, field(v, "emojis")) catch &.{};
        return .{ .server_create = .{ .server = try model.flattenServer(a, s), .channels = chans, .emojis = emojis } };
    }
    if (eq(u8, t, "ServerUpdate")) return .{ .server_update = .{ .id = try strField(a, v, "id"), .data = try P(ev.PartialServer, a, field(v, "data")), .clear = try clearList(a, v) } };
    if (eq(u8, t, "ServerDelete")) return .{ .server_delete = try strField(a, v, "id") };
    if (eq(u8, t, "ServerMemberUpdate")) return .{ .member_update = .{ .id = try P(model.MemberId, a, field(v, "id")), .data = try P(ev.PartialMember, a, field(v, "data")), .clear = try clearList(a, v) } };
    if (eq(u8, t, "ServerMemberJoin")) return .{ .member_join = .{ .server = try strField(a, v, "id"), .user = try strField(a, v, "user") } };
    if (eq(u8, t, "ServerMemberLeave")) return .{ .member_leave = .{ .server = try strField(a, v, "id"), .user = try strField(a, v, "user"), .reason = strField(a, v, "reason") catch "" } };
    if (eq(u8, t, "ServerRoleUpdate")) {
        var clear_colour = false;
        for (try clearList(a, v)) |cl| if (eq(u8, cl, "Colour")) {
            clear_colour = true;
        };
        return .{ .role_update = .{ .server = try strField(a, v, "id"), .role_id = try strField(a, v, "role_id"), .data = try P(ev.PartialRole, a, field(v, "data")), .clear_colour = clear_colour } };
    }
    if (eq(u8, t, "ServerRoleRanksUpdate")) return .{ .role_ranks = .{ .server = try strField(a, v, "id"), .ranks = try P([]const []const u8, a, field(v, "ranks")) } };
    if (eq(u8, t, "ServerRoleDelete")) return .{ .role_delete = .{ .server = try strField(a, v, "id"), .role_id = try strField(a, v, "role_id") } };
    if (eq(u8, t, "UserUpdate")) return .{ .user_update = .{ .id = try strField(a, v, "id"), .data = try P(ev.PartialUser, a, field(v, "data")), .clear = try clearList(a, v) } };
    if (eq(u8, t, "UserRelationship")) {
        // o backend atual manda {id, user} com o novo estado em user.relationship;
        // versões antigas mandavam também "status"
        const u = try P(model.User, a, field(v, "user"));
        const st = strField(a, v, "status") catch (u.relationship orelse "None");
        return .{ .user_relationship = .{ .user = u, .status = st } };
    }
    if (eq(u8, t, "UserPresence")) {
        const on = field(v, "online");
        return .{ .user_update = .{ .id = try strField(a, v, "id"), .data = .{ .online = if (on == .bool) on.bool else null }, .clear = &.{} } };
    }
    if (eq(u8, t, "UserSettingsUpdate")) {
        // {"update": {"notifications": [timestamp, "json"], "ordering": […]}}
        const up = field(v, "update");
        if (up != .object) return null;
        const S = struct {
            fn get(al: std.mem.Allocator, o: std.json.ObjectMap, k: []const u8) !?[]const u8 {
                const n = o.get(k) orelse return null;
                if (n != .array or n.array.items.len != 2 or n.array.items[1] != .string) return null;
                return try al.dupe(u8, n.array.items[1].string);
            }
        };
        const r: ev.Kind = .{ .settings_sync = .{
            .notifications = try S.get(a, up.object, "notifications"),
            .ordering = try S.get(a, up.object, "ordering"),
            .folders = try S.get(a, up.object, "server-folders"),
        } };
        const s = r.settings_sync;
        if (s.notifications == null and s.ordering == null and s.folders == null) return null;
        return r;
    }
    if (eq(u8, t, "EmojiCreate")) return .{ .emoji_create = try P(model.Emoji, a, v) };
    if (eq(u8, t, "EmojiDelete")) return .{ .emoji_delete = try strField(a, v, "id") };
    if (eq(u8, t, "VoiceChannelJoin")) return .{ .voice_join = .{ .channel = try strField(a, v, "id"), .participant = try P(model.VoiceParticipant, a, field(v, "state")) } };
    if (eq(u8, t, "VoiceChannelLeave")) return .{ .voice_leave = .{ .channel = try strField(a, v, "id"), .user = try strField(a, v, "user") } };
    if (eq(u8, t, "UserVoiceStateUpdate")) {
        const D = struct { is_publishing: ?bool = null, is_receiving: ?bool = null };
        const d = P(D, a, field(v, "data")) catch D{};
        const ch = field(v, "channel_id");
        return .{ .voice_state = .{
            .channel = if (ch == .string) try a.dupe(u8, ch.string) else null,
            .user = try strField(a, v, "id"),
            .is_publishing = d.is_publishing,
            .is_receiving = d.is_receiving,
        } };
    }
    return null;
}

test "toKind: Ready, Message e evento desconhecido" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ready = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"type":"Ready","users":[{"_id":"U1","username":"bia","discriminator":"0001","online":true}],
        \\ "servers":[{"_id":"S1","owner":"U1","name":"QAT","channels":["C1"],"roles":{"R1":{"name":"adm","rank":0,"colour":"#f00"}}}],
        \\ "channels":[{"_id":"C1","channel_type":"TextChannel","server":"S1","name":"geral"}],
        \\ "members":[],"emojis":[],"novo":1}
    , .{});
    const k = (try toKind(a, "Ready", ready)).?;
    try std.testing.expectEqualStrings("geral", k.ready.channels[0].name.?);
    const msg = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"type":"Message","_id":"M1","channel":"C1","author":"U1","content":"oi"}
    , .{});
    try std.testing.expectEqualStrings("oi", (try toKind(a, "Message", msg)).?.message.content.?);
    try std.testing.expect((try toKind(a, "EventoDoFuturo", msg)) == null);
    // malformado: falta canal -> ignorado sem erro
    const bad = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"type\":\"MessageDelete\",\"id\":\"x\"}", .{});
    try std.testing.expect((try toKind(a, "MessageDelete", bad)) == null);
}

test "toKind: UserSettingsUpdate com pastas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"type":"UserSettingsUpdate","id":"U1","update":{"server-folders":[1700000000000,"{\"folders\":[]}"],"ordering":[1,"{}"],"outra":[1,"x"]}}
    , .{});
    const k = (try toKind(a, "UserSettingsUpdate", v)).?;
    try std.testing.expectEqualStrings("{\"folders\":[]}", k.settings_sync.folders.?);
    try std.testing.expectEqualStrings("{}", k.settings_sync.ordering.?);
    try std.testing.expect(k.settings_sync.notifications == null);
    const so_outra = try std.json.parseFromSliceLeaky(std.json.Value, a,
        \\{"type":"UserSettingsUpdate","update":{"appearance":[1,"{}"]}}
    , .{});
    try std.testing.expect((try toKind(a, "UserSettingsUpdate", so_outra)) == null);
}
