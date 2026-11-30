//! Fila MPSC/MPMC simples protegida por mutex, com espera opcional.
const std = @import("std");
const Io = std.Io;

pub fn Queue(comptime T: type) type {
    return struct {
        io: Io,
        gpa: std.mem.Allocator,
        mutex: Io.Mutex = .init,
        cond: Io.Condition = .init,
        items: std.ArrayList(T) = .empty,
        head: usize = 0,
        closed: bool = false,
        /// Limite de itens (proteção contra crescimento sem fim).
        max: usize = 100_000,

        const Self = @This();

        pub fn init(gpa: std.mem.Allocator, io: Io) Self {
            return .{ .gpa = gpa, .io = io };
        }

        pub fn deinit(self: *Self) void {
            self.items.deinit(self.gpa);
        }

        pub fn push(self: *Self, item: T) !void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.closed) return error.Closed;
            if (self.items.items.len - self.head >= self.max) return error.QueueFull;
            if (self.head > 0 and self.head == self.items.items.len) {
                self.items.clearRetainingCapacity();
                self.head = 0;
            }
            try self.items.append(self.gpa, item);
            self.cond.signal(self.io);
        }

        pub fn tryPop(self: *Self) ?T {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            return self.popLocked();
        }

        fn popLocked(self: *Self) ?T {
            if (self.head >= self.items.items.len) return null;
            const v = self.items.items[self.head];
            self.head += 1;
            if (self.head == self.items.items.len) {
                self.items.clearRetainingCapacity();
                self.head = 0;
            }
            return v;
        }

        /// Bloqueia até ter item ou a fila ser fechada (null).
        pub fn pop(self: *Self) ?T {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            while (true) {
                if (self.popLocked()) |v| return v;
                if (self.closed) return null;
                self.cond.waitUncancelable(self.io, &self.mutex);
            }
        }

        pub fn close(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.closed = true;
            self.cond.broadcast(self.io);
        }
    };
}

test "fila" {
    var q = Queue(u32).init(std.testing.allocator, std.testing.io);
    defer q.deinit();
    try q.push(1);
    try q.push(2);
    try std.testing.expectEqual(@as(?u32, 1), q.tryPop());
    try std.testing.expectEqual(@as(?u32, 2), q.pop());
    try std.testing.expectEqual(@as(?u32, null), q.tryPop());
    q.close();
    try std.testing.expectEqual(@as(?u32, null), q.pop());
}
