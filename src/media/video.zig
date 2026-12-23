//! Vídeo recebido da call: decodificação VP8 num processo isolado.
//!
//! `toca --video-helper` (um por transmissão assistida, porque o decodificador
//! guarda estado entre quadros) entra no mesmo sandbox das imagens
//! (sandbox.zig: só read/write/mmap sem exec/brk/exit) e conversa pelo pipe:
//!   pedido:   "TOCV" | flags u8 | 0 0 0 | len u32 | len bytes (um quadro VP8)
//!   resposta: status u8 | 0 | w u16 | h u16 | 0 0 | I420 compacto (só se
//!             status = ok e o pedido tinha a flag `output`)
//! Quadros que o app não vai mostrar (atrasados) vão sem `output`: o
//! decodificador precisa deles para os próximos, mas os pixels não voltam.
const std = @import("std");
const i18n = @import("../i18n.zig");
const linux = std.os.linux;
const vp8 = @import("vp8.zig");
const sandbox = @import("sandbox.zig");
const decoder = @import("decoder.zig");
const sys = @import("../util/sys.zig");

pub const magic = "TOCV";
/// maior quadro VP8 aceito (um quadro-chave 4K fica bem abaixo disso)
pub const max_input: u32 = 4 * 1024 * 1024;
/// maior resolução aceita do helper (e do servidor)
pub const max_w = 3840;
pub const max_h = 2160;

pub const flag_output: u8 = 1;

pub const Status = enum(u8) { ok = 0, no_frame = 1, decode_failed = 2, too_large = 3 };

pub const Request = struct { flags: u8, len: u32 };

pub fn encodeRequest(buf: *[12]u8, r: Request) void {
    @memcpy(buf[0..4], magic);
    buf[4..8].* = .{ r.flags, 0, 0, 0 };
    std.mem.writeInt(u32, buf[8..12], r.len, .little);
}

pub fn decodeRequest(buf: *const [12]u8) !Request {
    if (!std.mem.eql(u8, buf[0..4], magic)) return error.BadMagic;
    const r: Request = .{ .flags = buf[4], .len = std.mem.readInt(u32, buf[8..12], .little) };
    if (r.len == 0 or r.len > max_input) return error.BadRequest;
    return r;
}

pub const Reply = struct { status: Status, w: u16 = 0, h: u16 = 0 };

pub fn encodeReply(buf: *[8]u8, r: Reply) void {
    buf.* = .{ @backingInt(r.status), 0, 0, 0, 0, 0, 0, 0 };
    std.mem.writeInt(u16, buf[2..4], r.w, .little);
    std.mem.writeInt(u16, buf[4..6], r.h, .little);
}

pub fn decodeReply(buf: *const [8]u8) !Reply {
    const st = std.enums.fromInt(Status, buf[0]) orelse return error.BadReply;
    return .{ .status = st, .w = std.mem.readInt(u16, buf[2..4], .little), .h = std.mem.readInt(u16, buf[4..6], .little) };
}

// ------------------------------------------------------------------ lado do helper

fn readAll(fd: i32, buf: []u8) bool {
    var off: usize = 0;
    while (off < buf.len) {
        const rc = linux.read(fd, buf[off..].ptr, buf.len - off);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) return false;
                off += rc;
            },
            .INTR => continue,
            else => return false,
        }
    }
    return true;
}

fn writeAll(fd: i32, buf: []const u8) bool {
    var off: usize = 0;
    while (off < buf.len) {
        const rc = linux.write(fd, buf[off..].ptr, buf.len - off);
        switch (linux.errno(rc)) {
            .SUCCESS => off += rc,
            .INTR => continue,
            else => return false,
        }
    }
    return true;
}

/// Cria o decodificador e já decodifica uns quadros antes do seccomp: a
/// libvpx só monta o decodificador interno no 1º quadro, e aí consulta o
/// número de CPUs (sysconf abre /sys/devices/system/cpu/online — openat, que
/// o filtro barra). Tamanho de aquecimento incomum (64×40): a transmissão de
/// verdade começa com quadro-chave de outro tamanho e reinicia tudo.
fn prepare(dec: *vp8.Decoder) !void {
    const a = std.heap.c_allocator;
    if (a.alloc(u8, 16 * 1024 * 1024)) |p| a.free(p) else |_| {}
    try dec.init();
    var e: vp8.Encoder = .{ .w = 0, .h = 0 };
    try e.init(64, 40, 30, 100);
    defer e.deinit();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    for (0..2) |i| {
        e.testPattern(@intCast(i));
        try e.encode(i == 0, &buf, a);
        _ = try dec.decode(buf.items);
    }
}

/// Loop do helper (sandbox já ativo). Retorna quando o stdin fecha.
pub fn serve(in_fd: i32, out_fd: i32, dec: *vp8.Decoder) void {
    const a = std.heap.c_allocator;
    var data: std.ArrayList(u8) = .empty;
    var pix: std.ArrayList(u8) = .empty;
    while (true) {
        var hb: [12]u8 = undefined;
        if (!readAll(in_fd, &hb)) return;
        const req = decodeRequest(&hb) catch return;
        data.resize(a, req.len) catch return;
        if (!readAll(in_fd, data.items)) return;
        var rb: [8]u8 = undefined;
        const got = dec.decode(data.items) catch {
            encodeReply(&rb, .{ .status = .decode_failed });
            if (!writeAll(out_fd, &rb)) return;
            continue;
        };
        const f = got orelse {
            encodeReply(&rb, .{ .status = .no_frame });
            if (!writeAll(out_fd, &rb)) return;
            continue;
        };
        if (f.w > max_w or f.h > max_h) {
            encodeReply(&rb, .{ .status = .too_large });
            if (!writeAll(out_fd, &rb)) return;
            continue;
        }
        encodeReply(&rb, .{ .status = .ok, .w = f.w, .h = f.h });
        if (!writeAll(out_fd, &rb)) return;
        if (req.flags & flag_output == 0) continue;
        pix.resize(a, f.packedLen()) catch return;
        f.pack(pix.items);
        if (!writeAll(out_fd, pix.items)) return;
    }
}

/// Limites do helper de vídeo: vive enquanto a transmissão estiver aberta.
pub const limits: sandbox.Limits = .{ .data_bytes = 768 * 1024 * 1024, .cpu_seconds = 12 * 3600 };

/// Ponto de entrada de `toca --video-helper`.
pub fn main() noreturn {
    var dec: vp8.Decoder = .{};
    prepare(&dec) catch linux.exit_group(71);
    sandbox.enter(limits) catch linux.exit_group(70);
    serve(0, 1, &dec);
    linux.exit_group(0);
}

// ------------------------------------------------------------------ lado do app

/// Quadro decodificado, em I420 compacto (buffer reaproveitado).
pub const Picture = struct {
    w: u16 = 0,
    h: u16 = 0,
    data: std.ArrayList(u8) = .empty,

    pub fn deinit(p: *Picture, gpa: std.mem.Allocator) void {
        p.data.deinit(gpa);
    }
};

pub const Result = enum { shown, decoded, nothing };

/// executável que vira o helper (o próprio toca; ferramentas de teste
/// apontam para zig-out/bin/toca)
pub var helper_exe: [:0]const u8 = "/proc/self/exe";

/// Um helper de vídeo vivo (bloqueante: use numa thread de vídeo).
pub const VideoDecoder = struct {
    proc: decoder.Decoder = .{ .helper_arg = "--video-helper", .timeout_ms = 3000 },

    pub fn deinit(self: *VideoDecoder) void {
        self.proc.deinit();
    }

    /// Manda um quadro; com `want`, o resultado vai para `out`.
    pub fn decode(self: *VideoDecoder, gpa: std.mem.Allocator, frame: []const u8, want: bool, out: *Picture) decoder.Error!Result {
        if (frame.len == 0 or frame.len > max_input) return error.TooLarge;
        const p = &self.proc;
        p.exe = helper_exe;
        p.ensure() catch return error.HelperUnavailable;
        const deadline = sys.monoMs() + p.timeout_ms;
        var hb: [12]u8 = undefined;
        encodeRequest(&hb, .{ .flags = if (want) flag_output else 0, .len = @intCast(frame.len) });
        p.send(&hb, deadline) catch |e| return p.fail(e);
        p.send(frame, deadline) catch |e| return p.fail(e);
        var rb: [8]u8 = undefined;
        p.recv(&rb, deadline) catch |e| return p.fail(e);
        const rep = decodeReply(&rb) catch return p.fail(error.HelperDied);
        switch (rep.status) {
            .ok => {},
            .no_frame => return .nothing,
            .decode_failed => return error.DecodeFailed,
            .too_large => return error.TooLarge,
        }
        // nunca confiar no helper
        if (rep.w == 0 or rep.h == 0 or rep.w > max_w or rep.h > max_h) return p.fail(error.HelperDied);
        if (!want) return .decoded;
        out.data.resize(gpa, vp8.i420Len(rep.w, rep.h)) catch {
            p.died(); // resposta ficaria pela metade no pipe
            return error.OutOfMemory;
        };
        p.recv(out.data.items, deadline) catch |e| return p.fail(e);
        out.w = rep.w;
        out.h = rep.h;
        return .shown;
    }
};

// ------------------------------------------------------------------ testes

fn forkVideoHelper(self: *decoder.Decoder) anyerror!void {
    var p_in: [2]i32 = undefined;
    var p_out: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&p_in, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&p_out, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    const pid = linux.fork();
    if (pid == 0) {
        _ = linux.dup2(p_in[0], 0);
        _ = linux.dup2(p_out[1], 1);
        var dec: vp8.Decoder = .{};
        prepare(&dec) catch linux.exit_group(71);
        var lim = limits;
        lim.trap = true; // teste: mostra a syscall se o filtro barrar algo
        sandbox.enter(lim) catch linux.exit_group(70);
        serve(0, 1, &dec);
        linux.exit_group(0);
    }
    _ = linux.close(p_in[0]);
    _ = linux.close(p_out[1]);
    self.pid = @intCast(pid);
    self.to = p_in[1];
    self.from = p_out[0];
}

test "cabeçalhos do protocolo de vídeo" {
    var b: [12]u8 = undefined;
    encodeRequest(&b, .{ .flags = flag_output, .len = 1234 });
    const r = try decodeRequest(&b);
    try std.testing.expectEqual(@as(u32, 1234), r.len);
    try std.testing.expectEqual(flag_output, r.flags);
    encodeRequest(&b, .{ .flags = 0, .len = max_input + 1 });
    try std.testing.expectError(error.BadRequest, decodeRequest(&b));
    var rb: [8]u8 = undefined;
    encodeReply(&rb, .{ .status = .ok, .w = 1280, .h = 720 });
    const rep = try decodeReply(&rb);
    try std.testing.expectEqual(@as(u16, 720), rep.h);
    rb[0] = 99;
    try std.testing.expectError(error.BadReply, decodeReply(&rb));
}

test "helper de vídeo isolado decodifica uma sequência" {
    if (!sandbox.supported) return error.SkipZigTest;
    const a = std.testing.allocator;
    var vd: VideoDecoder = .{};
    vd.proc.spawn_fn = forkVideoHelper;
    defer vd.deinit();
    var e: vp8.Encoder = .{ .w = 0, .h = 0 };
    try e.init(320, 180, 30, 400);
    defer e.deinit();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    var pic: Picture = .{};
    defer pic.deinit(a);
    for (0..6) |i| {
        e.testPattern(@intCast(i));
        try e.encode(i == 0, &buf, a);
        // só os pares voltam com pixels; os ímpares só alimentam o decodificador
        const want = i % 2 == 0;
        const r = try vd.decode(a, buf.items, want, &pic);
        try std.testing.expectEqual(if (want) Result.shown else Result.decoded, r);
    }
    try std.testing.expectEqual(@as(u16, 320), pic.w);
    try std.testing.expectEqual(@as(usize, vp8.i420Len(320, 180)), pic.data.items.len);
    // lixo: erro de decodificação, mas o helper continua vivo
    try std.testing.expectError(error.DecodeFailed, vd.decode(a, "não é VP8", true, &pic));
    e.testPattern(9);
    try e.encode(true, &buf, a);
    try std.testing.expectEqual(Result.shown, try vd.decode(a, buf.items, true, &pic));
}

/// `toca --video-check`: codifica um padrão de teste e decodifica no helper
/// isolado de verdade (exec), medindo o tempo por quadro.
pub fn selfCheck(gpa: std.mem.Allocator) !void {
    var vd: VideoDecoder = .{};
    defer vd.deinit();
    var pic: Picture = .{};
    defer pic.deinit(gpa);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    for ([_][2]u16{ .{ 1280, 720 }, .{ 1920, 1080 } }) |sz| {
        var e: vp8.Encoder = .{ .w = 0, .h = 0 };
        try e.init(sz[0], sz[1], 30, 2500);
        defer e.deinit();
        var total: i64 = 0;
        const n = 30;
        for (0..n) |i| {
            e.testPattern(@intCast(i));
            try e.encode(i == 0, &buf, gpa);
            const t0 = sys.monoMs();
            const r = try vd.decode(gpa, buf.items, true, &pic);
            total += sys.monoMs() - t0;
            if (r != .shown) return error.NoFrame;
        }
        i18n.debugPrint("✓ {d}×{d}: {d} quadros no helper isolado, {d} ms por quadro (com a cópia pelo pipe)\n", .{ pic.w, pic.h, n, @divTrunc(total, n) });
    }
}
