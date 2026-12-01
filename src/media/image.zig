//! Decodificação de imagens (WebP, PNG, JPEG) para RGBA, com limites.
//!
//! ATENÇÃO: estas funções processam bytes remotos com bibliotecas C — só
//! devem rodar dentro do processo isolado (`toca --decode-helper`, ver
//! helper.zig/sandbox.zig). O processo principal nunca chama `decode`.
const std = @import("std");
const c = @import("c");

/// Maior lado aceito na *entrada* (antes de reduzir). Os previews do Autumn
/// têm no máximo 1280 px; fotos locais (prévia de upload) podem ser maiores.
pub const max_input_side: u32 = 8192;
/// Limite de pixels da entrada (8192×8192 = 256 MB em RGBA seria demais).
pub const max_input_pixels: u64 = 40_000_000;
/// Maior lado da *saída* (o que volta pelo pipe).
pub const max_output_side: u16 = 1280;

pub const Format = enum { webp, png, jpeg };

pub const Error = error{ UnknownFormat, TooLarge, DecodeFailed, OutOfMemory };

pub const Image = struct {
    w: u16,
    h: u16,
    /// RGBA 8 bits, w*h*4 bytes
    rgba: []u8,
};

pub fn sniff(data: []const u8) ?Format {
    if (data.len >= 12 and std.mem.eql(u8, data[0..4], "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) return .webp;
    if (data.len >= 8 and std.mem.eql(u8, data[0..8], "\x89PNG\r\n\x1a\n")) return .png;
    if (data.len >= 3 and std.mem.eql(u8, data[0..3], "\xff\xd8\xff")) return .jpeg;
    return null;
}

/// Tamanho que cabe em max_w×max_h mantendo a proporção (nunca amplia).
pub fn fitSize(w: u32, h: u32, max_w: u32, max_h: u32) struct { w: u32, h: u32 } {
    if (w == 0 or h == 0) return .{ .w = 0, .h = 0 };
    if (w <= max_w and h <= max_h) return .{ .w = w, .h = h };
    // escala = min(max_w/w, max_h/h), em inteiros
    if (@as(u64, max_w) * h <= @as(u64, max_h) * w) {
        return .{ .w = max_w, .h = @max(1, @as(u32, @intCast(@as(u64, h) * max_w / w))) };
    }
    return .{ .w = @max(1, @as(u32, @intCast(@as(u64, w) * max_h / h))), .h = max_h };
}

/// Redução por média de área (box filter). `dst` tem dw*dh*4 bytes.
pub fn downscale(src: []const u8, sw: u32, sh: u32, dst: []u8, dw: u32, dh: u32) void {
    std.debug.assert(src.len == @as(usize, sw) * sh * 4 and dst.len == @as(usize, dw) * dh * 4);
    var y: u32 = 0;
    while (y < dh) : (y += 1) {
        const y0 = @as(u64, y) * sh / dh;
        const y1 = @max(y0 + 1, @as(u64, y + 1) * sh / dh);
        var x: u32 = 0;
        while (x < dw) : (x += 1) {
            const x0 = @as(u64, x) * sw / dw;
            const x1 = @max(x0 + 1, @as(u64, x + 1) * sw / dw);
            var acc = [4]u64{ 0, 0, 0, 0 };
            var sy = y0;
            while (sy < y1) : (sy += 1) {
                var sx = x0;
                while (sx < x1) : (sx += 1) {
                    const i = (sy * sw + sx) * 4;
                    inline for (0..4) |k| acc[k] += src[i + k];
                }
            }
            const n = (y1 - y0) * (x1 - x0);
            const o = (@as(usize, y) * dw + x) * 4;
            inline for (0..4) |k| dst[o + k] = @intCast(acc[k] / n);
        }
    }
}

fn checkDims(w: u32, h: u32) Error!void {
    if (w == 0 or h == 0 or w > max_input_side or h > max_input_side) return error.TooLarge;
    if (@as(u64, w) * h > max_input_pixels) return error.TooLarge;
}

/// RGBA alocado com malloc pela biblioteca (ou por nós), liberado por `free`.
const Raw = struct { px: [*]u8, w: u32, h: u32, free: *const fn (?*anyopaque) callconv(.c) void };

fn webpFree(p: ?*anyopaque) callconv(.c) void {
    c.WebPFree(p);
}

fn decodeWebp(data: []const u8) Error!Raw {
    var w: c_int = 0;
    var h: c_int = 0;
    if (c.WebPGetInfo(data.ptr, data.len, &w, &h) == 0) return error.DecodeFailed;
    try checkDims(@intCast(w), @intCast(h));
    const px = c.WebPDecodeRGBA(data.ptr, data.len, &w, &h) orelse return error.DecodeFailed;
    return .{ .px = px, .w = @intCast(w), .h = @intCast(h), .free = webpFree };
}

fn decodePng(data: []const u8) Error!Raw {
    var img: c.png_image = std.mem.zeroes(c.png_image);
    img.version = c.PNG_IMAGE_VERSION;
    if (c.png_image_begin_read_from_memory(&img, data.ptr, data.len) == 0) return error.DecodeFailed;
    defer c.png_image_free(&img);
    checkDims(img.width, img.height) catch |e| return e;
    img.format = c.PNG_FORMAT_RGBA;
    const n = @as(usize, img.width) * img.height * 4;
    const px: [*]u8 = @ptrCast(c.malloc(n) orelse return error.OutOfMemory);
    if (c.png_image_finish_read(&img, null, px, 0, null) == 0) {
        c.free(px);
        return error.DecodeFailed;
    }
    return .{ .px = px, .w = img.width, .h = img.height, .free = c.free };
}

fn decodeJpeg(data: []const u8) Error!Raw {
    const tj = c.tjInitDecompress() orelse return error.OutOfMemory;
    defer _ = c.tjDestroy(tj);
    var w: c_int = 0;
    var h: c_int = 0;
    var sub: c_int = 0;
    var cs: c_int = 0;
    if (data.len > std.math.maxInt(c_ulong)) return error.TooLarge;
    if (c.tjDecompressHeader3(tj, data.ptr, @intCast(data.len), &w, &h, &sub, &cs) != 0) return error.DecodeFailed;
    if (w <= 0 or h <= 0) return error.DecodeFailed;
    try checkDims(@intCast(w), @intCast(h));
    const n = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
    const px: [*]u8 = @ptrCast(c.malloc(n) orelse return error.OutOfMemory);
    if (c.tjDecompress2(tj, data.ptr, @intCast(data.len), px, w, 0, h, c.TJPF_RGBA, 0) != 0) {
        c.free(px);
        return error.DecodeFailed;
    }
    return .{ .px = px, .w = @intCast(w), .h = @intCast(h), .free = c.free };
}

/// Decodifica e reduz para caber em max_w×max_h. Resultado alocado em `gpa`.
pub fn decode(gpa: std.mem.Allocator, data: []const u8, max_w: u16, max_h: u16) Error!Image {
    const fmt = sniff(data) orelse return error.UnknownFormat;
    const raw = try switch (fmt) {
        .webp => decodeWebp(data),
        .png => decodePng(data),
        .jpeg => decodeJpeg(data),
    };
    defer raw.free(raw.px);
    const mw = @min(max_w, max_output_side);
    const mh = @min(max_h, max_output_side);
    const fit = fitSize(raw.w, raw.h, mw, mh);
    if (fit.w == 0) return error.DecodeFailed;
    const out = try gpa.alloc(u8, @as(usize, fit.w) * fit.h * 4);
    const src = raw.px[0 .. @as(usize, raw.w) * raw.h * 4];
    if (fit.w == raw.w and fit.h == raw.h) @memcpy(out, src) else downscale(src, raw.w, raw.h, out, fit.w, fit.h);
    return .{ .w = @intCast(fit.w), .h = @intCast(fit.h), .rgba = out };
}

// ------------------------------------------------------------------ testes

const testing = std.testing;

test "formato pela assinatura" {
    try testing.expectEqual(Format.webp, sniff(@embedFile("testdata/4x3.webp")).?);
    try testing.expectEqual(Format.png, sniff(@embedFile("testdata/4x3.png")).?);
    try testing.expectEqual(Format.jpeg, sniff(@embedFile("testdata/4x3.jpg")).?);
    try testing.expect(sniff("GIF89a......") == null);
    try testing.expect(sniff("") == null);
}

test "tamanho mantendo proporção" {
    const a = fitSize(1280, 720, 64, 64);
    try testing.expectEqual(@as(u32, 64), a.w);
    try testing.expectEqual(@as(u32, 36), a.h);
    const b = fitSize(10, 1000, 100, 100);
    try testing.expectEqual(@as(u32, 1), b.w);
    try testing.expectEqual(@as(u32, 100), b.h);
    const c2 = fitSize(20, 10, 100, 100); // nunca amplia
    try testing.expectEqual(@as(u32, 20), c2.w);
}

test "redução por média" {
    // 2×2 → 1×1: média dos quatro
    const src = [_]u8{ 0, 0, 0, 255, 100, 0, 0, 255, 0, 200, 0, 255, 0, 0, 40, 255 };
    var dst: [4]u8 = undefined;
    downscale(&src, 2, 2, &dst, 1, 1);
    try testing.expectEqualSlices(u8, &.{ 25, 50, 10, 255 }, &dst);
}

fn expectRedBlue(img: Image, tolerance: u8) !void {
    try testing.expectEqual(@as(u16, 4), img.w);
    try testing.expectEqual(@as(u16, 3), img.h);
    // (0,0) vermelho, (0,2) azul
    try testing.expect(img.rgba[0] >= 255 - tolerance and img.rgba[2] <= tolerance);
    const i = (2 * 4 + 0) * 4;
    try testing.expect(img.rgba[i + 2] >= 255 - tolerance and img.rgba[i] <= tolerance);
}

test "decodifica webp, png e jpeg" {
    inline for (.{ .{ "testdata/4x3.webp", 0 }, .{ "testdata/4x3.png", 0 }, .{ "testdata/4x3.jpg", 60 } }) |f| {
        const img = try decode(testing.allocator, @embedFile(f[0]), 64, 64);
        defer testing.allocator.free(img.rgba);
        try expectRedBlue(img, f[1]);
    }
}

test "reduz na saída" {
    const img = try decode(testing.allocator, @embedFile("testdata/64x48.webp"), 16, 16);
    defer testing.allocator.free(img.rgba);
    try testing.expectEqual(@as(u16, 16), img.w);
    try testing.expectEqual(@as(u16, 12), img.h);
    try testing.expectEqual(@as(u8, 255), img.rgba[1]); // verde
}

test "entrada malformada não crasha" {
    const good = @embedFile("testdata/4x3.webp");
    // truncado em vários pontos, e bytes trocados
    var i: usize = 0;
    while (i < good.len) : (i += 1) {
        if (decode(testing.allocator, good[0..i], 64, 64)) |img| testing.allocator.free(img.rgba) else |_| {}
    }
    var bad = good.*;
    for (bad[12..]) |*b| b.* ^= 0x5a;
    if (decode(testing.allocator, &bad, 64, 64)) |img| testing.allocator.free(img.rgba) else |_| {}
    const png = @embedFile("testdata/4x3.png");
    i = 0;
    while (i < png.len) : (i += 1) {
        if (decode(testing.allocator, png[0..i], 64, 64)) |img| testing.allocator.free(img.rgba) else |_| {}
    }
    try testing.expectError(error.UnknownFormat, decode(testing.allocator, "nada", 64, 64));
}
