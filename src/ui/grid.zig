//! Grade de células (o "terminal" virtual) e primitivas de desenho.
const std = @import("std");
const Color = @import("../theme/color.zig").Color;
const theme = @import("../theme/theme.zig");
const width = @import("width.zig");

pub const Style = packed struct(u8) {
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strike: bool = false,
    dim: bool = false,
    reverse: bool = false,
    _pad: u2 = 0,
};

pub const Cell = struct {
    ch: u21 = ' ',
    fg: Color = Color.white,
    bg: Color = Color.black,
    style: Style = .{},
    /// segunda metade de um caractere largo
    cont: bool = false,
};

pub const Rect = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,

    pub fn inset(r: Rect, n: i32) Rect {
        return .{ .x = r.x + n, .y = r.y + n, .w = @max(0, r.w - 2 * n), .h = @max(0, r.h - 2 * n) };
    }
    pub fn insetX(r: Rect, n: i32) Rect {
        return .{ .x = r.x + n, .y = r.y, .w = @max(0, r.w - 2 * n), .h = r.h };
    }
    pub fn contains(r: Rect, x: i32, y: i32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }
    pub fn takeLeft(r: *Rect, w: i32) Rect {
        const ww = @min(w, r.w);
        const out: Rect = .{ .x = r.x, .y = r.y, .w = ww, .h = r.h };
        r.x += ww;
        r.w -= ww;
        return out;
    }
    pub fn takeRight(r: *Rect, w: i32) Rect {
        const ww = @min(w, r.w);
        r.w -= ww;
        return .{ .x = r.x + r.w, .y = r.y, .w = ww, .h = r.h };
    }
    pub fn takeTop(r: *Rect, h: i32) Rect {
        const hh = @min(h, r.h);
        const out: Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = hh };
        r.y += hh;
        r.h -= hh;
        return out;
    }
    pub fn takeBottom(r: *Rect, h: i32) Rect {
        const hh = @min(h, r.h);
        r.h -= hh;
        return .{ .x = r.x, .y = r.y + r.h, .w = r.w, .h = hh };
    }
    pub fn centered(r: Rect, w: i32, h: i32) Rect {
        const ww = @min(w, r.w);
        const hh = @min(h, r.h);
        return .{ .x = r.x + @divTrunc(r.w - ww, 2), .y = r.y + @divTrunc(r.h - hh, 2), .w = ww, .h = hh };
    }
};

/// Imagem posicionada em células (desenhada pelo renderer depois dos glifos).
/// `band`/`bands`: esta colocação desenha só a faixa `band` de `bands` linhas
/// da imagem inteira (anexos: uma colocação por linha visível, então a rolagem
/// recorta sozinha). Avatar/ícone: band 0 de 1.
pub const ImagePlace = struct {
    key: []const u8,
    rect: Rect,
    band: u16 = 0,
    bands: u16 = 1,
    /// largura total (células) do bloco da imagem — para manter a proporção
    total_w: i32 = 0,
    /// centraliza no bloco (vídeo); senão só blocos de 1 linha centralizam
    center: bool = false,
};

pub const Occluder = struct { rect: Rect, hides_before: usize };

pub const Grid = struct {
    gpa: std.mem.Allocator,
    w: i32 = 0,
    h: i32 = 0,
    cells: []Cell = &.{},
    /// clip atual (tudo fora é descartado)
    clip: Rect = .{},
    /// posição/forma do cursor de texto (null = escondido)
    cursor: ?struct { x: i32, y: i32 } = null,
    /// imagens do frame (chaves no arena do frame) e áreas que as escondem
    /// (overlays desenhados por cima)
    images: std.ArrayList(ImagePlace) = .empty,
    occluders: std.ArrayList(Occluder) = .empty,

    pub fn init(gpa: std.mem.Allocator) Grid {
        return .{ .gpa = gpa };
    }
    pub fn deinit(g: *Grid) void {
        g.gpa.free(g.cells);
        g.images.deinit(g.gpa);
        g.occluders.deinit(g.gpa);
    }

    /// Registra uma imagem (a chave precisa viver até o fim do frame).
    pub fn image(g: *Grid, p: ImagePlace) void {
        // respeita o clip atual
        const r = p.rect;
        if (r.w <= 0 or r.h <= 0) return;
        if (r.x < g.clip.x or r.y < g.clip.y or r.x + r.w > g.clip.x + g.clip.w or r.y + r.h > g.clip.y + g.clip.h) return;
        g.images.append(g.gpa, p) catch {};
    }

    /// Tudo que for desenhado aqui (overlay) fica por cima das imagens já
    /// registradas; imagens registradas depois (a prévia dentro do próprio
    /// overlay) continuam visíveis.
    pub fn occlude(g: *Grid, r: Rect) void {
        g.occluders.append(g.gpa, .{ .rect = r, .hides_before = g.images.items.len }) catch {};
    }

    pub fn resize(g: *Grid, w: i32, h: i32) !void {
        const ww = @max(1, w);
        const hh = @max(1, h);
        if (ww == g.w and hh == g.h) return;
        g.gpa.free(g.cells);
        g.cells = try g.gpa.alloc(Cell, @intCast(ww * hh));
        g.w = ww;
        g.h = hh;
        g.clip = .{ .w = ww, .h = hh };
        @memset(g.cells, .{});
    }

    pub fn bounds(g: *const Grid) Rect {
        return .{ .w = g.w, .h = g.h };
    }

    pub fn setClip(g: *Grid, r: ?Rect) Rect {
        const old = g.clip;
        g.clip = r orelse g.bounds();
        return old;
    }

    pub fn at(g: *Grid, x: i32, y: i32) ?*Cell {
        if (!g.clip.contains(x, y) or x < 0 or y < 0 or x >= g.w or y >= g.h) return null;
        return &g.cells[@intCast(y * g.w + x)];
    }

    pub fn clear(g: *Grid, bg: Color) void {
        @memset(g.cells, .{ .bg = bg });
        g.cursor = null;
        g.images.clearRetainingCapacity();
        g.occluders.clearRetainingCapacity();
    }

    pub fn fill(g: *Grid, r: Rect, bg: Color) void {
        var y = r.y;
        while (y < r.y + r.h) : (y += 1) {
            var x = r.x;
            while (x < r.x + r.w) : (x += 1) if (g.at(x, y)) |c| {
                c.* = .{ .bg = bg, .fg = c.fg };
            };
        }
    }

    pub fn put(g: *Grid, x: i32, y: i32, ch: u21, fg: Color, bg: ?Color, st: Style) void {
        const c = g.at(x, y) orelse return;
        c.ch = ch;
        c.fg = fg;
        if (bg) |b| c.bg = b;
        c.style = st;
        c.cont = false;
    }

    pub const TextOpts = struct {
        fg: Color,
        bg: ?Color = null,
        style: Style = .{},
        /// largura máxima em células (null = até o clip)
        max: ?i32 = null,
        /// adiciona "…" se cortar
        ellipsis: bool = true,
    };

    /// Escreve texto numa linha (sem quebra). Retorna células usadas.
    /// Caracteres perigosos (controle/bidi) são descartados.
    pub fn text(g: *Grid, x0: i32, y: i32, s: []const u8, o: TextOpts) i32 {
        const limit: i32 = o.max orelse (g.clip.x + g.clip.w - x0);
        if (limit <= 0) return 0;
        const total: i32 = @intCast(@min(width.strWidth(s), 1 << 20));
        const cut = total > limit;
        const avail = if (cut and o.ellipsis) limit - 1 else limit;
        var x = x0;
        var it: width.Iter = .{ .s = s };
        while (it.next()) |cp0| {
            if (width.isDangerous(cp0)) continue;
            var cp = cp0;
            if (cp == '\t' or cp == '\n') cp = ' ';
            const w: i32 = width.width(cp);
            if (w == 0) continue;
            if (x - x0 + w > avail) break;
            g.put(x, y, cp, o.fg, o.bg, o.style);
            if (w == 2) if (g.at(x + 1, y)) |c| {
                c.cont = true;
                c.ch = ' ';
                if (o.bg) |b| c.bg = b;
            };
            x += w;
        }
        if (cut and o.ellipsis) {
            g.put(x, y, '…', o.fg, o.bg, o.style);
            x += 1;
        }
        return x - x0;
    }

    /// Texto alinhado à direita terminando em `right` (exclusivo).
    pub fn textRight(g: *Grid, right: i32, y: i32, s: []const u8, o: TextOpts) i32 {
        const w: i32 = @intCast(@min(width.strWidth(s), 4096));
        return g.text(right - w, y, s, o);
    }

    pub fn hline(g: *Grid, x: i32, y: i32, w: i32, ch: u21, fg: Color) void {
        var i: i32 = 0;
        while (i < w) : (i += 1) if (g.at(x + i, y)) |c| {
            c.ch = ch;
            c.fg = fg;
            c.style = .{};
            c.cont = false;
        };
    }
    pub fn vline(g: *Grid, x: i32, y: i32, h: i32, ch: u21, fg: Color) void {
        var i: i32 = 0;
        while (i < h) : (i += 1) if (g.at(x, y + i)) |c| {
            c.ch = ch;
            c.fg = fg;
            c.style = .{};
            c.cont = false;
        };
    }

    pub const BoxOpts = struct {
        border: theme.BorderStyle,
        fg: Color,
        bg: ?Color = null,
        title: ?[]const u8 = null,
        title_fg: ?Color = null,
        title_right: ?[]const u8 = null,
        bold_title: bool = true,
    };

    /// Desenha uma caixa com borda e título embutido na borda superior:
    /// ╭─ título ───────╮
    pub fn box(g: *Grid, r: Rect, o: BoxOpts) void {
        if (r.w < 2 or r.h < 2) return;
        if (o.bg) |b| g.fill(r, b);
        const c = o.border.chars();
        g.hline(r.x + 1, r.y, r.w - 2, c.h, o.fg);
        g.hline(r.x + 1, r.y + r.h - 1, r.w - 2, c.h, o.fg);
        g.vline(r.x, r.y + 1, r.h - 2, c.v, o.fg);
        g.vline(r.x + r.w - 1, r.y + 1, r.h - 2, c.v, o.fg);
        g.put(r.x, r.y, c.tl, o.fg, null, .{});
        g.put(r.x + r.w - 1, r.y, c.tr, o.fg, null, .{});
        g.put(r.x, r.y + r.h - 1, c.bl, o.fg, null, .{});
        g.put(r.x + r.w - 1, r.y + r.h - 1, c.br, o.fg, null, .{});
        if (o.title) |t| if (r.w > 7) {
            const tf = o.title_fg orelse o.fg;
            g.put(r.x + 2, r.y, ' ', tf, null, .{});
            const used = g.text(r.x + 3, r.y, t, .{ .fg = tf, .style = .{ .bold = o.bold_title }, .max = r.w - 6 });
            g.put(r.x + 3 + used, r.y, ' ', tf, null, .{});
        };
        if (o.title_right) |t| if (r.w > 12) {
            const w: i32 = @intCast(@min(width.strWidth(t), @as(usize, @intCast(@max(0, r.w - 8)))));
            const x = r.x + r.w - 3 - w;
            g.put(x - 1, r.y, ' ', o.fg, null, .{});
            _ = g.text(x, r.y, t, .{ .fg = o.title_fg orelse o.fg, .max = w });
            g.put(x + w, r.y, ' ', o.fg, null, .{});
        };
    }

    /// Separador horizontal que conecta nas bordas laterais (├────┤).
    pub fn separator(g: *Grid, r: Rect, y: i32, o: BoxOpts) void {
        const c = o.border.chars();
        g.hline(r.x + 1, y, r.w - 2, c.h, o.fg);
        g.put(r.x, y, c.lt, o.fg, null, .{});
        g.put(r.x + r.w - 1, y, c.rt, o.fg, null, .{});
    }
};

/// Quebra texto em linhas que cabem em `w` células, preferindo espaços.
/// Retorna fatias de `s` (sem copiar). Respeita '\n'.
pub fn wrap(a: std.mem.Allocator, s: []const u8, w: usize) ![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    if (w == 0) return lines.items;
    var start: usize = 0;
    var i: usize = 0;
    var col: usize = 0;
    var last_space: ?usize = null;
    while (i < s.len) {
        var it: width.Iter = .{ .s = s, .i = i };
        const cp = it.next() orelse break;
        const end = it.i;
        if (cp == '\n') {
            try lines.append(a, s[start..i]);
            i = end;
            start = i;
            col = 0;
            last_space = null;
            continue;
        }
        const cw: usize = if (width.isDangerous(cp)) 0 else if (cp == '\t') 4 else width.width(cp);
        if (col + cw > w and col > 0) {
            if (cp == ' ') {
                try lines.append(a, s[start..i]);
                start = end;
                i = end;
            } else if (last_space) |sp| {
                try lines.append(a, s[start..sp]);
                start = sp + 1;
                i = start;
            } else {
                try lines.append(a, s[start..i]);
                start = i;
            }
            col = 0;
            last_space = null;
            continue;
        }
        if (cp == ' ') last_space = i;
        col += cw;
        i = end;
    }
    try lines.append(a, s[start..]);
    return lines.items;
}

test "wrap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const l = try wrap(arena.allocator(), "ola mundo bonito\nfim", 9);
    try std.testing.expectEqual(@as(usize, 3), l.len);
    try std.testing.expectEqualStrings("ola mundo", l[0]);
    try std.testing.expectEqualStrings("bonito", l[1]);
    try std.testing.expectEqualStrings("fim", l[2]);
    const l2 = try wrap(arena.allocator(), "abcdefghij", 4);
    try std.testing.expectEqual(@as(usize, 3), l2.len);
    // ❤️ ocupa 2 células e não é partido no meio
    const l3 = try wrap(arena.allocator(), "abc❤️", 4);
    try std.testing.expectEqual(@as(usize, 2), l3.len);
    try std.testing.expectEqualStrings("❤️", l3[1]);
}

test "grid text descarta bidi e respeita largura" {
    var g = Grid.init(std.testing.allocator);
    defer g.deinit();
    try g.resize(10, 2);
    const n = g.text(0, 0, "a\u{202e}中b", .{ .fg = Color.white });
    try std.testing.expectEqual(@as(i32, 4), n);
    try std.testing.expectEqual(@as(u21, '中'), g.at(1, 0).?.ch);
    try std.testing.expect(g.at(2, 0).?.cont);
    const n2 = g.text(0, 1, "abcdefghijkl", .{ .fg = Color.white });
    try std.testing.expectEqual(@as(i32, 10), n2);
    try std.testing.expectEqual(@as(u21, '…'), g.at(9, 1).?.ch);
}
