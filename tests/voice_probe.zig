//! Teste de voz ponta a ponta contra um livekit-server local:
//! A publica um tom de 440 Hz, B só escuta e mede o nível recebido.
//! uso: voice_probe <ws://url> <token_A> <token_B>
const std = @import("std");
const toca = @import("toca");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4) return error.Usage;
    const gpa = init.gpa;
    const a = try toca.voice.Session.create(gpa, init.io, null, args[1], args[2], .{ .muted = false, .audio = .synthetic, .quiet = true });
    defer a.destroy();
    const b = try toca.voice.Session.create(gpa, init.io, null, args[1], args[3], .{ .muted = true, .audio = .synthetic, .quiet = true });
    defer b.destroy();
    var best: f32 = 0;
    var i: usize = 0;
    while (i < 60) : (i += 1) {
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 250_000_000 };
        _ = std.c.nanosleep(&ts, null);
        const lvl = b.outLevel();
        best = @max(best, lvl);
        std.debug.print("t={d:.2}s  A publicado={}  B conectado={}  nível em B={d:.3}\n", .{ @as(f32, @floatFromInt(i)) * 0.25, a.published.load(.acquire), b.connected.load(.acquire), lvl });
        if (best > 0.1 and i > 8) break;
    }
    if (best > 0.1) {
        std.debug.print("OK: áudio de A chegou em B (pico RMS {d:.3})\n", .{best});
    } else {
        std.debug.print("FALHOU: B não recebeu áudio\n", .{});
        std.process.exit(1);
    }
}
