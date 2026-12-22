//! Só no build debug: `TOCA_DEMO_VIDEO=1` faz a 1ª pessoa da call do canal
//! aberto "transmitir" um padrão de teste. O vídeo é codificado aqui (VP8) e
//! entra no mesmo voice/video.Stream de uma transmissão de verdade — fila,
//! helper isolado, buffer duplo, textura — para testar a tela da call contra
//! o servidor falso, que não tem LiveKit.
const std = @import("std");
const builtin = @import("builtin");
const vp8 = @import("../media/vp8.zig");
const Stream = @import("../voice/video.zig").Stream;

pub const enabled = builtin.mode == .debug;
/// três trilhas falsas: tela e câmera da 1ª pessoa, câmera da 2ª
pub const sids = [_][]const u8{ "TR_demo_tela", "TR_demo_cam1", "TR_demo_cam2" };

pub const Demo = struct {
    stream: *Stream,
    thread: std.Thread,
    stop: std.atomic.Value(bool) = .init(false),
    /// desloca o padrão de teste: cada trilha falsa fica diferente
    phase: u32 = 0,

    pub fn create(gpa: std.mem.Allocator, sid: []const u8, notify: @import("../voice/video.zig").Notify) !*Demo {
        const d = try gpa.create(Demo);
        errdefer gpa.destroy(d);
        const st = try Stream.create(gpa, sid, notify);
        d.* = .{ .stream = st, .thread = undefined, .phase = @as(u32, sid[sid.len - 1]) * 37 };
        d.thread = std.Thread.spawn(.{}, run, .{ d, gpa }) catch |e| {
            st.destroy();
            return e;
        };
        return d;
    }

    pub fn destroy(d: *Demo, gpa: std.mem.Allocator) void {
        d.stop.store(true, .release);
        d.thread.join();
        d.stream.destroy();
        gpa.destroy(d);
    }

    fn run(d: *Demo, gpa: std.mem.Allocator) void {
        var e: vp8.Encoder = .{ .w = 0, .h = 0 };
        e.init(1280, 720, 30, 1500) catch return;
        defer e.deinit();
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);
        var i: u32 = 0;
        while (!d.stop.load(.acquire)) : (i += 1) {
            e.testPattern(i + d.phase);
            e.encode(i % 90 == 0, &buf, gpa) catch return;
            if (buf.items.len > 0) d.stream.push(buf.items);
            var ts: std.c.timespec = .{ .sec = 0, .nsec = 33 * std.time.ns_per_ms };
            _ = std.c.nanosleep(&ts, null);
        }
    }
};
