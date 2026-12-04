//! VP8 com a libvpx: decodificador (só roda dentro do `toca --video-helper`,
//! isolado) e codificador (testes, loopback local e, depois, transmitir a tela).
const std = @import("std");
const c = @import("c");

/// Quadro I420 decodificado (aponta para a memória do decodificador: vale até
/// o próximo `decode`).
pub const Frame = struct {
    w: u16,
    h: u16,
    planes: [3][*]const u8,
    strides: [3]usize,

    /// Bytes do quadro em I420 compacto (Y w×h, U e V (w+1)/2×(h+1)/2).
    pub fn packedLen(f: Frame) usize {
        return i420Len(f.w, f.h);
    }

    /// Copia os planos sem as sobras de stride.
    pub fn pack(f: Frame, out: []u8) void {
        std.debug.assert(out.len == f.packedLen());
        const cw = (@as(usize, f.w) + 1) / 2;
        const ch = (@as(usize, f.h) + 1) / 2;
        var o: usize = 0;
        for (0..3) |p| {
            const w = if (p == 0) @as(usize, f.w) else cw;
            const h = if (p == 0) @as(usize, f.h) else ch;
            for (0..h) |y| {
                @memcpy(out[o .. o + w], f.planes[p][y * f.strides[p] ..][0..w]);
                o += w;
            }
        }
    }
};

pub fn i420Len(w: u16, h: u16) usize {
    const cw = (@as(usize, w) + 1) / 2;
    const ch = (@as(usize, h) + 1) / 2;
    return @as(usize, w) * h + 2 * cw * ch;
}

pub const Decoder = struct {
    ctx: c.vpx_codec_ctx_t = undefined,

    pub fn init(d: *Decoder) !void {
        // 1 thread: o seccomp do helper não deixa criar threads (clone)
        var cfg: c.vpx_codec_dec_cfg_t = .{ .threads = 1, .w = 0, .h = 0 };
        if (c.vpx_codec_dec_init_ver(&d.ctx, c.vpx_codec_vp8_dx(), &cfg, 0, c.VPX_DECODER_ABI_VERSION) != c.VPX_CODEC_OK)
            return error.DecoderInit;
    }

    pub fn deinit(d: *Decoder) void {
        _ = c.vpx_codec_destroy(&d.ctx);
    }

    /// Decodifica um quadro VP8 inteiro. null = nada para mostrar ainda.
    pub fn decode(d: *Decoder, data: []const u8) !?Frame {
        if (c.vpx_codec_decode(&d.ctx, data.ptr, @intCast(data.len), null, 0) != c.VPX_CODEC_OK) return error.DecodeFailed;
        var it: c.vpx_codec_iter_t = null;
        var last: ?*c.vpx_image_t = null;
        while (c.vpx_codec_get_frame(&d.ctx, &it)) |img| last = img;
        const img = last orelse return null;
        if (img.*.fmt != c.VPX_IMG_FMT_I420) return error.DecodeFailed;
        if (img.*.d_w == 0 or img.*.d_h == 0 or img.*.d_w > 0xffff or img.*.d_h > 0xffff) return error.DecodeFailed;
        return .{
            .w = @intCast(img.*.d_w),
            .h = @intCast(img.*.d_h),
            .planes = .{ img.*.planes[0], img.*.planes[1], img.*.planes[2] },
            .strides = .{ @intCast(img.*.stride[0]), @intCast(img.*.stride[1]), @intCast(img.*.stride[2]) },
        };
    }
};

pub const Encoder = struct {
    ctx: c.vpx_codec_ctx_t = undefined,
    img: c.vpx_image_t = undefined,
    w: u16,
    h: u16,
    pts: i64 = 0,
    /// threads da libvpx (o codificador roda no processo principal: é a
    /// nossa própria tela, não dado remoto)
    threads: u32 = 1,
    /// modo de conteúdo de tela (texto e bordas nítidos, quadros parados baratos)
    screen: bool = false,

    pub fn init(e: *Encoder, w: u16, h: u16, fps: u32, kbps: u32) !void {
        var cfg: c.vpx_codec_enc_cfg_t = undefined;
        if (c.vpx_codec_enc_config_default(c.vpx_codec_vp8_cx(), &cfg, 0) != c.VPX_CODEC_OK) return error.EncoderInit;
        cfg.g_w = w;
        cfg.g_h = h;
        cfg.g_timebase = .{ .num = 1, .den = @intCast(fps) };
        cfg.rc_target_bitrate = kbps;
        cfg.g_error_resilient = c.VPX_ERROR_RESILIENT_DEFAULT;
        cfg.g_lag_in_frames = 0; // tempo real: sem esperar quadros futuros
        cfg.kf_max_dist = fps * 3;
        cfg.g_threads = e.threads;
        if (e.screen) cfg.rc_end_usage = c.VPX_CBR;
        if (c.vpx_codec_enc_init_ver(&e.ctx, c.vpx_codec_vp8_cx(), &cfg, 0, c.VPX_ENCODER_ABI_VERSION) != c.VPX_CODEC_OK) return error.EncoderInit;
        errdefer _ = c.vpx_codec_destroy(&e.ctx);
        _ = c.vpx_codec_control_(&e.ctx, c.VP8E_SET_CPUUSED, @as(c_int, 8));
        if (e.screen) _ = c.vpx_codec_control_(&e.ctx, c.VP8E_SET_SCREEN_CONTENT_MODE, @as(c_uint, 1));
        if (c.vpx_img_alloc(&e.img, c.VPX_IMG_FMT_I420, w, h, 16) == null) return error.OutOfMemory;
        e.w = w;
        e.h = h;
    }

    pub fn deinit(e: *Encoder) void {
        c.vpx_img_free(&e.img);
        _ = c.vpx_codec_destroy(&e.ctx);
    }

    /// Planos do próximo quadro (escreva neles antes de `encode`).
    pub fn plane(e: *Encoder, p: usize) struct { data: [*]u8, stride: usize } {
        return .{ .data = e.img.planes[p], .stride = @intCast(e.img.stride[p]) };
    }

    /// Codifica o quadro atual; `out` recebe o quadro VP8 (pode ser vazio).
    pub fn encode(e: *Encoder, force_key: bool, out: *std.ArrayList(u8), a: std.mem.Allocator) !void {
        out.clearRetainingCapacity();
        const flags: c.vpx_enc_frame_flags_t = if (force_key) c.VPX_EFLAG_FORCE_KF else 0;
        if (c.vpx_codec_encode(&e.ctx, &e.img, e.pts, 1, flags, c.VPX_DL_REALTIME) != c.VPX_CODEC_OK) return error.EncodeFailed;
        e.pts += 1;
        var it: c.vpx_codec_iter_t = null;
        while (c.vpx_codec_get_cx_data(&e.ctx, &it)) |pkt| {
            if (pkt.*.kind != c.VPX_CODEC_CX_FRAME_PKT) continue;
            const f = pkt.*.data.frame;
            const bytes: [*]const u8 = @ptrCast(f.buf);
            try out.appendSlice(a, bytes[0..f.sz]);
        }
    }

    /// Padrão de teste: faixas que andam com `t` (para ver movimento).
    pub fn testPattern(e: *Encoder, t: u32) void {
        const y = e.plane(0);
        for (0..e.h) |row| for (0..e.w) |col| {
            y.data[row * y.stride + col] = @truncate((col + row + t * 4) & 0xff);
        };
        const cw = (@as(usize, e.w) + 1) / 2;
        const ch = (@as(usize, e.h) + 1) / 2;
        for (1..3) |p| {
            const pl = e.plane(p);
            for (0..ch) |row| for (0..cw) |col| {
                pl.data[row * pl.stride + col] = @truncate(if (p == 1) (col * 2 + t) & 0xff else (row * 2) & 0xff);
            };
        }
    }
};

test "VP8: codifica e decodifica um quadro" {
    const a = std.testing.allocator;
    var e: Encoder = .{ .w = 0, .h = 0 };
    try e.init(64, 48, 30, 300);
    defer e.deinit();
    var d: Decoder = .{};
    try d.init();
    defer d.deinit();
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    for (0..3) |i| {
        e.testPattern(@intCast(i));
        try e.encode(i == 0, &buf, a);
        try std.testing.expect(buf.items.len > 0);
        const f = (try d.decode(buf.items)).?;
        try std.testing.expectEqual(@as(u16, 64), f.w);
        try std.testing.expectEqual(@as(u16, 48), f.h);
        const out = try a.alloc(u8, f.packedLen());
        defer a.free(out);
        f.pack(out);
        try std.testing.expectEqual(@as(usize, 64 * 48 * 3 / 2), out.len);
    }
    try std.testing.expectError(error.DecodeFailed, d.decode("lixo que não é VP8"));
}
