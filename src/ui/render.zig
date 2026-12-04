//! Desenha a grade com SDL2. Caracteres de caixa (─│╭╮…) e blocos (█▌▀…)
//! são desenhados à mão para ficarem contínuos independente da fonte e do
//! espaçamento de linha — o mesmo truque que terminais como kitty usam.
const std = @import("std");
const c = @import("c");
const grid_mod = @import("grid.zig");
const Font = @import("font.zig").Font;
const Color = @import("../theme/color.zig").Color;
const CursorStyle = @import("../theme/theme.zig").CursorStyle;

const Grid = grid_mod.Grid;

/// Resolve a chave de uma imagem para a textura (null = ainda não carregou).
pub const TextureSource = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, key: []const u8) ?*c.SDL_Texture,
};

pub const Renderer = struct {
    ren: *c.SDL_Renderer,
    font: *Font,
    /// margem em pixels em volta da grade
    pad_x: i32 = 0,
    pad_y: i32 = 0,

    fn setColor(self: *Renderer, col: Color) void {
        _ = c.SDL_SetRenderDrawColor(self.ren, col.r, col.g, col.b, col.a);
    }

    fn rect(self: *Renderer, x: i32, y: i32, w: i32, h: i32) void {
        if (w <= 0 or h <= 0) return;
        const r: c.SDL_Rect = .{ .x = x, .y = y, .w = w, .h = h };
        _ = c.SDL_RenderFillRect(self.ren, &r);
    }

    pub fn draw(self: *Renderer, g: *Grid, bg: Color, cursor_on: bool, cursor_style: CursorStyle, cursor_color: Color, textures: ?TextureSource) void {
        const cw = self.font.cell_w;
        const ch = self.font.cell_h;
        self.setColor(bg);
        _ = c.SDL_RenderClear(self.ren);
        _ = c.SDL_SetRenderDrawBlendMode(self.ren, c.SDL_BLENDMODE_BLEND);

        // 1) fundos em "corridas" da mesma cor
        var y: i32 = 0;
        while (y < g.h) : (y += 1) {
            var x: i32 = 0;
            while (x < g.w) {
                const cell = &g.cells[@intCast(y * g.w + x)];
                const cbg = if (cell.style.reverse) cell.fg else cell.bg;
                var x2 = x + 1;
                while (x2 < g.w) : (x2 += 1) {
                    const n = &g.cells[@intCast(y * g.w + x2)];
                    const nbg = if (n.style.reverse) n.fg else n.bg;
                    if (!nbg.eql(cbg)) break;
                }
                if (!cbg.eql(bg)) {
                    self.setColor(cbg);
                    self.rect(self.pad_x + x * cw, self.pad_y + y * ch, (x2 - x) * cw, ch);
                }
                x = x2;
            }
        }

        // 2) glifos
        y = 0;
        while (y < g.h) : (y += 1) {
            var x: i32 = 0;
            while (x < g.w) : (x += 1) {
                const cell = &g.cells[@intCast(y * g.w + x)];
                if (cell.cont) continue;
                var fg = if (cell.style.reverse) cell.bg else cell.fg;
                if (cell.style.dim) fg = fg.mix(if (cell.style.reverse) cell.fg else cell.bg, 110);
                const px = self.pad_x + x * cw;
                const py = self.pad_y + y * ch;
                if (cell.ch != ' ' and cell.ch != 0) {
                    if (!self.drawSpecial(cell.ch, px, py, cw, ch, fg)) {
                        const wide = x + 1 < g.w and g.cells[@intCast(y * g.w + x + 1)].cont;
                        if (self.font.glyph(cell.ch, cell.style.bold, cell.style.italic, wide)) |gl| if (!gl.empty) {
                            const tex = self.font.pages.items[gl.page];
                            const src: c.SDL_Rect = .{ .x = gl.x, .y = gl.y, .w = gl.w, .h = gl.h };
                            const dst: c.SDL_Rect = .{ .x = px + gl.ox, .y = py + gl.oy, .w = gl.dw, .h = gl.dh };
                            if (gl.color) {
                                _ = c.SDL_SetTextureColorMod(tex, 255, 255, 255);
                            } else {
                                _ = c.SDL_SetTextureColorMod(tex, fg.r, fg.g, fg.b);
                            }
                            _ = c.SDL_SetTextureAlphaMod(tex, fg.a);
                            _ = c.SDL_RenderCopy(self.ren, tex, &src, &dst);
                        };
                    }
                }
                const thick = @max(1, @divTrunc(ch, 16));
                if (cell.style.underline) {
                    self.setColor(fg);
                    self.rect(px, py + self.font.baseline + 2, cw, thick);
                }
                if (cell.style.strike) {
                    self.setColor(fg);
                    self.rect(px, py + @divTrunc(ch, 2), cw, thick);
                }
            }
        }

        // 3) imagens (por cima dos glifos; overlays as escondem)
        if (textures) |ts| for (g.images.items, 0..) |p, i| {
            if (occluded(g, p.rect, i)) continue;
            const tex = ts.get(ts.ctx, p.key) orelse continue;
            self.drawImage(tex, p, cw, ch);
        };

        // 4) cursor
        if (cursor_on) if (g.cursor) |cur| {
            const px = self.pad_x + cur.x * cw;
            const py = self.pad_y + cur.y * ch;
            self.setColor(cursor_color);
            switch (cursor_style) {
                .bar => self.rect(px, py + 1, @max(2, @divTrunc(cw, 6)), ch - 2),
                .underline => self.rect(px, py + ch - 2, cw, 2),
                .block => {
                    _ = c.SDL_SetRenderDrawColor(self.ren, cursor_color.r, cursor_color.g, cursor_color.b, 150);
                    self.rect(px, py, cw, ch);
                },
            }
        };
        c.SDL_RenderPresent(self.ren);
    }

    fn occluded(g: *const Grid, r: grid_mod.Rect, idx: usize) bool {
        for (g.occluders.items) |oc| {
            if (idx >= oc.hides_before) continue;
            const o = oc.rect;
            if (r.x < o.x + o.w and o.x < r.x + r.w and r.y < o.y + o.h and o.y < r.y + r.h) return true;
        }
        return false;
    }

    /// Desenha a faixa `band` de `bands` de uma imagem que, inteira, ocupa
    /// total_w × bands células, mantendo a proporção (encaixa no canto
    /// superior esquerdo do bloco; avatar 2×1 fica centralizado).
    fn drawImage(self: *Renderer, tex: *c.SDL_Texture, p: grid_mod.ImagePlace, cw: i32, ch: i32) void {
        var tw: c_int = 0;
        var th: c_int = 0;
        if (c.SDL_QueryTexture(tex, null, null, &tw, &th) != 0 or tw <= 0 or th <= 0) return;
        const box_w: f32 = @floatFromInt((if (p.total_w > 0) p.total_w else p.rect.w) * cw);
        const box_h: f32 = @floatFromInt(@as(i32, p.bands) * ch);
        const ftw: f32 = @floatFromInt(tw);
        const fth: f32 = @floatFromInt(th);
        const scale = @min(box_w / ftw, box_h / fth);
        const dw = ftw * scale;
        const dh = fth * scale;
        // um bloco só (avatar/ícone): centraliza; anexos: alinha à esquerda/topo
        const off_x: f32 = if (p.bands == 1 or p.center) (box_w - dw) / 2 else 0;
        const off_y: f32 = if (p.bands == 1 or p.center) (box_h - dh) / 2 else 0;
        // faixa desta colocação, em pixels relativos ao topo do bloco
        const band_y0: f32 = @floatFromInt(@as(i32, p.band) * ch);
        const band_y1: f32 = band_y0 + @as(f32, @floatFromInt(ch));
        const y0 = @max(band_y0, off_y);
        const y1 = @min(band_y1, off_y + dh);
        if (y1 <= y0) return;
        const src: c.SDL_Rect = .{
            .x = 0,
            .y = @intFromFloat((y0 - off_y) / scale),
            .w = tw,
            .h = @max(1, @as(c_int, @intFromFloat((y1 - y0) / scale))),
        };
        const top_px = self.pad_y + p.rect.y * ch - @as(i32, p.band) * ch; // topo do bloco
        const dst: c.SDL_Rect = .{
            .x = self.pad_x + p.rect.x * cw + @as(c_int, @intFromFloat(off_x)),
            .y = top_px + @as(c_int, @intFromFloat(y0)),
            .w = @intFromFloat(dw),
            .h = @max(1, @as(c_int, @intFromFloat(y1 - y0))),
        };
        _ = c.SDL_RenderCopy(self.ren, tex, &src, &dst);
    }

    // ------------------------------------------------------------ caixas

    const L = enum(u2) { none, light, heavy, double };

    fn segs(cp: u21) ?[4]L {
        // ordem: esquerda, direita, cima, baixo
        const tbl = comptime blk: {
            @setEvalBranchQuota(20000);
            var t: [0x80]?[4]L = @splat(null);
            const defs = .{
                .{ 0x00, "LL00" }, .{ 0x01, "HH00" }, .{ 0x02, "00LL" }, .{ 0x03, "00HH" },
                .{ 0x0C, "0L0L" }, .{ 0x0D, "0H0L" }, .{ 0x0E, "0L0H" }, .{ 0x0F, "0H0H" },
                .{ 0x10, "L00L" }, .{ 0x11, "H00L" }, .{ 0x12, "L00H" }, .{ 0x13, "H00H" },
                .{ 0x14, "0LL0" }, .{ 0x15, "0HL0" }, .{ 0x16, "0LH0" }, .{ 0x17, "0HH0" },
                .{ 0x18, "L0L0" }, .{ 0x19, "H0L0" }, .{ 0x1A, "L0H0" }, .{ 0x1B, "H0H0" },
                .{ 0x1C, "0LLL" }, .{ 0x1D, "0HLL" }, .{ 0x1E, "0LHL" }, .{ 0x1F, "0LLH" },
                .{ 0x20, "0LHH" }, .{ 0x21, "0HHL" }, .{ 0x22, "0HLH" }, .{ 0x23, "0HHH" },
                .{ 0x24, "L0LL" }, .{ 0x25, "H0LL" }, .{ 0x26, "L0HL" }, .{ 0x27, "L0LH" },
                .{ 0x28, "L0HH" }, .{ 0x29, "H0HL" }, .{ 0x2A, "H0LH" }, .{ 0x2B, "H0HH" },
                .{ 0x2C, "LL0L" }, .{ 0x2D, "HL0L" }, .{ 0x2E, "LH0L" }, .{ 0x2F, "HH0L" },
                .{ 0x30, "LL0H" }, .{ 0x31, "HL0H" }, .{ 0x32, "LH0H" }, .{ 0x33, "HH0H" },
                .{ 0x34, "LLL0" }, .{ 0x35, "HLL0" }, .{ 0x36, "LHL0" }, .{ 0x37, "HHL0" },
                .{ 0x38, "LLH0" }, .{ 0x39, "HLH0" }, .{ 0x3A, "LHH0" }, .{ 0x3B, "HHH0" },
                .{ 0x3C, "LLLL" }, .{ 0x3D, "HLLL" }, .{ 0x3E, "LHLL" }, .{ 0x3F, "HHLL" },
                .{ 0x40, "LLHL" }, .{ 0x41, "LLLH" }, .{ 0x42, "LLHH" }, .{ 0x43, "HLHL" },
                .{ 0x44, "LHHL" }, .{ 0x45, "HLLH" }, .{ 0x46, "LHLH" }, .{ 0x47, "HHHL" },
                .{ 0x48, "HHLH" }, .{ 0x49, "HLHH" }, .{ 0x4A, "LHHH" }, .{ 0x4B, "HHHH" },
                .{ 0x50, "DD00" }, .{ 0x51, "00DD" }, .{ 0x52, "0D0L" }, .{ 0x53, "0L0D" },
                .{ 0x54, "0D0D" }, .{ 0x55, "D00L" }, .{ 0x56, "L00D" }, .{ 0x57, "D00D" },
                .{ 0x58, "0DL0" }, .{ 0x59, "0LD0" }, .{ 0x5A, "0DD0" }, .{ 0x5B, "D0L0" },
                .{ 0x5C, "L0D0" }, .{ 0x5D, "D0D0" }, .{ 0x5E, "0DLL" }, .{ 0x5F, "0LDD" },
                .{ 0x60, "0DDD" }, .{ 0x61, "D0LL" }, .{ 0x62, "L0DD" }, .{ 0x63, "D0DD" },
                .{ 0x64, "DD0L" }, .{ 0x65, "LL0D" }, .{ 0x66, "DD0D" }, .{ 0x67, "DDL0" },
                .{ 0x68, "LLD0" }, .{ 0x69, "DDD0" }, .{ 0x6A, "DDLL" }, .{ 0x6B, "LLDD" },
                .{ 0x6C, "DDDD" }, .{ 0x74, "L000" }, .{ 0x75, "00L0" }, .{ 0x76, "0L00" },
                .{ 0x77, "000L" }, .{ 0x78, "H000" }, .{ 0x79, "00H0" }, .{ 0x7A, "0H00" },
                .{ 0x7B, "000H" },
            };
            for (defs) |d| {
                var v: [4]L = undefined;
                for (d[1], 0..) |ch, i| v[i] = switch (ch) {
                    '0' => .none,
                    'L' => .light,
                    'H' => .heavy,
                    'D' => .double,
                    else => unreachable,
                };
                t[d[0]] = v;
            }
            break :blk t;
        };
        if (cp < 0x2500 or cp > 0x257F) return null;
        return tbl[cp - 0x2500];
    }

    fn drawSpecial(self: *Renderer, cp: u21, x: i32, y: i32, w: i32, h: i32, col: Color) bool {
        const lt = @max(1, @divTrunc(w + 4, 9)); // espessura fina
        const ht = lt * 2; // grossa
        const cx = x + @divTrunc(w - lt, 2);
        const cy = y + @divTrunc(h - lt, 2);
        self.setColor(col);
        if (segs(cp)) |s| {
            const mx = x + @divTrunc(w, 2);
            const my = y + @divTrunc(h, 2);
            // esquerda
            self.seg(s[0], .h, x, mx + @divTrunc(lt, 2) + 1, cy, lt, ht);
            self.seg(s[1], .h, mx - @divTrunc(lt + 1, 2), x + w, cy, lt, ht);
            self.seg(s[2], .v, y, my + @divTrunc(lt, 2) + 1, cx, lt, ht);
            self.seg(s[3], .v, my - @divTrunc(lt + 1, 2), y + h, cx, lt, ht);
            return true;
        }
        switch (cp) {
            // tracejados ┄┅┆┇┈┉┊┋
            0x2504, 0x2505, 0x2508, 0x2509 => {
                const n: i32 = if (cp <= 0x2505) 3 else 4;
                const t = if (cp == 0x2505 or cp == 0x2509) ht else lt;
                var i: i32 = 0;
                const step = @divTrunc(w, n);
                while (i < n) : (i += 1) self.rect(x + i * step, y + @divTrunc(h - t, 2), @max(1, step - @max(1, @divTrunc(step, 3))), t);
                return true;
            },
            0x2506, 0x2507, 0x250A, 0x250B => {
                const n: i32 = if (cp <= 0x2507) 3 else 4;
                const t = if (cp == 0x2507 or cp == 0x250B) ht else lt;
                var i: i32 = 0;
                const step = @divTrunc(h, n);
                while (i < n) : (i += 1) self.rect(x + @divTrunc(w - t, 2), y + i * step, t, @max(1, step - @max(1, @divTrunc(step, 3))));
                return true;
            },
            // cantos arredondados ╭╮╯╰
            0x256D, 0x256E, 0x256F, 0x2570 => {
                self.arc(cp, x, y, w, h, lt);
                return true;
            },
            // blocos
            0x2588 => self.rect(x, y, w, h),
            0x2580 => self.rect(x, y, w, @divTrunc(h, 2)),
            0x2594 => self.rect(x, y, w, @max(1, @divTrunc(h, 8))),
            0x2581...0x2587 => {
                const n: i32 = @intCast(cp - 0x2580);
                const hh = @divTrunc(h * n, 8);
                self.rect(x, y + h - hh, w, hh);
            },
            0x2589...0x258F => {
                const n: i32 = @intCast(0x2590 - cp);
                self.rect(x, y, @max(1, @divTrunc(w * n, 8)), h);
            },
            0x2590 => self.rect(x + @divTrunc(w, 2), y, w - @divTrunc(w, 2), h),
            0x2595 => self.rect(x + w - @max(1, @divTrunc(w, 8)), y, @max(1, @divTrunc(w, 8)), h),
            0x2591, 0x2592, 0x2593 => {
                const a: u8 = switch (cp) {
                    0x2591 => 64,
                    0x2592 => 128,
                    else => 192,
                };
                _ = c.SDL_SetRenderDrawColor(self.ren, col.r, col.g, col.b, a);
                self.rect(x, y, w, h);
            },
            else => return false,
        }
        return true;
    }

    const Dir = enum { h, v };

    fn seg(self: *Renderer, kind: L, dir: Dir, a: i32, b: i32, center: i32, lt: i32, ht: i32) void {
        if (kind == .none or b <= a) return;
        switch (kind) {
            .none => {},
            .light, .heavy => {
                const t = if (kind == .light) lt else ht;
                const off = @divTrunc(t - lt, 2);
                switch (dir) {
                    .h => self.rect(a, center - off, b - a, t),
                    .v => self.rect(center - off, a, t, b - a),
                }
            },
            .double => {
                const gap = lt + 1;
                switch (dir) {
                    .h => {
                        self.rect(a, center - gap, b - a, lt);
                        self.rect(a, center + gap, b - a, lt);
                    },
                    .v => {
                        self.rect(center - gap, a, lt, b - a);
                        self.rect(center + gap, a, lt, b - a);
                    },
                }
            },
        }
    }

    fn arc(self: *Renderer, cp: u21, x: i32, y: i32, w: i32, h: i32, lt: i32) void {
        const mx = x + @divTrunc(w - lt, 2);
        const my = y + @divTrunc(h - lt, 2);
        const r = @max(2, @divTrunc(@min(w, h), 2));
        // centro do arco e direções dos braços
        const right = cp == 0x256D or cp == 0x2570; // ╭ ╰ abrem para a direita
        const down = cp == 0x256D or cp == 0x256E; // ╭ ╮ abrem para baixo
        const ax = if (right) mx + r else mx - r;
        const ay = if (down) my + r else my - r;
        // braço horizontal
        if (right) self.rect(ax, my, x + w - ax, lt) else self.rect(x, my, ax - x + lt, lt);
        // braço vertical
        if (down) self.rect(mx, ay, lt, y + h - ay) else self.rect(mx, y, lt, ay - y + lt);
        // quarto de círculo
        const steps: i32 = r * 4;
        var i: i32 = 0;
        while (i <= steps) : (i += 1) {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps)) * (std.math.pi / 2.0);
            const dx: i32 = @intFromFloat(@round(@cos(t) * @as(f32, @floatFromInt(r))));
            const dy: i32 = @intFromFloat(@round(@sin(t) * @as(f32, @floatFromInt(r))));
            const px = if (right) ax - dx else ax + dx;
            const py = if (down) ay - dy else ay + dy;
            self.rect(px, py, lt, lt);
        }
    }
};
