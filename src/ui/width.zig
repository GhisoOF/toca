//! Largura de caracteres na grade (estilo wcwidth) e higienização de texto.
const std = @import("std");

/// Símbolo pedido em versão emoji (seguido de U+FE0F, como em ❤️ e ✌️): o
/// `Iter` devolve os dois juntos como um código só, acima do último do Unicode
/// (0x10FFFF), para a grade reservar 2 células e a fonte usar a colorida.
const emoji_variant: u21 = 0x110000;

pub fn isEmojiVariant(cp: u21) bool {
    return cp >= emoji_variant;
}

/// Codepoint de verdade (desfaz a marca de versão emoji).
pub fn baseCp(cp: u21) u21 {
    return if (cp >= emoji_variant) cp - emoji_variant else cp;
}

/// UTF-8 de um código do `Iter` (a versão emoji volta com o U+FE0F).
pub fn encode(cp: u21, buf: *[8]u8) ![]const u8 {
    const n = try std.unicode.utf8Encode(baseCp(cp), buf[0..4]);
    if (!isEmojiVariant(cp)) return buf[0..n];
    @memcpy(buf[n..][0..vs16.len], vs16);
    return buf[0 .. n + vs16.len];
}

/// U+FE0F (seletor de variação 16) em UTF-8.
pub const vs16 = "\u{FE0F}";

/// Símbolos que viram emoji com U+FE0F (os que já são largos não precisam;
/// dígitos, # e * ficam de fora: 1️⃣ é uma ligadura que a grade não desenha).
fn takesVariant(cp: u21) bool {
    return (in(cp, 0x203C, 0x3299) or in(cp, 0x1F000, 0x1FAFF)) and !isDangerous(cp) and width(cp) == 1;
}

/// 0 = não ocupa célula (combinantes, seletores de variação, ZWJ)
/// 1 = normal, 2 = largo (CJK, emoji).
pub fn width(cp: u21) u2 {
    if (cp < 0x300) return 1;
    if (isEmojiVariant(cp)) return 2;
    if (isZero(cp)) return 0;
    if (isWide(cp)) return 2;
    return 1;
}

fn in(cp: u21, a: u21, b: u21) bool {
    return cp >= a and cp <= b;
}

fn isZero(cp: u21) bool {
    return in(cp, 0x0300, 0x036F) or in(cp, 0x0483, 0x0489) or in(cp, 0x0591, 0x05BD) or
        in(cp, 0x0610, 0x061A) or in(cp, 0x064B, 0x065F) or in(cp, 0x0E31, 0x0E31) or in(cp, 0x0E34, 0x0E3A) or
        in(cp, 0x1AB0, 0x1AFF) or in(cp, 0x1DC0, 0x1DFF) or in(cp, 0x200B, 0x200F) or
        in(cp, 0x202A, 0x202E) or in(cp, 0x2060, 0x206F) or in(cp, 0x20D0, 0x20FF) or
        in(cp, 0xFE00, 0xFE0F) or in(cp, 0xFE20, 0xFE2F) or cp == 0xFEFF or
        in(cp, 0x1F3FB, 0x1F3FF) or in(cp, 0xE0000, 0xE0FFF);
}

fn isWide(cp: u21) bool {
    return in(cp, 0x1100, 0x115F) or in(cp, 0x231A, 0x231B) or in(cp, 0x23E9, 0x23EC) or
        cp == 0x23F0 or cp == 0x23F3 or in(cp, 0x25FD, 0x25FE) or in(cp, 0x2614, 0x2615) or
        in(cp, 0x2648, 0x2653) or cp == 0x267F or cp == 0x2693 or cp == 0x26A1 or
        in(cp, 0x26AA, 0x26AB) or in(cp, 0x26BD, 0x26BE) or in(cp, 0x26C4, 0x26C5) or cp == 0x26CE or
        cp == 0x26D4 or cp == 0x26EA or in(cp, 0x26F2, 0x26F3) or cp == 0x26F5 or cp == 0x26FA or
        cp == 0x26FD or cp == 0x2705 or in(cp, 0x270A, 0x270B) or cp == 0x2728 or cp == 0x274C or
        cp == 0x274E or in(cp, 0x2753, 0x2755) or cp == 0x2757 or in(cp, 0x2795, 0x2797) or
        cp == 0x27B0 or cp == 0x27BF or in(cp, 0x2B1B, 0x2B1C) or cp == 0x2B50 or cp == 0x2B55 or
        in(cp, 0x2E80, 0x303E) or in(cp, 0x3041, 0x33FF) or in(cp, 0x3400, 0x4DBF) or
        in(cp, 0x4E00, 0x9FFF) or in(cp, 0xA000, 0xA4CF) or in(cp, 0xA960, 0xA97F) or
        in(cp, 0xAC00, 0xD7A3) or in(cp, 0xF900, 0xFAFF) or in(cp, 0xFE10, 0xFE19) or
        in(cp, 0xFE30, 0xFE6F) or in(cp, 0xFF00, 0xFF60) or in(cp, 0xFFE0, 0xFFE6) or
        in(cp, 0x16FE0, 0x16FE4) or in(cp, 0x17000, 0x18CFF) or in(cp, 0x1B000, 0x1B2FF) or
        cp == 0x1F004 or cp == 0x1F0CF or cp == 0x1F18E or in(cp, 0x1F191, 0x1F19A) or
        in(cp, 0x1F200, 0x1F251) or in(cp, 0x1F300, 0x1F320) or in(cp, 0x1F32D, 0x1F335) or
        in(cp, 0x1F337, 0x1F37C) or in(cp, 0x1F37E, 0x1F393) or in(cp, 0x1F3A0, 0x1F3CA) or
        in(cp, 0x1F3CF, 0x1F3D3) or in(cp, 0x1F3E0, 0x1F3F0) or cp == 0x1F3F4 or
        in(cp, 0x1F3F8, 0x1F43E) or cp == 0x1F440 or in(cp, 0x1F442, 0x1F4FC) or
        in(cp, 0x1F4FF, 0x1F53D) or in(cp, 0x1F54B, 0x1F54E) or in(cp, 0x1F550, 0x1F567) or
        cp == 0x1F57A or in(cp, 0x1F595, 0x1F596) or cp == 0x1F5A4 or in(cp, 0x1F5FB, 0x1F64F) or
        in(cp, 0x1F680, 0x1F6C5) or cp == 0x1F6CC or in(cp, 0x1F6D0, 0x1F6D2) or
        in(cp, 0x1F6D5, 0x1F6D7) or in(cp, 0x1F6DC, 0x1F6DF) or in(cp, 0x1F6EB, 0x1F6EC) or
        in(cp, 0x1F6F4, 0x1F6FC) or in(cp, 0x1F7E0, 0x1F7EB) or cp == 0x1F7F0 or
        in(cp, 0x1F90C, 0x1F93A) or in(cp, 0x1F93C, 0x1F945) or in(cp, 0x1F947, 0x1F9FF) or
        in(cp, 0x1FA70, 0x1FAFF) or in(cp, 0x20000, 0x2FFFD) or in(cp, 0x30000, 0x3FFFD);
}

/// Caracteres que nunca devem ser desenhados vindos de conteúdo remoto:
/// controles C0/C1 e controles bidi (ataques "Trojan Source"/spoofing).
pub fn isDangerous(cp: u21) bool {
    return (cp < 0x20 and cp != '\n' and cp != '\t') or (cp >= 0x7F and cp < 0xA0) or
        in(cp, 0x202A, 0x202E) or in(cp, 0x2066, 0x2069) or cp == 0x200E or cp == 0x200F or
        cp == 0x061C or in(cp, 0xFFF9, 0xFFFB) or (cp >= 0xD800 and cp <= 0xDFFF);
}

/// Itera codepoints de texto possivelmente inválido (bytes ruins viram U+FFFD).
pub const Iter = struct {
    s: []const u8,
    i: usize = 0,

    pub fn next(self: *Iter) ?u21 {
        if (self.i >= self.s.len) return null;
        const n = std.unicode.utf8ByteSequenceLength(self.s[self.i]) catch {
            self.i += 1;
            return 0xFFFD;
        };
        if (self.i + n > self.s.len) {
            self.i = self.s.len;
            return 0xFFFD;
        }
        const cp = std.unicode.utf8Decode(self.s[self.i .. self.i + n]) catch {
            self.i += 1;
            return 0xFFFD;
        };
        self.i += n;
        if (std.mem.startsWith(u8, self.s[self.i..], vs16) and takesVariant(cp)) {
            self.i += vs16.len;
            return emoji_variant + cp;
        }
        return cp;
    }
};

/// Cópia de uma linha para mostrar: controle/bidi (e quebras) viram "?" e
/// UTF-8 inválido vira U+FFFD. `max` corta em bytes, sem partir um caractere.
pub fn sanitizeMax(a: std.mem.Allocator, s: []const u8, max: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: Iter = .{ .s = s };
    while (it.next()) |cp| {
        const ch: u21 = if (isDangerous(cp) or cp < 0x20) '?' else cp;
        var tmp: [8]u8 = undefined;
        const u = encode(ch, &tmp) catch continue;
        if (out.items.len + u.len > max) break;
        try out.appendSlice(a, u);
    }
    return out.items;
}

pub fn sanitize(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    return sanitizeMax(a, s, 256);
}

test "sanitize" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("a?b?c", try sanitize(a, "a\x1bb\u{202E}c"));
    try std.testing.expectEqualStrings("ação", try sanitize(a, "ação"));
    try std.testing.expectEqualStrings("ab", try sanitizeMax(a, "abç", 3)); // não parte o ç
}

/// Primeiro codepoint de uma string (ou null se vazia).
pub fn firstCp(s: []const u8) ?u21 {
    var it: Iter = .{ .s = s };
    return it.next();
}

/// Largura total de uma string na grade (já higienizada).
pub fn strWidth(s: []const u8) usize {
    var it: Iter = .{ .s = s };
    var w: usize = 0;
    while (it.next()) |cp| {
        if (isDangerous(cp)) continue;
        w += if (cp == '\t') 4 else width(cp);
    }
    return w;
}

test "larguras" {
    try std.testing.expectEqual(@as(u2, 1), width('a'));
    try std.testing.expectEqual(@as(u2, 2), width('中'));
    try std.testing.expectEqual(@as(u2, 2), width(0x1F600));
    try std.testing.expectEqual(@as(u2, 0), width(0x0301));
    try std.testing.expect(isDangerous(0x202E));
    try std.testing.expect(isDangerous(0x1B));
    try std.testing.expectEqual(@as(usize, 5), strWidth("ab中\u{202e}c"));
}

test "versão emoji (U+FE0F)" {
    const t = std.testing;
    try t.expectEqual(@as(usize, 1), strWidth("❤"));
    try t.expectEqual(@as(usize, 2), strWidth("❤️"));
    try t.expectEqual(@as(usize, 2), strWidth("✅")); // já é largo sem o seletor
    try t.expectEqual(@as(usize, 1), strWidth("1️⃣"));
    var it: Iter = .{ .s = "❤️a" };
    const cp = it.next().?;
    try t.expect(isEmojiVariant(cp));
    try t.expectEqual(@as(u21, 0x2764), baseCp(cp));
    try t.expectEqual(@as(?u21, 'a'), it.next());
    var b: [8]u8 = undefined;
    try t.expectEqualStrings("❤️", try encode(cp, &b));
    try t.expectEqualStrings("ç", try encode('ç', &b));
    // o seletor não esconde um caractere perigoso
    var bad: Iter = .{ .s = "\u{2066}\u{FE0F}" };
    try t.expect(isDangerous(bad.next().?));
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("a❤️", try sanitize(arena.allocator(), "a❤️"));
}
