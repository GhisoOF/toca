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

const Stream = struct {
    id: i32,
    dec: *c.OpusDecoder,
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
    gain: f32 = 1.0,
    volume: f32 = 1.0,
    lock: std.atomic.Mutex = .unlocked,
    streams: std.ArrayList(*Stream) = .empty,
    stop: std.atomic.Value(bool) = .init(false),
    synth_threads: [2]?std.Thread = .{ null, null },
    /// nível (RMS 0..1) do que está sendo tocado — usado pelos testes e pela UI
    out_level: std.atomic.Value(u32) = .init(0),
    in_level: std.atomic.Value(u32) = .init(0),
    synth_phase: f32 = 0,

    pub fn create(gpa: std.mem.Allocator, mode: Mode, ctx: *anyopaque, on_frame: FrameFn) !*Audio {
        var err: c_int = 0;
        const enc = c.opus_encoder_create(rate, 1, c.OPUS_APPLICATION_VOIP, &err) orelse return error.OpusInit;
        if (err != c.OPUS_OK) return error.OpusInit;
        _ = c.opus_encoder_ctl(enc, c.OPUS_SET_BITRATE_REQUEST, @as(c_int, 48000));
        _ = c.opus_encoder_ctl(enc, c.OPUS_SET_INBAND_FEC_REQUEST, @as(c_int, 1));
        _ = c.opus_encoder_ctl(enc, c.OPUS_SET_PACKET_LOSS_PERC_REQUEST, @as(c_int, 5));
        const self = try gpa.create(Audio);
        self.* = .{ .gpa = gpa, .mode = mode, .on_frame = on_frame, .ctx = ctx, .enc = enc };
        errdefer gpa.destroy(self);
        switch (mode) {
            .sdl => try self.openSdl(),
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

    fn openSdl(self: *Audio) !void {
        if (c.SDL_InitSubSystem(c.SDL_INIT_AUDIO) != 0) return error.NoAudio;
        var want: c.SDL_AudioSpec = std.mem.zeroes(c.SDL_AudioSpec);
        want.freq = rate;
        want.format = c.AUDIO_S16SYS;
        want.channels = 1;
        want.samples = frame / 2;
        want.userdata = self;
        want.callback = playCb;
        var have: c.SDL_AudioSpec = undefined;
        self.play_dev = c.SDL_OpenAudioDevice(null, 0, &want, &have, 0);
        if (self.play_dev == 0) return error.NoAudio;
        want.callback = captureCb;
        self.cap_dev = c.SDL_OpenAudioDevice(null, 1, &want, &have, 0);
        // sem microfone ainda dá para ouvir
        c.SDL_PauseAudioDevice(self.play_dev, 0);
        if (self.cap_dev != 0) c.SDL_PauseAudioDevice(self.cap_dev, 0);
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
        for (&self.pending) |*v| {
            const g = @as(f32, @floatFromInt(v.*)) * self.gain;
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
        self.lockMix();
        for (self.streams.items) |s| {
            if (!s.playing) {
                if (s.len < start_cushion) continue;
                s.playing = true;
            }
            const take = @min(n, s.len);
            for (0..take) |i| acc[i] += s.ring[(s.head + i) % ring_cap];
            s.head = (s.head + take) % ring_cap;
            s.len -= take;
            if (s.len == 0) s.playing = false;
        }
        self.lock.unlock();
        const deaf = self.deafened.load(.acquire);
        var sum: f32 = 0;
        for (0..n) |i| {
            const v = @as(f32, @floatFromInt(acc[i])) * self.volume;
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
