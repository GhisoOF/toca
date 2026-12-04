//! Captura da tela inteira no X11 com MIT-SHM (XShmGetImage na janela raiz).
//! No Wayland (inclusive pelo XWayland) não serve: só enxergaria as janelas X.
const std = @import("std");
const c = @import("c");
const capture = @import("capture.zig");

pub const X11 = struct {
    gpa: std.mem.Allocator,
    dpy: *c.Display,
    root: c.Window,
    img: *c.XImage,
    shm: c.XShmSegmentInfo,
    w: u32,
    h: u32,

    pub fn open(gpa: std.mem.Allocator) !capture.Source {
        const dpy = c.XOpenDisplay(null) orelse return error.NoDisplay;
        errdefer _ = c.XCloseDisplay(dpy);
        if (c.XShmQueryExtension(dpy) == 0) return error.NoShm;
        const scr = c.XDefaultScreen(dpy);
        const root = c.XRootWindow(dpy, scr);
        var attrs: c.XWindowAttributes = undefined;
        if (c.XGetWindowAttributes(dpy, root, &attrs) == 0) return error.NoRoot;
        const self = try gpa.create(X11);
        errdefer gpa.destroy(self);
        self.* = .{ .gpa = gpa, .dpy = dpy, .root = root, .img = undefined, .shm = std.mem.zeroes(c.XShmSegmentInfo), .w = @intCast(attrs.width), .h = @intCast(attrs.height) };
        const img = c.XShmCreateImage(dpy, c.XDefaultVisual(dpy, scr), @intCast(c.XDefaultDepth(dpy, scr)), c.ZPixmap, null, &self.shm, self.w, self.h) orelse return error.ShmImage;
        if (img.*.bits_per_pixel != 32) return error.UnsupportedDepth;
        // segmento só nosso (0600) e marcado para sumir quando os dois soltarem
        const size: usize = @as(usize, @intCast(img.*.bytes_per_line)) * self.h;
        self.shm.shmid = c.shmget(c.IPC_PRIVATE, size, c.IPC_CREAT | 0o600);
        if (self.shm.shmid < 0) return error.Shm;
        const addr = c.shmat(self.shm.shmid, null, 0);
        if (@intFromPtr(addr) == std.math.maxInt(usize)) return error.Shm;
        self.shm.shmaddr = @ptrCast(addr);
        img.*.data = @ptrCast(addr);
        self.shm.readOnly = 0;
        if (c.XShmAttach(dpy, &self.shm) == 0) return error.ShmAttach;
        _ = c.XSync(dpy, 0);
        _ = c.shmctl(self.shm.shmid, c.IPC_RMID, null);
        self.img = img;
        return .{ .ctx = self, .grabFn = grab, .deinitFn = deinit, .name = "X11" };
    }

    fn grab(ctx: *anyopaque, gpa: std.mem.Allocator, out: *capture.Owned) !bool {
        const self: *X11 = @ptrCast(@alignCast(ctx));
        if (c.XShmGetImage(self.dpy, self.root, self.img, 0, 0, c.XAllPlanes()) == 0) return error.Grab;
        const stride: u32 = @intCast(self.img.*.bytes_per_line);
        const dst = try out.set(gpa, self.w, self.h, stride);
        const src: [*]const u8 = @ptrCast(self.img.*.data);
        @memcpy(dst, src[0..dst.len]);
        return true;
    }

    fn deinit(ctx: *anyopaque) void {
        const self: *X11 = @ptrCast(@alignCast(ctx));
        _ = c.XShmDetach(self.dpy, &self.shm);
        _ = c.shmdt(self.shm.shmaddr);
        self.img.*.data = null;
        // XDestroyImage é macro (chama f.destroy_image): o translate-c não traduz
        if (self.img.*.f.destroy_image) |f| _ = f(self.img);
        _ = c.XCloseDisplay(self.dpy);
        self.gpa.destroy(self);
    }
};
