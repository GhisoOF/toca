//! Loopback WebRTC sem servidor: duas PeerConnections no mesmo processo.
//! A envia Opus (tom de 440 Hz do modo sintético) pela mesma trilha usada em
//! voice/session.zig (SDP próprio + RTP montado em voice/rtp.zig, com a
//! extensão de nível de áudio); B recebe com o
//! depacketizer + mixer e mede o nível. Valida DTLS-SRTP, RTP e o pipeline
//! de áudio sem precisar de LiveKit.
//!
//! `rtc-loopback renegociar` imita o subscriber do LiveKit: o primeiro offer
//! só tem data channel e o áudio chega numa renegociação. Sem
//! `forceMediaTransport` a libdatachannel cria o transporte sem SRTP e a
//! trilha nunca abre ("The connection has no media transport").
const std = @import("std");
const toca = @import("toca");
const c = toca.c;
const Audio = toca.audio.Audio;
const rtp = toca.rtp;

var g_pc_b: c_int = -1;
var g_pc_a: c_int = -1;
var g_track: c_int = -1;
var g_ts: u32 = 1234;
var g_seq: u16 = 777;
var g_audio_b: ?*Audio = null;
var g_frames_rx = std.atomic.Value(u32).init(0);
var g_connected = std.atomic.Value(bool).init(false);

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
fn onTrack(_: c_int, tr: c_int, _: ?*anyopaque) callconv(.c) void {
    _ = c.rtcSetOpusDepacketizer(tr);
    _ = c.rtcChainRtcpReceivingSession(tr);
    _ = c.rtcSetFrameCallback(tr, onFrame);
}
fn onFrame(tr: c_int, data: [*c]const u8, size: c_int, _: [*c]const c.rtcFrameInfo, _: ?*anyopaque) callconv(.c) void {
    _ = g_frames_rx.fetchAdd(1, .monotonic);
    if (g_audio_b) |b| b.pushOpus(tr, data[0..@intCast(size)]);
}
fn onAudioA(_: *anyopaque, opus: ?[]const u8) void {
    g_ts +%= toca.audio.frame;
    const d = opus orelse return;
    if (g_track < 0 or !c.rtcIsOpen(g_track)) return;
    var buf: [rtp.max_header_len + 1500]u8 = undefined;
    const pkt = rtp.writeRtp(&buf, .{ .seq = g_seq, .ts = g_ts, .ssrc = 42, .level = 20, .voice = true }, d) catch return;
    g_seq +%= 1;
    _ = c.rtcSendMessage(g_track, pkt.ptr, @intCast(pkt.len));
}
fn onAudioB(_: *anyopaque, _: ?[]const u8) void {}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const reneg = args.len > 1 and std.mem.eql(u8, args[1], "renegociar");
    var cfg: c.rtcConfiguration = std.mem.zeroes(c.rtcConfiguration);
    cfg.bindAddress = "127.0.0.1";
    cfg.forceMediaTransport = true; // igual a voice/session.zig
    cfg.disableAutoNegotiation = true;
    g_pc_a = c.rtcCreatePeerConnection(&cfg);
    cfg.disableAutoNegotiation = false;
    g_pc_b = c.rtcCreatePeerConnection(&cfg);
    for ([_]c_int{ g_pc_a, g_pc_b }) |pc| {
        _ = c.rtcSetLocalDescriptionCallback(pc, onDesc);
        _ = c.rtcSetLocalCandidateCallback(pc, onCand);
        _ = c.rtcSetStateChangeCallback(pc, onState);
    }
    _ = c.rtcSetTrackCallback(g_pc_b, onTrack);

    var sdp_buf: [1024]u8 = undefined;
    const sdp = try rtp.micSdp(&sdp_buf, 42, "toca-mic-test", if (reneg) "1" else "0");
    if (reneg) {
        // 1ª negociação só com data channel, espera conectar
        if (c.rtcCreateDataChannel(g_pc_a, "_reliable") < 0) std.process.exit(1);
        _ = c.rtcSetLocalDescription(g_pc_a, "offer");
        var w: usize = 0;
        while (!g_connected.load(.acquire) and w < 50) : (w += 1) {
            var ts: std.c.timespec = .{ .sec = 0, .nsec = 100_000_000 };
            _ = std.c.nanosleep(&ts, null);
        }
        std.debug.print("1ª negociação (só data channel): conectado={}\n", .{g_connected.load(.acquire)});
    }
    g_track = c.rtcAddTrack(g_pc_a, sdp.ptr);
    if (g_track < 0) {
        std.debug.print("FALHOU: rtcAddTrack recusou o SDP do microfone\n", .{});
        std.process.exit(1);
    }
    _ = c.rtcSetLocalDescription(g_pc_a, "offer");

    var dummy: u8 = 0;
    var ctl_a: toca.audio.Controls = .{};
    var ctl_b: toca.audio.Controls = .{};
    g_audio_b = try Audio.create(gpa, .synthetic, &ctl_b, .{}, &dummy, onAudioB);
    defer g_audio_b.?.destroy();
    g_audio_b.?.muted.store(true, .release);
    const a = try Audio.create(gpa, .synthetic, &ctl_a, .{}, &dummy, onAudioA);
    defer a.destroy();
    a.muted.store(false, .release);

    var best: f32 = 0;
    var i: usize = 0;
    while (i < 40) : (i += 1) {
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 100_000_000 };
        _ = std.c.nanosleep(&ts, null);
        best = @max(best, g_audio_b.?.outLevel());
        if (i % 5 == 0) std.debug.print("t={d:.1}s conectado={} quadros_rx={d} nível={d:.3}\n", .{ @as(f32, @floatFromInt(i)) / 10.0, g_connected.load(.acquire), g_frames_rx.load(.monotonic), g_audio_b.?.outLevel() });
    }
    _ = c.rtcDeletePeerConnection(g_pc_a);
    _ = c.rtcDeletePeerConnection(g_pc_b);
    if (best > 0.1 and g_frames_rx.load(.monotonic) > 50) {
        std.debug.print("OK: {d} quadros Opus via DTLS-SRTP, pico RMS {d:.3} (esperado ~0.19 para o tom)\n", .{ g_frames_rx.load(.monotonic), best });
    } else {
        std.debug.print("FALHOU\n", .{});
        std.process.exit(1);
    }
}
