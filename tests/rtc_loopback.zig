//! Loopback WebRTC sem servidor: duas PeerConnections no mesmo processo.
//! A envia Opus (tom de 440 Hz do modo sintético) pela mesma configuração
//! de trilha/packetizer usada em voice/session.zig; B recebe com o
//! depacketizer + mixer e mede o nível. Valida DTLS-SRTP, RTP e o pipeline
//! de áudio sem precisar de LiveKit.
const std = @import("std");
const toca = @import("toca");
const c = toca.c;
const Audio = toca.audio.Audio;

var g_pc_b: c_int = -1;
var g_pc_a: c_int = -1;
var g_track: c_int = -1;
var g_ts: u32 = 1234;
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
    _ = c.rtcSetTrackRtpTimestamp(g_track, g_ts);
    _ = c.rtcSendMessage(g_track, d.ptr, @intCast(d.len));
}
fn onAudioB(_: *anyopaque, _: ?[]const u8) void {}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var cfg: c.rtcConfiguration = std.mem.zeroes(c.rtcConfiguration);
    cfg.bindAddress = "127.0.0.1";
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

    var ti: c.rtcTrackInit = std.mem.zeroes(c.rtcTrackInit);
    ti.direction = c.RTC_DIRECTION_SENDONLY;
    ti.codec = c.RTC_CODEC_OPUS;
    ti.payloadType = 111;
    ti.ssrc = 42;
    ti.mid = "0";
    ti.name = "microphone";
    ti.msid = "toca-stream";
    ti.trackId = "toca-mic-test";
    g_track = c.rtcAddTrackEx(g_pc_a, &ti);
    var pk: c.rtcPacketizerInit = std.mem.zeroes(c.rtcPacketizerInit);
    pk.ssrc = 42;
    pk.cname = "toca";
    pk.payloadType = 111;
    pk.clockRate = toca.audio.rate;
    pk.timestamp = g_ts;
    _ = c.rtcSetOpusPacketizer(g_track, &pk);
    _ = c.rtcChainRtcpSrReporter(g_track);
    _ = c.rtcSetLocalDescription(g_pc_a, "offer");

    var dummy: u8 = 0;
    g_audio_b = try Audio.create(gpa, .synthetic, &dummy, onAudioB);
    defer g_audio_b.?.destroy();
    g_audio_b.?.muted.store(true, .release);
    const a = try Audio.create(gpa, .synthetic, &dummy, onAudioA);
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
