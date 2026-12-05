//! Loopback de vídeo sem servidor: A codifica um padrão de teste em VP8 e
//! manda por uma trilha com o packetizer da libdatachannel; B recebe com o
//! mesmo caminho de voice/session.zig (msid → Stream, depacketizer VP8,
//! fila, helper isolado `toca --video-helper`). Valida DTLS-SRTP, RTP VP8,
//! quadro-chave, decodificação e o buffer duplo sem precisar de LiveKit.
//!
//! `video-loopback tela`: em vez do padrão de teste, captura o X11 (DISPLAY)
//! com o voice/screen.Publisher de verdade (720p30, PLI → quadro-chave).
//!
//! uso: video-loopback [tela] [caminho do toca]   (padrão: zig-out/bin/toca)
const std = @import("std");
const toca = @import("toca");
const c = toca.c;
const Stream = toca.video.Stream;

var g_pc_a: c_int = -1;
var g_pc_b: c_int = -1;
var g_connected = std.atomic.Value(bool).init(false);
var g_stream: ?*Stream = null;
var g_frames_shown = std.atomic.Value(u32).init(0);

fn onDesc(pc: c_int, sdp: [*c]const u8, typ: [*c]const u8, _: ?*anyopaque) callconv(.c) void {
    const other = if (pc == g_pc_a) g_pc_b else g_pc_a;
    _ = c.rtcSetRemoteDescription(other, sdp, typ);
}
fn onCand(pc: c_int, cand: [*c]const u8, mid: [*c]const u8, _: ?*anyopaque) callconv(.c) void {
    const other = if (pc == g_pc_a) g_pc_b else g_pc_a;
    _ = c.rtcAddRemoteCandidate(other, cand, mid);
}
fn onState(_: c_int, st: c.rtcState, _: ?*anyopaque) callconv(.c) void {
    if (st == c.RTC_CONNECTED) g_connected.store(true, .release);
}

/// igual a Session.attachVideo
fn onTrack(_: c_int, tr: c_int, _: ?*anyopaque) callconv(.c) void {
    var desc: [4096]u8 = undefined;
    const n = c.rtcGetTrackDescription(tr, &desc, desc.len);
    if (n <= 0) return;
    const d = desc[0..@intCast(n)];
    const tid = toca.video.msidTrack(d) orelse {
        std.debug.print("trilha sem msid:\n{s}\n", .{d});
        return;
    };
    const st = g_stream orelse return;
    if (!std.mem.eql(u8, tid, st.sid())) return;
    _ = c.rtcSetVP8Depacketizer(tr);
    _ = c.rtcChainRtcpReceivingSession(tr);
    _ = c.rtcSetFrameCallback(tr, onFrame);
    st.tr.store(tr, .release);
    std.debug.print("B: trilha de vídeo {s} ligada ao Stream\n", .{tid});
}
fn onFrame(_: c_int, data: [*c]const u8, size: c_int, _: [*c]const c.rtcFrameInfo, _: ?*anyopaque) callconv(.c) void {
    if (g_stream) |s| if (size > 0) s.push(data[0..@intCast(size)]);
}
fn onNewPicture(_: *anyopaque) void {
    _ = g_frames_shown.fetchAdd(1, .monotonic);
    if (g_stream) |s| s.ack();
}

fn sleepMs(ms: u64) void {
    var ts: std.c.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = std.c.nanosleep(&ts, null);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const all = try init.minimal.args.toSlice(init.arena.allocator());
    const tela = all.len > 1 and std.mem.eql(u8, all[1], "tela");
    const args = if (tela) all[1..] else all;
    toca.media_video.helper_exe = if (args.len > 1) try init.arena.allocator().dupeSentinel(u8, args[1], 0) else "zig-out/bin/toca";

    var cfg: c.rtcConfiguration = std.mem.zeroes(c.rtcConfiguration);
    cfg.bindAddress = "127.0.0.1";
    cfg.forceMediaTransport = true;
    g_pc_a = c.rtcCreatePeerConnection(&cfg);
    g_pc_b = c.rtcCreatePeerConnection(&cfg);
    for ([_]c_int{ g_pc_a, g_pc_b }) |pc| {
        _ = c.rtcSetLocalDescriptionCallback(pc, onDesc);
        _ = c.rtcSetLocalCandidateCallback(pc, onCand);
        _ = c.rtcSetStateChangeCallback(pc, onState);
    }
    _ = c.rtcSetTrackCallback(g_pc_b, onTrack);

    // o Stream já existe antes da trilha chegar (como depois de Session.watch)
    var dummy: u8 = 0;
    g_stream = try Stream.create(gpa, "TR_teste", .{ .ctx = &dummy, .f = onNewPicture });
    defer g_stream.?.destroy();

    var ti: c.rtcTrackInit = std.mem.zeroes(c.rtcTrackInit);
    ti.direction = c.RTC_DIRECTION_SENDONLY;
    ti.codec = c.RTC_CODEC_VP8;
    ti.payloadType = 96;
    ti.ssrc = 4242;
    ti.mid = "v";
    ti.name = "tela";
    ti.msid = "PA_teste";
    ti.trackId = "TR_teste";
    const tr = c.rtcAddTrackEx(g_pc_a, &ti);
    if (tr < 0) return fail("rtcAddTrackEx recusou a trilha de vídeo", .{});
    var pk: c.rtcPacketizerInit = std.mem.zeroes(c.rtcPacketizerInit);
    pk.ssrc = 4242;
    pk.cname = "teste";
    pk.payloadType = 96;
    pk.clockRate = 90000;
    pk.maxFragmentSize = 1200;
    if (c.rtcSetVP8Packetizer(tr, &pk) < 0) return fail("rtcSetVP8Packetizer falhou", .{});
    _ = c.rtcChainRtcpSrReporter(tr);
    _ = c.rtcChainPliHandler(tr, if (tela) onPli else null);
    _ = c.rtcSetLocalDescription(g_pc_a, "offer");

    var w: usize = 0;
    while (!(g_connected.load(.acquire) and c.rtcIsOpen(tr)) and w < 100) : (w += 1) sleepMs(50);
    if (!c.rtcIsOpen(tr)) return fail("a trilha de vídeo não abriu", .{});

    if (tela) return screenTest(gpa, tr);
    var enc: toca.vp8.Encoder = .{ .w = 0, .h = 0 };
    try enc.init(640, 360, 30, 800);
    defer enc.deinit();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    // os 5 primeiros (com o quadro-chave inicial) não vão: o receptor "entra
    // no meio" da transmissão, tem que descartar quadros delta e pedir PLI
    const frames = 90;
    for (0..frames) |i| {
        enc.testPattern(@intCast(i));
        try enc.encode(i == 10 or i == 45, &buf, gpa);
        if (buf.items.len == 0 or i < 5) continue;
        _ = c.rtcSetTrackRtpTimestamp(tr, @intCast(i * 3000));
        _ = c.rtcSendMessage(tr, buf.items.ptr, @intCast(buf.items.len));
        sleepMs(33);
    }
    sleepMs(300);
    const st = g_stream.?.stats();
    const pic = g_stream.?.lockPicture();
    const pw = pic.w;
    const ph = pic.h;
    g_stream.?.unlockPicture();
    _ = c.rtcDeletePeerConnection(g_pc_a);
    _ = c.rtcDeletePeerConnection(g_pc_b);
    std.debug.print("recebidos {d}, decodificados {d}, mostrados {d}, descartados {d}, erros {d}, PLI pedidos {d}; último quadro {d}×{d}\n", .{ st.received, st.decoded, st.shown, st.dropped, st.errors, st.keyframes_asked, pw, ph });
    if (st.shown >= 40 and st.errors == 0 and pw == 640 and ph == 360 and st.dropped >= 1) {
        std.debug.print("OK: vídeo VP8 via DTLS-SRTP decodificado no helper isolado\n", .{});
    } else return fail("vídeo não chegou como esperado", .{});
}

var g_pub: ?*toca.screen.Publisher = null;

fn onPli(_: c_int, _: ?*anyopaque) callconv(.c) void {
    if (g_pub) |p| p.requestKeyframe();
}

/// Transmite a tela do X11 por ~3 s pelo Publisher e confere o lado B.
fn screenTest(gpa: std.mem.Allocator, tr: c_int) !void {
    const src = toca.x11.X11.open(gpa) catch |e| return fail("captura X11: {s} (DISPLAY certo? Xvfb com MIT-SHM?)", .{@errorName(e)});
    const p = try toca.screen.Publisher.create(gpa, src, false);
    g_pub = p;
    p.tr.store(tr, .release);
    p.preview_on.store(true, .release);
    sleepMs(3000);
    const prev_n = p.preview.version.load(.acquire);
    const prev = p.preview.lockPicture();
    const prev_ok = prev.w == p.enc_w.load(.acquire) and prev.h == p.enc_h.load(.acquire) and prev.data.items.len == toca.vp8.i420Len(prev.w, prev.h);
    p.preview.unlockPicture();
    const sent = p.sent.load(.monotonic);
    const keys = p.keyframes.load(.monotonic);
    const ew = p.enc_w.load(.acquire);
    const eh = p.enc_h.load(.acquire);
    const failed = p.failed.load(.acquire);
    g_pub = null;
    p.destroy();
    sleepMs(300);
    const st = g_stream.?.stats();
    const pic = g_stream.?.lockPicture();
    const pw = pic.w;
    const ph = pic.h;
    g_stream.?.unlockPicture();
    _ = c.rtcDeletePeerConnection(g_pc_a);
    _ = c.rtcDeletePeerConnection(g_pc_b);
    std.debug.print("A: {d} quadros enviados ({d} chave), {d}×{d}{s}\n", .{ sent, keys, ew, eh, if (failed) " — FALHOU a captura" else "" });
    std.debug.print("prévia: {d} quadros{s}\n", .{ prev_n, if (prev_ok) "" else " — tamanho errado" });
    std.debug.print("B: recebidos {d}, mostrados {d}, descartados {d}, erros {d}; {d}×{d}\n", .{ st.received, st.shown, st.dropped, st.errors, pw, ph });
    if (!failed and prev_ok and prev_n >= 60 and sent >= 60 and st.shown >= 50 and st.errors == 0 and pw == ew and ph == eh) {
        std.debug.print("OK: tela capturada, 720p30 VP8, recebida e decodificada\n", .{});
    } else return fail("transmissão da tela não chegou como esperado", .{});
}

fn fail(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("FALHOU: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}
