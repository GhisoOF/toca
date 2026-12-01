//! LRU com orçamento em bytes (cache de imagens decodificadas/texturas).
//! Chaves são copiadas; ao remover, chama `Ctx.free(valor)`. Poucas centenas
//! de entradas: busca do mais antigo é linear, sem lista ligada.
const std = @import("std");

pub fn Lru(comptime V: type, comptime Ctx: type) type {
    return struct {
        const Self = @This();
        const Slot = struct { value: V, cost: usize, tick: u64 };

        gpa: std.mem.Allocator,
        ctx: Ctx,
        budget: usize,
        used: usize = 0,
        tick: u64 = 0,
        map: std.StringHashMapUnmanaged(Slot) = .empty,

        pub fn init(gpa: std.mem.Allocator, ctx: Ctx, budget: usize) Self {
            return .{ .gpa = gpa, .ctx = ctx, .budget = budget };
        }

        pub fn deinit(self: *Self) void {
            var it = self.map.iterator();
            while (it.next()) |e| {
                self.ctx.free(e.value_ptr.value);
                self.gpa.free(e.key_ptr.*);
            }
            self.map.deinit(self.gpa);
        }

        /// Valor e marca como usado agora.
        pub fn get(self: *Self, key: []const u8) ?V {
            const s = self.map.getPtr(key) orelse return null;
            self.tick += 1;
            s.tick = self.tick;
            return s.value;
        }

        pub fn contains(self: *const Self, key: []const u8) bool {
            return self.map.contains(key);
        }

        /// Insere (substitui se já existe) e remove os mais antigos até caber.
        /// Um item maior que o orçamento inteiro é recusado (e liberado).
        pub fn put(self: *Self, key: []const u8, value: V, cost: usize) !void {
            if (cost > self.budget) {
                self.ctx.free(value);
                return error.TooLarge;
            }
            self.remove(key);
            while (self.used + cost > self.budget) if (!self.evictOldest()) break;
            const k = try self.gpa.dupe(u8, key);
            errdefer self.gpa.free(k);
            self.tick += 1;
            try self.map.put(self.gpa, k, .{ .value = value, .cost = cost, .tick = self.tick });
            self.used += cost;
        }

        pub fn remove(self: *Self, key: []const u8) void {
            const kv = self.map.fetchRemove(key) orelse return;
            self.used -= kv.value.cost;
            self.ctx.free(kv.value.value);
            self.gpa.free(kv.key);
        }

        fn evictOldest(self: *Self) bool {
            var oldest: ?[]const u8 = null;
            var t: u64 = std.math.maxInt(u64);
            var it = self.map.iterator();
            while (it.next()) |e| if (e.value_ptr.tick < t) {
                t = e.value_ptr.tick;
                oldest = e.key_ptr.*;
            };
            const k = oldest orelse return false;
            self.remove(k);
            return true;
        }
    };
}

test "LRU por orçamento" {
    const Ctx = struct {
        freed: *usize,
        pub fn free(c: @This(), _: u32) void {
            c.freed.* += 1;
        }
    };
    var freed: usize = 0;
    var l = Lru(u32, Ctx).init(std.testing.allocator, .{ .freed = &freed }, 100);
    defer l.deinit();
    try l.put("a", 1, 40);
    try l.put("b", 2, 40);
    _ = l.get("a"); // "b" vira o mais antigo
    try l.put("c", 3, 40); // estoura: sai "b"
    try std.testing.expect(l.contains("a"));
    try std.testing.expect(!l.contains("b"));
    try std.testing.expectEqual(@as(usize, 80), l.used);
    try std.testing.expectEqual(@as(usize, 1), freed);
    try std.testing.expectError(error.TooLarge, l.put("d", 4, 101));
    try std.testing.expectEqual(@as(usize, 2), freed);
    try l.put("a", 9, 10); // substitui
    try std.testing.expectEqual(@as(u32, 9), l.get("a").?);
    try std.testing.expectEqual(@as(usize, 50), l.used);
}
