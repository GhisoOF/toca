//! Protobuf mínimo (só o necessário para a sinalização do LiveKit).
const std = @import("std");

pub const Wire = enum(u3) { varint = 0, i64 = 1, len = 2, i32 = 5, _ };

pub const Writer = struct {
    a: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,

    pub fn init(a: std.mem.Allocator) Writer {
        return .{ .a = a };
    }

    fn varint(self: *Writer, v0: u64) !void {
        var v = v0;
        while (v >= 0x80) {
            try self.buf.append(self.a, @as(u8, @truncate(v)) | 0x80);
            v >>= 7;
        }
        try self.buf.append(self.a, @truncate(v));
    }
    fn tag(self: *Writer, field: u32, w: Wire) !void {
        try self.varint((@as(u64, field) << 3) | @intFromEnum(w));
    }
    pub fn uint(self: *Writer, field: u32, v: u64) !void {
        if (v == 0) return;
        try self.tag(field, .varint);
        try self.varint(v);
    }
    pub fn int(self: *Writer, field: u32, v: i64) !void {
        try self.uint(field, @bitCast(v));
    }
    pub fn boolean(self: *Writer, field: u32, v: bool) !void {
        try self.uint(field, @intFromBool(v));
    }
    pub fn bytes(self: *Writer, field: u32, v: []const u8) !void {
        try self.tag(field, .len);
        try self.varint(v.len);
        try self.buf.appendSlice(self.a, v);
    }
    pub fn string(self: *Writer, field: u32, v: []const u8) !void {
        if (v.len == 0) return;
        try self.bytes(field, v);
    }
    /// Escreve uma submensagem já codificada.
    pub fn message(self: *Writer, field: u32, sub: *const Writer) !void {
        try self.bytes(field, sub.buf.items);
    }
    pub fn slice(self: *const Writer) []const u8 {
        return self.buf.items;
    }
};

pub const Field = struct {
    num: u32,
    wire: Wire,
    int: u64 = 0,
    data: []const u8 = &.{},

    pub fn asString(f: Field) []const u8 {
        return if (f.wire == .len) f.data else "";
    }
    pub fn asBool(f: Field) bool {
        return f.wire == .varint and f.int != 0;
    }
    pub fn asF32(f: Field) f32 {
        return if (f.wire == .i32) @bitCast(@as(u32, @truncate(f.int))) else 0;
    }
};

pub const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    pub const Error = error{Malformed};

    fn varint(self: *Reader) Error!u64 {
        var v: u64 = 0;
        var shift: u7 = 0;
        while (true) {
            if (self.pos >= self.data.len or shift > 63) return error.Malformed;
            const b = self.data[self.pos];
            self.pos += 1;
            v |= @as(u64, b & 0x7f) << @intCast(shift);
            if (b & 0x80 == 0) return v;
            shift += 7;
        }
    }

    pub fn next(self: *Reader) Error!?Field {
        if (self.pos >= self.data.len) return null;
        const key = try self.varint();
        const num: u32 = @intCast(key >> 3);
        const wire: Wire = @enumFromInt(@as(u3, @truncate(key)));
        switch (wire) {
            .varint => return .{ .num = num, .wire = wire, .int = try self.varint() },
            .i64 => {
                if (self.pos + 8 > self.data.len) return error.Malformed;
                const v = std.mem.readInt(u64, self.data[self.pos..][0..8], .little);
                self.pos += 8;
                return .{ .num = num, .wire = wire, .int = v };
            },
            .i32 => {
                if (self.pos + 4 > self.data.len) return error.Malformed;
                const v = std.mem.readInt(u32, self.data[self.pos..][0..4], .little);
                self.pos += 4;
                return .{ .num = num, .wire = wire, .int = v };
            },
            .len => {
                const n = try self.varint();
                if (n > self.data.len - self.pos) return error.Malformed;
                const d = self.data[self.pos..][0..@intCast(n)];
                self.pos += @intCast(n);
                return .{ .num = num, .wire = wire, .data = d };
            },
            _ => return error.Malformed,
        }
    }
};

test "roundtrip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var sub = Writer.init(arena.allocator());
    try sub.string(1, "offer");
    try sub.string(2, "v=0");
    try sub.uint(3, 300);
    var w = Writer.init(arena.allocator());
    try w.message(1, &sub);
    try w.int(14, 1234567);
    var r: Reader = .{ .data = w.slice() };
    const f1 = (try r.next()).?;
    try std.testing.expectEqual(@as(u32, 1), f1.num);
    var rs: Reader = .{ .data = f1.data };
    try std.testing.expectEqualStrings("offer", (try rs.next()).?.asString());
    try std.testing.expectEqualStrings("v=0", (try rs.next()).?.asString());
    try std.testing.expectEqual(@as(u64, 300), (try rs.next()).?.int);
    try std.testing.expectEqual(@as(u64, 1234567), (try r.next()).?.int);
    try std.testing.expect((try r.next()) == null);
    // malformado não estoura
    var bad: Reader = .{ .data = &.{ 0x0a, 0xff, 0xff } };
    try std.testing.expectError(error.Malformed, bad.next());
}
