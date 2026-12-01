//! Agrupamento da lista de membros como no Revite/for-web: um grupo por
//! cargo com `hoist` (ordenados por rank — menor = mais alto), depois
//! "online" e "offline". Quem está offline vai para "offline" mesmo tendo
//! cargo com hoist.
const std = @import("std");

pub const Entry = struct {
    id: []const u8,
    name: []const u8,
    online: bool,
    /// cargo com hoist mais alto (só conta se online)
    hoist_id: ?[]const u8 = null,
    hoist_rank: i64 = 0,
};

pub const Group = union(enum) {
    role: []const u8, // id do cargo
    online,
    offline,
};

pub const Row = union(enum) {
    header: struct { group: Group, count: usize },
    member: usize, // índice em entries
};

fn groupOf(e: Entry) Group {
    if (!e.online) return .offline;
    if (e.hoist_id) |r| return .{ .role = r };
    return .online;
}

fn order(e: Entry) i128 {
    if (!e.online) return std.math.maxInt(i64) + @as(i128, 2);
    if (e.hoist_id != null) return e.hoist_rank;
    return std.math.maxInt(i64) + @as(i128, 1);
}

/// Ordena `entries` (grupo, depois nome) e devolve as linhas com cabeçalhos.
pub fn build(a: std.mem.Allocator, entries: []Entry) ![]Row {
    std.mem.sort(Entry, entries, {}, struct {
        fn lt(_: void, x: Entry, y: Entry) bool {
            const ox = order(x);
            const oy = order(y);
            if (ox != oy) return ox < oy;
            // mesmo rank em cargos diferentes: agrupa pelo id
            if (x.hoist_id != null and y.hoist_id != null and x.online and y.online) {
                const c = std.mem.order(u8, x.hoist_id.?, y.hoist_id.?);
                if (c != .eq) return c == .lt;
            }
            return std.ascii.lessThanIgnoreCase(x.name, y.name);
        }
    }.lt);
    var rows: std.ArrayList(Row) = .empty;
    var i: usize = 0;
    while (i < entries.len) {
        const g = groupOf(entries[i]);
        var j = i;
        while (j < entries.len and sameGroup(groupOf(entries[j]), g)) j += 1;
        try rows.append(a, .{ .header = .{ .group = g, .count = j - i } });
        var k = i;
        while (k < j) : (k += 1) try rows.append(a, .{ .member = k });
        i = j;
    }
    return rows.toOwnedSlice(a);
}

fn sameGroup(x: Group, y: Group) bool {
    return switch (x) {
        .role => |r| y == .role and std.mem.eql(u8, r, y.role),
        .online => y == .online,
        .offline => y == .offline,
    };
}

test "grupos por cargo com hoist, online e offline" {
    var es = [_]Entry{
        .{ .id = "1", .name = "zeca", .online = true },
        .{ .id = "2", .name = "ana", .online = true, .hoist_id = "MOD", .hoist_rank = 5 },
        .{ .id = "3", .name = "bia", .online = false, .hoist_id = "ADM", .hoist_rank = 1 },
        .{ .id = "4", .name = "caio", .online = true, .hoist_id = "ADM", .hoist_rank = 1 },
        .{ .id = "5", .name = "Beto", .online = true, .hoist_id = "MOD", .hoist_rank = 5 },
        .{ .id = "6", .name = "dani", .online = false },
    };
    const rows = try build(std.testing.allocator, &es);
    defer std.testing.allocator.free(rows);
    // ADM(1): caio | MOD(2): ana, Beto | online(1): zeca | offline(2): bia, dani
    try std.testing.expectEqual(@as(usize, 10), rows.len);
    try std.testing.expectEqualStrings("ADM", rows[0].header.group.role);
    try std.testing.expectEqual(@as(usize, 1), rows[0].header.count);
    try std.testing.expectEqualStrings("caio", es[rows[1].member].name);
    try std.testing.expectEqualStrings("MOD", rows[2].header.group.role);
    try std.testing.expectEqualStrings("ana", es[rows[3].member].name);
    try std.testing.expectEqualStrings("Beto", es[rows[4].member].name);
    try std.testing.expect(rows[5].header.group == .online);
    try std.testing.expect(rows[7].header.group == .offline);
    try std.testing.expectEqual(@as(usize, 2), rows[7].header.count);
    try std.testing.expectEqualStrings("bia", es[rows[8].member].name);
}

test "lista vazia" {
    var es = [_]Entry{};
    const rows = try build(std.testing.allocator, &es);
    defer std.testing.allocator.free(rows);
    try std.testing.expectEqual(@as(usize, 0), rows.len);
}
