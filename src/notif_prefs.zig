//! Preferências de notificação por servidor/canal, no mesmo formato que o
//! for-web guarda na chave `notifications` das configurações sincronizadas
//! (`/sync/settings`), para valer nos dois clientes:
//!
//!   {"server":{"ID":"mention"}, "channel":{"ID":"none"},
//!    "server_mutes":{"ID":{"until":1700000000000}}, "channel_mutes":{"ID":{}}}
//!
//! Regras (NotificationOptions.ts): nível do canal > do servidor > padrão
//! (servidor: só menções; DM/grupo: tudo). Silêncio sem `until` é para sempre.
const std = @import("std");
const model = @import("net/model.zig");

pub const Level = enum {
    all,
    mention,
    none,

    pub fn fromStr(s: []const u8) ?Level {
        if (std.mem.eql(u8, s, "all")) return .all;
        if (std.mem.eql(u8, s, "mention")) return .mention;
        if (std.mem.eql(u8, s, "none")) return .none;
        return null;
    }

    pub fn str(l: Level) []const u8 {
        return @tagName(l);
    }

    pub fn label(l: Level) []const u8 {
        return switch (l) {
            .all => "todas as mensagens",
            .mention => "só menções",
            .none => "nada",
        };
    }
};

/// Padrão do servidor sem escolha (DEFAULT_SERVER_STATE do for-web).
pub const default_server: Level = .mention;

/// Silêncio: `until` em ms desde a época; null = até reativar.
pub const Mute = struct { until: ?i64 = null };

/// Limite do JSON remoto (é texto que outro cliente gravou).
pub const max_json = 256 * 1024;

pub const Prefs = struct {
    server: std.StringHashMapUnmanaged(Level) = .empty,
    channel: std.StringHashMapUnmanaged(Level) = .empty,
    server_mutes: std.StringHashMapUnmanaged(Mute) = .empty,
    channel_mutes: std.StringHashMapUnmanaged(Mute) = .empty,

    pub fn deinit(self: *Prefs, gpa: std.mem.Allocator) void {
        inline for (.{ "server", "channel", "server_mutes", "channel_mutes" }) |f| {
            var it = @field(self, f).keyIterator();
            while (it.next()) |k| gpa.free(k.*);
            @field(self, f).deinit(gpa);
        }
        self.* = .{};
    }

    /// Lê o JSON (como o `clean` do for-web: ignora o que não entende e os
    /// silêncios já vencidos). Erro de formato = preferências vazias.
    pub fn parse(gpa: std.mem.Allocator, json: []const u8, now_ms: i64) !Prefs {
        var p: Prefs = .{};
        errdefer p.deinit(gpa);
        if (json.len > max_json) return p;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{}) catch return p;
        if (v != .object) return p;
        inline for (.{ "server", "channel" }) |f| if (v.object.get(f)) |obj| if (obj == .object) {
            var it = obj.object.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* != .string) continue;
                const s = e.value_ptr.string;
                // "muted" antigo vira silêncio para sempre
                if (std.mem.eql(u8, s, "muted")) {
                    try putMute(gpa, if (comptime std.mem.eql(u8, f, "server")) &p.server_mutes else &p.channel_mutes, e.key_ptr.*, .{});
                    continue;
                }
                const l = Level.fromStr(s) orelse continue;
                try putLevel(gpa, &@field(p, f), e.key_ptr.*, l);
            }
        };
        inline for (.{ "server_mutes", "channel_mutes" }) |f| if (v.object.get(f)) |obj| if (obj == .object) {
            var it = obj.object.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* != .object) continue;
                const until: ?i64 = if (e.value_ptr.object.get("until")) |u| switch (u) {
                    .integer => |i| i,
                    .float => |x| if (std.math.isFinite(x) and @abs(x) < 1e15) @intFromFloat(x) else continue,
                    .null => null,
                    else => continue,
                } else null;
                if (until) |u| if (u <= now_ms) continue;
                try putMute(gpa, &@field(p, f), e.key_ptr.*, .{ .until = until });
            }
        };
        return p;
    }

    /// JSON no formato do for-web (para `/sync/settings/set`).
    pub fn toJson(self: *const Prefs, a: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &out.writer };
        try w.beginObject();
        inline for (.{ "server", "channel" }) |f| {
            try w.objectField(f);
            try w.beginObject();
            var it = @field(self, f).iterator();
            while (it.next()) |e| {
                try w.objectField(e.key_ptr.*);
                try w.write(e.value_ptr.str());
            }
            try w.endObject();
        }
        inline for (.{ "server_mutes", "channel_mutes" }) |f| {
            try w.objectField(f);
            try w.beginObject();
            var it = @field(self, f).iterator();
            while (it.next()) |e| {
                try w.objectField(e.key_ptr.*);
                try w.beginObject();
                if (e.value_ptr.until) |u| {
                    try w.objectField("until");
                    try w.write(u);
                }
                try w.endObject();
            }
            try w.endObject();
        }
        try w.endObject();
        return out.toOwnedSlice();
    }

    fn putLevel(gpa: std.mem.Allocator, m: *std.StringHashMapUnmanaged(Level), k: []const u8, l: Level) !void {
        const gop = try m.getOrPut(gpa, k);
        if (!gop.found_existing) gop.key_ptr.* = gpa.dupe(u8, k) catch |e| {
            _ = m.remove(k);
            return e;
        };
        gop.value_ptr.* = l;
    }

    fn putMute(gpa: std.mem.Allocator, m: *std.StringHashMapUnmanaged(Mute), k: []const u8, v: Mute) !void {
        const gop = try m.getOrPut(gpa, k);
        if (!gop.found_existing) gop.key_ptr.* = gpa.dupe(u8, k) catch |e| {
            _ = m.remove(k);
            return e;
        };
        gop.value_ptr.* = v;
    }

    fn drop(gpa: std.mem.Allocator, m: anytype, k: []const u8) void {
        if (m.fetchRemove(k)) |kv| gpa.free(kv.key);
    }

    /// null = volta ao padrão
    pub fn setServer(self: *Prefs, gpa: std.mem.Allocator, id: []const u8, l: ?Level) !void {
        if (l) |x| try putLevel(gpa, &self.server, id, x) else drop(gpa, &self.server, id);
    }

    pub fn setChannel(self: *Prefs, gpa: std.mem.Allocator, id: []const u8, l: ?Level) !void {
        if (l) |x| try putLevel(gpa, &self.channel, id, x) else drop(gpa, &self.channel, id);
    }

    /// `mute` null = reativar
    pub fn muteServer(self: *Prefs, gpa: std.mem.Allocator, id: []const u8, mute: ?Mute) !void {
        if (mute) |x| try putMute(gpa, &self.server_mutes, id, x) else drop(gpa, &self.server_mutes, id);
    }

    pub fn muteChannel(self: *Prefs, gpa: std.mem.Allocator, id: []const u8, mute: ?Mute) !void {
        if (mute) |x| try putMute(gpa, &self.channel_mutes, id, x) else drop(gpa, &self.channel_mutes, id);
    }

    fn active(m: ?Mute, now_ms: i64) ?Mute {
        const x = m orelse return null;
        if (x.until) |u| if (u <= now_ms) return null;
        return x;
    }

    pub fn serverMute(self: *const Prefs, id: []const u8, now_ms: i64) ?Mute {
        return active(self.server_mutes.get(id), now_ms);
    }

    /// Silêncio só do canal (o "exclusive" do for-web).
    pub fn channelMute(self: *const Prefs, id: []const u8, now_ms: i64) ?Mute {
        return active(self.channel_mutes.get(id), now_ms);
    }

    /// Canal silenciado por ele mesmo ou pelo servidor.
    pub fn isMuted(self: *const Prefs, ch: *const model.Channel, now_ms: i64) bool {
        if (self.channelMute(ch._id, now_ms) != null) return true;
        if (ch.server) |sid| if (self.serverMute(sid, now_ms) != null) return true;
        return false;
    }

    pub fn serverLevel(self: *const Prefs, id: []const u8) Level {
        return self.server.get(id) orelse default_server;
    }

    /// Nível efetivo: canal > servidor > padrão do tipo de canal.
    pub fn levelFor(self: *const Prefs, ch: *const model.Channel) Level {
        if (self.channel.get(ch._id)) |l| return l;
        if (ch.server) |sid| return self.serverLevel(sid);
        return .all;
    }
};

/// Presença de quem recebe (Busy = Ocupado, Focus = Foco).
pub const Presence = enum { other, busy, focus };

/// Tudo que decide se uma mensagem vira notificação (NotificationsWorker do
/// for-web). Função pura para testar.
pub const Incoming = struct {
    own: bool,
    blocked: bool,
    /// canal aberto na tela e janela com foco
    viewing: bool,
    mentioned: bool,
    saved_notes: bool,
    muted: bool,
    level: Level,
    presence: Presence,
};

pub fn shouldNotify(m: Incoming) bool {
    if (m.viewing or m.own or m.blocked or m.saved_notes or m.muted) return false;
    switch (m.level) {
        .none => return false,
        .mention => if (!m.mentioned) return false,
        .all => {},
    }
    if (m.presence == .busy) return false;
    if (m.presence == .focus and !m.mentioned) return false;
    return true;
}

// ------------------------------------------------------------------ testes

test "preferências: ler, regras e gravar" {
    const gpa = std.testing.allocator;
    const json =
        \\{"server":{"S1":"all","S2":"muted","S3":"lixo"},"channel":{"C1":"none"},
        \\ "server_mutes":{"S4":{"until":5000},"S5":{"until":10}},"channel_mutes":{"C2":{}},"extra":1}
    ;
    var p = try Prefs.parse(gpa, json, 100);
    defer p.deinit(gpa);
    try std.testing.expectEqual(Level.all, p.serverLevel("S1"));
    try std.testing.expectEqual(Level.mention, p.serverLevel("S3")); // inválido → padrão
    try std.testing.expect(p.serverMute("S2", 100) != null); // "muted" antigo
    try std.testing.expect(p.serverMute("S4", 100) != null);
    try std.testing.expect(p.serverMute("S4", 6000) == null); // venceu
    try std.testing.expect(p.serverMute("S5", 100) == null); // já vencido no parse
    const c1: model.Channel = .{ ._id = "C1", .channel_type = "TextChannel", .server = "S1" };
    const c3: model.Channel = .{ ._id = "C3", .channel_type = "TextChannel", .server = "S1" };
    const c4: model.Channel = .{ ._id = "C4", .channel_type = "TextChannel", .server = "S4" };
    const dm: model.Channel = .{ ._id = "D1", .channel_type = "DirectMessage" };
    try std.testing.expectEqual(Level.none, p.levelFor(&c1));
    try std.testing.expectEqual(Level.all, p.levelFor(&c3));
    try std.testing.expectEqual(Level.all, p.levelFor(&dm));
    try std.testing.expect(p.isMuted(&c4, 100)); // pelo servidor
    try std.testing.expect(!p.isMuted(&c3, 100));

    try p.setChannel(gpa, "C1", null);
    try p.muteChannel(gpa, "C3", .{ .until = 9000 });
    try p.setServer(gpa, "S9", .none);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const out = try p.toJson(arena.allocator());
    var q = try Prefs.parse(gpa, out, 100);
    defer q.deinit(gpa);
    try std.testing.expectEqual(Level.all, q.levelFor(&c1));
    try std.testing.expect(q.isMuted(&c3, 100));
    try std.testing.expectEqual(Level.none, q.serverLevel("S9"));
    try std.testing.expect(q.serverMute("S2", 100) != null);

    var bad = try Prefs.parse(gpa, "não é json", 0);
    defer bad.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), bad.server.count());
}

test "quando notificar" {
    const base: Incoming = .{ .own = false, .blocked = false, .viewing = false, .mentioned = false, .saved_notes = false, .muted = false, .level = .all, .presence = .other };
    try std.testing.expect(shouldNotify(base));
    var m = base;
    m.level = .mention;
    try std.testing.expect(!shouldNotify(m));
    m.mentioned = true;
    try std.testing.expect(shouldNotify(m));
    m.presence = .busy;
    try std.testing.expect(!shouldNotify(m)); // Ocupado: nada
    m.presence = .focus;
    try std.testing.expect(shouldNotify(m)); // Foco: só menções
    m = base;
    m.presence = .focus;
    try std.testing.expect(!shouldNotify(m));
    m = base;
    m.viewing = true;
    try std.testing.expect(!shouldNotify(m));
    m = base;
    m.muted = true;
    m.mentioned = true;
    try std.testing.expect(!shouldNotify(m));
}
