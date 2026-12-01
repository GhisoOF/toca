//! Áudio da voz: captura/reprodução (SDL2 — funciona com PipeWire, Pulse e
//! ALSA), codificação Opus e mixagem dos participantes.
//! Também tem um modo "sintético" (tom senoidal + medidor) usado nos testes.
const std = @import("std");
const c = @import("c");

pub const rate = 48000;
pub const frame = 960; // 20 ms
const ring_cap = rate; // 1 s por participante
const start_cushion = frame * 3; // 60 ms antes de começar a tocar

pub const Mode = enum { sdl, synthetic };

pub const FrameFn = *const fn (ctx: *anyopaque, opus: ?[]const u8) void;

/// Ajustes de áudio compartilhados entre a UI (thread principal), a
/// sinalização e os callbacks de áudio. Tudo de tamanho fixo (sem alocação) e
/// protegido por atomics ou por um spinlock curto.
pub const Controls = struct {
    pub const max_id = 64;
    const Slot = struct { key: [max_id]u8 = undefined, key_len: u8 = 0, val: [max_id]u8 = undefined, val_len: u8 = 0 };
    const VolSlot = struct { id: [max_id]u8 = undefined, len: u8 = 0, pct: u16 = 100 };

    /// ganho do microfone e volume geral, em % (0–200)
    gain_pct: std.atomic.Value(u16) = .init(100),
    volume_pct: std.atomic.Value(u16) = .init(100),
    /// muda sempre que uma tabela abaixo muda: os fluxos recalculam o volume
    gen: std.atomic.Value(u32) = .init(1),
    lock: std.atomic.Mutex = .unlocked,
    /// trilha da libdatachannel → sid do participante (do msid da trilha)
    tracks: [64]struct { tr: i32 = -1, sid: Slot = .{} } = @splat(.{}),
    /// sid do participante → identidade (id do usuário no Stoat)
    idents: [64]Slot = @splat(.{}),
    /// identidade → volume em % (só os diferentes de 100)
    vols: [128]VolSlot = @splat(.{}),

    fn acquire(self: *Controls) void {
        while (!self.lock.tryLock()) std.atomic.spinLoopHint();
    }

    fn copy(dst: *[max_id]u8, src: []const u8) u8 {
        const n = @min(src.len, max_id);
        @memcpy(dst[0..n], src[0..n]);
        return @intCast(n);
    }

    pub fn setTrackSid(self: *Controls, tr: i32, sid: []const u8) void {
        self.acquire();
        defer self.lock.unlock();
        var free: ?usize = null;
        for (&self.tracks, 0..) |*t, i| {
            if (t.tr == tr) {
                t.sid.key_len = copy(&t.sid.key, sid);
                _ = self.gen.fetchAdd(1, .release);
                return;
            }
            if (t.tr == -1 and free == null) free = i;
        }
        const i = free orelse return;
        self.tracks[i] = .{ .tr = tr };
        self.tracks[i].sid.key_len = copy(&self.tracks[i].sid.key, sid);
        _ = self.gen.fetchAdd(1, .release);
    }

    pub fn dropTrack(self: *Controls, tr: i32) void {
        self.acquire();
        defer self.lock.unlock();
        for (&self.tracks) |*t| if (t.tr == tr) {
            t.* = .{};
        };
    }

    pub fn setIdentity(self: *Controls, sid: []const u8, ident: []const u8) void {
        self.acquire();
        defer self.lock.unlock();
        var free: ?usize = null;
        for (&self.idents, 0..) |*sl, i| {
            if (sl.key_len > 0 and std.mem.eql(u8, sl.key[0..sl.key_len], sid)) return;
            if (sl.key_len == 0 and free == null) free = i;
        }
        const i = free orelse return;
        self.idents[i].key_len = copy(&self.idents[i].key, sid);
        self.idents[i].val_len = copy(&self.idents[i].val, ident);
        _ = self.gen.fetchAdd(1, .release);
    }

    /// Volume local de um usuário (100 = normal). Vale para a call atual e as
    /// próximas (a UI guarda no config.json).
    pub fn setUserVolume(self: *Controls, ident: []const u8, pct: u16) void {
        self.acquire();
        defer self.lock.unlock();
        defer _ = self.gen.fetchAdd(1, .release);
        var free: ?usize = null;
        for (&self.vols, 0..) |*v, i| {
            if (v.len > 0 and std.mem.eql(u8, v.id[0..v.len], ident)) {
                if (pct == 100) v.* = .{} else v.pct = pct;
                return;
            }
            if (v.len == 0 and free == null) free = i;
        }
        if (pct == 100) return;
        const i = free orelse return;
        self.vols[i].len = copy(&self.vols[i].id, ident);
        self.vols[i].pct = pct;
    }

    /// % de volume de uma trilha: trilha → sid → identidade → volume.
    pub fn trackVolume(self: *Controls, tr: i32) u16 {
        self.acquire();
        defer self.lock.unlock();
        const sid = for (&self.tracks) |*t| {
            if (t.tr == tr) break t.sid.key[0..t.sid.key_len];
        } else return 100;
        const ident = for (&self.idents) |*sl| {
            if (sl.key_len > 0 and std.mem.eql(u8, sl.key[0..sl.key_len], sid)) break sl.val[0..sl.val_len];
        } else return 100;
        for (&self.vols) |*v| if (v.len > 0 and std.mem.eql(u8, v.id[0..v.len], ident)) return v.pct;
        return 100;
    }
};

/// Pega o sid do participante do `a=msid:` da descrição de uma trilha
/// recebida. O LiveKit usa "PA_xxx|TR_xxx" como id do stream (às vezes só
/// "PA_xxx").
pub fn msidParticipant(desc: []const u8) ?[]const u8 {
    const key = "a=msid:";
    const i = std.mem.find(u8, desc, key) orelse return null;
    const rest = desc[i + key.len ..];
    const end = std.mem.findAny(u8, rest, "| \r\n") orelse rest.len;
    if (end == 0) return null;
    return rest[0..end];
}

test "msid → participante" {
    try std.testing.expectEqualStrings("PA_abc", msidParticipant("m=audio 9\r\na=msid:PA_abc|TR_x TR_x\r\n").?);
    try std.testing.expectEqualStrings("PA_abc", msidParticipant("a=msid:PA_abc TR_x").?);
    try std.testing.expect(msidParticipant("m=audio 9\r\n") == null);
}

test "volume por usuário via trilha" {
    var ctl: Controls = .{};
    try std.testing.expectEqual(@as(u16, 100), ctl.trackVolume(7));
    ctl.setTrackSid(7, "PA_1");
    ctl.setIdentity("PA_1", "01USER");
    ctl.setUserVolume("01USER", 40);
    try std.testing.expectEqual(@as(u16, 40), ctl.trackVolume(7));
    ctl.setUserVolume("01USER", 100); // volta ao normal: some da tabela
    try std.testing.expectEqual(@as(u16, 100), ctl.trackVolume(7));
    ctl.dropTrack(7);
    try std.testing.expectEqual(@as(u16, 100), ctl.trackVolume(7));
}

const Stream = struct {
    id: i32,
    dec: *c.OpusDecoder,
    /// volume desta trilha (0–2) e a geração de `Controls` em que foi lido
    vol: f32 = 1,
    vol_gen: u32 = 0,
    ring: [ring_cap]i16 = undefined,
    head: usize = 0,
    len: usize = 0,
    playing: bool = false,
    level: f32 = 0,

    fn push(s: *Stream, pcm: []const i16) void {
        for (pcm) |v| {
            if (s.len == ring_cap) {
                s.head = (s.head + 1) % ring_cap;
                s.len -= 1;
            }
            s.ring[(s.head + s.len) % ring_cap] = v;
            s.len += 1;
        }
    }
};

pub const Audio = struct {
    gpa: std.mem.Allocator,
    mode: Mode,
    on_frame: FrameFn,
    ctx: *anyopaque,
    enc: *c.OpusEncoder,
    cap_dev: c.SDL_AudioDeviceID = 0,
    play_dev: c.SDL_AudioDeviceID = 0,
    pending: [frame]i16 = undefined,
    pending_len: usize = 0,
    muted: std.atomic.Value(bool) = .init(true),
    deafened: std.atomic.Value(bool) = .init(false),
    ctl: *Controls,
    lock: std.atomic.Mutex = .unlocked,
    streams: std.ArrayList(*Stream) = .empty,
    stop: std.atomic.Value(bool) = .init(false),
    synth_threads: [2]?std.Thread = .{ null, null },
    /// nível (RMS 0..1) do que está sendo tocado — usado pelos testes e pela UI
    out_level: std.atomic.Value(u32) = .init(0),
    in_level: std.atomic.Value(u32) = .init(0),
    synth_phase: f32 = 0,

    /// Dispositivos por nome (null = padrão do sistema), como listados por
    /// `listDevices`.
    pub const Devices = struct { mic: ?[:0]const u8 = null, out: ?[:0]const u8 = null };

    pub fn create(gpa: std.mem.Allocator, mode: Mode, ctl: *Controls, devs: Devices, ctx: *anyopaque, on_frame: FrameFn) !*Audio {
        var err: c_int = 0;
        const enc = c.opus_encoder_create(rate, 1, c.OPUS_APPLICATION_VOIP, &err) orelse return error.OpusInit;
        if (err != c.OPUS_OK) return error.OpusInit;
        _ = c.opus_encoder_ctl(enc, c.OPUS_SET_BITRATE_REQUEST, @as(c_int, 48000));
        _ = c.opus_encoder_ctl(enc, c.OPUS_SET_INBAND_FEC_REQUEST, @as(c_int, 1));
        _ = c.opus_encoder_ctl(enc, c.OPUS_SET_PACKET_LOSS_PERC_REQUEST, @as(c_int, 5));
        const self = try gpa.create(Audio);
        self.* = .{ .gpa = gpa, .mode = mode, .on_frame = on_frame, .ctx = ctx, .enc = enc, .ctl = ctl };
        errdefer gpa.destroy(self);
        switch (mode) {
            .sdl => {
                if (c.SDL_InitSubSystem(c.SDL_INIT_AUDIO) != 0) return error.NoAudio;
                errdefer c.SDL_QuitSubSystem(c.SDL_INIT_AUDIO);
                try self.openSdl(devs);
            },
            .synthetic => {
                self.synth_threads[0] = try std.Thread.spawn(.{}, synthSource, .{self});
                self.synth_threads[1] = try std.Thread.spawn(.{}, synthSink, .{self});
            },
        }
        return self;
    }

    pub fn destroy(self: *Audio) void {
        self.stop.store(true, .release);
        for (self.synth_threads) |t| if (t) |th| th.join();
        if (self.cap_dev != 0) c.SDL_CloseAudioDevice(self.cap_dev);
        if (self.play_dev != 0) c.SDL_CloseAudioDevice(self.play_dev);
        if (self.mode == .sdl) c.SDL_QuitSubSystem(c.SDL_INIT_AUDIO);
        c.opus_encoder_destroy(self.enc);
        for (self.streams.items) |s| {
            c.opus_decoder_destroy(s.dec);
            self.gpa.destroy(s);
        }
        self.streams.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    fn openSdl(self: *Audio, devs: Devices) !void {
        var want: c.SDL_AudioSpec = std.mem.zeroes(c.SDL_AudioSpec);
        want.freq = rate;
        want.format = c.AUDIO_S16SYS;
        want.channels = 1;
        want.samples = frame / 2;
        want.userdata = self;
        want.callback = playCb;
        var have: c.SDL_AudioSpec = undefined;
        // dispositivo escolhido que sumiu (USB desligado…): cai no padrão
        self.play_dev = c.SDL_OpenAudioDevice(if (devs.out) |d| d.ptr else null, 0, &want, &have, 0);
        if (self.play_dev == 0 and devs.out != null) self.play_dev = c.SDL_OpenAudioDevice(null, 0, &want, &have, 0);
        if (self.play_dev == 0) return error.NoAudio;
        want.callback = captureCb;
        self.cap_dev = c.SDL_OpenAudioDevice(if (devs.mic) |d| d.ptr else null, 1, &want, &have, 0);
        if (self.cap_dev == 0 and devs.mic != null) self.cap_dev = c.SDL_OpenAudioDevice(null, 1, &want, &have, 0);
        // sem microfone ainda dá para ouvir
        c.SDL_PauseAudioDevice(self.play_dev, 0);
        if (self.cap_dev != 0) c.SDL_PauseAudioDevice(self.cap_dev, 0);
    }

    /// Troca os dispositivos no meio da call (fecha e reabre os dois).
    pub fn reopen(self: *Audio, devs: Devices) !void {
        if (self.mode != .sdl) return;
        if (self.cap_dev != 0) c.SDL_CloseAudioDevice(self.cap_dev);
        if (self.play_dev != 0) c.SDL_CloseAudioDevice(self.play_dev);
        self.cap_dev = 0;
        self.play_dev = 0;
        self.pending_len = 0;
        try self.openSdl(devs);
    }

    fn lockMix(self: *Audio) void {
        while (!self.lock.tryLock()) std.atomic.spinLoopHint();
    }

    // ------------------------------------------------------------ captura

    fn feed(self: *Audio, samples: []const i16) void {
        var i: usize = 0;
        while (i < samples.len) {
            const n = @min(frame - self.pending_len, samples.len - i);
            @memcpy(self.pending[self.pending_len..][0..n], samples[i..][0..n]);
            self.pending_len += n;
            i += n;
            if (self.pending_len == frame) {
                self.pending_len = 0;
                self.encodeFrame();
            }
        }
    }

    fn encodeFrame(self: *Audio) void {
        var sum: f32 = 0;
        const gain = @as(f32, @floatFromInt(self.ctl.gain_pct.load(.acquire))) / 100.0;
        for (&self.pending) |*v| {
            const g = @as(f32, @floatFromInt(v.*)) * gain;
            v.* = @intFromFloat(std.math.clamp(g, -32768, 32767));
            const f = @as(f32, @floatFromInt(v.*)) / 32768.0;
            sum += f * f;
        }
        self.in_level.store(@bitCast(@sqrt(sum / frame)), .release);
        if (self.muted.load(.acquire)) {
            self.on_frame(self.ctx, null);
            return;
        }
        var out: [1500]u8 = undefined;
        const n = c.opus_encode(self.enc, &self.pending, frame, &out, out.len);
        if (n <= 0) {
            self.on_frame(self.ctx, null);
            return;
        }
        self.on_frame(self.ctx, out[0..@intCast(n)]);
    }

    fn captureCb(ud: ?*anyopaque, stream: [*c]u8, len: c_int) callconv(.c) void {
        const self: *Audio = @ptrCast(@alignCast(ud));
        const samples: [*]const i16 = @ptrCast(@alignCast(stream));
        self.feed(samples[0..@intCast(@divTrunc(len, 2))]);
    }

    // ------------------------------------------------------------ recepção

    /// Chamado pelas threads da libdatachannel com um pacote Opus de `track`.
    pub fn pushOpus(self: *Audio, track: i32, data: []const u8) void {
        var pcm: [5760]i16 = undefined;
        self.lockMix();
        defer self.lock.unlock();
        const s = self.streamFor(track) orelse return;
        const n = c.opus_decode(s.dec, data.ptr, @intCast(data.len), &pcm, pcm.len, 0);
        if (n <= 0) return;
        s.push(pcm[0..@intCast(n)]);
    }

    fn streamFor(self: *Audio, track: i32) ?*Stream {
        for (self.streams.items) |s| if (s.id == track) return s;
        if (self.streams.items.len >= 64) return null;
        var err: c_int = 0;
        const dec = c.opus_decoder_create(rate, 1, &err) orelse return null;
        const s = self.gpa.create(Stream) catch {
            c.opus_decoder_destroy(dec);
            return null;
        };
        s.* = .{ .id = track, .dec = dec };
        self.streams.append(self.gpa, s) catch {
            c.opus_decoder_destroy(dec);
            self.gpa.destroy(s);
            return null;
        };
        return s;
    }

    pub fn removeTrack(self: *Audio, track: i32) void {
        self.lockMix();
        defer self.lock.unlock();
        for (self.streams.items, 0..) |s, i| if (s.id == track) {
            c.opus_decoder_destroy(s.dec);
            self.gpa.destroy(s);
            _ = self.streams.swapRemove(i);
            return;
        };
    }

    fn mix(self: *Audio, out: []i16) void {
        @memset(out, 0);
        var acc: [frame * 4]i32 = undefined;
        const n = @min(out.len, acc.len);
        @memset(acc[0..n], 0);
        const gen = self.ctl.gen.load(.acquire);
        self.lockMix();
        for (self.streams.items) |s| {
            if (s.vol_gen != gen) {
                s.vol = @as(f32, @floatFromInt(self.ctl.trackVolume(s.id))) / 100.0;
                s.vol_gen = gen;
            }
            if (!s.playing) {
                if (s.len < start_cushion) continue;
                s.playing = true;
            }
            const take = @min(n, s.len);
            if (s.vol == 1) {
                for (0..take) |i| acc[i] += s.ring[(s.head + i) % ring_cap];
            } else {
                for (0..take) |i| acc[i] += @intFromFloat(@as(f32, @floatFromInt(s.ring[(s.head + i) % ring_cap])) * s.vol);
            }
            s.head = (s.head + take) % ring_cap;
            s.len -= take;
            if (s.len == 0) s.playing = false;
        }
        self.lock.unlock();
        const deaf = self.deafened.load(.acquire);
        const volume = @as(f32, @floatFromInt(self.ctl.volume_pct.load(.acquire))) / 100.0;
        var sum: f32 = 0;
        for (0..n) |i| {
            const v = @as(f32, @floatFromInt(acc[i])) * volume;
            const cl: i16 = @intFromFloat(std.math.clamp(v, -32768, 32767));
            out[i] = if (deaf) 0 else cl;
            const f = @as(f32, @floatFromInt(cl)) / 32768.0;
            sum += f * f;
        }
        self.out_level.store(@bitCast(@sqrt(sum / @as(f32, @floatFromInt(@max(1, n))))), .release);
    }

    fn playCb(ud: ?*anyopaque, stream: [*c]u8, len: c_int) callconv(.c) void {
        const self: *Audio = @ptrCast(@alignCast(ud));
        const samples: [*]i16 = @ptrCast(@alignCast(stream));
        self.mix(samples[0..@intCast(@divTrunc(len, 2))]);
    }

    pub fn outLevel(self: *Audio) f32 {
        return @bitCast(self.out_level.load(.acquire));
    }

    pub fn inLevel(self: *Audio) f32 {
        return @bitCast(self.in_level.load(.acquire));
    }

    // ------------------------------------------------------------ sintético

    fn sleepMs(ms: u64) void {
        var ts: std.c.timespec = .{ .sec = 0, .nsec = @intCast(ms * 1_000_000) };
        _ = std.c.nanosleep(&ts, null);
    }

    fn synthSource(self: *Audio) void {
        var buf: [frame]i16 = undefined;
        while (!self.stop.load(.acquire)) {
            for (&buf) |*v| {
                v.* = @intFromFloat(@sin(self.synth_phase) * 9000.0);
                self.synth_phase += 2.0 * std.math.pi * 440.0 / @as(f32, rate);
                if (self.synth_phase > 2.0 * std.math.pi) self.synth_phase -= 2.0 * std.math.pi;
            }
            self.feed(&buf);
            sleepMs(20);
        }
    }

    fn synthSink(self: *Audio) void {
        var buf: [frame]i16 = undefined;
        while (!self.stop.load(.acquire)) {
            self.mix(&buf);
            sleepMs(20);
        }
    }
};

/// Nomes dos dispositivos de captura (`capture`) ou reprodução, alocados em
/// `a`. Precisa do subsistema de áudio do SDL iniciado.
pub fn listDevices(a: std.mem.Allocator, capture: bool) []const [:0]const u8 {
    const n = c.SDL_GetNumAudioDevices(@intFromBool(capture));
    if (n <= 0) return &.{};
    const out = a.alloc([:0]const u8, @intCast(@min(n, 64))) catch return &.{};
    var k: usize = 0;
    for (0..out.len) |i| {
        const nm = c.SDL_GetAudioDeviceName(@intCast(i), @intFromBool(capture)) orelse continue;
        out[k] = a.dupeSentinel(u8, std.mem.span(nm), 0) catch continue;
        k += 1;
    }
    return out[0..k];
}

/// Medidor do microfone para a tela de áudio fora da call: abre só a captura
/// e calcula o nível (RMS com o ganho escolhido), sem codificar nem enviar.
pub const Meter = struct {
    dev: c.SDL_AudioDeviceID = 0,
    gain_pct: std.atomic.Value(u16) = .init(100),
    level: std.atomic.Value(u32) = .init(0),

    /// `self` precisa ter endereço estável enquanto aberto (vai no callback).
    pub fn open(self: *Meter, mic: ?[:0]const u8) void {
        self.close();
        var want: c.SDL_AudioSpec = std.mem.zeroes(c.SDL_AudioSpec);
        want.freq = rate;
        want.format = c.AUDIO_S16SYS;
        want.channels = 1;
        want.samples = frame / 2;
        want.userdata = self;
        want.callback = cb;
        var have: c.SDL_AudioSpec = undefined;
        self.dev = c.SDL_OpenAudioDevice(if (mic) |d| d.ptr else null, 1, &want, &have, 0);
        if (self.dev != 0) c.SDL_PauseAudioDevice(self.dev, 0);
    }

    pub fn close(self: *Meter) void {
        if (self.dev != 0) c.SDL_CloseAudioDevice(self.dev);
        self.dev = 0;
        self.level.store(0, .release);
    }

    pub fn value(self: *Meter) f32 {
        return @bitCast(self.level.load(.acquire));
    }

    fn cb(ud: ?*anyopaque, stream: [*c]u8, len: c_int) callconv(.c) void {
        const self: *Meter = @ptrCast(@alignCast(ud));
        const samples: [*]const i16 = @ptrCast(@alignCast(stream));
        const n: usize = @intCast(@divTrunc(len, 2));
        if (n == 0) return;
        const gain = @as(f32, @floatFromInt(self.gain_pct.load(.acquire))) / 100.0;
        var sum: f32 = 0;
        for (samples[0..n]) |v| {
            const f = std.math.clamp(@as(f32, @floatFromInt(v)) * gain, -32768, 32767) / 32768.0;
            sum += f * f;
        }
        self.level.store(@bitCast(@sqrt(sum / @as(f32, @floatFromInt(n)))), .release);
    }
};
