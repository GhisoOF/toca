//! Fontes: fontconfig para achar arquivos, FreeType para rasterizar e um
//! atlas de texturas SDL. Inclui fallback por caractere (emoji colorido,
//! CJK, símbolos) e negrito/itálico sintéticos quando a família não tem.
const std = @import("std");
const c = @import("c");
const width = @import("width.zig");

pub const Error = error{ FreeTypeInit, FontNotFound, FontLoad, Atlas } || std.mem.Allocator.Error;

const Face = struct {
    face: c.FT_Face,
    color: bool,
    /// tamanho fixo (fontes bitmap como Noto Color Emoji)
    fixed: bool,
    synth_bold: bool = false,
    synth_italic: bool = false,
};

pub const Glyph = struct {
    page: u16,
    x: u16,
    y: u16,
    w: u16,
    h: u16,
    /// deslocamento a partir do topo-esquerda da célula (em px de destino)
    ox: i16,
    oy: i16,
    /// tamanho de destino (≠ w/h quando escalado, p.ex. emoji)
    dw: u16,
    dh: u16,
    color: bool,
    empty: bool,
};

const Key = struct { cp: u21, style: u2 };

const page_size = 1024;

pub const Font = struct {
    gpa: std.mem.Allocator,
    ren: *c.SDL_Renderer,
    lib: c.FT_Library,
    /// regular, bold, italic, bold-italic da família principal
    main: [4]Face,
    fallbacks: std.ArrayList(Face) = .empty,
    emoji: ?Face = null,
    emoji_tried: bool = false,
    fallback_paths: std.StringHashMapUnmanaged(usize) = .empty,
    missing: std.AutoHashMapUnmanaged(u21, void) = .empty,
    glyphs: std.AutoHashMapUnmanaged(Key, Glyph) = .empty,
    pages: std.ArrayList(*c.SDL_Texture) = .empty,
    pen_x: u32 = 0,
    pen_y: u32 = 0,
    row_h: u32 = 0,
    px: u32,
    cell_w: i32,
    cell_h: i32,
    baseline: i32,
    family: []u8,

    pub fn init(gpa: std.mem.Allocator, ren: *c.SDL_Renderer, family: []const u8, px: u32, line_height_pct: u32) Error!Font {
        var lib: c.FT_Library = null;
        if (c.FT_Init_FreeType(&lib) != 0) return error.FreeTypeInit;
        _ = c.FcInit();
        var self: Font = .{
            .gpa = gpa,
            .ren = ren,
            .lib = lib,
            .main = undefined,
            .px = px,
            .cell_w = 8,
            .cell_h = 16,
            .baseline = 12,
            .family = try gpa.dupe(u8, family),
        };
        var reg_path_buf: [1024]u8 = undefined;
        const reg_m = try matchFile(&reg_path_buf, family, false, false);
        const reg = try self.openFace(reg_m.path.ptr, reg_m.index);
        self.main[0] = reg;
        // variações: se o fontconfig devolver o mesmo arquivo, usa sintético
        inline for (.{ .{ 1, true, false }, .{ 2, false, true }, .{ 3, true, true } }) |v| {
            var pb: [1024]u8 = undefined;
            var f = reg;
            if (matchFile(&pb, family, v[1], v[2])) |m| {
                if (!std.mem.eql(u8, m.path, reg_m.path) or m.index != reg_m.index) {
                    if (self.openFace(m.path.ptr, m.index)) |of| {
                        f = of;
                    } else |_| {}
                }
            } else |_| {}
            if (f.face == reg.face) {
                f.synth_bold = v[1];
                f.synth_italic = v[2];
            } else {
                const st = f.face.*.style_flags;
                f.synth_bold = v[1] and (st & c.FT_STYLE_FLAG_BOLD) == 0;
                f.synth_italic = v[2] and (st & c.FT_STYLE_FLAG_ITALIC) == 0;
            }
            self.main[v[0]] = f;
        }
        self.computeMetrics(line_height_pct);
        return self;
    }

    pub fn deinit(self: *Font) void {
        for (self.pages.items) |p| c.SDL_DestroyTexture(p);
        self.pages.deinit(self.gpa);
        self.glyphs.deinit(self.gpa);
        self.missing.deinit(self.gpa);
        var seen: [4]c.FT_Face = .{ null, null, null, null };
        for (self.main, 0..) |f, i| {
            var dup = false;
            for (seen[0..i]) |s| if (s == f.face) {
                dup = true;
            };
            seen[i] = f.face;
            if (!dup) _ = c.FT_Done_Face(f.face);
        }
        for (self.fallbacks.items) |f| _ = c.FT_Done_Face(f.face);
        if (self.emoji) |e| _ = c.FT_Done_Face(e.face);
        self.fallbacks.deinit(self.gpa);
        var it = self.fallback_paths.iterator();
        while (it.next()) |e| self.gpa.free(e.key_ptr.*);
        self.fallback_paths.deinit(self.gpa);
        _ = c.FT_Done_FreeType(self.lib);
        self.gpa.free(self.family);
    }

    const Match = struct { path: [:0]const u8, index: c_int };

    /// Resolve família/estilo para um arquivo de fonte via fontconfig.
    fn matchFile(buf: []u8, family: []const u8, bold: bool, italic: bool) Error!Match {
        var name_buf: [128]u8 = undefined;
        const fam = std.fmt.bufPrintSentinel(&name_buf, "{s}", .{if (family.len > 0 and family.len < 120) family else "monospace"}, 0) catch unreachable;
        const pat = c.FcNameParse(fam.ptr) orelse return error.FontNotFound;
        defer c.FcPatternDestroy(pat);
        _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, if (bold) c.FC_WEIGHT_BOLD else c.FC_WEIGHT_REGULAR);
        _ = c.FcPatternAddInteger(pat, c.FC_SLANT, if (italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN);
        _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
        c.FcDefaultSubstitute(pat);
        var result: c.FcResult = undefined;
        const m = c.FcFontMatch(null, pat, &result) orelse return error.FontNotFound;
        defer c.FcPatternDestroy(m);
        var file: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(m, c.FC_FILE, 0, &file) != c.FcResultMatch) return error.FontNotFound;
        var index: c_int = 0;
        _ = c.FcPatternGetInteger(m, c.FC_INDEX, 0, &index);
        const path = std.mem.span(@as([*:0]const u8, @ptrCast(file)));
        const out = std.fmt.bufPrintSentinel(buf, "{s}", .{path}, 0) catch return error.FontNotFound;
        return .{ .path = out, .index = index };
    }

    fn computeMetrics(self: *Font, line_height_pct: u32) void {
        const f = self.main[0].face;
        _ = c.FT_Set_Pixel_Sizes(f, 0, self.px);
        var adv: i32 = @intCast(self.px / 2);
        const idx = c.FT_Get_Char_Index(f, 'M');
        if (idx != 0 and c.FT_Load_Glyph(f, idx, c.FT_LOAD_DEFAULT) == 0) {
            adv = @intCast((f.*.glyph.*.advance.x + 32) >> 6);
        }
        const m = f.*.size.*.metrics;
        const asc: i32 = @intCast((m.ascender + 63) >> 6);
        const desc: i32 = @intCast(-((m.descender) >> 6));
        const natural = asc + desc;
        const h: i32 = @max(natural, @as(i32, @intCast((@as(u32, @intCast(natural)) * line_height_pct + 50) / 100)));
        self.cell_w = @max(1, adv);
        self.cell_h = @max(1, h);
        self.baseline = asc + @divTrunc(h - natural, 2);
    }

    fn openFace(self: *Font, path: [*:0]const u8, index: c_int) Error!Face {
        var face: c.FT_Face = null;
        if (c.FT_New_Face(self.lib, path, index, &face) != 0) return error.FontLoad;
        const color = c.FT_HAS_COLOR(face);
        const fixed = !c.FT_IS_SCALABLE(face) and face.*.num_fixed_sizes > 0;
        if (fixed) {
            _ = c.FT_Select_Size(face, 0);
        } else {
            _ = c.FT_Set_Pixel_Sizes(face, 0, self.px);
        }
        return .{ .face = face, .color = color, .fixed = fixed };
    }

    fn loadMatch(self: *Font, family: []const u8, bold: bool, italic: bool, cp: ?u21) Error!Face {
        var name_buf: [128]u8 = undefined;
        const fam = std.fmt.bufPrintSentinel(&name_buf, "{s}", .{if (family.len > 0 and family.len < 120) family else "monospace"}, 0) catch unreachable;
        const pat = c.FcNameParse(fam.ptr) orelse return error.FontNotFound;
        defer c.FcPatternDestroy(pat);
        _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, if (bold) c.FC_WEIGHT_BOLD else c.FC_WEIGHT_REGULAR);
        _ = c.FcPatternAddInteger(pat, c.FC_SLANT, if (italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN);
        var cs: ?*c.FcCharSet = null;
        if (cp) |ch| {
            cs = c.FcCharSetCreate();
            _ = c.FcCharSetAddChar(cs, ch);
            _ = c.FcPatternAddCharSet(pat, c.FC_CHARSET, cs);
        }
        defer if (cs) |x| c.FcCharSetDestroy(x);
        _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
        c.FcDefaultSubstitute(pat);
        var result: c.FcResult = undefined;
        const m = c.FcFontMatch(null, pat, &result) orelse return error.FontNotFound;
        defer c.FcPatternDestroy(m);
        var file: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(m, c.FC_FILE, 0, &file) != c.FcResultMatch) return error.FontNotFound;
        var index: c_int = 0;
        _ = c.FcPatternGetInteger(m, c.FC_INDEX, 0, &index);
        if (cp != null) {
            // fallback: verifica se a fonte achada realmente tem o caractere
            var mcs: ?*c.FcCharSet = null;
            if (c.FcPatternGetCharSet(m, c.FC_CHARSET, 0, &mcs) == c.FcResultMatch) {
                if (c.FcCharSetHasChar(mcs, cp.?) == 0) return error.FontNotFound;
            }
            const path = std.mem.span(@as([*:0]const u8, @ptrCast(file)));
            if (self.fallback_paths.get(path)) |i| return self.fallbacks.items[i];
            const f = try self.openFace(@ptrCast(file), index);
            try self.fallbacks.append(self.gpa, f);
            try self.fallback_paths.put(self.gpa, try self.gpa.dupe(u8, path), self.fallbacks.items.len - 1);
            return f;
        }
        return self.openFace(@ptrCast(file), index);
    }

    fn isEmoji(cp: u21) bool {
        return width.width(cp) == 2 and (cp >= 0x1F000 or (cp >= 0x2300 and cp < 0x2C00));
    }

    fn emojiFace(self: *Font) ?Face {
        if (!self.emoji_tried) {
            self.emoji_tried = true;
            var pb: [1024]u8 = undefined;
            if (matchFile(&pb, "emoji", false, false)) |m| {
                if (self.openFace(m.path.ptr, m.index)) |f| {
                    if (f.color) self.emoji = f else _ = c.FT_Done_Face(f.face);
                } else |_| {}
            } else |_| {}
        }
        return self.emoji;
    }

    /// `want_emoji`: símbolo pedido em versão emoji (❤️), que é texto por padrão.
    fn faceFor(self: *Font, cp: u21, style: u2, want_emoji: bool) ?Face {
        // emoji: prefere a fonte colorida mesmo que a principal tenha um glifo P&B
        if (isEmoji(cp) or want_emoji) if (self.emojiFace()) |ef| if (c.FT_Get_Char_Index(ef.face, cp) != 0) return ef;
        const m = self.main[style];
        if (c.FT_Get_Char_Index(m.face, cp) != 0) return m;
        if (style != 0 and c.FT_Get_Char_Index(self.main[0].face, cp) != 0) {
            var f = self.main[0];
            f.synth_bold = (style & 1) != 0;
            f.synth_italic = (style & 2) != 0;
            return f;
        }
        for (self.fallbacks.items) |f| if (c.FT_Get_Char_Index(f.face, cp) != 0) return f;
        if (self.missing.contains(cp)) return null;
        const f = self.loadMatch(self.family, false, false, cp) catch {
            self.missing.put(self.gpa, cp, {}) catch {};
            return null;
        };
        if (c.FT_Get_Char_Index(f.face, cp) == 0) {
            self.missing.put(self.gpa, cp, {}) catch {};
            return null;
        }
        return f;
    }

    fn newPage(self: *Font) Error!void {
        const t = c.SDL_CreateTexture(self.ren, c.SDL_PIXELFORMAT_ARGB8888, c.SDL_TEXTUREACCESS_STATIC, page_size, page_size) orelse return error.Atlas;
        _ = c.SDL_SetTextureBlendMode(t, c.SDL_BLENDMODE_BLEND);
        // limpa a página (textura nova tem conteúdo indefinido)
        const zero = try self.gpa.alloc(u32, page_size * page_size);
        defer self.gpa.free(zero);
        @memset(zero, 0);
        _ = c.SDL_UpdateTexture(t, null, zero.ptr, page_size * 4);
        try self.pages.append(self.gpa, t);
        self.pen_x = 1;
        self.pen_y = 1;
        self.row_h = 0;
    }

    const Spot = struct { page: u16, x: u32, y: u32 };

    fn reserve(self: *Font, w: u32, h: u32) Error!Spot {
        if (w + 2 > page_size or h + 2 > page_size) return error.Atlas;
        if (self.pages.items.len == 0) try self.newPage();
        if (self.pen_x + w + 1 > page_size) {
            self.pen_x = 1;
            self.pen_y += self.row_h + 1;
            self.row_h = 0;
        }
        if (self.pen_y + h + 1 > page_size) {
            if (self.pages.items.len >= 16) return error.Atlas;
            try self.newPage();
        }
        const r: Spot = .{ .page = @intCast(self.pages.items.len - 1), .x = self.pen_x, .y = self.pen_y };
        self.pen_x += w + 1;
        self.row_h = @max(self.row_h, h);
        return r;
    }

    /// Devolve o glifo (rasterizando e guardando no atlas na primeira vez).
    pub fn glyph(self: *Font, cp: u21, bold: bool, italic: bool, wide: bool) ?Glyph {
        const style: u2 = @as(u2, @intFromBool(bold)) | (@as(u2, @intFromBool(italic)) << 1);
        const key: Key = .{ .cp = cp, .style = style };
        if (self.glyphs.get(key)) |g| return g;
        const g = self.render(cp, style, wide) catch return null;
        self.glyphs.put(self.gpa, key, g) catch {};
        return g;
    }

    fn render(self: *Font, cell_cp: u21, style: u2, wide: bool) !Glyph {
        const cp = width.baseCp(cell_cp);
        const empty: Glyph = .{ .page = 0, .x = 0, .y = 0, .w = 0, .h = 0, .ox = 0, .oy = 0, .dw = 0, .dh = 0, .color = false, .empty = true };
        const f = self.faceFor(cp, style, width.isEmojiVariant(cell_cp)) orelse self.faceFor(0xFFFD, 0, false) orelse return empty;
        const idx = c.FT_Get_Char_Index(f.face, cp);
        var flags: i32 = c.FT_LOAD_DEFAULT | c.FT_LOAD_TARGET_LIGHT;
        if (f.color) flags |= c.FT_LOAD_COLOR;
        if (!f.fixed) _ = c.FT_Set_Pixel_Sizes(f.face, 0, self.px);
        if (c.FT_Load_Glyph(f.face, if (idx == 0) c.FT_Get_Char_Index(f.face, 0xFFFD) else idx, flags) != 0) return empty;
        const slot = f.face.*.glyph;
        if (f.synth_bold and slot.*.format == c.FT_GLYPH_FORMAT_OUTLINE) c.FT_GlyphSlot_Embolden(slot);
        if (f.synth_italic and slot.*.format == c.FT_GLYPH_FORMAT_OUTLINE) c.FT_GlyphSlot_Oblique(slot);
        if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return empty;
        const bm = slot.*.bitmap;
        const bw: u32 = bm.width;
        const bh: u32 = bm.rows;
        if (bw == 0 or bh == 0) return empty;
        const is_color = bm.pixel_mode == c.FT_PIXEL_MODE_BGRA;
        var pix = try self.gpa.alloc(u32, bw * bh);
        defer self.gpa.free(pix);
        const pitch: i32 = bm.pitch;
        var y: u32 = 0;
        while (y < bh) : (y += 1) {
            const row: [*]const u8 = @ptrCast(bm.buffer + @as(usize, @intCast(@as(i32, @intCast(y)) * pitch)));
            var x: u32 = 0;
            while (x < bw) : (x += 1) {
                var px: u32 = 0;
                switch (bm.pixel_mode) {
                    c.FT_PIXEL_MODE_GRAY => {
                        const a: u32 = row[x];
                        px = (a << 24) | 0x00FFFFFF;
                    },
                    c.FT_PIXEL_MODE_MONO => {
                        const bit = (row[x / 8] >> @intCast(7 - (x % 8))) & 1;
                        px = if (bit != 0) 0xFFFFFFFF else 0;
                    },
                    c.FT_PIXEL_MODE_BGRA => {
                        // FreeType entrega pré-multiplicado; SDL quer alpha reto
                        const b: u32 = row[x * 4];
                        const g: u32 = row[x * 4 + 1];
                        const r: u32 = row[x * 4 + 2];
                        const a: u32 = row[x * 4 + 3];
                        if (a > 0) {
                            const ur: u32 = @min(255, r * 255 / a);
                            const ug: u32 = @min(255, g * 255 / a);
                            const ub: u32 = @min(255, b * 255 / a);
                            px = (a << 24) | (ur << 16) | (ug << 8) | ub;
                        }
                    },
                    else => {},
                }
                pix[y * bw + x] = px;
            }
        }
        var dw: i32 = @intCast(bw);
        var dh: i32 = @intCast(bh);
        var ox: i32 = slot.*.bitmap_left;
        var oy: i32 = self.baseline - slot.*.bitmap_top;
        const cells: i32 = if (wide) 2 else 1;
        if (f.fixed or is_color) {
            // escala para caber na(s) célula(s) mantendo proporção
            const max_w = self.cell_w * cells;
            const max_h = self.cell_h;
            const sx = @as(f32, @floatFromInt(max_w)) / @as(f32, @floatFromInt(bw));
            const sy = @as(f32, @floatFromInt(max_h)) / @as(f32, @floatFromInt(bh));
            const s = @min(sx, sy, 1.0 * @as(f32, @floatFromInt(self.px)) * 1.3 / @as(f32, @floatFromInt(bh)));
            dw = @intFromFloat(@round(@as(f32, @floatFromInt(bw)) * s));
            dh = @intFromFloat(@round(@as(f32, @floatFromInt(bh)) * s));
            ox = @divTrunc(max_w - dw, 2);
            oy = @divTrunc(max_h - dh, 2);
        }
        // Emoji vem num tamanho só (136×128 na Noto): vai para o atlas já no
        // tamanho da tela. Inteiros cabiam uns 780 nas 16 páginas (~64 MB); o
        // seletor mostra mais de mil e, com o atlas cheio, nem letra nova saía.
        var aw = bw;
        var ah = bh;
        if (dw > 0 and dh > 0 and dw < bw and dh < bh) {
            aw = @intCast(dw);
            ah = @intCast(dh);
            const small = try self.gpa.alloc(u32, aw * ah);
            shrink(pix, bw, bh, small, aw, ah);
            self.gpa.free(pix);
            pix = small;
        }
        const spot = try self.reserve(aw, ah);
        const rect: c.SDL_Rect = .{ .x = @intCast(spot.x), .y = @intCast(spot.y), .w = @intCast(aw), .h = @intCast(ah) };
        _ = c.SDL_UpdateTexture(self.pages.items[spot.page], &rect, pix.ptr, @intCast(aw * 4));
        return .{
            .page = spot.page,
            .x = @intCast(spot.x),
            .y = @intCast(spot.y),
            .w = @intCast(aw),
            .h = @intCast(ah),
            .ox = @intCast(std.math.clamp(ox, -512, 512)),
            .oy = @intCast(std.math.clamp(oy, -512, 512)),
            .dw = @intCast(@max(0, dw)),
            .dh = @intCast(@max(0, dh)),
            .color = is_color,
            .empty = false,
        };
    }
};

/// Reduz uma imagem ARGB (alpha reto) pela média de cada área. A cor pesa pelo
/// alpha: pixel transparente não escurece a borda.
fn shrink(src: []const u32, sw: u32, sh: u32, dst: []u32, dw: u32, dh: u32) void {
    var y: u32 = 0;
    while (y < dh) : (y += 1) {
        const y0 = y * sh / dh;
        const y1 = @max(y0 + 1, (y + 1) * sh / dh);
        var x: u32 = 0;
        while (x < dw) : (x += 1) {
            const x0 = x * sw / dw;
            const x1 = @max(x0 + 1, (x + 1) * sw / dw);
            var a: u32 = 0;
            var rgb: [3]u32 = @splat(0);
            var sy = y0;
            while (sy < y1) : (sy += 1) for (src[sy * sw + x0 .. sy * sw + x1]) |px| {
                const pa = px >> 24;
                a += pa;
                rgb[0] += ((px >> 16) & 0xFF) * pa;
                rgb[1] += ((px >> 8) & 0xFF) * pa;
                rgb[2] += (px & 0xFF) * pa;
            };
            const n = (y1 - y0) * (x1 - x0);
            dst[y * dw + x] = if (a == 0) 0 else ((a / n) << 24) | ((rgb[0] / a) << 16) | ((rgb[1] / a) << 8) | (rgb[2] / a);
        }
    }
}

test "shrink: média por área, sem escurecer a borda" {
    const red = 0xFFFF0000;
    // 4×2 → 2×1: a esquerda toda vermelha, a direita metade transparente
    const src = [_]u32{ red, red, red, 0, red, red, 0, red };
    var out: [2]u32 = undefined;
    shrink(&src, 4, 2, &out, 2, 1);
    try std.testing.expectEqual(@as(u32, red), out[0]);
    try std.testing.expectEqual(@as(u32, 0x7FFF0000), out[1]);
    // tudo transparente continua transparente
    shrink(&.{ 0, 0, 0, 0 }, 2, 2, out[0..1], 1, 1);
    try std.testing.expectEqual(@as(u32, 0), out[0]);
}
