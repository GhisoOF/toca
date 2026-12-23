//! Sessão de voz: sinalização LiveKit (WebSocket + protobuf), duas
//! PeerConnections WebRTC (publicação e assinatura) via libdatachannel e o
//! pipeline de áudio Opus. O transporte de mídia é DTLS-SRTP (obrigatório
//! no WebRTC) — o servidor de voz nunca recebe áudio em claro pela rede.
const std = @import("std");
const i18n = @import("../i18n.zig");
const Io = std.Io;
const c = @import("c");
const proto = @import("proto.zig");
const rtp = @import("rtp.zig");
const audio_mod = @import("audio.zig");
const video_mod = @import("video.zig");
const screen_mod = @import("screen.zig");
const capture = @import("../capture/capture.zig");
const model = @import("../net/model.zig");
const ws_mod = @import("../net/ws.zig");
const Queue = @import("../util/queue.zig").Queue;
const ev = @import("../events.zig");
const Sink = @import("../net/bonfire.zig").Sink;

const log = std.log.scoped(.voz);

pub const Options = struct {
    muted: bool = true,
    mic_gain: u16 = 100,
    out_volume: u16 = 100,
    /// dispositivos por nome (null = padrão do sistema); copiados na criação
    mic_device: ?[]const u8 = null,
    out_device: ?[]const u8 = null,
    /// volumes locais por usuário (id → %) já salvos
    user_volumes: []const UserVolume = &.{},
    audio: audio_mod.Mode = .sdl,
    /// só testes: não posta eventos de UI
    quiet: bool = false,
};

pub const UserVolume = struct { id: []const u8, pct: u16 };

/// transmissões assistidas ao mesmo tempo
pub const max_watch = 8;

const Participant = struct { sid: []u8, identity: []u8 };

/// Construtores de SignalRequest (funções puras — testadas contra os .proto oficiais).
pub const msg = struct {
    fn wrap(a: std.mem.Allocator, field: u32, inner: *const proto.Writer) ![]const u8 {
        var req = proto.Writer.init(a);
        try req.message(field, inner);
        return req.slice();
    }
    /// SignalRequest.offer (1) / answer (2)
    pub fn sdp(a: std.mem.Allocator, field: u32, kind: []const u8, s: []const u8, id: u32) ![]const u8 {
        var sd = proto.Writer.init(a);
        try sd.string(1, kind);
        try sd.string(2, s);
        try sd.uint(3, id);
        return wrap(a, field, &sd);
    }
    /// SignalRequest.trickle (3)
    pub fn trickle(a: std.mem.Allocator, candidate: []const u8, mid: []const u8, target: u32) ![]const u8 {
        const init_json = try std.json.Stringify.valueAlloc(a, .{ .candidate = candidate, .sdpMid = mid, .sdpMLineIndex = @as(u32, 0) }, .{});
        var tr = proto.Writer.init(a);
        try tr.string(1, init_json);
        try tr.uint(2, target);
        return wrap(a, 3, &tr);
    }
    /// SignalRequest.add_track (4) — áudio do microfone
    pub fn addTrack(a: std.mem.Allocator, cid: []const u8, muted: bool) ![]const u8 {
        var add = proto.Writer.init(a);
        try add.string(1, cid);
        try add.string(2, "microphone");
        try add.uint(3, 0); // AUDIO
        try add.boolean(6, muted);
        try add.uint(8, 2); // MICROPHONE
        return wrap(a, 4, &add);
    }
    /// AddTrackRequest de vídeo (tela ou câmera): uma camada só (HIGH), VP8.
    pub fn addVideoTrack(a: std.mem.Allocator, cid: []const u8, w: u32, h: u32, kind: VideoKind) ![]const u8 {
        var add = proto.Writer.init(a);
        try add.string(1, cid);
        try add.string(2, kind.trackName());
        try add.uint(3, 1); // VIDEO
        try add.uint(4, w);
        try add.uint(5, h);
        try add.uint(8, kind.source());
        var layer = proto.Writer.init(a);
        try layer.uint(1, 2); // HIGH
        try layer.uint(2, w);
        try layer.uint(3, h);
        try layer.uint(4, kind.kbps() * 1000);
        try add.message(9, &layer);
        var codec = proto.Writer.init(a);
        try codec.string(1, "vp8");
        try codec.string(2, cid);
        try codec.message(4, &layer);
        try add.message(10, &codec);
        return wrap(a, 4, &add);
    }
    /// SignalRequest.mute (5)
    pub fn mute(a: std.mem.Allocator, sid: []const u8, muted: bool) ![]const u8 {
        var m = proto.Writer.init(a);
        try m.string(1, sid);
        try m.boolean(2, muted);
        return wrap(a, 5, &m);
    }
    /// SignalRequest.subscription (6)
    pub fn subscribe(a: std.mem.Allocator, sids: []const []const u8) ![]const u8 {
        return subscription(a, sids, true);
    }
    pub fn subscription(a: std.mem.Allocator, sids: []const []const u8, on: bool) ![]const u8 {
        var sub = proto.Writer.init(a);
        for (sids) |sid| try sub.string(1, sid);
        try sub.boolean(2, on);
        return wrap(a, 6, &sub);
    }
    /// SignalRequest.track_setting (7): qualidade/tamanho que queremos receber
    /// (o SFU escolhe a camada do simulcast por isto).
    pub fn trackSetting(a: std.mem.Allocator, sid: []const u8, quality: u32, w: u32, h: u32) ![]const u8 {
        var ts = proto.Writer.init(a);
        try ts.string(1, sid);
        try ts.uint(4, quality); // VideoQuality: 0 LOW, 1 MEDIUM, 2 HIGH
        if (w > 0) try ts.uint(5, w);
        if (h > 0) try ts.uint(6, h);
        return wrap(a, 7, &ts);
    }
    /// SignalRequest.leave (8), motivo CLIENT_INITIATED
    pub fn leave(a: std.mem.Allocator) ![]const u8 {
        var lv = proto.Writer.init(a);
        try lv.uint(2, 1);
        return wrap(a, 8, &lv);
    }
    /// SignalRequest.ping (14, legado) e ping_req (16)
    pub fn ping(a: std.mem.Allocator, now: i64) ![2][]const u8 {
        var req = proto.Writer.init(a);
        try req.int(14, now);
        var p = proto.Writer.init(a);
        try p.int(1, now);
        return .{ req.slice(), try wrap(a, 16, &p) };
    }
};

/// Vídeo que o toca publica.
pub const VideoKind = enum(u1) {
    screen,
    camera,

    pub fn trackName(k: VideoKind) [:0]const u8 {
        return if (k == .camera) "camera" else "screen";
    }
    /// TrackSource do LiveKit: CAMERA = 1, SCREEN_SHARE = 3
    pub fn source(k: VideoKind) u64 {
        return if (k == .camera) 1 else 3;
    }
    pub fn kbps(k: VideoKind) u32 {
        return if (k == .camera) screen_mod.camera_kbps else screen_mod.kbps;
    }
};

const VideoSlot = struct {
    publisher: ?*screen_mod.Publisher = null,
    state: enum { idle, sizing, announced, published, stopping } = .idle,
    cid: [32]u8 = undefined,
    cid_len: usize = 0,
    sid: [64]u8 = undefined,
    sid_len: usize = 0,
    mid: [8]u8 = undefined,
    mid_len: usize = 0,
    tr: c_int = -1,
    sizing_ticks: u32 = 0,
};

pub const Session = struct {
    gpa: std.mem.Allocator,
    io: Io,
    sink: ?Sink,
    opts: Options,
    http: std.http.Client,
    url: []u8,
    token: []u8,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    waker: ws_mod.Waker,
    outbox: Queue([]u8),
    audio: ?*audio_mod.Audio = null,
    /// ganho, volumes e quem é dono de cada trilha (lido pelo mixer)
    ctl: audio_mod.Controls = .{},
    mic_dev: ?[:0]u8 = null,
    out_dev: ?[:0]u8 = null,

    pub_pc: c_int = -1,
    sub_pc: c_int = -1,
    mic_track: c_int = -1,
    mic_cid: [20]u8 = undefined,
    mic_sid: [64]u8 = undefined,
    mic_sid_len: usize = 0,
    published: std.atomic.Value(bool) = .init(false),
    muted: std.atomic.Value(bool) = .init(true),
    rtp_ts: u32 = 0,
    // estado do RTP enviado (só a thread de áudio mexe, depois de `published`)
    rtp_ssrc: u32 = 0,
    rtp_seq: u16 = 0,
    rtp_packets: u32 = 0,
    rtp_octets: u32 = 0,
    rtp_talking: bool = false,
    last_sr_ms: i64 = 0,
    /// id do extmap de nível de áudio aceito pelo servidor (0 = recusado)
    level_ext_id: std.atomic.Value(u8) = .init(0),
    /// qualidade que o servidor atribui à nossa conexão (ConnectionQuality+1; 0 = desconhecida)
    quality: std.atomic.Value(u8) = .init(0),
    connected: std.atomic.Value(bool) = .init(false),
    /// a thread de sinalização terminou (erro ou servidor encerrou)
    dead: std.atomic.Value(bool) = .init(false),
    /// socket da sinalização (-1 = nenhum); usado só para destravar a thread
    sock_fd: std.atomic.Value(i32) = .init(-1),
    /// contadores para diagnóstico (--voice-check)
    tx_frames: std.atomic.Value(u32) = .init(0),
    /// última trilha de vídeo anunciada (só para o --voice-check --watch)
    last_video_count: std.atomic.Value(u8) = .init(0),
    last_video_sid: [64]u8 = undefined,
    last_video_sid_len: usize = 0,
    last_video_dims: [2]u32 = .{ 0, 0 },
    rx_frames: std.atomic.Value(u32) = .init(0),
    rx_tracks: std.atomic.Value(u32) = .init(0),

    /// transmissão da nossa tela (thread principal cria/para; a sinalização
    /// anuncia/renegocia; o PLI vem das threads da libdatachannel) — `slock`
    slock: std.atomic.Mutex = .unlocked,
    /// vídeo que publicamos: tela e câmera, cada um com a sua trilha
    slots: [2]VideoSlot = .{ .{}, .{} },
    /// contador de mids de vídeo ("v1", "v2"…; nunca reaproveita)
    video_n: u32 = 0,

    /// transmissões assistidas: o app cria/destrói (thread principal); as
    /// threads da libdatachannel procuram por trilha com `vlock`
    vlock: std.atomic.Mutex = .unlocked,
    streams: [max_watch]?*video_mod.Stream = @splat(null),

    // só a thread de sinalização mexe nestes
    participants: std.ArrayList(Participant) = .empty,
    subscribed: std.StringHashMapUnmanaged(void) = .empty,
    self_sid: [64]u8 = undefined,
    self_sid_len: usize = 0,
    ping_interval_ms: i64 = 5000,

    pub fn create(gpa: std.mem.Allocator, io: Io, sink: ?Sink, url: []const u8, token: []const u8, opts: Options) !*Session {
        const self = try gpa.create(Session);
        errdefer gpa.destroy(self);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .opts = opts,
            .http = .{ .allocator = gpa, .io = io },
            .url = try gpa.dupe(u8, url),
            .token = try gpa.dupe(u8, token),
            .waker = try .init(),
            .outbox = .init(gpa, io),
        };
        self.muted.store(opts.muted, .release);
        self.ctl.gain_pct.store(opts.mic_gain, .release);
        self.ctl.volume_pct.store(opts.out_volume, .release);
        for (opts.user_volumes) |v| self.ctl.setUserVolume(v.id, v.pct);
        if (opts.mic_device) |d| self.mic_dev = try gpa.dupeSentinel(u8, d, 0);
        if (opts.out_device) |d| self.out_dev = try gpa.dupeSentinel(u8, d, 0);
        self.opts.mic_device = null; // as cópias ficam em mic_dev/out_dev
        self.opts.out_device = null;
        self.opts.user_volumes = &.{};
        var r: [10]u8 = undefined;
        io.random(&r);
        _ = std.fmt.bufPrint(&self.mic_cid, "toca-mic-{x}", .{r[0..5].*}) catch {};
        io.random(std.mem.asBytes(&self.rtp_ts));
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    pub fn destroy(self: *Session) void {
        self.stop.store(true, .release);
        self.waker.wake();
        // A thread pode estar bloqueada no meio de um registro TLS (sock.read
        // espera o resto). Dá um tempo para sair educadamente (enviando leave)
        // e, se não sair, derruba o socket: a leitura volta com erro na hora.
        var waited: u32 = 0;
        while (!self.dead.load(.acquire) and waited < 1500) : (waited += 50) {
            var ts: std.c.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };
            _ = std.c.nanosleep(&ts, null);
        }
        if (!self.dead.load(.acquire)) {
            const fd = self.sock_fd.load(.acquire);
            log.debug("sinalização não saiu em {d} ms; derrubando o socket", .{waited});
            if (fd >= 0) _ = std.c.shutdown(fd, std.c.SHUT.RDWR);
        }
        if (self.thread) |t| t.join();
        for (&self.slots) |*sl| {
            if (sl.publisher) |p| p.destroy();
            sl.publisher = null;
        }
        // PeerConnections primeiro: ao fechar, a libdatachannel ainda chama
        // callbacks (trilha fechada, quadros) que usam `self.audio`.
        if (self.pub_pc >= 0) _ = c.rtcDeletePeerConnection(self.pub_pc);
        if (self.sub_pc >= 0) _ = c.rtcDeletePeerConnection(self.sub_pc);
        if (self.audio) |a| a.destroy();
        for (&self.streams) |*st| if (st.*) |x| {
            x.destroy();
            st.* = null;
        };
        while (self.outbox.tryPop()) |m| self.gpa.free(m);
        self.outbox.deinit();
        self.waker.deinit();
        self.http.deinit();
        for (self.participants.items) |p| {
            self.gpa.free(p.sid);
            self.gpa.free(p.identity);
        }
        self.participants.deinit(self.gpa);
        var it = self.subscribed.iterator();
        while (it.next()) |e| self.gpa.free(e.key_ptr.*);
        self.subscribed.deinit(self.gpa);
        if (self.mic_dev) |d| self.gpa.free(d);
        if (self.out_dev) |d| self.gpa.free(d);
        std.crypto.secureZero(u8, self.token);
        self.gpa.free(self.token);
        self.gpa.free(self.url);
        self.gpa.destroy(self);
    }

    pub fn setMuted(self: *Session, m: bool) void {
        self.muted.store(m, .release);
        if (self.audio) |a| a.muted.store(m, .release);
        if (self.mic_sid_len == 0) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        self.enqueue(msg.mute(arena.allocator(), self.mic_sid[0..self.mic_sid_len], m) catch return);
    }

    pub fn setDeafened(self: *Session, d: bool) void {
        if (self.audio) |a| a.deafened.store(d, .release);
    }

    pub fn setGain(self: *Session, pct: u16) void {
        self.ctl.gain_pct.store(pct, .release);
    }

    pub fn setVolume(self: *Session, pct: u16) void {
        self.ctl.volume_pct.store(pct, .release);
    }

    /// Volume local de um usuário (id do Stoat), em % (100 = normal).
    pub fn setUserVolume(self: *Session, user: []const u8, pct: u16) void {
        self.ctl.setUserVolume(user, pct);
    }

    /// Troca microfone/saída no meio da call (null = padrão do sistema).
    pub fn setDevices(self: *Session, mic: ?[]const u8, out: ?[]const u8) !void {
        const m = if (mic) |d| try self.gpa.dupeSentinel(u8, d, 0) else null;
        errdefer if (m) |d| self.gpa.free(d);
        const o = if (out) |d| try self.gpa.dupeSentinel(u8, d, 0) else null;
        if (self.mic_dev) |d| self.gpa.free(d);
        if (self.out_dev) |d| self.gpa.free(d);
        self.mic_dev = m;
        self.out_dev = o;
        if (self.audio) |a| try a.reopen(self.devices());
    }

    fn devices(self: *Session) audio_mod.Audio.Devices {
        return .{ .mic = if (self.mic_dev) |d| d else null, .out = if (self.out_dev) |d| d else null };
    }

    pub fn outLevel(self: *Session) f32 {
        return if (self.audio) |a| a.outLevel() else 0;
    }

    /// Nível (RMS 0..1) do microfone, mesmo quando mudo.
    pub fn inLevel(self: *Session) f32 {
        const a = self.audio orelse return 0;
        return @bitCast(a.in_level.load(.acquire));
    }

    // ------------------------------------------------------------ eventos p/ UI

    fn status(self: *Session, state: ev.VoiceState, info: []const u8) void {
        log.debug("estado da voz: {s} {s}", .{ @tagName(state), info });
        if (self.opts.quiet) return;
        const s = self.sink orelse return;
        const e = ev.Event.create(self.gpa) catch return;
        e.kind = .{ .voice_status = .{ .state = state, .info = e.alloc().dupe(u8, info) catch "" } };
        s.post(e);
    }

    fn speaking(self: *Session, identity: []const u8, on: bool) void {
        if (self.opts.quiet) return;
        const s = self.sink orelse return;
        const e = ev.Event.create(self.gpa) catch return;
        e.kind = .{ .voice_speaking = .{ .identity = e.alloc().dupe(u8, identity) catch return, .speaking = on } };
        s.post(e);
    }

    // ------------------------------------------------------------ saída

    fn enqueue(self: *Session, bytes: []const u8) void {
        const copy = self.gpa.dupe(u8, bytes) catch return;
        self.outbox.push(copy) catch {
            self.gpa.free(copy);
            return;
        };
        self.waker.wake();
    }

    fn sendSdp(self: *Session, field: u32, kind: []const u8, sdp: []const u8, id: u32) void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        self.enqueue(msg.sdp(arena.allocator(), field, kind, sdp, id) catch return);
    }

    // ------------------------------------------------------------ callbacks C

    fn fromPtr(ptr: ?*anyopaque) *Session {
        return @ptrCast(@alignCast(ptr));
    }

    fn onLocalDescription(pc: c_int, sdp: [*c]const u8, typ: [*c]const u8, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        const t = std.mem.span(typ);
        const s = std.mem.span(sdp);
        log.debug("descrição local {s} no pc {s} ({d} bytes)", .{ t, if (pc == self.pub_pc) "pub" else "sub", s.len });
        // o answer do subscriber é enviado em onOffer (síncrono, com o id certo)
        if (pc == self.pub_pc and std.mem.eql(u8, t, "offer")) self.sendSdp(1, "offer", s, 0);
    }

    fn onLocalCandidate(pc: c_int, cand: [*c]const u8, mid: [*c]const u8, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        log.debug("candidato local ({s}): {s}", .{ if (pc == self.sub_pc) "sub" else "pub", std.mem.span(cand) });
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        self.enqueue(msg.trickle(arena.allocator(), std.mem.span(cand), std.mem.span(mid), if (pc == self.sub_pc) 1 else 0) catch return);
    }

    fn onState(pc: c_int, state: c.rtcState, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        log.debug("estado do pc {s}: {d}", .{ if (pc == self.sub_pc) "sub" else "pub", state });
        if (pc != self.sub_pc) return;
        switch (state) {
            c.RTC_CONNECTED => {
                if (!self.connected.swap(true, .acq_rel)) self.status(.connected, i18n.tr("conectado"));
            },
            c.RTC_FAILED => self.status(.failed, i18n.tr("falha na conexão de mídia (ICE/DTLS) — rede bloqueando UDP?")),
            else => {},
        }
    }

    fn onTrack(pc: c_int, tr: c_int, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        _ = pc;
        var desc: [4096]u8 = undefined;
        const n = c.rtcGetTrackDescription(tr, &desc, desc.len);
        log.debug("trilha remota {d}: {s}", .{ tr, if (n > 0) desc[0..@min(@as(usize, @intCast(n)), 80)] else "?" });
        // a descrição vem como "m=audio 9 …" (com o prefixo)
        if (n > 0 and isVideoDesc(desc[0..@intCast(n)])) return self.attachVideo(tr, desc[0..@intCast(n)]);
        if (n > 0 and !isAudioDesc(desc[0..@intCast(n)])) return;
        // trilha nossa voltando (não deveria): não toca a própria voz
        if (n > 0) if (audio_mod.msidParticipant(desc[0..@intCast(n)])) |psid| if (self.isSelf(psid)) {
            log.warn("o servidor mandou a nossa própria trilha de áudio; ignorada", .{});
            return;
        };
        // dono da trilha (para o volume por usuário)
        if (n > 0) if (audio_mod.msidParticipant(desc[0..@intCast(n)])) |sid| self.ctl.setTrackSid(tr, sid);
        c.rtcSetUserPointer(tr, self);
        _ = c.rtcSetClosedCallback(tr, onTrackClosed);
        _ = c.rtcSetOpusDepacketizer(tr);
        _ = c.rtcChainRtcpReceivingSession(tr);
        _ = c.rtcSetFrameCallback(tr, onFrame);
        _ = self.rx_tracks.fetchAdd(1, .monotonic);
    }

    /// Data channel aberto pelo servidor no subscriber: prova que o
    /// transporte (ICE + DTLS + SCTP) do subscriber funciona (diagnóstico).
    fn onDataChannel(pc: c_int, dc: c_int, ptr: ?*anyopaque) callconv(.c) void {
        _ = ptr;
        _ = pc;
        var name: [64]u8 = undefined;
        const n = c.rtcGetDataChannelLabel(dc, &name, name.len);
        log.debug("data channel do servidor no subscriber: {s}", .{if (n > 0) std.mem.sliceTo(name[0..@min(@as(usize, @intCast(n)), name.len)], 0) else "?"});
    }

    pub fn isAudioDesc(d: []const u8) bool {
        return std.mem.startsWith(u8, d, "m=audio") or std.mem.startsWith(u8, d, "audio");
    }

    pub fn isVideoDesc(d: []const u8) bool {
        return std.mem.startsWith(u8, d, "m=video") or std.mem.startsWith(u8, d, "video");
    }

    /// Trilha de vídeo recebida: liga ao Stream de quem pediu para assistir.
    fn attachVideo(self: *Session, tr: c_int, desc: []const u8) void {
        const tid = video_mod.msidTrack(desc) orelse return log.debug("trilha de vídeo {d} sem msid", .{tr});
        while (!self.vlock.tryLock()) std.atomic.spinLoopHint();
        defer self.vlock.unlock();
        for (self.streams) |st| if (st) |x| if (std.mem.eql(u8, x.sid(), tid)) {
            c.rtcSetUserPointer(tr, self);
            _ = c.rtcSetClosedCallback(tr, onTrackClosed);
            _ = c.rtcSetVP8Depacketizer(tr);
            // RTCP de recepção: relatórios e o PLI de rtcRequestKeyframe
            _ = c.rtcChainRtcpReceivingSession(tr);
            _ = c.rtcSetFrameCallback(tr, onVideoFrame);
            x.tr.store(tr, .release);
            log.debug("vídeo {s} na trilha {d}", .{ tid, tr });
            return;
        };
        log.debug("trilha de vídeo {s} sem ninguém assistindo", .{tid});
    }

    fn onVideoFrame(tr: c_int, data: [*c]const u8, size: c_int, info: [*c]const c.rtcFrameInfo, ptr: ?*anyopaque) callconv(.c) void {
        _ = info;
        const self = fromPtr(ptr);
        if (size <= 0) return;
        while (!self.vlock.tryLock()) std.atomic.spinLoopHint();
        defer self.vlock.unlock();
        for (self.streams) |st| if (st) |x| if (x.tr.load(.acquire) == tr) return x.push(data[0..@intCast(size)]);
    }

    fn postVideoFrame(ctx: *anyopaque) void {
        const self: *Session = @ptrCast(@alignCast(ctx));
        if (self.opts.quiet) return;
        const s = self.sink orelse return;
        const e = ev.Event.create(self.gpa) catch return;
        e.kind = .{ .video_frame = {} };
        s.post(e);
    }

    // ------------------------------------------------------------ transmitir a tela

    /// Thread principal: começa a capturar; a trilha é anunciada quando o
    /// 1º quadro definir o tamanho (videoTick). Fica dona de `src`.
    pub fn startVideo(self: *Session, kind: VideoKind, src: capture.Source) !void {
        const sl = &self.slots[@backingInt(kind)];
        while (!self.slock.tryLock()) std.atomic.spinLoopHint();
        const busy = sl.publisher != null or sl.state != .idle;
        self.slock.unlock();
        if (busy) {
            src.deinit();
            return error.AlreadySharing;
        }
        const p = try screen_mod.Publisher.create(self.gpa, src, kind == .camera);
        while (!self.slock.tryLock()) std.atomic.spinLoopHint();
        sl.publisher = p;
        sl.state = .sizing;
        self.slock.unlock();
        self.waker.wake();
    }

    /// Thread principal: para de capturar; a sinalização tira a trilha.
    pub fn stopVideo(self: *Session, kind: VideoKind) void {
        const sl = &self.slots[@backingInt(kind)];
        while (!self.slock.tryLock()) std.atomic.spinLoopHint();
        const p = sl.publisher;
        sl.publisher = null;
        if (sl.state != .idle) sl.state = .stopping;
        self.slock.unlock();
        if (p) |x| x.destroy();
        self.waker.wake();
    }

    pub fn videoOn(self: *Session, kind: VideoKind) bool {
        return self.slots[@backingInt(kind)].publisher != null;
    }

    /// Prévia do próprio vídeo (thread principal; vale até `stopVideo`).
    pub fn videoPreview(self: *Session, kind: VideoKind, on: bool) ?*video_mod.Preview {
        const p = self.slots[@backingInt(kind)].publisher orelse return null;
        p.preview_on.store(on, .release);
        return &p.preview;
    }

    pub const VideoStats = struct { w: u16, h: u16, sent: u32, published: bool, failed: bool };

    /// Estatística para a UI (thread principal).
    pub fn videoStats(self: *Session, kind: VideoKind) ?VideoStats {
        const sl = &self.slots[@backingInt(kind)];
        const p = sl.publisher orelse return null;
        return .{ .w = p.enc_w.load(.acquire), .h = p.enc_h.load(.acquire), .sent = p.sent.load(.monotonic), .published = sl.state == .published, .failed = p.failed.load(.acquire) };
    }

    // atalhos da tela (nomes de antes, usados pelo app)
    pub fn startScreen(self: *Session, src: capture.Source) !void {
        return self.startVideo(.screen, src);
    }
    pub fn stopScreen(self: *Session) void {
        self.stopVideo(.screen);
    }
    pub fn sharingScreen(self: *Session) bool {
        return self.videoOn(.screen);
    }
    pub fn screenPreview(self: *Session, on: bool) ?*video_mod.Preview {
        return self.videoPreview(.screen, on);
    }
    pub fn screenStats(self: *Session) ?VideoStats {
        return self.videoStats(.screen);
    }

    fn slotByCid(self: *Session, cid: []const u8) ?VideoKind {
        for (&self.slots, 0..) |*sl, i| if (sl.cid_len > 0 and std.mem.eql(u8, cid, sl.cid[0..sl.cid_len])) return @fromBackingInt(@intCast(i));
        return null;
    }

    /// Thread de sinalização, a cada volta do laço.
    fn videoTick(self: *Session) void {
        while (!self.slock.tryLock()) std.atomic.spinLoopHint();
        defer self.slock.unlock();
        for (&self.slots, 0..) |*sl, i| {
            const kind: VideoKind = @fromBackingInt(@intCast(i));
            switch (sl.state) {
                .sizing => {
                    const p = sl.publisher orelse continue;
                    const w = p.enc_w.load(.acquire);
                    const h = p.enc_h.load(.acquire);
                    if (w == 0 or !self.published.load(.acquire)) { // espera o 1º quadro e o microfone
                        sl.sizing_ticks +%= 1;
                        if (sl.sizing_ticks % 40 == 0) log.debug("{s}: esperando (quadro {d}×{d}, microfone publicado: {})", .{ kind.trackName(), w, h, self.published.load(.acquire) });
                        continue;
                    }
                    self.announceVideo(kind, p, w, h) catch |e| {
                        log.warn("não deu para publicar {s}: {s}", .{ kind.trackName(), @errorName(e) });
                        p.failed.store(true, .release);
                        sl.state = .idle;
                    };
                },
                .stopping => {
                    self.retireVideo(kind);
                    sl.state = .idle;
                },
                else => {},
            }
        }
    }

    /// Cria a trilha VP8 no publisher e pede ao LiveKit para publicar.
    fn announceVideo(self: *Session, kind: VideoKind, p: *screen_mod.Publisher, w: u16, h: u16) !void {
        const sl = &self.slots[@backingInt(kind)];
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        self.video_n += 1;
        var rnd: [4]u8 = undefined;
        self.io.random(&rnd);
        const cid = try std.fmt.bufPrint(&sl.cid, "toca-{s}-{x}", .{ kind.trackName(), std.mem.readInt(u32, &rnd, .little) });
        sl.cid_len = cid.len;
        const mid = try std.fmt.bufPrint(&sl.mid, "v{d}", .{self.video_n});
        sl.mid_len = mid.len;
        var ssrc: u32 = undefined;
        self.io.random(std.mem.asBytes(&ssrc));
        const cidz = try a.dupeSentinel(u8, cid, 0);
        const midz = try a.dupeSentinel(u8, mid, 0);
        var ti: c.rtcTrackInit = std.mem.zeroes(c.rtcTrackInit);
        ti.direction = c.RTC_DIRECTION_SENDONLY;
        ti.codec = c.RTC_CODEC_VP8;
        ti.payloadType = 96;
        ti.ssrc = ssrc;
        ti.mid = midz.ptr;
        ti.name = kind.trackName().ptr;
        ti.msid = if (kind == .camera) "toca-camera" else "toca-stream";
        ti.trackId = cidz.ptr; // o LiveKit casa a trilha pelo cid no msid
        const tr = c.rtcAddTrackEx(self.pub_pc, &ti);
        if (tr < 0) return error.Track;
        var pk: c.rtcPacketizerInit = std.mem.zeroes(c.rtcPacketizerInit);
        pk.ssrc = ssrc;
        pk.cname = "toca";
        pk.payloadType = 96;
        pk.clockRate = 90000;
        pk.maxFragmentSize = 1100;
        if (c.rtcSetVP8Packetizer(tr, &pk) < 0) return error.Packetizer;
        _ = c.rtcChainRtcpSrReporter(tr);
        _ = c.rtcChainRtcpNackResponder(tr, 512);
        c.rtcSetUserPointer(tr, self);
        _ = c.rtcChainPliHandler(tr, onPli);
        sl.tr = tr;
        p.tr.store(tr, .release);
        self.enqueue(try msg.addVideoTrack(a, cid, w, h, kind));
        sl.state = .announced;
        log.debug("{s}: trilha {d} (mid {s}, {d}×{d}) anunciada", .{ kind.trackName(), tr, mid, w, h });
    }

    fn videoPublished(self: *Session, kind: VideoKind, sid: []const u8) void {
        const sl = &self.slots[@backingInt(kind)];
        while (!self.slock.tryLock()) std.atomic.spinLoopHint();
        defer self.slock.unlock();
        const n = @min(sid.len, sl.sid.len);
        @memcpy(sl.sid[0..n], sid[0..n]);
        sl.sid_len = n;
        if (sl.state == .announced) sl.state = .published;
        log.debug("{s} publicada como {s}", .{ kind.trackName(), sid });
        _ = c.rtcSetLocalDescription(self.pub_pc, "offer");
    }

    /// Tira a trilha: pausa no LiveKit e troca a seção por uma inativa (o
    /// SFU despublica quando a renegociação chega).
    fn retireVideo(self: *Session, kind: VideoKind) void {
        const sl = &self.slots[@backingInt(kind)];
        if (sl.tr < 0) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (sl.sid_len > 0) if (msg.mute(a, sl.sid[0..sl.sid_len], true)) |m| self.enqueue(m) else |_| {};
        const sdp = std.fmt.allocPrintSentinel(a, "video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:{s}\r\na=inactive\r\na=rtpmap:96 VP8/90000\r\n", .{sl.mid[0..sl.mid_len]}, 0) catch return;
        const nt = c.rtcAddTrack(self.pub_pc, sdp.ptr);
        log.debug("{s}: trilha {d} retirada (nova descrição inativa {d})", .{ kind.trackName(), sl.tr, nt });
        sl.tr = -1;
        sl.cid_len = 0;
        sl.sid_len = 0;
        _ = c.rtcSetLocalDescription(self.pub_pc, "offer");
    }

    fn onPli(tr: c_int, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        while (!self.slock.tryLock()) std.atomic.spinLoopHint();
        defer self.slock.unlock();
        for (&self.slots) |*sl| if (sl.publisher) |p| if (p.tr.load(.acquire) == tr) p.requestKeyframe();
    }

    // ------------------------------------------------------------ assistir (thread principal)

    /// Começa a assistir uma trilha de vídeo (assina no SFU e cria o Stream).
    pub fn watch(self: *Session, sid: []const u8, w: u32, h: u32) !void {
        if (self.stream(sid) != null) return;
        const st = try video_mod.Stream.create(self.gpa, sid, .{ .ctx = self, .f = postVideoFrame });
        if (!self.putStream(st)) {
            st.destroy();
            return error.TooManyStreams;
        }
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const one = [_][]const u8{sid};
        self.enqueue(try msg.subscription(a, &one, true));
        self.enqueue(try msg.trackSetting(a, sid, 2, w, h));
        log.debug("assistindo {s} ({d}×{d})", .{ sid, w, h });
    }

    /// Muda o tamanho pedido de uma trilha já assistida (o cartão cresceu ou
    /// encolheu): o SFU troca a camada do simulcast, sem reassinar.
    pub fn setWatchSize(self: *Session, sid: []const u8, w: u32, h: u32) void {
        if (self.stream(sid) == null) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        if (msg.trackSetting(arena.allocator(), sid, 2, w, h)) |m| self.enqueue(m) else |_| {}
    }

    fn putStream(self: *Session, st: *video_mod.Stream) bool {
        while (!self.vlock.tryLock()) std.atomic.spinLoopHint();
        defer self.vlock.unlock();
        for (&self.streams) |*slot| if (slot.* == null) {
            slot.* = st;
            return true;
        };
        return false;
    }

    pub fn unwatch(self: *Session, sid: []const u8) void {
        var found: ?*video_mod.Stream = null;
        {
            while (!self.vlock.tryLock()) std.atomic.spinLoopHint();
            defer self.vlock.unlock();
            for (&self.streams) |*slot| if (slot.*) |x| if (std.mem.eql(u8, x.sid(), sid)) {
                found = x;
                slot.* = null;
            };
        }
        const st = found orelse return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const one = [_][]const u8{sid};
        if (msg.subscription(arena.allocator(), &one, false)) |m| self.enqueue(m) else |_| {}
        st.destroy();
        log.debug("parou de assistir {s}", .{sid});
    }

    /// Stream de uma trilha assistida (só a thread principal; vale até unwatch).
    pub fn stream(self: *Session, sid: []const u8) ?*video_mod.Stream {
        for (self.streams) |st| if (st) |x| if (std.mem.eql(u8, x.sid(), sid)) return x;
        return null;
    }

    /// trilha removida (participante saiu / despublicou): libera o decoder
    fn onTrackClosed(tr: c_int, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        log.debug("trilha remota {d} fechada", .{tr});
        {
            while (!self.vlock.tryLock()) std.atomic.spinLoopHint();
            defer self.vlock.unlock();
            for (self.streams) |st| if (st) |x| if (x.tr.load(.acquire) == tr) x.tr.store(-1, .release);
        }
        if (self.audio) |a| a.removeTrack(tr);
        self.ctl.dropTrack(tr);
    }

    fn onFrame(tr: c_int, data: [*c]const u8, size: c_int, info: [*c]const c.rtcFrameInfo, ptr: ?*anyopaque) callconv(.c) void {
        _ = info;
        const self = fromPtr(ptr);
        if (size <= 0 or size > 1500) return;
        _ = self.rx_frames.fetchAdd(1, .monotonic);
        if (self.audio) |a| a.pushOpus(tr, data[0..@intCast(size)]);
    }

    /// Chamado pela thread de áudio a cada 20 ms (opus = null quando mudo).
    fn onAudioFrame(ctx: *anyopaque, opus: ?[]const u8) void {
        const self: *Session = @ptrCast(@alignCast(ctx));
        self.rtp_ts +%= audio_mod.frame;
        const data = opus orelse {
            self.rtp_talking = false;
            return;
        };
        if (!self.published.load(.acquire) or self.mic_track < 0) return;
        if (!c.rtcIsOpen(self.mic_track)) return;
        const rms: f32 = if (self.audio) |a| @bitCast(a.in_level.load(.acquire)) else 0;
        const level = rtp.audioLevel(rms);
        var buf: [rtp.max_header_len + 1500]u8 = undefined;
        const pkt = rtp.writeRtp(&buf, .{
            .seq = self.rtp_seq,
            .ts = self.rtp_ts,
            .ssrc = self.rtp_ssrc,
            // marker no início de cada trecho de fala (RFC 3551)
            .marker = !self.rtp_talking,
            .level = level,
            .voice = level < voice_level_threshold,
            .ext_id = self.level_ext_id.load(.acquire),
        }, data) catch return;
        self.rtp_talking = true;
        if (c.rtcSendMessage(self.mic_track, pkt.ptr, @intCast(pkt.len)) < 0) return;
        self.rtp_seq +%= 1;
        self.rtp_packets +%= 1;
        self.rtp_octets +%= @intCast(data.len);
        _ = self.tx_frames.fetchAdd(1, .monotonic);
        self.maybeSendSr();
    }

    /// abaixo disto (em -dBov) marcamos o pacote como voz ativa
    const voice_level_threshold: u7 = 50;

    /// RTCP Sender Report a cada 5 s (o servidor usa para sincronia e RTT).
    fn maybeSendSr(self: *Session) void {
        const now = Io.Clock.awake.now(self.io).toMilliseconds();
        if (now - self.last_sr_ms < 5000) return;
        self.last_sr_ms = now;
        const real = Io.Clock.real.now(self.io).toNanoseconds();
        var sb: [rtp.sr_len]u8 = undefined;
        const sr = rtp.writeSr(&sb, self.rtp_ssrc, rtp.ntpFromUnixNs(real), self.rtp_ts, self.rtp_packets, self.rtp_octets);
        _ = c.rtcSendMessage(self.mic_track, sr.ptr, @intCast(sr.len));
    }

    // ------------------------------------------------------------ thread

    fn run(self: *Session) void {
        defer self.dead.store(true, .release);
        self.session() catch |err| {
            if (!self.stop.load(.acquire)) {
                var b: [96]u8 = undefined;
                self.status(.failed, i18n.bufPrint(&b, "desconectado ({s})", .{@errorName(err)}) catch i18n.tr("desconectado"));
            }
        };
    }

    fn session(self: *Session) !void {
        var ub: [4096]u8 = undefined;
        const base = std.mem.trimEnd(u8, self.url, "/");
        // padrão do protocolo LiveKit: o token vai na query da conexão de sinalização
        const url = try std.fmt.bufPrint(&ub, "{s}/rtc?access_token={s}&protocol=15&sdk=rust&version=0.1.0&auto_subscribe=0&adaptive_stream=0", .{ base, self.token });
        var sock = try ws_mod.Ws.connect(self.gpa, self.io, &self.http, url, .{ .max_message = 4 * 1024 * 1024 });
        defer {
            // pede para sair educadamente
            var arena = std.heap.ArenaAllocator.init(self.gpa);
            defer arena.deinit();
            if (msg.leave(arena.allocator())) |m| sock.sendBinary(m) catch {} else |_| {}
            sock.deinit();
        }
        self.audio = audio_mod.Audio.create(self.gpa, self.opts.audio, &self.ctl, self.devices(), self, onAudioFrame) catch |err| blk: {
            var b: [96]u8 = undefined;
            self.status(.connecting, i18n.bufPrint(&b, "sem dispositivo de áudio ({s})", .{@errorName(err)}) catch i18n.tr("sem áudio"));
            break :blk null;
        };
        if (self.audio) |a| a.muted.store(self.muted.load(.acquire), .release);
        const fd = sock.fd();
        self.sock_fd.store(fd, .release);
        defer self.sock_fd.store(-1, .release);
        var last_ping: i64 = 0;
        while (!self.stop.load(.acquire)) {
            self.videoTick();
            while (self.outbox.tryPop()) |m| {
                defer self.gpa.free(m);
                try sock.sendBinary(m);
            }
            const now = Io.Clock.awake.now(self.io).toMilliseconds();
            if (now - last_ping >= self.ping_interval_ms) {
                last_ping = now;
                try self.sendPing(&sock, now);
            }
            if (!sock.hasBuffered() and !ws_mod.waitReadable(fd, &self.waker, 250)) continue;
            const m = try sock.read();
            if (m.op != .binary) continue;
            self.handle(m.data) catch |err| switch (err) {
                error.Leave => return error.ServerClosed,
                else => {},
            };
        }
    }

    fn sendPing(self: *Session, sock: *ws_mod.Ws, now: i64) !void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const both = try msg.ping(arena.allocator(), now);
        for (both) |m| try sock.sendBinary(m);
    }

    pub fn handle(self: *Session, data: []const u8) !void {
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| switch (f.num) {
            1 => try self.onJoin(f.data),
            9, 11, 13, 15, 16, 18, 20, 23 => {}, // mute, sala, stream, permissões, refresh, pong… (frequentes)
            12 => try self.onQuality(f.data),
            2 => try self.onAnswer(f.data),
            3 => try self.onOffer(f.data),
            4 => try self.onTrickle(f.data),
            5 => try self.onParticipants(f.data, 1),
            6 => try self.onTrackPublished(f.data),
            8 => {
                self.status(.failed, i18n.tr("o servidor encerrou a chamada"));
                return error.Leave;
            },
            10 => try self.onSpeakers(f.data),
            else => log.debug("sinalização: campo {d} ignorado ({d} bytes)", .{ f.num, f.data.len }),
        };
    }

    fn onJoin(self: *Session, data: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var ice: std.ArrayList([:0]const u8) = .empty;
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| switch (f.num) {
            2 => {
                const p = try parseParticipant(f.data);
                const n = @min(p.sid.len, self.self_sid.len);
                @memcpy(self.self_sid[0..n], p.sid[0..n]);
                self.self_sid_len = n;
                try self.rememberParticipant(p.sid, p.identity);
            },
            3 => try self.onParticipantInfo(f.data),
            5 => try parseIce(a, f.data, &ice),
            11 => if (f.int > 0 and f.int < 120) {
                self.ping_interval_ms = @intCast(f.int * 1000);
            },
            else => {},
        };
        var ptrs = try a.alloc([*c]const u8, ice.items.len);
        for (ice.items, 0..) |s, i| ptrs[i] = s.ptr;
        var cfg: c.rtcConfiguration = std.mem.zeroes(c.rtcConfiguration);
        cfg.iceServers = if (ptrs.len > 0) @ptrCast(ptrs.ptr) else null;
        cfg.iceServersCount = @intCast(ptrs.len);
        // negociação manual nos dois: o answer do subscriber é gerado e enviado
        // em onOffer, junto com o id do offer (ver comentário lá)
        cfg.disableAutoNegotiation = true;
        // O 1º offer do subscriber só tem data channel; o áudio chega em
        // renegociações. Sem isto a libdatachannel cria o transporte sem SRTP
        // e as trilhas nunca abrem ("The connection has no media transport"):
        // nenhum áudio dos outros chegava. Reproduzido em `rtc-loopback renegociar`.
        cfg.forceMediaTransport = true;
        self.pub_pc = c.rtcCreatePeerConnection(&cfg);
        self.sub_pc = c.rtcCreatePeerConnection(&cfg);
        if (self.pub_pc < 0 or self.sub_pc < 0) return error.PeerConnection;
        for ([_]c_int{ self.pub_pc, self.sub_pc }) |pc| {
            c.rtcSetUserPointer(pc, self);
            _ = c.rtcSetLocalDescriptionCallback(pc, onLocalDescription);
            _ = c.rtcSetLocalCandidateCallback(pc, onLocalCandidate);
            _ = c.rtcSetStateChangeCallback(pc, onState);
        }
        _ = c.rtcSetTrackCallback(self.sub_pc, onTrack);
        _ = c.rtcSetDataChannelCallback(self.sub_pc, onDataChannel);

        // trilha do microfone (sempre publicada; "mudo" só para de enviar pacotes)
        var ssrc: u32 = undefined;
        self.io.random(std.mem.asBytes(&ssrc));
        const cid = std.mem.sliceTo(&self.mic_cid, 0);
        const cidz = try a.dupeSentinel(u8, cid[0..@min(cid.len, 19)], 0);
        // descrição SDP própria (com o extmap de nível de áudio) e RTP montado
        // à mão em onAudioFrame — ver rtp.zig
        var sdp_buf: [1024]u8 = undefined;
        const sdp = try rtp.micSdp(&sdp_buf, ssrc, cidz, "0");
        self.rtp_ssrc = ssrc;
        self.io.random(std.mem.asBytes(&self.rtp_seq));
        self.mic_track = c.rtcAddTrack(self.pub_pc, sdp.ptr);
        if (self.mic_track < 0) return error.Track;

        self.enqueue(try msg.addTrack(a, cidz, self.muted.load(.acquire)));
        self.status(.connecting, i18n.tr("negociando mídia…"));
    }

    fn onTrackPublished(self: *Session, data: []const u8) !void {
        var r: proto.Reader = .{ .data = data };
        var cid: []const u8 = "";
        var sid: []const u8 = "";
        while (try r.next()) |f| switch (f.num) {
            1 => cid = f.asString(),
            2 => {
                var tr: proto.Reader = .{ .data = f.data };
                while (try tr.next()) |tf| if (tf.num == 1) {
                    sid = tf.asString();
                };
            },
            else => {},
        };
        if (self.slotByCid(cid)) |k| return self.videoPublished(k, sid);
        if (!std.mem.eql(u8, cid, std.mem.sliceTo(&self.mic_cid, 0)[0..@min(cid.len, 19)])) return;
        const n = @min(sid.len, self.mic_sid.len);
        @memcpy(self.mic_sid[0..n], sid[0..n]);
        self.mic_sid_len = n;
        self.published.store(true, .release);
        _ = c.rtcSetLocalDescription(self.pub_pc, "offer");
    }

    fn sdpOf(data: []const u8) !struct { kind: []const u8, sdp: []const u8, id: u32 } {
        var r: proto.Reader = .{ .data = data };
        var kind: []const u8 = "";
        var sdp: []const u8 = "";
        var id: u32 = 0;
        while (try r.next()) |f| switch (f.num) {
            1 => kind = f.asString(),
            2 => sdp = f.asString(),
            3 => id = @truncate(f.int),
            else => {},
        };
        return .{ .kind = kind, .sdp = sdp, .id = id };
    }

    fn onAnswer(self: *Session, data: []const u8) !void {
        const d = try sdpOf(data);
        log.debug("answer do publisher ({d} bytes)", .{d.sdp.len});
        const z = try self.gpa.dupeSentinel(u8, d.sdp, 0);
        defer self.gpa.free(z);
        const rc = c.rtcSetRemoteDescription(self.pub_pc, z.ptr, "answer");
        if (rc < 0) log.debug("rtcSetRemoteDescription(pub) falhou: {d}", .{rc});
        const ext = rtp.findExtId(d.sdp, rtp.audio_level_uri) orelse 0;
        log.debug("extensão de nível de áudio negociada: id {d}", .{ext});
        self.level_ext_id.store(if (ext <= 14) ext else 0, .release);
    }

    /// Offer do subscriber → answer. O LiveKit manda vários offers seguidos
    /// (um por trilha assinada) e só aceita o answer cujo id bate com o offer
    /// mais recente. O callback de descrição local da libdatachannel é
    /// assíncrono: usar ele fazia o answer do offer N sair com o id de N+1 e o
    /// servidor nunca ligava as trilhas novas (nenhum RTP chegava). Por isso o
    /// answer é gerado e lido aqui mesmo, ainda com o id deste offer.
    fn onOffer(self: *Session, data: []const u8) !void {
        const d = try sdpOf(data);
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const z = try rtp.onlyOpus(a, d.sdp);
        log.debug("offer do subscriber id={d} ({d} bytes, {d} só com Opus)", .{ d.id, d.sdp.len, z.len });
        var rc = c.rtcSetRemoteDescription(self.sub_pc, z.ptr, "offer");
        if (rc < 0) return log.debug("rtcSetRemoteDescription(sub) falhou: {d}", .{rc});
        rc = c.rtcSetLocalDescription(self.sub_pc, "answer");
        if (rc < 0) return log.debug("rtcSetLocalDescription(sub) falhou: {d}", .{rc});
        const buf = try a.alloc(u8, 64 * 1024);
        const n = c.rtcGetLocalDescription(self.sub_pc, buf.ptr, @intCast(buf.len));
        if (n <= 1) return log.debug("rtcGetLocalDescription(sub) falhou: {d}", .{n});
        const answer = std.mem.sliceTo(buf[0..@intCast(n)], 0);
        log.debug("answer do subscriber id={d}:\n{s}", .{ d.id, answer });
        self.sendSdp(2, "answer", answer, d.id);
    }

    fn onTrickle(self: *Session, data: []const u8) !void {
        var r: proto.Reader = .{ .data = data };
        var init_json: []const u8 = "";
        var target: u64 = 0;
        while (try r.next()) |f| switch (f.num) {
            1 => init_json = f.asString(),
            2 => target = f.int,
            else => {},
        };
        if (init_json.len == 0 or init_json.len > 4096) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const Cand = struct { candidate: []const u8 = "", sdpMid: ?[]const u8 = null };
        const cand = std.json.parseFromSliceLeaky(Cand, arena.allocator(), init_json, .{ .ignore_unknown_fields = true }) catch return;
        if (cand.candidate.len == 0) return;
        const cz = try arena.allocator().dupeSentinel(u8, cand.candidate, 0);
        const mz = try arena.allocator().dupeSentinel(u8, cand.sdpMid orelse "0", 0);
        const pc = if (target == 1) self.sub_pc else self.pub_pc;
        if (pc >= 0) _ = c.rtcAddRemoteCandidate(pc, cz.ptr, mz.ptr);
    }

    const PInfo = struct { sid: []const u8 = "", identity: []const u8 = "" };

    pub fn parseParticipant(data: []const u8) !PInfo {
        var r: proto.Reader = .{ .data = data };
        var p: PInfo = .{};
        while (try r.next()) |f| switch (f.num) {
            1 => p.sid = f.asString(),
            2 => p.identity = f.asString(),
            else => {},
        };
        return p;
    }

    fn rememberParticipant(self: *Session, sid: []const u8, identity: []const u8) !void {
        for (self.participants.items) |p| if (std.mem.eql(u8, p.sid, sid)) return;
        if (self.participants.items.len >= 256) return;
        try self.participants.append(self.gpa, .{ .sid = try self.gpa.dupe(u8, sid), .identity = try self.gpa.dupe(u8, identity) });
        self.ctl.setIdentity(sid, identity);
    }

    fn identityOf(self: *Session, sid: []const u8) ?[]const u8 {
        for (self.participants.items) |p| if (std.mem.eql(u8, p.sid, sid)) return p.identity;
        return null;
    }

    /// Somos nós? (o LiveKit também manda ParticipantUpdate do participante
    /// local, com as nossas próprias trilhas)
    fn isSelf(self: *const Session, participant_sid: []const u8) bool {
        return self.self_sid_len > 0 and std.mem.eql(u8, participant_sid, self.self_sid[0..self.self_sid_len]);
    }

    /// ParticipantInfo: lembra identidade e assina trilhas de áudio novas.
    fn onParticipantInfo(self: *Session, data: []const u8) !void {
        const p = try parseParticipant(data);
        try self.rememberParticipant(p.sid, p.identity);
        // Nunca assinar as próprias trilhas: o servidor obedece e devolve o
        // nosso microfone, e a pessoa se ouve (bug do "retorno").
        if (self.isSelf(p.sid)) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        var new_sids: std.ArrayList([]const u8) = .empty;
        var videos: std.ArrayList(model.VideoTrack) = .empty;
        var gone = false;
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| if (f.num == 3 and f.int == 3) {
            gone = true; // DISCONNECTED
        } else if (f.num == 4) {
            var tr: proto.Reader = .{ .data = f.data };
            var sid: []const u8 = "";
            var typ: u64 = 0;
            var vt: model.VideoTrack = .{ .sid = "" };
            var mime: []const u8 = "";
            var source: u64 = 0;
            while (try tr.next()) |tf| switch (tf.num) {
                1 => sid = tf.asString(),
                2 => typ = tf.int,
                4 => vt.muted = tf.int != 0,
                5 => vt.width = @intCast(@min(tf.int, 65535)),
                6 => vt.height = @intCast(@min(tf.int, 65535)),
                9 => source = tf.int,
                11 => mime = tf.asString(),
                else => {},
            };
            if (typ == 1 and sid.len > 0 and sid.len <= 64 and videos.items.len < 8) {
                vt.sid = sid;
                vt.source = if (source == 1) .camera else .screen;
                vt.vp8 = mime.len == 0 or std.ascii.eqlIgnoreCase(mime, "video/vp8");
                try videos.append(arena.allocator(), vt);
                continue;
            }
            if (typ != 0 or sid.len == 0 or self.subscribed.contains(sid)) continue; // só áudio
            try self.subscribed.put(self.gpa, try self.gpa.dupe(u8, sid), {});
            try new_sids.append(arena.allocator(), sid);
        };
        if (new_sids.items.len > 0) log.debug("assinando {d} trilha(s) de {s}", .{ new_sids.items.len, p.identity });
        if (new_sids.items.len > 0) self.enqueue(try msg.subscribe(arena.allocator(), new_sids.items));
        if (gone) videos.clearRetainingCapacity();
        self.postVideos(p.identity, videos.items);
    }

    /// Lista de vídeos de alguém para o app (e para o --voice-check).
    fn postVideos(self: *Session, identity: []const u8, tracks: []const model.VideoTrack) void {
        if (tracks.len == 0) log.debug("vídeo de {s}: nenhum", .{identity});
        for (tracks) |t| log.debug("vídeo de {s}: {s} {s} {d}×{d}{s}{s}", .{ identity, t.sid, @tagName(t.source), t.width, t.height, if (t.muted) i18n.tr(" (pausado)") else "", if (t.vp8) "" else " (codec sem suporte)" });
        self.last_video_count.store(@intCast(@min(tracks.len, 255)), .release);
        if (tracks.len > 0) {
            const n = @min(tracks[0].sid.len, self.last_video_sid.len);
            while (!self.vlock.tryLock()) std.atomic.spinLoopHint();
            @memcpy(self.last_video_sid[0..n], tracks[0].sid[0..n]);
            self.last_video_sid_len = n;
            self.last_video_dims = .{ tracks[0].width, tracks[0].height };
            self.vlock.unlock();
        }
        if (self.opts.quiet) return;
        const s = self.sink orelse return;
        const e = ev.Event.create(self.gpa) catch return;
        const ea = e.alloc();
        const list = ea.alloc(model.VideoTrack, tracks.len) catch return e.destroy(self.gpa);
        for (tracks, list) |t, *o| {
            o.* = t;
            o.sid = ea.dupe(u8, t.sid) catch return e.destroy(self.gpa);
        }
        e.kind = .{ .voice_video = .{ .identity = ea.dupe(u8, identity) catch return e.destroy(self.gpa), .tracks = list } };
        s.post(e);
    }

    fn onParticipants(self: *Session, data: []const u8, field: u32) !void {
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| if (f.num == field) try self.onParticipantInfo(f.data);
    }

    /// ConnectionQualityUpdate: guarda a qualidade que o servidor vê para nós.
    fn onQuality(self: *Session, data: []const u8) !void {
        const me = self.self_sid[0..self.self_sid_len];
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| if (f.num == 1) {
            var qr: proto.Reader = .{ .data = f.data };
            var sid: []const u8 = "";
            var q: u64 = 0;
            while (try qr.next()) |qf| switch (qf.num) {
                1 => sid = qf.asString(),
                2 => q = qf.int,
                else => {},
            };
            if (std.mem.eql(u8, sid, me) and q <= 3) self.quality.store(@intCast(q + 1), .release);
        };
    }

    /// Texto da qualidade da conexão segundo o servidor (null = ainda não veio).
    pub fn qualityText(self: *Session) ?[]const u8 {
        return switch (self.quality.load(.acquire)) {
            1 => i18n.tr("ruim"),
            2 => i18n.tr("boa"),
            3 => i18n.tr("excelente"),
            4 => i18n.tr("perdida"),
            else => null,
        };
    }

    fn onSpeakers(self: *Session, data: []const u8) !void {
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| if (f.num == 1) {
            var sr: proto.Reader = .{ .data = f.data };
            var sid: []const u8 = "";
            var active = false;
            while (try sr.next()) |sf| switch (sf.num) {
                1 => sid = sf.asString(),
                3 => active = sf.asBool(),
                else => {},
            };
            if (self.identityOf(sid)) |id| self.speaking(id, active);
        };
    }
};

/// ICEServer{urls, username, credential} -> strings no formato da libdatachannel
/// ("stun:host:port", "turn:user:pass@host:port?transport=udp").
pub fn parseIce(a: std.mem.Allocator, data: []const u8, out: *std.ArrayList([:0]const u8)) !void {
    var r: proto.Reader = .{ .data = data };
    var urls: std.ArrayList([]const u8) = .empty;
    var user: []const u8 = "";
    var pass: []const u8 = "";
    while (try r.next()) |f| switch (f.num) {
        1 => try urls.append(a, f.asString()),
        2 => user = f.asString(),
        3 => pass = f.asString(),
        else => {},
    };
    for (urls.items) |u| {
        if (out.items.len >= 16) return;
        if (std.mem.startsWith(u8, u, "turn:") or std.mem.startsWith(u8, u, "turns:")) {
            const colon = std.mem.findScalar(u8, u, ':').?;
            var eu: [512]u8 = undefined;
            var ep: [512]u8 = undefined;
            const s = try std.fmt.allocPrintSentinel(a, "{s}:{s}:{s}@{s}", .{
                u[0..colon],
                @import("../net/api.zig").percentEncode(&eu, user) orelse continue,
                @import("../net/api.zig").percentEncode(&ep, pass) orelse continue,
                u[colon + 1 ..],
            }, 0);
            try out.append(a, s);
        } else if (std.mem.startsWith(u8, u, "stun:")) {
            try out.append(a, try a.dupeSentinel(u8, u, 0));
        }
    }
}

test "descrição de trilha de áudio" {
    try std.testing.expect(Session.isAudioDesc("m=audio 9 UDP/TLS/RTP/SAVPF 111"));
    try std.testing.expect(Session.isAudioDesc("audio 9 UDP/TLS/RTP/SAVPF 111"));
    try std.testing.expect(!Session.isAudioDesc("m=video 9 UDP/TLS/RTP/SAVPF 96"));
}

test "não assina a própria trilha (retorno do microfone)" {
    const a = std.testing.allocator;
    var s: Session = .{
        .gpa = a,
        .io = std.testing.io,
        .sink = null,
        .opts = .{},
        .http = undefined,
        .url = &.{},
        .token = &.{},
        .waker = try ws_mod.Waker.init(),
        .outbox = .init(a, std.testing.io),
    };
    defer {
        s.waker.deinit();
        while (s.outbox.tryPop()) |m| a.free(m);
        s.outbox.deinit();
        for (s.participants.items) |p| {
            a.free(p.sid);
            a.free(p.identity);
        }
        s.participants.deinit(a);
        var it = s.subscribed.keyIterator();
        while (it.next()) |k| a.free(k.*);
        s.subscribed.deinit(a);
    }
    const me = "PA_eu";
    @memcpy(s.self_sid[0..me.len], me);
    s.self_sid_len = me.len;

    // ParticipantInfo { sid, identity, tracks: [ TrackInfo { sid, type = AUDIO } ] }
    const info = struct {
        fn make(al: std.mem.Allocator, psid: []const u8, tsid: []const u8) ![]u8 {
            var t: proto.Writer = .init(al);
            defer t.buf.deinit(al);
            try t.string(1, tsid);
            try t.uint(2, 0);
            var p: proto.Writer = .init(al);
            defer p.buf.deinit(al);
            try p.string(1, psid);
            try p.string(2, "user");
            try p.message(4, &t);
            return al.dupe(u8, p.buf.items);
        }
    }.make;
    const mine = try info(a, me, "TR_meu_mic");
    defer a.free(mine);
    try s.onParticipantInfo(mine);
    try std.testing.expectEqual(@as(usize, 0), s.subscribed.count());
    try std.testing.expect(s.outbox.tryPop() == null);

    const other = try info(a, "PA_outra", "TR_mic_dela");
    defer a.free(other);
    try s.onParticipantInfo(other);
    try std.testing.expect(s.subscribed.contains("TR_mic_dela"));
}
