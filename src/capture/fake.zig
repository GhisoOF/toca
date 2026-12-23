//! Câmera sintética para testes (só no build de debug, com TOCA_FAKE_CAMERA):
//! faixas coloridas que andam e um quadrado que quica, 640×480 a cada grab.
//! Serve para testar a publicação da câmera sem ligar a webcam de ninguém.
const std = @import("std");
const i18n = @import("../i18n.zig");
const capture = @import("capture.zig");

pub const enabled = @import("builtin").mode == .debug;

pub const Fake = struct {
    gpa: std.mem.Allocator,
    t: u32 = 0,

    const w = 640;
    const h = 480;

    pub fn open(gpa: std.mem.Allocator) !capture.Source {
        const self = try gpa.create(Fake);
        self.* = .{ .gpa = gpa };
        return .{ .ctx = self, .grabFn = grab, .deinitFn = deinit, .name = i18n.tr("câmera de teste") };
    }

    fn grab(ctx: *anyopaque, gpa: std.mem.Allocator, out: *capture.Owned) !bool {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        const px = try out.set(gpa, w, h, w * 4);
        out.rgb = false;
        self.t +%= 1;
        const t = self.t;
        const bx = @mod(@as(i64, t) * 7, w - 80);
        const by = @mod(@as(i64, t) * 5, h - 80);
        for (0..h) |y| for (0..w) |x| {
            const o = (y * w + x) * 4;
            const inside = @as(i64, @intCast(x)) >= bx and @as(i64, @intCast(x)) < bx + 80 and @as(i64, @intCast(y)) >= by and @as(i64, @intCast(y)) < by + 80;
            // BGRX
            px[o] = if (inside) 255 else @truncate((x + t * 3) & 0xff);
            px[o + 1] = if (inside) 255 else @truncate((y + t * 2) & 0xff);
            px[o + 2] = if (inside) 255 else @truncate((x + y) & 0xff);
            px[o + 3] = 255;
        };
        return true;
    }

    fn deinit(ctx: *anyopaque) void {
        const self: *Fake = @ptrCast(@alignCast(ctx));
        self.gpa.destroy(self);
    }
};
