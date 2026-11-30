//! Sessão de voz: sinalização LiveKit (WebSocket + protobuf), duas
//! PeerConnections WebRTC (publicação e assinatura) via libdatachannel e o
//! pipeline de áudio Opus. O transporte de mídia é DTLS-SRTP (obrigatório
//! no WebRTC) — o servidor de voz nunca recebe áudio em claro pela rede.
const std = @import("std");
const Io = std.Io;
const c = @import("c");
const proto = @import("proto.zig");
const audio_mod = @import("audio.zig");
const ws_mod = @import("../net/ws.zig");
const Queue = @import("../util/queue.zig").Queue;
const ev = @import("../events.zig");
const Sink = @import("../net/bonfire.zig").Sink;

pub const Options = struct {
    muted: bool = true,
    mic_gain: u8 = 100,
    out_volume: u8 = 100,
    audio: audio_mod.Mode = .sdl,
    /// só testes: não posta eventos de UI
    quiet: bool = false,
};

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
    /// SignalRequest.mute (5)
    pub fn mute(a: std.mem.Allocator, sid: []const u8, muted: bool) ![]const u8 {
        var m = proto.Writer.init(a);
        try m.string(1, sid);
        try m.boolean(2, muted);
        return wrap(a, 5, &m);
    }
    /// SignalRequest.subscription (6)
    pub fn subscribe(a: std.mem.Allocator, sids: []const []const u8) ![]const u8 {
        var sub = proto.Writer.init(a);
        for (sids) |sid| try sub.string(1, sid);
        try sub.boolean(2, true);
        return wrap(a, 6, &sub);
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

    pub_pc: c_int = -1,
    sub_pc: c_int = -1,
    mic_track: c_int = -1,
    mic_cid: [20]u8 = undefined,
    mic_sid: [64]u8 = undefined,
    mic_sid_len: usize = 0,
    published: std.atomic.Value(bool) = .init(false),
    muted: std.atomic.Value(bool) = .init(true),
    rtp_ts: u32 = 0,
    connected: std.atomic.Value(bool) = .init(false),
    /// a thread de sinalização terminou (erro ou servidor encerrou)
    dead: std.atomic.Value(bool) = .init(false),

    // só a thread de sinalização mexe nestes
    participants: std.ArrayList(Participant) = .empty,
    subscribed: std.StringHashMapUnmanaged(void) = .empty,
    self_sid: [64]u8 = undefined,
    self_sid_len: usize = 0,
    ping_interval_ms: i64 = 5000,
    last_offer_id: u32 = 0,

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
        if (self.thread) |t| t.join();
        if (self.audio) |a| a.destroy();
        if (self.pub_pc >= 0) _ = c.rtcDeletePeerConnection(self.pub_pc);
        if (self.sub_pc >= 0) _ = c.rtcDeletePeerConnection(self.sub_pc);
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

    pub fn outLevel(self: *Session) f32 {
        return if (self.audio) |a| a.outLevel() else 0;
    }

    /// Nível (RMS 0..1) do microfone, mesmo quando mudo.
    pub fn inLevel(self: *Session) f32 {
        const a = self.audio orelse return 0;
        return @bitCast(a.in_level.load(.acquire));
    }

    // ------------------------------------------------------------ eventos p/ UI

    fn status(self: *Session, connected: bool, info: []const u8) void {
        if (self.opts.quiet) return;
        const s = self.sink orelse return;
        const e = ev.Event.create(self.gpa) catch return;
        e.kind = .{ .voice_status = .{ .connected = connected, .info = e.alloc().dupe(u8, info) catch "" } };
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
        if (pc == self.pub_pc and std.mem.eql(u8, t, "offer")) {
            self.sendSdp(1, "offer", s, 0);
        } else if (pc == self.sub_pc and std.mem.eql(u8, t, "answer")) {
            self.sendSdp(2, "answer", s, self.last_offer_id);
        }
    }

    fn onLocalCandidate(pc: c_int, cand: [*c]const u8, mid: [*c]const u8, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        self.enqueue(msg.trickle(arena.allocator(), std.mem.span(cand), std.mem.span(mid), if (pc == self.sub_pc) 1 else 0) catch return);
    }

    fn onState(pc: c_int, state: c.rtcState, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        if (pc != self.sub_pc) return;
        switch (state) {
            c.RTC_CONNECTED => {
                if (!self.connected.swap(true, .acq_rel)) self.status(true, "conectado");
            },
            c.RTC_FAILED => self.status(false, "falha na conexão de mídia (ICE/DTLS)"),
            else => {},
        }
    }

    fn onTrack(pc: c_int, tr: c_int, ptr: ?*anyopaque) callconv(.c) void {
        const self = fromPtr(ptr);
        _ = pc;
        var desc: [4096]u8 = undefined;
        const n = c.rtcGetTrackDescription(tr, &desc, desc.len);
        if (n > 0 and !std.mem.startsWith(u8, desc[0..@intCast(n)], "audio")) return;
        c.rtcSetUserPointer(tr, self);
        _ = c.rtcSetOpusDepacketizer(tr);
        _ = c.rtcChainRtcpReceivingSession(tr);
        _ = c.rtcSetFrameCallback(tr, onFrame);
    }

    fn onFrame(tr: c_int, data: [*c]const u8, size: c_int, info: [*c]const c.rtcFrameInfo, ptr: ?*anyopaque) callconv(.c) void {
        _ = info;
        const self = fromPtr(ptr);
        if (size <= 0 or size > 1500) return;
        if (self.audio) |a| a.pushOpus(tr, data[0..@intCast(size)]);
    }

    /// Chamado pela thread de áudio a cada 20 ms (opus = null quando mudo).
    fn onAudioFrame(ctx: *anyopaque, opus: ?[]const u8) void {
        const self: *Session = @ptrCast(@alignCast(ctx));
        self.rtp_ts +%= audio_mod.frame;
        const data = opus orelse return;
        if (!self.published.load(.acquire) or self.mic_track < 0) return;
        if (!c.rtcIsOpen(self.mic_track)) return;
        _ = c.rtcSetTrackRtpTimestamp(self.mic_track, self.rtp_ts);
        _ = c.rtcSendMessage(self.mic_track, data.ptr, @intCast(data.len));
    }

    // ------------------------------------------------------------ thread

    fn run(self: *Session) void {
        defer self.dead.store(true, .release);
        self.session() catch |err| {
            if (!self.stop.load(.acquire)) {
                var b: [96]u8 = undefined;
                self.status(false, std.fmt.bufPrint(&b, "desconectado ({s})", .{@errorName(err)}) catch "desconectado");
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
        self.audio = audio_mod.Audio.create(self.gpa, self.opts.audio, self, onAudioFrame) catch |err| blk: {
            var b: [96]u8 = undefined;
            self.status(false, std.fmt.bufPrint(&b, "sem dispositivo de áudio ({s})", .{@errorName(err)}) catch "sem áudio");
            break :blk null;
        };
        if (self.audio) |a| {
            a.muted.store(self.muted.load(.acquire), .release);
            a.gain = @as(f32, @floatFromInt(self.opts.mic_gain)) / 100.0;
            a.volume = @as(f32, @floatFromInt(self.opts.out_volume)) / 100.0;
        }
        const fd = sock.fd();
        var last_ping: i64 = 0;
        while (!self.stop.load(.acquire)) {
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
            2 => try self.onAnswer(f.data),
            3 => try self.onOffer(f.data),
            4 => try self.onTrickle(f.data),
            5 => try self.onParticipants(f.data, 1),
            6 => try self.onTrackPublished(f.data),
            8 => {
                self.status(false, "o servidor encerrou a chamada");
                return error.Leave;
            },
            10 => try self.onSpeakers(f.data),
            else => {},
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
        cfg.disableAutoNegotiation = true;
        self.pub_pc = c.rtcCreatePeerConnection(&cfg);
        cfg.disableAutoNegotiation = false;
        self.sub_pc = c.rtcCreatePeerConnection(&cfg);
        if (self.pub_pc < 0 or self.sub_pc < 0) return error.PeerConnection;
        for ([_]c_int{ self.pub_pc, self.sub_pc }) |pc| {
            c.rtcSetUserPointer(pc, self);
            _ = c.rtcSetLocalDescriptionCallback(pc, onLocalDescription);
            _ = c.rtcSetLocalCandidateCallback(pc, onLocalCandidate);
            _ = c.rtcSetStateChangeCallback(pc, onState);
        }
        _ = c.rtcSetTrackCallback(self.sub_pc, onTrack);

        // trilha do microfone (sempre publicada; "mudo" só para de enviar pacotes)
        var ssrc: u32 = undefined;
        self.io.random(std.mem.asBytes(&ssrc));
        const cid = std.mem.sliceTo(&self.mic_cid, 0);
        const cidz = try a.dupeSentinel(u8, cid[0..@min(cid.len, 19)], 0);
        var ti: c.rtcTrackInit = std.mem.zeroes(c.rtcTrackInit);
        ti.direction = c.RTC_DIRECTION_SENDONLY;
        ti.codec = c.RTC_CODEC_OPUS;
        ti.payloadType = 111;
        ti.ssrc = ssrc;
        ti.mid = "0";
        ti.name = "microphone";
        ti.msid = "toca-stream";
        ti.trackId = cidz.ptr;
        self.mic_track = c.rtcAddTrackEx(self.pub_pc, &ti);
        if (self.mic_track < 0) return error.Track;
        var pk: c.rtcPacketizerInit = std.mem.zeroes(c.rtcPacketizerInit);
        pk.ssrc = ssrc;
        pk.cname = "toca";
        pk.payloadType = 111;
        pk.clockRate = audio_mod.rate;
        pk.timestamp = self.rtp_ts;
        var seq: u16 = undefined;
        self.io.random(std.mem.asBytes(&seq));
        pk.sequenceNumber = seq;
        _ = c.rtcSetOpusPacketizer(self.mic_track, &pk);
        _ = c.rtcChainRtcpSrReporter(self.mic_track);
        _ = c.rtcChainRtcpNackResponder(self.mic_track, 256);

        self.enqueue(try msg.addTrack(a, cidz, self.muted.load(.acquire)));
        self.status(false, "negociando mídia…");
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
        const z = try self.gpa.dupeSentinel(u8, d.sdp, 0);
        defer self.gpa.free(z);
        _ = c.rtcSetRemoteDescription(self.pub_pc, z.ptr, "answer");
    }

    fn onOffer(self: *Session, data: []const u8) !void {
        const d = try sdpOf(data);
        self.last_offer_id = d.id;
        const z = try self.gpa.dupeSentinel(u8, d.sdp, 0);
        defer self.gpa.free(z);
        _ = c.rtcSetRemoteDescription(self.sub_pc, z.ptr, "offer");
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
    }

    fn identityOf(self: *Session, sid: []const u8) ?[]const u8 {
        for (self.participants.items) |p| if (std.mem.eql(u8, p.sid, sid)) return p.identity;
        return null;
    }

    /// ParticipantInfo: lembra identidade e assina trilhas de áudio novas.
    fn onParticipantInfo(self: *Session, data: []const u8) !void {
        const p = try parseParticipant(data);
        try self.rememberParticipant(p.sid, p.identity);
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        var new_sids: std.ArrayList([]const u8) = .empty;
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| if (f.num == 4) {
            var tr: proto.Reader = .{ .data = f.data };
            var sid: []const u8 = "";
            var typ: u64 = 0;
            while (try tr.next()) |tf| switch (tf.num) {
                1 => sid = tf.asString(),
                2 => typ = tf.int,
                else => {},
            };
            if (typ != 0 or sid.len == 0 or self.subscribed.contains(sid)) continue; // só áudio
            try self.subscribed.put(self.gpa, try self.gpa.dupe(u8, sid), {});
            try new_sids.append(arena.allocator(), sid);
        };
        if (new_sids.items.len > 0) self.enqueue(try msg.subscribe(arena.allocator(), new_sids.items));
    }

    fn onParticipants(self: *Session, data: []const u8, field: u32) !void {
        var r: proto.Reader = .{ .data = data };
        while (try r.next()) |f| if (f.num == field) try self.onParticipantInfo(f.data);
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
