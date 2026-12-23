//! Webcam (V4L2) como fonte de captura: o mesmo `capture.Source` da tela,
//! então o voice/screen.Publisher codifica e manda do mesmo jeito.
//!
//! O dispositivo é local (a nossa câmera, não dado remoto): o MJPEG é
//! decodificado aqui mesmo, com a libjpeg-turbo, com limite de tamanho.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const capture = @import("capture.zig");

pub const want_w = 1280;
pub const want_h = 720;
pub const fps = 30;

pub const Camera = struct {
    gpa: std.mem.Allocator,
    dev: *c.struct_toca_v4l2,
    tj: c.tjhandle,
    w: u32,
    h: u32,
    mjpeg: bool,
    raw: std.ArrayList(u8) = .empty,
    path: [32]u8 = undefined,
    path_len: usize = 0,

    /// Abre a 1ª câmera que funcionar (/dev/video0…15) ou `path`.
    pub fn open(gpa: std.mem.Allocator, path: ?[]const u8) !capture.Source {
        if (path) |p| return openPath(gpa, p);
        var buf: [32]u8 = undefined;
        for (0..16) |i| {
            const p = std.fmt.bufPrint(&buf, "/dev/video{d}", .{i}) catch unreachable;
            if (openPath(gpa, p)) |s| return s else |_| {}
        }
        return error.NoCamera;
    }

    fn openPath(gpa: std.mem.Allocator, p: []const u8) !capture.Source {
        var zbuf: [64]u8 = undefined;
        if (p.len >= zbuf.len) return error.NoCamera;
        const z = std.fmt.bufPrintSentinel(&zbuf, "{s}", .{p}, 0) catch return error.NoCamera;
        var w: u32 = 0;
        var h: u32 = 0;
        var mj: c_int = 0;
        const dev = c.toca_v4l2_open(z.ptr, want_w, want_h, fps, &w, &h, &mj) orelse return error.NoCamera;
        errdefer c.toca_v4l2_close(dev);
        const tj = c.tjInitDecompress() orelse return error.OutOfMemory;
        errdefer _ = c.tjDestroy(tj);
        const self = try gpa.create(Camera);
        self.* = .{ .gpa = gpa, .dev = dev, .tj = tj, .w = w, .h = h, .mjpeg = mj != 0 };
        const n = @min(p.len, self.path.len);
        @memcpy(self.path[0..n], p[0..n]);
        self.path_len = n;
        return .{ .ctx = self, .grabFn = grab, .deinitFn = deinit, .name = if (self.mjpeg) i18n.tr("câmera (MJPEG)") else i18n.tr("câmera (YUYV)") };
    }

    fn grab(ctx: *anyopaque, gpa: std.mem.Allocator, out: *capture.Owned) !bool {
        const self: *Camera = @ptrCast(@alignCast(ctx));
        if (self.raw.capacity == 0) try self.raw.ensureTotalCapacity(gpa, @as(usize, self.w) * self.h * 2);
        self.raw.items.len = self.raw.capacity;
        var len: usize = 0;
        switch (c.toca_v4l2_grab(self.dev, self.raw.items.ptr, self.raw.items.len, &len)) {
            1 => {},
            0 => return false,
            -2 => {
                try self.raw.ensureTotalCapacity(gpa, len);
                return false;
            },
            else => return error.CameraGone,
        }
        const data = self.raw.items[0..len];
        const dst = try out.set(gpa, self.w, self.h, self.w * 4);
        out.rgb = false;
        if (self.mjpeg) {
            self.decodeMjpeg(data, dst) catch return false; // quadro quebrado: pula
        } else {
            if (data.len < @as(usize, self.w) * self.h * 2) return false;
            if (c.SDL_ConvertPixels(@intCast(self.w), @intCast(self.h), c.SDL_PIXELFORMAT_YUY2, data.ptr, @intCast(self.w * 2), c.SDL_PIXELFORMAT_ARGB8888, dst.ptr, @intCast(self.w * 4)) != 0) return false;
        }
        return true;
    }

    fn decodeMjpeg(self: *Camera, data: []const u8, dst: []u8) !void {
        var w: c_int = 0;
        var h: c_int = 0;
        var sub: c_int = 0;
        var cs: c_int = 0;
        if (c.tjDecompressHeader3(self.tj, data.ptr, @intCast(data.len), &w, &h, &sub, &cs) != 0) return error.BadFrame;
        // o tamanho tem que ser o negociado (senão escreveria fora de `dst`)
        if (w != self.w or h != self.h) return error.BadFrame;
        // BGRX na memória = ARGB8888 do SDL, como a tela
        if (c.tjDecompress2(self.tj, data.ptr, @intCast(data.len), dst.ptr, w, @intCast(self.w * 4), h, c.TJPF_BGRX, c.TJFLAG_FASTDCT | c.TJFLAG_FASTUPSAMPLE) != 0) {
            // quadro com erro leve (comum em MJPEG de câmera): usa o que saiu
            if (c.tjGetErrorCode(self.tj) != c.TJERR_WARNING) return error.BadFrame;
        }
    }

    fn deinit(ctx: *anyopaque) void {
        const self: *Camera = @ptrCast(@alignCast(ctx));
        c.toca_v4l2_close(self.dev);
        _ = c.tjDestroy(self.tj);
        self.raw.deinit(self.gpa);
        self.gpa.destroy(self);
    }
};
