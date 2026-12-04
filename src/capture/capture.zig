//! Captura da tela para transmitir: interface comum a X11 (XShm) e Wayland
//! (portal ScreenCast + PipeWire). Só dados locais (a nossa tela), nada
//! remoto: não passa pelo helper isolado.
const std = @import("std");

/// Quadro capturado: 32 bits, ordem B, G, R, X na memória (ou R, G, B, X com `rgb`).
pub const Frame = struct {
    w: u32 = 0,
    h: u32 = 0,
    stride: u32 = 0,
    rgb: bool = false,
    data: []const u8 = &.{},
};

pub const Source = struct {
    ctx: *anyopaque,
    /// Copia o quadro mais recente para `out` (buffer do chamador, que
    /// cresce se precisar). false = nada novo ainda.
    grabFn: *const fn (*anyopaque, gpa: std.mem.Allocator, out: *Owned) anyerror!bool,
    deinitFn: *const fn (*anyopaque) void,
    name: []const u8,

    pub fn grab(s: Source, gpa: std.mem.Allocator, out: *Owned) !bool {
        return s.grabFn(s.ctx, gpa, out);
    }
    pub fn deinit(s: Source) void {
        s.deinitFn(s.ctx);
    }
};

/// Quadro com memória própria (reaproveitada entre capturas).
pub const Owned = struct {
    w: u32 = 0,
    h: u32 = 0,
    stride: u32 = 0,
    rgb: bool = false,
    buf: std.ArrayList(u8) = .empty,

    pub fn frame(o: *const Owned) Frame {
        return .{ .w = o.w, .h = o.h, .stride = o.stride, .rgb = o.rgb, .data = o.buf.items };
    }
    pub fn set(o: *Owned, gpa: std.mem.Allocator, w: u32, h: u32, stride: u32) ![]u8 {
        if (w == 0 or h == 0 or w > 16384 or h > 16384 or stride < w * 4) return error.BadFrame;
        try o.buf.resize(gpa, @as(usize, stride) * h);
        o.w = w;
        o.h = h;
        o.stride = stride;
        return o.buf.items;
    }
    pub fn deinit(o: *Owned, gpa: std.mem.Allocator) void {
        o.buf.deinit(gpa);
    }
};

/// Abre a captura certa para a sessão: portal no Wayland, XShm no X11.
/// Bloqueia (o portal espera a pessoa escolher): chame numa thread própria.
pub fn open(gpa: std.mem.Allocator, wayland: bool, cancel: ?*const std.atomic.Value(bool)) !Source {
    if (wayland) return @import("portal.zig").Portal.open(gpa, cancel);
    return @import("x11.zig").X11.open(gpa);
}
