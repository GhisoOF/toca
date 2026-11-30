//! Cópia profunda / liberação genérica de structs de dados (strings, slices,
//! opcionais e structs aninhadas). Usado para mover dados de um arena de
//! parsing JSON para memória própria do store.
const std = @import("std");

pub fn clone(gpa: std.mem.Allocator, comptime T: type, v: T) std.mem.Allocator.Error!T {
    switch (@typeInfo(T)) {
        .bool, .int, .float, .@"enum", .void => return v,
        .optional => |o| return if (v) |x| try clone(gpa, o.child, x) else null,
        .pointer => |p| {
            if (p.size != .slice) @compileError("deep.clone: só slices: " ++ @typeName(T));
            if (p.child == u8) return try gpa.dupe(u8, v);
            const out = try gpa.alloc(p.child, v.len);
            for (v, 0..) |item, i| out[i] = try clone(gpa, p.child, item);
            return out;
        },
        .array => |a| {
            var out: T = undefined;
            for (v, 0..) |item, i| out[i] = try clone(gpa, a.child, item);
            return out;
        },
        .@"struct" => |s| {
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, FT| {
                @field(out, name) = try clone(gpa, FT, @field(v, name));
            }
            return out;
        },
        else => @compileError("deep.clone: tipo não suportado: " ++ @typeName(T)),
    }
}

pub fn free(gpa: std.mem.Allocator, comptime T: type, v: T) void {
    switch (@typeInfo(T)) {
        .bool, .int, .float, .@"enum", .void => {},
        .optional => |o| if (v) |x| free(gpa, o.child, x),
        .pointer => |p| {
            if (p.child != u8) for (v) |item| free(gpa, p.child, item);
            gpa.free(v);
        },
        .array => |a| for (v) |item| free(gpa, a.child, item),
        .@"struct" => |s| {
            inline for (s.field_names, s.field_types) |name, FT| free(gpa, FT, @field(v, name));
        },
        else => @compileError("deep.free: tipo não suportado: " ++ @typeName(T)),
    }
}

/// Substitui `dst` por uma cópia de `src`, liberando o valor antigo.
pub fn replace(gpa: std.mem.Allocator, comptime T: type, dst: *T, src: T) !void {
    const n = try clone(gpa, T, src);
    free(gpa, T, dst.*);
    dst.* = n;
}

test "clone/free sem vazamento" {
    const S = struct {
        a: []const u8,
        b: ?[]const u8 = null,
        c: []const []const u8,
        d: ?struct { x: []const u8, n: u32 } = null,
        e: bool = false,
    };
    const gpa = std.testing.allocator;
    const v: S = .{ .a = "oi", .b = "x", .c = &.{ "1", "2" }, .d = .{ .x = "y", .n = 3 } };
    var c = try clone(gpa, S, v);
    try replace(gpa, []const u8, &c.a, "tchau");
    try std.testing.expectEqualStrings("tchau", c.a);
    try std.testing.expectEqualStrings("2", c.c[1]);
    free(gpa, S, c);
}
