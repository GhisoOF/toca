//! Imagens na thread principal: estado de cada preview (carregando,
//! pronto, falhou), texturas SDL num LRU com orçamento de memória e o modo
//! "media" do config (on / click / off). Os bytes remotos nunca são
//! decodificados aqui — só chegam RGBA prontos do processo isolado.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const Io = std.Io;
const service = @import("../media/service.zig");
const Lru = @import("../media/lru.zig").Lru;
const Sink = @import("../net/bonfire.zig").Sink;
const model = @import("../net/model.zig");

const log = std.log.scoped(.midia);

pub const Mode = enum {
    on,
    /// avatares/ícones/emojis aparecem; anexos só depois de pedir (v / clique)
    click,
    off,

    pub fn parse(s: []const u8) Mode {
        return std.meta.stringToEnum(Mode, s) orelse .on;
    }
};

/// orçamento das texturas em memória (RGBA na GPU/RAM do renderer)
pub const texture_budget = 64 * 1024 * 1024;

const TexCtx = struct {
    pub fn free(_: TexCtx, t: *c.SDL_Texture) void {
        c.SDL_DestroyTexture(t);
    }
};

pub const Lookup = union(enum) {
    ready: struct { key: []const u8, w: u16, h: u16 },
    loading,
    failed: []const u8,
    /// modo "click": anexo esperando o usuário pedir
    hidden,
    off,
};

/// prefixo das chaves de vídeo no TextureSource ("\x00v:" + id da trilha)
pub const video_prefix = "\x00v:";
/// vídeos da call com textura ao mesmo tempo (transmissões + prévias)
pub const max_videos = 12;

/// Textura YUV de um vídeo da call, atualizada a cada quadro novo.
pub const VideoSlot = struct {
    key_buf: [80]u8 = undefined,
    key_len: u8 = 0,
    tex: ?*c.SDL_Texture = null,
    w: u16 = 0,
    h: u16 = 0,
    seen: u32 = 0,
    /// pedido neste frame (quem não for pedido perde a textura no sweep)
    used: bool = false,
    /// quadros por segundo mostrados (medido a cada ~1 s)
    fps: u32 = 0,
    fps_n: u32 = 0,
    fps_t: i64 = 0,

    pub fn key(s: *const VideoSlot) []const u8 {
        return s.key_buf[0..s.key_len];
    }

    fn free(s: *VideoSlot) void {
        if (s.tex) |t| c.SDL_DestroyTexture(t);
        s.* = .{};
    }
};

pub const Media = struct {
    gpa: std.mem.Allocator,
    io: Io,
    ren: *c.SDL_Renderer,
    mode: Mode = .on,
    cache_dir: []const u8,
    cache_mb: u32,
    ca_file: ?[]const u8 = null,
    svc: ?*service.Service = null,
    tex: Lru(*c.SDL_Texture, TexCtx),
    /// dimensões das texturas prontas (mesmas chaves do LRU)
    dims: std.StringHashMapUnmanaged([2]u16) = .empty,
    pending: std.StringHashMapUnmanaged(void) = .empty,
    failed: std.StringHashMapUnmanaged([]u8) = .empty,
    revealed: std.StringHashMapUnmanaged(void) = .empty,
    /// vídeos da call (um por trilha/prévia na tela)
    videos: [max_videos]VideoSlot = @splat(.{}),

    pub fn init(gpa: std.mem.Allocator, io: Io, ren: *c.SDL_Renderer, mode: Mode, cache_dir: []const u8, cache_mb: u32) Media {
        return .{ .gpa = gpa, .io = io, .ren = ren, .mode = mode, .cache_dir = cache_dir, .cache_mb = cache_mb, .tex = .init(gpa, .{}, texture_budget) };
    }

    pub fn deinit(self: *Media) void {
        self.clearVideos();
        if (self.svc) |s| s.destroy();
        self.tex.deinit();
        freeKeys(self.gpa, &self.dims);
        freeKeys(self.gpa, &self.pending);
        freeKeys(self.gpa, &self.revealed);
        var it = self.failed.iterator();
        while (it.next()) |e| {
            self.gpa.free(e.key_ptr.*);
            self.gpa.free(e.value_ptr.*);
        }
        self.failed.deinit(self.gpa);
    }

    fn freeKeys(gpa: std.mem.Allocator, m: anytype) void {
        var it = m.iterator();
        while (it.next()) |e| gpa.free(e.key_ptr.*);
        m.deinit(gpa);
    }

    /// Liga o serviço quando a instância informa o Autumn.
    pub fn start(self: *Media, sink: Sink, autumn: []const u8) void {
        if (self.mode == .off or self.svc != null) return;
        self.svc = service.Service.create(self.gpa, self.io, sink, autumn, self.cache_dir, self.cache_mb, self.ca_file) catch |e| {
            log.warn("serviço de mídia não iniciou: {s}", .{@errorName(e)});
            return;
        };
    }

    /// Troca de conta: se a instância nova tem outro Autumn, recria o serviço
    /// apontando para ele. As texturas ficam (a chave é o id do arquivo); os
    /// pedidos em andamento são refeitos no próximo frame.
    pub fn useAutumn(self: *Media, sink: Sink, autumn: []const u8) void {
        if (self.svc) |s| {
            if (std.mem.eql(u8, s.autumn, autumn)) return;
            s.destroy();
            self.svc = null;
            var it = self.pending.iterator();
            while (it.next()) |e| self.gpa.free(e.key_ptr.*);
            self.pending.clearRetainingCapacity();
        }
        self.start(sink, autumn);
    }

    /// Estado do preview (pede o download na primeira vez). `key_out` recebe
    /// a chave (para registrar a imagem na grade).
    pub fn lookup(self: *Media, tag: service.Tag, id: []const u8) Lookup {
        if (self.mode == .off or self.svc == null) return .off;
        var kb: [128]u8 = undefined;
        const k = service.key(&kb, .{ .tag = tag, .id = id }) orelse return .{ .failed = i18n.tr("id inválido") };
        if (self.tex.contains(k)) {
            const d = self.dims.get(k) orelse .{ 0, 0 };
            const owned = self.dims.getKey(k) orelse return .loading;
            return .{ .ready = .{ .key = owned, .w = d[0], .h = d[1] } };
        }
        if (self.failed.get(k)) |why| return .{ .failed = why };
        if (self.mode == .click and tag == .attachments and !self.revealed.contains(k)) return .hidden;
        if (self.pending.contains(k)) return .loading;
        if (self.pending.count() >= 256) return .loading; // fila cheia: tenta no próximo frame
        const owned = self.gpa.dupe(u8, k) catch return .loading;
        self.pending.put(self.gpa, owned, {}) catch {
            self.gpa.free(owned);
            return .loading;
        };
        if (!self.svc.?.request(.{ .tag = tag, .id = id })) {
            _ = self.pending.remove(k);
            self.gpa.free(owned);
        }
        return .loading;
    }

    /// Pede a prévia de bytes locais (upload). Chave resultante: "local-<id>".
    /// Funciona mesmo com media "off" se o serviço estiver de pé.
    pub fn previewLocal(self: *Media, id: []const u8, data: []const u8) void {
        const svc = self.svc orelse return;
        const copy = self.gpa.dupe(u8, data) catch return;
        var kb: [128]u8 = undefined;
        const k = std.fmt.bufPrint(&kb, "local-{s}", .{id}) catch return self.gpa.free(copy);
        if (!self.pending.contains(k)) {
            const owned = self.gpa.dupe(u8, k) catch return self.gpa.free(copy);
            self.pending.put(self.gpa, owned, {}) catch {
                self.gpa.free(owned);
                return self.gpa.free(copy);
            };
        }
        _ = svc.requestLocal(id, copy);
    }

    /// Estado de uma chave já pedida (sem disparar download).
    pub fn lookupKey(self: *Media, k: []const u8) Lookup {
        if (self.tex.contains(k)) {
            const d = self.dims.get(k) orelse .{ 0, 0 };
            const owned = self.dims.getKey(k) orelse return .loading;
            return .{ .ready = .{ .key = owned, .w = d[0], .h = d[1] } };
        }
        if (self.failed.get(k)) |why| return .{ .failed = why };
        if (self.pending.contains(k)) return .loading;
        return .off;
    }

    /// Modo "click": libera os anexos de imagem desta mensagem.
    pub fn reveal(self: *Media, files: []const model.File) void {
        for (files) |f| {
            if (f.imageSize() == null) continue;
            var kb: [128]u8 = undefined;
            const k = service.key(&kb, .{ .tag = .attachments, .id = f._id }) orelse continue;
            if (self.revealed.contains(k)) continue;
            const owned = self.gpa.dupe(u8, k) catch continue;
            self.revealed.put(self.gpa, owned, {}) catch self.gpa.free(owned);
        }
    }

    pub fn onReady(self: *Media, key: []const u8, w: u16, h: u16, rgba: []const u8) void {
        if (self.pending.fetchRemove(key)) |kv| self.gpa.free(kv.key);
        if (rgba.len != @as(usize, w) * h * 4 or w == 0 or h == 0) return;
        const t = c.SDL_CreateTexture(self.ren, c.SDL_PIXELFORMAT_RGBA32, c.SDL_TEXTUREACCESS_STATIC, w, h) orelse return;
        _ = c.SDL_UpdateTexture(t, null, rgba.ptr, @as(c_int, w) * 4);
        _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
        _ = c.SDL_SetTextureScaleMode(t, c.SDL_ScaleModeLinear);
        self.tex.put(key, t, rgba.len) catch return;
        // dims: chave própria (o LRU tem a dele); limpa as que saíram do LRU
        if (self.dims.count() > 2048) self.pruneDims();
        if (self.dims.getPtr(key)) |d| {
            d.* = .{ w, h };
        } else {
            const owned = self.gpa.dupe(u8, key) catch return;
            self.dims.put(self.gpa, owned, .{ w, h }) catch self.gpa.free(owned);
        }
    }

    fn pruneDims(self: *Media) void {
        var dead: std.ArrayList([]const u8) = .empty;
        defer dead.deinit(self.gpa);
        var it = self.dims.iterator();
        while (it.next()) |e| if (!self.tex.contains(e.key_ptr.*)) dead.append(self.gpa, e.key_ptr.*) catch {};
        for (dead.items) |k| if (self.dims.fetchRemove(k)) |kv| self.gpa.free(kv.key);
    }

    pub fn onFailed(self: *Media, key: []const u8, reason: []const u8) void {
        if (self.pending.fetchRemove(key)) |kv| self.gpa.free(kv.key);
        if (self.failed.count() >= 1024 or self.failed.contains(key)) return;
        const k = self.gpa.dupe(u8, key) catch return;
        const r = self.gpa.dupe(u8, reason) catch {
            self.gpa.free(k);
            return;
        };
        self.failed.put(self.gpa, k, r) catch {
            self.gpa.free(k);
            self.gpa.free(r);
        };
    }

    /// Para o renderer: chave → textura (marca como usada).
    pub fn textureSource(self: *Media) @import("render.zig").TextureSource {
        return .{ .ctx = self, .get = getTex };
    }

    fn getTex(ctx: *anyopaque, key: []const u8) ?*c.SDL_Texture {
        const self: *Media = @ptrCast(@alignCast(ctx));
        if (std.mem.startsWith(u8, key, video_prefix)) return if (self.videoByKey(key)) |v| v.tex else null;
        return self.tex.get(key);
    }

    fn videoByKey(self: *Media, key: []const u8) ?*VideoSlot {
        for (&self.videos) |*v| if (v.key_len > 0 and std.mem.eql(u8, v.key(), key)) return v;
        return null;
    }

    /// Slot do vídeo `id` (sid da trilha ou nome da prévia), se já existe.
    pub fn video(self: *Media, id: []const u8) ?*VideoSlot {
        for (&self.videos) |*v| if (v.key_len > video_prefix.len and std.mem.eql(u8, v.key()[video_prefix.len..], id)) return v;
        return null;
    }

    /// Copia o quadro novo de um vídeo para a textura dele (só se mudou). O
    /// SDL converte I420 → RGB (textura IYUV em streaming).
    /// `st`: *Stream (transmissão assistida) ou *Preview (a própria).
    pub fn updateVideo(self: *Media, id: []const u8, st: anytype) void {
        defer st.ack();
        const v = self.video(id) orelse new: {
            if (id.len == 0 or id.len + video_prefix.len > 80) return;
            for (&self.videos) |*x| if (x.key_len == 0) {
                @memcpy(x.key_buf[0..video_prefix.len], video_prefix);
                @memcpy(x.key_buf[video_prefix.len..][0..id.len], id);
                x.key_len = @intCast(video_prefix.len + id.len);
                x.fps_t = @import("../util/sys.zig").monoMs();
                break :new x;
            };
            return;
        };
        v.used = true;
        const now = @import("../util/sys.zig").monoMs();
        if (now - v.fps_t >= 1000) {
            v.fps = @intCast(@divTrunc(@as(i64, v.fps_n) * 1000, now - v.fps_t));
            v.fps_n = 0;
            v.fps_t = now;
        }
        const ver = st.version.load(.acquire);
        if (ver == v.seen and v.tex != null) return;
        const pic = st.lockPicture();
        defer st.unlockPicture();
        if (pic.w == 0 or pic.h == 0 or pic.data.items.len != @import("../media/vp8.zig").i420Len(pic.w, pic.h)) return;
        if (v.tex == null or pic.w != v.w or pic.h != v.h) {
            if (v.tex) |t| c.SDL_DestroyTexture(t);
            v.tex = c.SDL_CreateTexture(self.ren, c.SDL_PIXELFORMAT_IYUV, c.SDL_TEXTUREACCESS_STREAMING, pic.w, pic.h);
            if (v.tex) |t| _ = c.SDL_SetTextureScaleMode(t, c.SDL_ScaleModeLinear);
            v.w = pic.w;
            v.h = pic.h;
        }
        const t = v.tex orelse return;
        const w: usize = pic.w;
        const cw: usize = (w + 1) / 2;
        const ysz = w * pic.h;
        const csz = cw * ((@as(usize, pic.h) + 1) / 2);
        const d = pic.data.items;
        _ = c.SDL_UpdateYUVTexture(t, null, d.ptr, @intCast(w), d[ysz..].ptr, @intCast(cw), d[ysz + csz ..].ptr, @intCast(cw));
        v.seen = ver;
        v.fps_n += 1;
    }

    /// Depois de atualizar os vídeos do frame: solta os que ninguém pediu.
    pub fn sweepVideos(self: *Media) void {
        for (&self.videos) |*v| {
            if (v.key_len > 0 and !v.used) v.free();
            v.used = false;
        }
    }

    pub fn clearVideos(self: *Media) void {
        for (&self.videos) |*v| v.free();
    }
};

/// Assinatura de imagem que o helper sabe mostrar (só para decidir a prévia).
pub fn isImageBytes(d: []const u8) bool {
    return @import("../media/image.zig").sniff(d) != null;
}

/// Linhas×colunas de um anexo de imagem: altura até `max_rows`, largura
/// proporcional (em células de cw×ch px) limitada a `max_cols`.
pub fn attachmentCells(img_w: u32, img_h: u32, cw: i32, ch: i32, max_rows: i32, max_cols: i32) struct { cols: i32, rows: i32 } {
    if (img_w == 0 or img_h == 0 or cw <= 0 or ch <= 0 or max_rows <= 0 or max_cols <= 0) return .{ .cols = 0, .rows = 0 };
    // o Autumn reduz anexos para no máx. 1280 px; não amplia além do tamanho real
    const fw: f32 = @floatFromInt(img_w);
    const fh: f32 = @floatFromInt(img_h);
    const max_w_px: f32 = @floatFromInt(max_cols * cw);
    const max_h_px: f32 = @floatFromInt(max_rows * ch);
    const scale = @min(@min(max_w_px / fw, max_h_px / fh), 1.0);
    const w_px = fw * scale;
    const h_px = fh * scale;
    const cols: i32 = @max(1, @as(i32, @intFromFloat(@ceil(w_px / @as(f32, @floatFromInt(cw))))));
    const rows: i32 = @max(1, @as(i32, @intFromFloat(@ceil(h_px / @as(f32, @floatFromInt(ch))))));
    return .{ .cols = @min(cols, max_cols), .rows = @min(rows, max_rows) };
}

test "células de um anexo" {
    // 640×400 com células 10×20, até 12 linhas e 80 colunas: altura manda (240 px)
    const a = attachmentCells(640, 400, 10, 20, 12, 80);
    try std.testing.expectEqual(@as(i32, 12), a.rows);
    try std.testing.expectEqual(@as(i32, 39), a.cols); // 384 px / 10
    // estreito na largura: 30 colunas = 300 px → 188 px de altura → 10 linhas
    const b = attachmentCells(640, 400, 10, 20, 12, 30);
    try std.testing.expectEqual(@as(i32, 30), b.cols);
    try std.testing.expectEqual(@as(i32, 10), b.rows);
    // imagem pequena não é ampliada
    const s = attachmentCells(32, 32, 10, 20, 12, 80);
    try std.testing.expectEqual(@as(i32, 4), s.cols);
    try std.testing.expectEqual(@as(i32, 2), s.rows);
    try std.testing.expectEqual(@as(i32, 0), attachmentCells(0, 10, 10, 20, 12, 80).rows);
}

test "modo de mídia" {
    try std.testing.expectEqual(Mode.click, Mode.parse("click"));
    try std.testing.expectEqual(Mode.on, Mode.parse("qualquer"));
}
