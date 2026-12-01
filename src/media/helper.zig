//! `toca --decode-helper`: processo isolado que decodifica imagens.
//!
//! Protocolo (little-endian) pelo stdin/stdout:
//!   pedido:   "TOCI" | max_w u16 | max_h u16 | len u32 | len bytes
//!   resposta: status u8 | 0 0 0 | w u16 | h u16 | w*h*4 bytes RGBA (se status = ok)
//! O helper entra no sandbox (sandbox.zig) antes de ler qualquer byte e
//! sai quando o stdin fecha. Qualquer erro grave = sai; o pai recria.
const std = @import("std");
const linux = std.os.linux;
const image = @import("image.zig");
const sandbox = @import("sandbox.zig");

pub const magic = "TOCI";
/// maior entrada aceita (prévia de upload; os previews do Autumn são bem menores)
pub const max_input: u32 = 24 * 1024 * 1024;

pub const Status = enum(u8) { ok = 0, unknown_format = 1, too_large = 2, decode_failed = 3, no_memory = 4 };

pub const Request = struct { max_w: u16, max_h: u16, len: u32 };

pub fn encodeRequest(buf: *[12]u8, r: Request) void {
    @memcpy(buf[0..4], magic);
    std.mem.writeInt(u16, buf[4..6], r.max_w, .little);
    std.mem.writeInt(u16, buf[6..8], r.max_h, .little);
    std.mem.writeInt(u32, buf[8..12], r.len, .little);
}

pub fn decodeRequest(buf: *const [12]u8) !Request {
    if (!std.mem.eql(u8, buf[0..4], magic)) return error.BadMagic;
    const r: Request = .{
        .max_w = std.mem.readInt(u16, buf[4..6], .little),
        .max_h = std.mem.readInt(u16, buf[6..8], .little),
        .len = std.mem.readInt(u32, buf[8..12], .little),
    };
    if (r.len > max_input or r.max_w == 0 or r.max_h == 0) return error.BadRequest;
    return r;
}

pub const Reply = struct { status: Status, w: u16 = 0, h: u16 = 0 };

pub fn encodeReply(buf: *[8]u8, r: Reply) void {
    buf.* = .{ @backingInt(r.status), 0, 0, 0, 0, 0, 0, 0 };
    std.mem.writeInt(u16, buf[4..6], r.w, .little);
    std.mem.writeInt(u16, buf[6..8], r.h, .little);
}

pub fn decodeReply(buf: *const [8]u8) !Reply {
    const st = std.enums.fromInt(Status, buf[0]) orelse return error.BadReply;
    return .{ .status = st, .w = std.mem.readInt(u16, buf[4..6], .little), .h = std.mem.readInt(u16, buf[6..8], .little) };
}

// ------------------------------------------------------------------ lado do helper
// Só syscalls cruas daqui para baixo (read/write/exit): nada de std.Io, que
// usaria syscalls fora do filtro.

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

/// Prepara o que as bibliotecas fariam na 1ª chamada (malloc, tabelas) antes
/// do seccomp, para não morrer por uma syscall de inicialização.
fn warmUp() void {
    const a = std.heap.c_allocator;
    if (a.alloc(u8, 8 * 1024 * 1024)) |p| a.free(p) else |_| {}
    const tiny = @embedFile("testdata/4x3.webp");
    if (image.decode(a, tiny, 4, 4)) |img| a.free(img.rgba) else |_| {}
    const png = @embedFile("testdata/4x3.png");
    if (image.decode(a, png, 4, 4)) |img| a.free(img.rgba) else |_| {}
    const jpg = @embedFile("testdata/4x3.jpg");
    if (image.decode(a, jpg, 4, 4)) |img| a.free(img.rgba) else |_| {}
}

/// Loop do helper (já com o sandbox ativo). Retorna quando o stdin fecha.
pub fn serve(in_fd: i32, out_fd: i32) void {
    const a = std.heap.c_allocator;
    while (true) {
        var hb: [12]u8 = undefined;
        if (!readAll(in_fd, &hb)) return;
        const req = decodeRequest(&hb) catch return;
        const data = a.alloc(u8, req.len) catch return;
        defer a.free(data);
        if (!readAll(in_fd, data)) return;
        var rb: [8]u8 = undefined;
        if (image.decode(a, data, req.max_w, req.max_h)) |img| {
            defer a.free(img.rgba);
            encodeReply(&rb, .{ .status = .ok, .w = img.w, .h = img.h });
            if (!writeAll(out_fd, &rb) or !writeAll(out_fd, img.rgba)) return;
        } else |err| {
            encodeReply(&rb, .{ .status = switch (err) {
                error.UnknownFormat => .unknown_format,
                error.TooLarge => .too_large,
                error.OutOfMemory => .no_memory,
                error.DecodeFailed => .decode_failed,
            } });
            if (!writeAll(out_fd, &rb)) return;
        }
    }
}

/// Ponto de entrada de `toca --decode-helper`.
pub fn main() noreturn {
    warmUp();
    sandbox.enter(.{}) catch linux.exit_group(70);
    serve(0, 1);
    linux.exit_group(0);
}

// ------------------------------------------------------------------ testes

test "cabeçalhos do protocolo" {
    var b: [12]u8 = undefined;
    encodeRequest(&b, .{ .max_w = 64, .max_h = 32, .len = 1000 });
    const r = try decodeRequest(&b);
    try std.testing.expectEqual(@as(u16, 32), r.max_h);
    try std.testing.expectEqual(@as(u32, 1000), r.len);
    b[0] = 'X';
    try std.testing.expectError(error.BadMagic, decodeRequest(&b));
    encodeRequest(&b, .{ .max_w = 1, .max_h = 1, .len = max_input + 1 });
    try std.testing.expectError(error.BadRequest, decodeRequest(&b));
    var rb: [8]u8 = undefined;
    encodeReply(&rb, .{ .status = .ok, .w = 7, .h = 9 });
    const rep = try decodeReply(&rb);
    try std.testing.expectEqual(@as(u16, 9), rep.h);
    rb[0] = 200;
    try std.testing.expectError(error.BadReply, decodeReply(&rb));
}
