//! Permissões de servidor do Stoat, calculadas como o backend faz
//! (core/permissions/src/impl.rs, calculate_server_permissions), para o toca
//! só mostrar ações que o servidor vai aceitar. O servidor continua sendo a
//! verdade: um erro dele aparece como aviso.
const std = @import("std");
const model = @import("net/model.zig");
const Store = @import("store.zig").Store;

/// Bits (core/permissions/src/models/channel.rs).
pub const Perm = enum(u6) {
    manage_channel = 0,
    manage_server = 1,
    manage_permissions = 2,
    manage_role = 3,
    manage_customisation = 4,
    kick_members = 6,
    ban_members = 7,
    timeout_members = 8,
    assign_roles = 9,
    change_nickname = 10,
    manage_nicknames = 11,
    change_avatar = 12,
    remove_avatars = 13,
    view_channel = 20,
    read_message_history = 21,
    send_message = 22,
    manage_messages = 23,
    manage_webhooks = 24,
    invite_others = 25,
};

pub fn bit(p: Perm) u64 {
    return @as(u64, 1) << @intFromEnum(p);
}

/// GrantAllSafe: o que o dono tem.
pub const all: u64 = 0x000F_FFFF_FFFF_FFFF;
/// De castigo só dá para ver e ler (ALLOW_IN_TIMEOUT).
pub const in_timeout: u64 = (1 << 20) | (1 << 21);

pub fn has(perms: u64, p: Perm) bool {
    return perms & bit(p) != 0;
}

/// "2026-12-05T03:04:05.678Z" (ou com +00:00) → ms desde 1970 (UTC). null se não der.
pub fn parseIso(s: []const u8) ?i64 {
    if (s.len < 19 or s[4] != '-' or s[7] != '-' or (s[10] != 'T' and s[10] != ' ') or s[13] != ':' or s[16] != ':') return null;
    const num = struct {
        fn f(x: []const u8) ?i64 {
            return std.fmt.parseInt(i64, x, 10) catch null;
        }
    }.f;
    const y = num(s[0..4]) orelse return null;
    const mo = num(s[5..7]) orelse return null;
    const d = num(s[8..10]) orelse return null;
    const h = num(s[11..13]) orelse return null;
    const mi = num(s[14..16]) orelse return null;
    const se = num(s[17..19]) orelse return null;
    if (mo < 1 or mo > 12 or d < 1 or d > 31 or h > 23 or mi > 59 or se > 60) return null;
    var ms: i64 = 0;
    var i: usize = 19;
    if (i < s.len and s[i] == '.') {
        i += 1;
        var digits: u8 = 0;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {
            if (digits < 3) {
                ms = ms * 10 + (s[i] - '0');
                digits += 1;
            }
        }
        while (digits < 3) : (digits += 1) ms *= 10;
    }
    // fuso: Z ou ±HH:MM
    var off_min: i64 = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-') and s.len >= i + 6) {
        const oh = num(s[i + 1 .. i + 3]) orelse return null;
        const om = num(s[i + 4 .. i + 6]) orelse return null;
        off_min = oh * 60 + om;
        if (s[i] == '-') off_min = -off_min;
    }
    // dias desde 1970 (algoritmo de Howard Hinnant)
    const yy = if (mo <= 2) y - 1 else y;
    const era = @divFloor(yy, 400);
    const yoe = yy - era * 400;
    const mp = @mod(mo + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    return ((days * 24 + h) * 60 + mi) * 60_000 + se * 1000 + ms - off_min * 60_000;
}

/// Está de castigo agora?
pub fn timedOut(m: *const model.Member, now_ms: i64) bool {
    const t = m.timeout orelse return false;
    const until = parseIso(t) orelse return false;
    return until > now_ms;
}

/// Permissões de `user` no servidor (sem as sobreposições de canal).
pub fn server(store: *Store, server_id: []const u8, user: []const u8, now_ms: i64) u64 {
    const s = store.server(server_id) orelse return 0;
    if (std.mem.eql(u8, s.owner, user)) return all;
    const m = store.member(server_id, user) orelse return 0;
    var p = s.default_permissions;
    // cargos do mais baixo (rank maior) ao mais alto: o mais alto vence
    var i = s.roles.len;
    while (i > 0) {
        i -= 1;
        const r = s.roles[i];
        if (!hasRole(m, r.id)) continue;
        p = (p | r.permissions.a) & ~r.permissions.d;
    }
    if (timedOut(m, now_ms)) p &= in_timeout;
    return p;
}

fn hasRole(m: *const model.Member, id: []const u8) bool {
    for (m.roles orelse &.{}) |r| if (std.mem.eql(u8, r, id)) return true;
    return false;
}

/// Rank do membro: menor = mais alto. Dono = minInt; sem cargo = maxInt.
pub fn rank(store: *Store, server_id: []const u8, user: []const u8) i64 {
    const s = store.server(server_id) orelse return std.math.maxInt(i64);
    if (std.mem.eql(u8, s.owner, user)) return std.math.minInt(i64);
    const m = store.member(server_id, user) orelse return std.math.maxInt(i64);
    var best: i64 = std.math.maxInt(i64);
    for (s.roles) |r| if (hasRole(m, r.id)) {
        best = @min(best, r.rank);
    };
    return best;
}

/// `me` pode usar `p` em `target`? (não em si, não no dono, e só abaixo de si)
pub fn canActOn(store: *Store, server_id: []const u8, me: []const u8, target: []const u8, p: Perm, now_ms: i64) bool {
    if (std.mem.eql(u8, me, target)) return false;
    const s = store.server(server_id) orelse return false;
    if (std.mem.eql(u8, s.owner, target)) return false;
    if (!has(server(store, server_id, me, now_ms), p)) return false;
    return rank(store, server_id, me) < rank(store, server_id, target);
}

test "parseIso" {
    try std.testing.expectEqual(@as(?i64, 0), parseIso("1970-01-01T00:00:00Z"));
    try std.testing.expectEqual(@as(?i64, 1796440245678), parseIso("2026-12-05T03:10:45.678Z"));
    try std.testing.expectEqual(@as(?i64, 1796440245000), parseIso("2026-12-05T00:10:45-03:00"));
    try std.testing.expectEqual(@as(?i64, 951782400000), parseIso("2000-02-29T00:00:00.000Z"));
    try std.testing.expect(parseIso("ontem") == null);
}

test "permissões e rank" {
    const a = std.testing.allocator;
    var s = Store.init(a);
    defer s.deinit();
    const roles = [_]model.RoleEntry{
        .{ .id = "MOD", .name = "mod", .rank = 1, .permissions = .{ .a = bit(.kick_members) | bit(.ban_members) } },
        .{ .id = "MUDO", .name = "sem kick", .rank = 5, .permissions = .{ .d = bit(.kick_members) } },
    };
    try s.servers.append(a, try @import("util/deep.zig").clone(a, model.StoredServer, .{
        ._id = "S",
        .owner = "DONO",
        .name = "s",
        .channels = &.{},
        .roles = &roles,
        .default_permissions = bit(.send_message),
    }));
    try s.putMember(.{ ._id = .{ .server = "S", .user = "M" }, .roles = &.{ "MOD", "MUDO" } });
    try s.putMember(.{ ._id = .{ .server = "S", .user = "X" } });
    try s.putMember(.{ ._id = .{ .server = "S", .user = "T" }, .timeout = "2999-01-01T00:00:00Z" });
    const now: i64 = 1796440245678;
    // MOD (rank 1, mais alto) vence o "deny" do MUDO (rank 5)
    try std.testing.expect(has(server(&s, "S", "M", now), .kick_members));
    try std.testing.expect(has(server(&s, "S", "M", now), .send_message));
    try std.testing.expect(!has(server(&s, "S", "X", now), .kick_members));
    try std.testing.expectEqual(all, server(&s, "S", "DONO", now));
    // de castigo: só ver e ler
    try std.testing.expectEqual(@as(u64, 0), server(&s, "S", "T", now) & bit(.send_message));
    try std.testing.expect(canActOn(&s, "S", "M", "X", .kick_members, now));
    try std.testing.expect(!canActOn(&s, "S", "M", "DONO", .kick_members, now));
    try std.testing.expect(!canActOn(&s, "S", "X", "M", .kick_members, now));
    try std.testing.expect(!canActOn(&s, "S", "M", "M", .kick_members, now));
    try std.testing.expect(canActOn(&s, "S", "DONO", "M", .ban_members, now));
}
