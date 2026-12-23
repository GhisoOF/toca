//! Campo de texto UTF-8 com edição estilo readline.
const std = @import("std");
const grid_mod = @import("grid.zig");
const width = @import("width.zig");
const Color = @import("../theme/color.zig").Color;

pub const Input = struct {
    gpa: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    cur: usize = 0,
    mask: bool = false,
    max_bytes: usize = 8000,
    /// histórico simples (↑/↓ em campos de linha única)
    scroll_row: usize = 0,

    pub fn init(gpa: std.mem.Allocator) Input {
        return .{ .gpa = gpa };
    }
    pub fn deinit(self: *Input) void {
        self.wipe();
        self.buf.deinit(self.gpa);
    }

    pub fn slice(self: *const Input) []const u8 {
        return self.buf.items;
    }
    pub fn isEmpty(self: *const Input) bool {
        return self.buf.items.len == 0;
    }

    /// Limpa apagando o conteúdo da memória (senhas/códigos).
    pub fn wipe(self: *Input) void {
        std.crypto.secureZero(u8, self.buf.items);
        self.buf.clearRetainingCapacity();
        self.cur = 0;
        self.scroll_row = 0;
    }

    pub fn set(self: *Input, s: []const u8) void {
        self.wipe();
        self.insert(s);
    }

    pub fn insert(self: *Input, s: []const u8) void {
        if (!std.unicode.utf8ValidateSlice(s)) return;
        const room = self.max_bytes -| self.buf.items.len;
        var n = @min(room, s.len);
        while (n > 0 and n < s.len and (s[n] & 0xC0) == 0x80) n -= 1;
        self.buf.insertSlice(self.gpa, self.cur, s[0..n]) catch return;
        self.cur += n;
    }

    fn prevBoundary(self: *const Input, i: usize) usize {
        if (i == 0) return 0;
        var j = i - 1;
        while (j > 0 and (self.buf.items[j] & 0xC0) == 0x80) j -= 1;
        // ❤️ = ❤ + U+FE0F: anda e apaga como um caractere só
        if (j > 0 and std.mem.startsWith(u8, self.buf.items[j..], width.vs16)) return self.prevBoundary(j);
        return j;
    }
    fn nextBoundary(self: *const Input, i: usize) usize {
        if (i >= self.buf.items.len) return self.buf.items.len;
        const n = std.unicode.utf8ByteSequenceLength(self.buf.items[i]) catch 1;
        const next = @min(self.buf.items.len, i + n);
        return if (std.mem.startsWith(u8, self.buf.items[next..], width.vs16)) next + width.vs16.len else next;
    }

    pub fn left(self: *Input) void {
        self.cur = self.prevBoundary(self.cur);
    }
    pub fn right(self: *Input) void {
        self.cur = self.nextBoundary(self.cur);
    }
    pub fn home(self: *Input) void {
        // início da linha atual
        while (self.cur > 0 and self.buf.items[self.cur - 1] != '\n') self.cur -= 1;
    }
    pub fn end(self: *Input) void {
        while (self.cur < self.buf.items.len and self.buf.items[self.cur] != '\n') self.cur += 1;
    }
    pub fn backspace(self: *Input) void {
        if (self.cur == 0) return;
        const p = self.prevBoundary(self.cur);
        self.buf.replaceRange(self.gpa, p, self.cur - p, &.{}) catch return;
        self.cur = p;
    }
    pub fn delete(self: *Input) void {
        if (self.cur >= self.buf.items.len) return;
        const n = self.nextBoundary(self.cur);
        self.buf.replaceRange(self.gpa, self.cur, n - self.cur, &.{}) catch return;
    }
    fn isWordByte(b: u8) bool {
        return b != ' ' and b != '\n' and b != '\t';
    }
    pub fn wordLeft(self: *Input) void {
        while (self.cur > 0 and !isWordByte(self.buf.items[self.cur - 1])) self.cur -= 1;
        while (self.cur > 0 and isWordByte(self.buf.items[self.cur - 1])) self.cur -= 1;
    }
    pub fn wordRight(self: *Input) void {
        const len = self.buf.items.len;
        while (self.cur < len and !isWordByte(self.buf.items[self.cur])) self.cur += 1;
        while (self.cur < len and isWordByte(self.buf.items[self.cur])) self.cur += 1;
    }
    pub fn killWord(self: *Input) void {
        const e = self.cur;
        self.wordLeft();
        self.buf.replaceRange(self.gpa, self.cur, e - self.cur, &.{}) catch return;
    }
    pub fn killToStart(self: *Input) void {
        const e = self.cur;
        self.home();
        self.buf.replaceRange(self.gpa, self.cur, e - self.cur, &.{}) catch return;
    }
    pub fn killToEnd(self: *Input) void {
        const s = self.cur;
        self.end();
        self.buf.replaceRange(self.gpa, s, self.cur - s, &.{}) catch return;
        self.cur = s;
    }

    /// Número de linhas visuais com quebra por caractere.
    pub fn rows(self: *const Input, w: i32) usize {
        if (w <= 0) return 1;
        var r: usize = 1;
        var col: i32 = 0;
        var it: width.Iter = .{ .s = self.buf.items };
        while (it.next()) |cp| {
            if (cp == '\n') {
                r += 1;
                col = 0;
                continue;
            }
            const cw: i32 = if (self.mask) 1 else width.width(cp);
            if (col + cw > w) {
                r += 1;
                col = 0;
            }
            col += cw;
        }
        return r;
    }

    pub const RenderOpts = struct {
        fg: Color,
        bg: ?Color = null,
        placeholder: []const u8 = "",
        placeholder_fg: Color,
        focused: bool = true,
    };

    /// Desenha o campo no retângulo e posiciona o cursor da grade.
    pub fn render(self: *Input, g: *grid_mod.Grid, r: grid_mod.Rect, o: RenderOpts) void {
        if (r.w <= 0 or r.h <= 0) return;
        if (o.bg) |b| g.fill(r, b);
        if (self.buf.items.len == 0) {
            if (o.placeholder.len > 0) _ = g.text(r.x, r.y, o.placeholder, .{ .fg = o.placeholder_fg, .max = r.w, .style = .{ .italic = true } });
            if (o.focused) g.cursor = .{ .x = r.x, .y = r.y };
            return;
        }
        // calcula linha/coluna do cursor para rolar
        var row: usize = 0;
        var col: i32 = 0;
        var cur_row: usize = 0;
        var cur_col: i32 = 0;
        var it: width.Iter = .{ .s = self.buf.items };
        while (true) {
            if (it.i == self.cur) {
                cur_row = row;
                cur_col = col;
            }
            const cp = it.next() orelse break;
            if (cp == '\n') {
                row += 1;
                col = 0;
                continue;
            }
            const cw: i32 = if (self.mask) 1 else width.width(cp);
            if (col + cw > r.w) {
                row += 1;
                col = 0;
            }
            col += cw;
        }
        if (cur_col >= r.w) {
            cur_row += 1;
            cur_col = 0;
        }
        const vis: usize = @intCast(r.h);
        if (cur_row < self.scroll_row) self.scroll_row = cur_row;
        if (cur_row >= self.scroll_row + vis) self.scroll_row = cur_row + 1 - vis;
        // desenha
        row = 0;
        col = 0;
        it = .{ .s = self.buf.items };
        while (it.next()) |cp0| {
            if (cp0 == '\n') {
                row += 1;
                col = 0;
                continue;
            }
            const cp: u21 = if (self.mask) '•' else if (width.isDangerous(cp0)) 0xFFFD else cp0;
            const cw: i32 = width.width(cp);
            if (col + cw > r.w) {
                row += 1;
                col = 0;
            }
            if (row >= self.scroll_row and row < self.scroll_row + vis and cw > 0) {
                const yy = r.y + @as(i32, @intCast(row - self.scroll_row));
                g.put(r.x + col, yy, cp, o.fg, o.bg, .{});
                if (cw == 2) if (g.at(r.x + col + 1, yy)) |cc| {
                    cc.cont = true;
                };
            }
            col += cw;
        }
        if (o.focused) g.cursor = .{ .x = r.x + cur_col, .y = r.y + @as(i32, @intCast(cur_row - self.scroll_row)) };
    }
};

test "input edição" {
    var in = Input.init(std.testing.allocator);
    defer in.deinit();
    in.insert("olá mundo");
    in.wordLeft();
    in.insert("lindo ");
    try std.testing.expectEqualStrings("olá lindo mundo", in.slice());
    in.end();
    in.killWord();
    try std.testing.expectEqualStrings("olá lindo ", in.slice());
    in.backspace();
    in.left();
    in.backspace();
    try std.testing.expectEqualStrings("olá lino", in.slice());
    in.home();
    in.delete();
    try std.testing.expectEqualStrings("lá lino", in.slice());
    in.insert("\xff"); // UTF-8 inválido é recusado
    try std.testing.expectEqualStrings("lá lino", in.slice());
    try std.testing.expectEqual(@as(usize, 2), in.rows(4));
    // emoji com U+FE0F é um caractere só para o cursor e o Backspace
    in.set("a❤️b");
    in.left();
    in.left();
    try std.testing.expectEqual(@as(usize, 1), in.cur);
    in.right();
    in.backspace();
    try std.testing.expectEqualStrings("ab", in.slice());
}

/// Tecla morta ' + c: fora de locale pt_* a tabela Compose do X dá "ć";
/// quem escreve em português quer "ç" (o GTK faz a mesma troca). Vale só
/// para o que foi digitado, não para texto colado.
pub fn cedilha(txt: []const u8) []const u8 {
    if (std.mem.eql(u8, txt, "ć")) return "ç";
    if (std.mem.eql(u8, txt, "Ć")) return "Ç";
    return txt;
}

test "cedilha: ' + c vira ç, o resto passa" {
    try std.testing.expectEqualStrings("ç", cedilha("ć"));
    try std.testing.expectEqualStrings("Ç", cedilha("Ć"));
    try std.testing.expectEqualStrings("c", cedilha("c"));
    try std.testing.expectEqualStrings("ção", cedilha("ção"));
}
