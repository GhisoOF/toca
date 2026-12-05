//! Transmitir a tela: captura (capture/*.zig) → 720p30 VP8 → trilha da
//! libdatachannel (packetizer VP8). Uma thread própria a 30 quadros/s.
//!
//! Redimensionar e converter para I420 é com o SDL (C otimizado, rápido até
//! no build debug): SDL_SoftStretchLinear + SDL_ConvertPixels. Sem aumentar:
//! uma tela menor que 1280×720 vai no tamanho dela. A proporção é mantida
//! (faixas pretas se a fonte mudar de formato no meio).
const std = @import("std");
const c = @import("c");
const vp8 = @import("../media/vp8.zig");
const capture = @import("../capture/capture.zig");
const sys = @import("../util/sys.zig");
const video = @import("video.zig");

const log = std.log.scoped(.tela);

pub const max_w = 1280;
pub const max_h = 720;
pub const fps = 30;
/// tela parada: repete o último quadro a cada 1 s
const repeat_us = 1_000_000;
/// ScreenSharePresets.h720fps30 do livekit-client
pub const kbps = 2000;
/// VideoPresets.h720 do livekit-client (câmera)
pub const camera_kbps = 1700;

/// Tamanho codificado: cabe em 1280×720, mesma proporção, par, sem aumentar.
pub fn fit(sw: u32, sh: u32) [2]u16 {
    if (sw == 0 or sh == 0) return .{ 0, 0 };
    const sx = @as(f64, max_w) / @as(f64, @floatFromInt(sw));
    const sy = @as(f64, max_h) / @as(f64, @floatFromInt(sh));
    const s = @min(1.0, @min(sx, sy));
    const w: u32 = @intFromFloat(@floor(@as(f64, @floatFromInt(sw)) * s));
    const h: u32 = @intFromFloat(@floor(@as(f64, @floatFromInt(sh)) * s));
    return .{ @intCast(@max(2, w & ~@as(u32, 1))), @intCast(@max(2, h & ~@as(u32, 1))) };
}

pub const Publisher = struct {
    gpa: std.mem.Allocator,
    src: capture.Source,
    /// trilha na libdatachannel (a sessão liga quando cria; -1 = ainda não)
    tr: std.atomic.Value(c_int) = .init(-1),
    stop: std.atomic.Value(bool) = .init(false),
    force_key: std.atomic.Value(bool) = .init(true),
    thread: ?std.Thread = null,
    /// tamanho que vai ser codificado (o 1º quadro decide)
    enc_w: std.atomic.Value(u16) = .init(0),
    enc_h: std.atomic.Value(u16) = .init(0),
    sent: std.atomic.Value(u32) = .init(0),
    /// quadros novos vindos da captura — diagnóstico
    captured: std.atomic.Value(u32) = .init(0),
    /// codificados (enviados ou não) — diagnóstico
    encoded: std.atomic.Value(u32) = .init(0),
    enc_bytes: std.atomic.Value(u64) = .init(0),
    bytes: std.atomic.Value(u64) = .init(0),
    keyframes: std.atomic.Value(u32) = .init(0),
    /// a captura falhou de vez (o app mostra e para)
    failed: std.atomic.Value(bool) = .init(false),
    /// prévia para a própria tela da call (só copia quando o app liga)
    preview: video.Preview = .{},
    preview_on: std.atomic.Value(bool) = .init(false),
    /// fonte é a câmera: codificação normal (não a de conteúdo de tela)
    camera: bool = false,

    pub fn create(gpa: std.mem.Allocator, src: capture.Source, camera: bool) !*Publisher {
        const p = try gpa.create(Publisher);
        p.* = .{ .gpa = gpa, .src = src, .camera = camera };
        p.thread = std.Thread.spawn(.{}, run, .{p}) catch |e| {
            gpa.destroy(p);
            return e;
        };
        return p;
    }

    /// Para a thread e fecha a captura. A trilha é da sessão.
    pub fn destroy(p: *Publisher) void {
        p.stop.store(true, .release);
        if (p.thread) |t| t.join();
        p.src.deinit();
        p.preview.deinit(p.gpa);
        p.gpa.destroy(p);
    }

    /// PLI do servidor: o próximo quadro sai como quadro-chave.
    pub fn requestKeyframe(p: *Publisher) void {
        p.force_key.store(true, .release);
    }

    fn sleepUntil(deadline_us: i64) void {
        const left = deadline_us - sys.monoUs();
        if (left <= 0) return;
        var ts: std.c.timespec = .{ .sec = @intCast(@divTrunc(left, 1_000_000)), .nsec = @intCast(@mod(left, 1_000_000) * 1000) };
        _ = std.c.nanosleep(&ts, null);
    }

    fn run(p: *Publisher) void {
        p.loop() catch |e| {
            log.warn("transmissão parou: {s}", .{@errorName(e)});
            p.failed.store(true, .release);
        };
    }

    fn loop(p: *Publisher) !void {
        const a = p.gpa;
        var frame: capture.Owned = .{};
        defer frame.deinit(a);
        var enc: vp8.Encoder = .{ .w = 0, .h = 0, .threads = 4, .screen = !p.camera };
        var have_enc = false;
        defer if (have_enc) enc.deinit();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        var dst: ?*c.SDL_Surface = null;
        defer if (dst) |d| c.SDL_FreeSurface(d);
        var yuv: std.ArrayList(u8) = .empty;
        defer yuv.deinit(a);
        const t0 = sys.monoUs();
        var next = t0;
        var fails: u32 = 0;
        var last_enc = t0;
        while (!p.stop.load(.acquire)) {
            next += 1_000_000 / fps;
            sleepUntil(next);
            if (sys.monoUs() - next > 500_000) next = sys.monoUs(); // atrasou muito: não tenta "recuperar"
            const got = p.src.grab(a, &frame) catch |e| {
                fails += 1;
                if (fails > 60) return e; // ~2 s seguidos sem conseguir capturar
                continue;
            };
            fails = 0;
            if (got and frame.w != 0) {
                _ = p.captured.fetchAdd(1, .monotonic);
            } else {
                // Sem quadro novo: no Wayland o compositor só manda quando a
                // tela muda. Repete o último (que continua na imagem do
                // codificador) se alguém pediu quadro-chave e, fora isso, 1×/s,
                // para quem entrar assistindo uma tela parada não ficar no preto.
                if (!have_enc) continue;
                const pli = p.tr.load(.acquire) >= 0 and p.force_key.load(.acquire);
                if (!pli and sys.monoUs() - last_enc < repeat_us) continue;
            }
            if (got and frame.w != 0 and !have_enc) {
                const wh = fit(frame.w, frame.h);
                try enc.init(wh[0], wh[1], fps, if (p.camera) camera_kbps else kbps);
                have_enc = true;
                p.enc_w.store(wh[0], .release);
                p.enc_h.store(wh[1], .release);
                dst = c.SDL_CreateRGBSurfaceWithFormat(0, wh[0], wh[1], 32, c.SDL_PIXELFORMAT_ARGB8888) orelse return error.Surface;
                try yuv.resize(a, vp8.i420Len(wh[0], wh[1]));
                log.debug("transmitindo {s} {d}×{d} → {d}×{d}", .{ p.src.name, frame.w, frame.h, wh[0], wh[1] });
            }
            if (got and frame.w != 0) {
                try p.convert(&frame, dst.?, yuv.items, &enc);
                if (p.preview_on.load(.acquire)) p.preview.put(a, yuv.items, enc.w, enc.h);
            }
            last_enc = sys.monoUs();
            const key = p.force_key.swap(false, .acq_rel);
            try enc.encode(key, &out, a);
            if (out.items.len == 0) continue;
            _ = p.encoded.fetchAdd(1, .monotonic);
            _ = p.enc_bytes.fetchAdd(out.items.len, .monotonic);
            const tr = p.tr.load(.acquire);
            if (tr < 0 or !c.rtcIsOpen(tr)) {
                p.force_key.store(true, .release); // quem chegar agora precisa de um quadro-chave
                continue;
            }
            const ts: u32 = @truncate(@as(u64, @intCast(sys.monoUs() - t0)) * 90 / 1000);
            _ = c.rtcSetTrackRtpTimestamp(tr, ts);
            if (c.rtcSendMessage(tr, out.items.ptr, @intCast(out.items.len)) >= 0) {
                _ = p.sent.fetchAdd(1, .monotonic);
                _ = p.bytes.fetchAdd(out.items.len, .monotonic);
                if (key) _ = p.keyframes.fetchAdd(1, .monotonic);
            }
        }
    }

    /// BGRX da captura → (encaixa no tamanho do codificador) → I420 nos planos do vpx.
    fn convert(p: *Publisher, f: *const capture.Owned, dst: *c.SDL_Surface, yuv: []u8, enc: *vp8.Encoder) !void {
        _ = p;
        // BGRX na memória = ARGB8888 do SDL (little-endian); RGBX = ABGR8888
        const fmt: u32 = if (f.rgb) c.SDL_PIXELFORMAT_ABGR8888 else c.SDL_PIXELFORMAT_ARGB8888;
        const src = c.SDL_CreateRGBSurfaceWithFormatFrom(@constCast(f.buf.items.ptr), @intCast(f.w), @intCast(f.h), 32, @intCast(f.stride), fmt) orelse return error.Surface;
        defer c.SDL_FreeSurface(src);
        // retângulo de destino com a proporção da fonte (faixas pretas no resto)
        const ew: f64 = @floatFromInt(enc.w);
        const eh: f64 = @floatFromInt(enc.h);
        const s = @min(ew / @as(f64, @floatFromInt(f.w)), eh / @as(f64, @floatFromInt(f.h)));
        var r: c.SDL_Rect = .{ .x = 0, .y = 0, .w = @intFromFloat(@as(f64, @floatFromInt(f.w)) * s), .h = @intFromFloat(@as(f64, @floatFromInt(f.h)) * s) };
        r.w = @max(1, @min(r.w, enc.w));
        r.h = @max(1, @min(r.h, enc.h));
        r.x = @divTrunc(@as(c_int, enc.w) - r.w, 2);
        r.y = @divTrunc(@as(c_int, enc.h) - r.h, 2);
        if (r.w != enc.w or r.h != enc.h) _ = c.SDL_FillRect(dst, null, 0xff000000);
        if (f.w == enc.w and f.h == enc.h and !f.rgb) {
            _ = c.SDL_BlitSurface(src, null, dst, null);
        } else if (c.SDL_SoftStretchLinear(src, null, dst, &r) != 0) {
            // sem a versão linear (formatos estranhos): vizinho mais próximo
            if (c.SDL_SoftStretch(src, null, dst, &r) != 0) return error.Stretch;
        }
        if (c.SDL_ConvertPixels(enc.w, enc.h, c.SDL_PIXELFORMAT_ARGB8888, dst.pixels, dst.pitch, c.SDL_PIXELFORMAT_IYUV, yuv.ptr, enc.w) != 0) return error.Convert;
        // I420 compacto → planos do vpx (com stride próprio)
        const w: usize = enc.w;
        const h: usize = enc.h;
        const cw = (w + 1) / 2;
        const ch = (h + 1) / 2;
        var o: usize = 0;
        for (0..3) |pl| {
            const plane = enc.plane(pl);
            const pw = if (pl == 0) w else cw;
            const ph = if (pl == 0) h else ch;
            for (0..ph) |y| {
                @memcpy(plane.data[y * plane.stride ..][0..pw], yuv[o .. o + pw]);
                o += pw;
            }
        }
    }
};

test "tamanho codificado da tela" {
    try std.testing.expectEqual([2]u16{ 1280, 720 }, fit(1920, 1080));
    try std.testing.expectEqual([2]u16{ 1280, 720 }, fit(2560, 1440));
    try std.testing.expectEqual([2]u16{ 1280, 534 }, fit(3440, 1440));
    try std.testing.expectEqual([2]u16{ 1024, 576 }, fit(1024, 576)); // não aumenta
    try std.testing.expectEqual([2]u16{ 1152, 720 }, fit(1280, 800));
}

/// `toca --screen-check` / `--camera-check`: abre a captura da sessão (portal
/// ou X11) ou a webcam, codifica 720p30 por 5 s sem mandar para lugar nenhum
/// e mostra o resultado.
pub fn selfCheck(gpa: std.mem.Allocator, wayland: bool, camera: bool) !void {
    if (camera) {
        std.debug.print("· captura: webcam (V4L2, /dev/video*)\n", .{});
    } else {
        std.debug.print("· captura: {s}{s}\n", .{ if (wayland) "Wayland (portal ScreenCast + PipeWire)" else "X11 (MIT-SHM)", if (wayland) " — escolha a tela ou janela no seletor" else "" });
    }
    const src = (if (camera) @import("../capture/camera.zig").Camera.open(gpa, null) else capture.open(gpa, wayland, null)) catch |e| {
        std.debug.print("✗ não abriu a captura: {s}\n", .{@errorName(e)});
        return e;
    };
    std.debug.print("✓ captura aberta ({s})\n", .{src.name});
    const p = try Publisher.create(gpa, src, camera);
    defer p.destroy();
    // sem trilha: o publicador codifica e descarta; conta pelos quadros-chave pedidos
    var ts: std.c.timespec = .{ .sec = 5, .nsec = 0 };
    _ = std.c.nanosleep(&ts, null);
    const w = p.enc_w.load(.acquire);
    const h = p.enc_h.load(.acquire);
    if (p.failed.load(.acquire) or w == 0) {
        std.debug.print("✗ nenhum quadro capturado em 5 s\n", .{});
        return error.NoFrames;
    }
    const cap = p.captured.load(.monotonic);
    std.debug.print("✓ codificando {d}×{d}: {d} quadros em 5 s, {d} KB\n", .{ w, h, p.encoded.load(.monotonic), p.enc_bytes.load(.monotonic) / 1024 });
    std.debug.print("· {d} quadros novos da captura (~{d} fps){s}\n", .{ cap, cap / 5, if (wayland and !camera and cap < 100) " — o compositor só manda quando a tela muda; mexa em algo (ou rode um vídeo) para ver os 30 fps" else "" });
}
