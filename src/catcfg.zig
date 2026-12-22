//! Configuração própria de cada categoria de canais: regras por cargo,
//! maduro e modo lento. O Stoat não tem permissão de categoria, então ela
//! fica guardada no toca (`~/.config/toca/categorias.json`, 0600) e é gravada
//! nos canais quando a pessoa manda aplicar — ou sozinha, quando um canal
//! entra na categoria.
const std = @import("std");
const Io = std.Io;
const model = @import("net/model.zig");
const paths = @import("util/paths.zig");

pub const file_name = "categorias.json";
const max_bytes = 512 * 1024;

/// `roles`: só os cargos com regra (o resto herda). null = não mexer.
pub const Stored = struct {
    id: []const u8 = "",
    default: model.Override = .{},
    roles: []const model.RolePerm = &.{},
    nsfw: ?bool = null,
    slowmode: ?u32 = null,

    /// Regra guardada para o cargo (sem regra = herda).
    pub fn role(s: *const Stored, id: []const u8) model.Override {
        for (s.roles) |r| if (std.mem.eql(u8, r.id, id)) return .{ .a = r.a, .d = r.d };
        return .{};
    }
};

const File = struct { categorias: []const Stored = &.{} };

pub fn decode(arena: std.mem.Allocator, bytes: []const u8) []const Stored {
    const f = std.json.parseFromSliceLeaky(File, arena, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return &.{};
    return f.categorias;
}

/// Lista com `cfg` no lugar da entrada de mesmo id (ou no fim).
pub fn upsert(arena: std.mem.Allocator, list: []const Stored, cfg: Stored) ![]const Stored {
    var out: std.ArrayList(Stored) = .empty;
    var found = false;
    for (list) |x| {
        if (std.mem.eql(u8, x.id, cfg.id)) {
            found = true;
            try out.append(arena, cfg);
        } else try out.append(arena, x);
    }
    if (!found) try out.append(arena, cfg);
    return out.items;
}

pub fn encode(arena: std.mem.Allocator, list: []const Stored) ![]u8 {
    return std.json.Stringify.valueAlloc(arena, File{ .categorias = list }, .{ .whitespace = .indent_2 });
}

fn readAll(arena: std.mem.Allocator, io: Io, p: *const paths.Paths) []const Stored {
    const path = std.fs.path.join(arena, &.{ p.config, file_name }) catch return &.{};
    const data = paths.readLimited(io, arena, path, max_bytes) catch return &.{};
    return decode(arena, data);
}

/// Configuração guardada da categoria (null = nunca foi configurada).
pub fn load(arena: std.mem.Allocator, io: Io, p: *const paths.Paths, cat_id: []const u8) ?Stored {
    for (readAll(arena, io, p)) |x| if (std.mem.eql(u8, x.id, cat_id)) return x;
    return null;
}

pub fn save(arena: std.mem.Allocator, io: Io, p: *const paths.Paths, cfg: Stored) !void {
    const list = try upsert(arena, readAll(arena, io, p), cfg);
    try paths.writePrivate(io, p.config, file_name, try encode(arena, list));
}

test "guarda e relê a configuração de cada categoria" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list: []const Stored = &.{};
    list = try upsert(a, list, .{ .id = "C1", .default = .{ .d = 1 << 22 }, .roles = &.{.{ .id = "R1", .a = 1 << 22 }}, .nsfw = true });
    list = try upsert(a, list, .{ .id = "C2", .slowmode = 30 });
    // regravar a mesma categoria substitui, não duplica
    list = try upsert(a, list, .{ .id = "C1", .default = .{ .d = 1 << 20 }, .roles = &.{.{ .id = "R1", .a = 1 << 22 }} });
    const back = decode(a, try encode(a, list));
    try std.testing.expectEqual(@as(usize, 2), back.len);
    try std.testing.expectEqual(@as(u64, 1 << 20), back[0].default.d);
    try std.testing.expectEqual(@as(u64, 1 << 22), back[0].role("R1").a);
    try std.testing.expectEqual(@as(u64, 0), back[0].role("outro").a);
    try std.testing.expect(back[0].nsfw == null);
    try std.testing.expectEqual(@as(u32, 30), back[1].slowmode.?);
    // arquivo estragado: começa vazio em vez de falhar
    try std.testing.expectEqual(@as(usize, 0), decode(a, "{não é json").len);
}
