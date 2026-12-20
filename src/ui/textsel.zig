//! Seleção de texto com o mouse nas mensagens, como num terminal: arrasta
//! com o botão esquerdo, solta e o trecho vai para a área de transferência
//! (e para a seleção primária do X11/Wayland, a do botão do meio).
//!
//! Os pontos ficam presos à mensagem (id + linha visual dentro do bloco +
//! coluna), não à posição na tela: rolar ou chegar mensagem nova não faz a
//! seleção "escorregar" para outro texto.
const std = @import("std");
const width = @import("width.zig");

pub const Point = struct {
    id_buf: [32]u8 = undefined,
    id_len: u8 = 0,
    /// linha visual dentro do bloco da mensagem
    row: u16 = 0,
    /// coluna a partir do começo do texto (inclui o recuo da linha)
    col: i32 = 0,

    pub fn id(p: *const Point) []const u8 {
        return p.id_buf[0..p.id_len];
    }
    pub fn init(msg_id: []const u8, row: u16, col: i32) Point {
        var p: Point = .{ .row = row, .col = col };
        p.id_len = @intCast(@min(msg_id.len, p.id_buf.len));
        @memcpy(p.id_buf[0..p.id_len], msg_id[0..p.id_len]);
        return p;
    }
    pub fn eql(a: Point, b: Point) bool {
        return a.row == b.row and a.col == b.col and std.mem.eql(u8, a.id(), b.id());
    }
};

/// Ponto já resolvido no frame: `msg` é o índice em `currentMessages()`
/// (crescente = mais antiga = mais para cima na tela).
pub const Pos = struct {
    msg: usize,
    row: u16,
    col: i32,

    pub fn lessThan(a: Pos, b: Pos) bool {
        if (a.msg != b.msg) return a.msg < b.msg;
        if (a.row != b.row) return a.row < b.row;
        return a.col < b.col;
    }
};

pub const State = struct {
    channel_buf: [32]u8 = undefined,
    channel_len: u8 = 0,
    anchor: Point = .{},
    head: Point = .{},
    /// botão esquerdo apertado começando numa mensagem
    dragging: bool = false,
    /// há trecho selecionado (arrastou para fora do ponto inicial)
    active: bool = false,
    /// soltou o botão: o próximo frame monta o texto e copia
    copy_pending: bool = false,

    pub fn channel(s: *const State) []const u8 {
        return s.channel_buf[0..s.channel_len];
    }

    pub fn begin(s: *State, ch: []const u8, p: Point) void {
        s.* = .{ .anchor = p, .head = p, .dragging = true };
        s.channel_len = @intCast(@min(ch.len, s.channel_buf.len));
        @memcpy(s.channel_buf[0..s.channel_len], ch[0..s.channel_len]);
    }

    pub fn clear(s: *State) void {
        s.* = .{};
    }
};

/// Linha visível do último frame (para converter o mouse em ponto).
pub const MsgRow = struct { y: i32, msg: usize, row: u16 };

/// Faixa de colunas [c0, c1) selecionada na linha (msg,row), dados início
/// e fim já ordenados (fim inclusivo, como num terminal).
pub fn rowRange(start: Pos, end: Pos, msg: usize, row: u16) ?struct { c0: i32, c1: i32 } {
    const here: Pos = .{ .msg = msg, .row = row, .col = 0 };
    const line_start: Pos = .{ .msg = start.msg, .row = start.row, .col = 0 };
    const line_end: Pos = .{ .msg = end.msg, .row = end.row, .col = 0 };
    if (here.lessThan(line_start) or line_end.lessThan(here)) return null;
    const first = msg == start.msg and row == start.row;
    const last = msg == end.msg and row == end.row;
    return .{
        .c0 = if (first) start.col else 0,
        .c1 = if (last) end.col + 1 else std.math.maxInt(i32),
    };
}

/// Trecho de texto visual: o que está escrito a partir de `col0`.
/// `skip`: ocupa colunas mas não é texto (imagem inline, barra de citação).
pub const Piece = struct { text: []const u8, skip: bool = false };

/// Acrescenta em `out` os caracteres de `pieces` (que começam na coluna
/// `col0`) cujas colunas caem em [c0, c1). Pedaços `skip` não viram texto,
/// nem os espaços logo depois deles (o vão entre o avatar e o nome).
pub fn appendRange(a: std.mem.Allocator, out: *std.ArrayList(u8), col0: i32, pieces: []const Piece, c0: i32, c1: i32) !void {
    var col = col0;
    var after_skip = false;
    for (pieces) |p| {
        if (p.skip) {
            col += @intCast(width.strWidth(p.text));
            after_skip = true;
            continue;
        }
        var it: width.Iter = .{ .s = p.text };
        while (true) {
            const before = it.i;
            const cp = it.next() orelse break;
            const cw: i32 = width.width(cp);
            if (after_skip and cp == ' ') {
                col += cw;
                continue;
            }
            after_skip = false;
            if (col >= c0 and col < c1 and !width.isDangerous(cp)) try out.appendSlice(a, p.text[before..it.i]);
            col += cw;
        }
    }
}

/// Tira os espaços do fim da última linha de `out` (a linha visual tem
/// espaços de preenchimento que ninguém quer copiar).
pub fn trimLineEnd(out: *std.ArrayList(u8)) void {
    while (out.items.len > 0 and out.items[out.items.len - 1] == ' ') out.items.len -= 1;
}

test "rowRange: uma linha, várias linhas e fora" {
    const s: Pos = .{ .msg = 1, .row = 2, .col = 3 };
    const e: Pos = .{ .msg = 2, .row = 0, .col = 4 };
    try std.testing.expect(rowRange(s, e, 1, 1) == null);
    try std.testing.expect(rowRange(s, e, 2, 1) == null);
    const r1 = rowRange(s, e, 1, 2).?;
    try std.testing.expectEqual(@as(i32, 3), r1.c0);
    try std.testing.expectEqual(std.math.maxInt(i32), r1.c1);
    const r2 = rowRange(s, e, 1, 5).?;
    try std.testing.expectEqual(@as(i32, 0), r2.c0);
    const r3 = rowRange(s, e, 2, 0).?;
    try std.testing.expectEqual(@as(i32, 0), r3.c0);
    try std.testing.expectEqual(@as(i32, 5), r3.c1);
    // mesma linha
    const r4 = rowRange(.{ .msg = 0, .row = 0, .col = 2 }, .{ .msg = 0, .row = 0, .col = 4 }, 0, 0).?;
    try std.testing.expectEqual(@as(i32, 2), r4.c0);
    try std.testing.expectEqual(@as(i32, 5), r4.c1);
}

test "appendRange: pedaço do meio, caractere largo e imagem" {
    const a = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const pieces = [_]Piece{ .{ .text = "olá " }, .{ .text = "  ", .skip = true }, .{ .text = "mundo文!" } };
    // colunas: o0 l1 á2 ' '3 [img 4-5] m6 u7 n8 d9 o10 文11-12 !13
    try appendRange(a, &out, 0, &pieces, 1, 9);
    try std.testing.expectEqualStrings("lá mun", out.items);
    out.clearRetainingCapacity();
    try appendRange(a, &out, 2, &pieces, 11, 100);
    try std.testing.expectEqualStrings("do文!", out.items);
    // espaço depois do avatar não entra
    out.clearRetainingCapacity();
    const hdr = [_]Piece{ .{ .text = "  ", .skip = true }, .{ .text = " ana" } };
    try appendRange(a, &out, 0, &hdr, 0, 100);
    try std.testing.expectEqualStrings("ana", out.items);
}

test "Point: id copiado e comparação" {
    const p = Point.init("01ABC", 1, 2);
    try std.testing.expectEqualStrings("01ABC", p.id());
    try std.testing.expect(p.eql(Point.init("01ABC", 1, 2)));
    try std.testing.expect(!p.eql(Point.init("01ABC", 1, 3)));
}
