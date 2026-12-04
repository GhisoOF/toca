//! Uma transmissão de vídeo assistida (trilha VP8 de outra pessoa na call).
//!
//! Quadros chegam das threads da libdatachannel (`push`), vão para uma fila
//! curta e uma thread própria manda cada um para o helper isolado
//! (media/video.zig). O VP8 precisa de todos os quadros na ordem, mas só o
//! mais recente volta com pixels. Fila estourada, erro de decodificação ou
//! início da transmissão: descarta até o próximo quadro-chave e pede um ao
//! servidor (PLI).
//!
//! O app lê o quadro pronto com `lockPicture`/`unlockPicture` (buffer duplo:
//! a thread troca os buffers só com o lock).
const std = @import("std");
const c = @import("c");
const vid = @import("../media/video.zig");
const sys = @import("../util/sys.zig");

const log = std.log.scoped(.video);

/// quadros esperando decodificação; acima disso, descarta e pede quadro-chave
const max_queue = 30;

pub const Notify = struct {
    ctx: *anyopaque,
    f: *const fn (*anyopaque) void,
};

pub const Stats = struct { received: u32, decoded: u32, shown: u32, dropped: u32, errors: u32, keyframes_asked: u32 };

/// Prévia da própria transmissão: o publicador põe o I420 que acabou de
/// codificar; o app lê como lê um `Stream` (mesmos lockPicture/unlockPicture,
/// `version`, `ack`), então a tela da call mostra os dois do mesmo jeito.
pub const Preview = struct {
    plock: std.atomic.Mutex = .unlocked,
    pic: vid.Picture = .{},
    version: std.atomic.Value(u32) = .init(0),

    /// Thread do publicador: copia o quadro (I420 compacto w×h).
    pub fn put(p: *Preview, gpa: std.mem.Allocator, yuv: []const u8, w: u16, h: u16) void {
        while (!p.plock.tryLock()) std.atomic.spinLoopHint();
        defer p.plock.unlock();
        p.pic.data.resize(gpa, yuv.len) catch return;
        @memcpy(p.pic.data.items, yuv);
        p.pic.w = w;
        p.pic.h = h;
        _ = p.version.fetchAdd(1, .release);
    }

    pub fn lockPicture(p: *Preview) *const vid.Picture {
        while (!p.plock.tryLock()) std.atomic.spinLoopHint();
        return &p.pic;
    }

    pub fn unlockPicture(p: *Preview) void {
        p.plock.unlock();
    }

    pub fn ack(_: *Preview) void {}

    pub fn deinit(p: *Preview, gpa: std.mem.Allocator) void {
        p.pic.deinit(gpa);
    }
};

pub const Stream = struct {
    gpa: std.mem.Allocator,
    sid_buf: [64]u8 = undefined,
    sid_len: usize = 0,
    /// trilha da libdatachannel (-1 = ainda não chegou / fechou)
    tr: std.atomic.Value(c_int) = .init(-1),

    qlock: std.atomic.Mutex = .unlocked,
    queue: std.ArrayList([]u8) = .empty,

    plock: std.atomic.Mutex = .unlocked,
    bufs: [2]vid.Picture = .{ .{}, .{} },
    front: u1 = 0,
    /// sobe a cada quadro novo no buffer da frente
    version: std.atomic.Value(u32) = .init(0),

    notify: ?Notify = null,
    /// já avisou o app e ele ainda não desenhou (evita inundar a fila de eventos)
    notified: std.atomic.Value(bool) = .init(false),

    stop: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    received: std.atomic.Value(u32) = .init(0),
    decoded: std.atomic.Value(u32) = .init(0),
    shown: std.atomic.Value(u32) = .init(0),
    dropped: std.atomic.Value(u32) = .init(0),
    errors: std.atomic.Value(u32) = .init(0),
    keyframes_asked: std.atomic.Value(u32) = .init(0),
    /// o helper caiu de vez (3 mortes por minuto): o app mostra o motivo
    failed: std.atomic.Value(bool) = .init(false),

    pub fn create(gpa: std.mem.Allocator, track_sid: []const u8, notify: ?Notify) !*Stream {
        if (track_sid.len == 0 or track_sid.len > 64) return error.BadSid;
        const s = try gpa.create(Stream);
        s.* = .{ .gpa = gpa, .notify = notify };
        @memcpy(s.sid_buf[0..track_sid.len], track_sid);
        s.sid_len = track_sid.len;
        s.thread = std.Thread.spawn(.{}, run, .{s}) catch |e| {
            gpa.destroy(s);
            return e;
        };
        return s;
    }

    /// Para a thread (o helper morre junto) e libera tudo. Só o dono chama.
    pub fn destroy(s: *Stream) void {
        s.stop.store(true, .release);
        if (s.thread) |t| t.join();
        for (s.queue.items) |f| s.gpa.free(f);
        s.queue.deinit(s.gpa);
        for (&s.bufs) |*b| b.deinit(s.gpa);
        s.gpa.destroy(s);
    }

    pub fn sid(s: *const Stream) []const u8 {
        return s.sid_buf[0..s.sid_len];
    }

    pub fn stats(s: *const Stream) Stats {
        return .{
            .received = s.received.load(.monotonic),
            .decoded = s.decoded.load(.monotonic),
            .shown = s.shown.load(.monotonic),
            .dropped = s.dropped.load(.monotonic),
            .errors = s.errors.load(.monotonic),
            .keyframes_asked = s.keyframes_asked.load(.monotonic),
        };
    }

    /// Quadro VP8 inteiro vindo da libdatachannel (qualquer thread).
    pub fn push(s: *Stream, frame: []const u8) void {
        if (frame.len == 0 or frame.len > vid.max_input) return;
        _ = s.received.fetchAdd(1, .monotonic);
        const copy = s.gpa.dupe(u8, frame) catch return;
        while (!s.qlock.tryLock()) std.atomic.spinLoopHint();
        defer s.qlock.unlock();
        s.queue.append(s.gpa, copy) catch s.gpa.free(copy);
    }

    fn pop(s: *Stream) ?struct { frame: []u8, more: bool, overflow: bool } {
        while (!s.qlock.tryLock()) std.atomic.spinLoopHint();
        defer s.qlock.unlock();
        if (s.queue.items.len == 0) return null;
        if (s.queue.items.len > max_queue) {
            // atrasou demais (CPU ocupada?): joga tudo fora e recomeça do próximo quadro-chave
            for (s.queue.items) |f| s.gpa.free(f);
            const n = s.queue.items.len;
            s.queue.clearRetainingCapacity();
            _ = s.dropped.fetchAdd(@intCast(n), .monotonic);
            return .{ .frame = &.{}, .more = false, .overflow = true };
        }
        const f = s.queue.orderedRemove(0);
        return .{ .frame = f, .more = s.queue.items.len > 0, .overflow = false };
    }

    /// Buffer da frente travado (para copiar para a textura). Sempre destrave.
    pub fn lockPicture(s: *Stream) *const vid.Picture {
        while (!s.plock.tryLock()) std.atomic.spinLoopHint();
        return &s.bufs[s.front];
    }

    pub fn unlockPicture(s: *Stream) void {
        s.plock.unlock();
    }

    /// O app desenhou: pode avisar de novo no próximo quadro.
    pub fn ack(s: *Stream) void {
        s.notified.store(false, .release);
    }

    fn askKeyframe(s: *Stream, last_ms: *i64) void {
        const tr = s.tr.load(.acquire);
        if (tr < 0) return;
        const now = sys.monoMs();
        if (now - last_ms.* < 400) return;
        last_ms.* = now;
        _ = c.rtcRequestKeyframe(tr);
        _ = s.keyframes_asked.fetchAdd(1, .monotonic);
    }

    fn run(s: *Stream) void {
        var dec: vid.VideoDecoder = .{};
        defer dec.deinit();
        var need_key = true;
        var last_ask: i64 = -1_000_000;
        while (!s.stop.load(.acquire)) {
            const item = s.pop() orelse {
                if (need_key) s.askKeyframe(&last_ask);
                var ts: std.c.timespec = .{ .sec = 0, .nsec = 3_000_000 };
                _ = std.c.nanosleep(&ts, null);
                continue;
            };
            if (item.overflow) {
                need_key = true;
                s.askKeyframe(&last_ask);
                continue;
            }
            defer s.gpa.free(item.frame);
            if (need_key) {
                if (!isKeyframe(item.frame)) {
                    _ = s.dropped.fetchAdd(1, .monotonic);
                    s.askKeyframe(&last_ask);
                    continue;
                }
                need_key = false;
            }
            const back = &s.bufs[1 - s.front];
            // só o último da fila volta com pixels
            const r = dec.decode(s.gpa, item.frame, !item.more, back) catch |e| {
                _ = s.errors.fetchAdd(1, .monotonic);
                if (e == error.HelperUnavailable) {
                    s.failed.store(true, .release);
                    log.warn("vídeo {s}: helper indisponível", .{s.sid()});
                }
                need_key = true;
                continue;
            };
            _ = s.decoded.fetchAdd(1, .monotonic);
            if (r != .shown) continue;
            while (!s.plock.tryLock()) std.atomic.spinLoopHint();
            s.front = 1 - s.front;
            s.plock.unlock();
            _ = s.shown.fetchAdd(1, .monotonic);
            _ = s.version.fetchAdd(1, .release);
            if (s.notify) |n| if (!s.notified.swap(true, .acq_rel)) n.f(n.ctx);
        }
    }
};

/// VP8 (RFC 6386 §9.1): bit 0 do 1º byte = 0 → quadro-chave.
pub fn isKeyframe(frame: []const u8) bool {
    return frame.len >= 10 and frame[0] & 1 == 0 and frame[3] == 0x9d and frame[4] == 0x01 and frame[5] == 0x2a;
}

/// Track id do LiveKit no `a=msid:` de uma trilha recebida ("PA_x|TR_y TR_y").
pub fn msidTrack(desc: []const u8) ?[]const u8 {
    const key = "a=msid:";
    const at = std.mem.find(u8, desc, key) orelse return null;
    const rest = desc[at + key.len ..];
    const end = std.mem.findAny(u8, rest, "\r\n") orelse rest.len;
    const line = rest[0..end];
    const sp = std.mem.findScalar(u8, line, ' ') orelse return null;
    const tid = std.mem.trim(u8, line[sp + 1 ..], " ");
    if (!std.mem.startsWith(u8, tid, "TR_")) {
        // às vezes o track id vem só depois do "|" do stream id
        const bar = std.mem.findScalar(u8, line[0..sp], '|') orelse return null;
        const t2 = line[bar + 1 .. sp];
        return if (std.mem.startsWith(u8, t2, "TR_")) t2 else null;
    }
    return tid;
}

test "msid → track id" {
    try std.testing.expectEqualStrings("TR_v1", msidTrack("m=video 9\r\na=msid:PA_a|TR_v1 TR_v1\r\n").?);
    try std.testing.expectEqualStrings("TR_v2", msidTrack("a=msid:PA_a|TR_v2 x").?);
    try std.testing.expect(msidTrack("a=msid:stream track") == null);
    try std.testing.expect(msidTrack("m=video 9\r\n") == null);
}

test "quadro-chave VP8" {
    const vp8 = @import("../media/vp8.zig");
    const a = std.testing.allocator;
    var e: vp8.Encoder = .{ .w = 0, .h = 0 };
    try e.init(32, 32, 30, 100);
    defer e.deinit();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    e.testPattern(0);
    try e.encode(true, &buf, a);
    try std.testing.expect(isKeyframe(buf.items));
    e.testPattern(1);
    try e.encode(false, &buf, a);
    try std.testing.expect(!isKeyframe(buf.items));
}
