//! Emojis unicode que o Stoat aceita: tabela (emoji, nomes e seções do seletor)
//! e o que compara/procura. Sem estado nem desenho — o seletor está
//! em emojipicker.zig e o autocompletar de `:nome` em complete.zig.
const std = @import("std");
const i18n = @import("../i18n.zig");
const model = @import("../net/model.zig");
const width = @import("width.zig");
const matchScore = @import("complete.zig").matchScore;

/// Formato no cabeçalho do arquivo.
const tsv = @embedFile("../data/emoji.tsv");

/// Reações diferentes por mensagem (limite do servidor).
pub const max_reactions = 20;

pub const Item = struct {
    emoji: []const u8,
    /// nomes curtos em português, inglês e espanhol; em cada idioma, separados
    /// por espaço (o primeiro é o principal)
    names: [3][]const u8,
    /// título da seção em que está
    section: []const u8 = "",

    /// Nomes no idioma da interface.
    pub fn shownNames(it: Item) []const u8 {
        return it.names[@backingInt(i18n.lang())];
    }

    pub fn name(it: Item) []const u8 {
        const n = it.shownNames();
        return n[0 .. std.mem.findScalar(u8, n, ' ') orelse n.len];
    }

    pub const Match = struct { name: []const u8, score: u8 };

    /// O nome que melhor casa com a busca, já sem acento (null = nenhum). Vale
    /// em qualquer idioma; no empate, o da interface.
    pub fn match(it: Item, q: []const u8) ?Match {
        var best: ?Match = null;
        for ([_][]const u8{ it.shownNames(), it.names[0], it.names[1], it.names[2] }) |list| {
            var names = std.mem.splitScalar(u8, list, ' ');
            while (names.next()) |n| if (matchScore(n, q)) |s| if (best == null or s < best.?.score) {
                best = .{ .name = n, .score = s };
            };
        }
        return best;
    }
};

pub const Iter = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    section: []const u8 = "",

    pub fn next(self: *Iter) ?Item {
        while (self.lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "== ")) {
                self.section = line[3..];
                continue;
            }
            // comentário é "# " (com espaço): #️⃣ também começa com #
            if (std.mem.startsWith(u8, line, "# ")) continue;
            var cols = std.mem.splitScalar(u8, line, '\t');
            return .{
                .emoji = cols.first(),
                .names = .{ cols.next() orelse continue, cols.next() orelse continue, cols.next() orelse continue },
                .section = self.section,
            };
        }
        return null;
    }
};

pub fn iter() Iter {
    return .{ .lines = std.mem.splitScalar(u8, tsv, '\n') };
}

/// Busca sem acento e sem diferença entre maiúsculas (os nomes da tabela são
/// ASCII): "Coração" vira "coracao". O que não é letra latina fica como está.
pub fn fold(buf: []u8, s: []const u8) []const u8 {
    // À..ÿ (U+00C0..U+00FF); '?' = não é letra que perca acento
    const latin = "aaaaaa?ceeeeiiii?nooooo?ouuuuy??aaaaaa?ceeeeiiii?nooooo?ouuuuy?y";
    comptime std.debug.assert(latin.len == 64);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const raw = s[i..@min(i + len, s.len)];
        i += raw.len;
        const cp = std.unicode.utf8Decode(raw) catch 0;
        // acento solto (texto decomposto: a + ◌́)
        if (cp >= 0x300 and cp <= 0x36F) continue;
        var one: [1]u8 = undefined;
        const out: []const u8 = if (cp >= 0xC0 and cp <= 0xFF and latin[cp - 0xC0] != '?') blk: {
            one[0] = latin[cp - 0xC0];
            break :blk &one;
        } else if (raw.len == 1) blk: {
            one[0] = std.ascii.toLower(raw[0]);
            break :blk &one;
        } else raw;
        if (n + out.len > buf.len) break;
        @memcpy(buf[n..][0..out.len], out);
        n += out.len;
    }
    return buf[0..n];
}

/// Sem os seletores invisíveis: ❤️ e ❤ são o mesmo emoji (o servidor também
/// ignora o U+FE0F ao validar e o U+200C no começo).
const Plain = struct {
    it: std.unicode.Utf8Iterator,

    fn next(self: *Plain) ?u21 {
        while (self.it.nextCodepoint()) |cp| if (cp != 0xFE0F and cp != 0x200C) return cp;
        return null;
    }
};

pub fn same(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return true;
    if (!std.unicode.utf8ValidateSlice(a) or !std.unicode.utf8ValidateSlice(b)) return false;
    var x: Plain = .{ .it = .{ .bytes = a, .i = 0 } };
    var y: Plain = .{ .it = .{ .bytes = b, .i = 0 } };
    while (true) {
        const cx = x.next();
        if (cx != y.next()) return false;
        if (cx == null) return true;
    }
}

pub fn byEmoji(e: []const u8) ?Item {
    if (e.len == 0) return null;
    var it = iter();
    while (it.next()) |x| if (same(x.emoji, e)) return x;
    return null;
}

/// Sequência com ZWJ (🧑‍🚀 = 🧑 + 🚀): a grade desenha as partes, não a junção.
pub fn isSequence(e: []const u8) bool {
    return std.mem.find(u8, e, "\u{200D}") != null;
}

/// Letra regional sozinha (🇧): no texto, duas seguidas virariam bandeira;
/// um U+200C antes separa.
pub fn needsSeparator(e: []const u8) bool {
    const cp = width.firstCp(e) orelse return false;
    return cp >= 0x1F1E6 and cp <= 0x1F1FF and e.len == 4;
}

pub fn hasUser(users: []const []const u8, id: []const u8) bool {
    for (users) |u| if (std.mem.eql(u8, u, id)) return true;
    return false;
}

/// Reações na ordem de exibição: primeiro as que o autor deixou prontas
/// (mesmo com zero), depois as outras.
pub fn shown(a: std.mem.Allocator, m: *const model.Message) ![]const model.Reaction {
    const fixed: []const []const u8 = if (m.interactions) |i| i.reactions orelse &.{} else &.{};
    if (fixed.len == 0) return m.reactions;
    var out: std.ArrayList(model.Reaction) = .empty;
    for (fixed[0..@min(fixed.len, max_reactions)]) |e| {
        const users = for (m.reactions) |r| {
            if (same(r.emoji, e)) break r.users;
        } else &.{};
        try out.append(a, .{ .emoji = e, .users = users });
    }
    outer: for (m.reactions) |r| {
        for (fixed) |e| if (same(r.emoji, e)) continue :outer;
        try out.append(a, r);
    }
    return out.items;
}

test "tabela: tudo em uma seção, com nome buscável e sem repetir" {
    const t = std.testing;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(t.allocator);
    var it = iter();
    var sections: usize = 0;
    var last: []const u8 = "";
    var buf: [128]u8 = undefined;
    while (it.next()) |x| {
        try t.expect(x.section.len > 0);
        if (!std.mem.eql(u8, x.section, last)) sections += 1;
        last = x.section;
        // o fold da busca não pode mudar um nome, senão ele nunca seria achado
        for (x.names) |n| {
            try t.expect(n.len > 0 and n.len <= buf.len);
            try t.expectEqualStrings(n, fold(&buf, n));
        }
        try t.expect(!(try seen.getOrPut(t.allocator, x.emoji)).found_existing);
    }
    try t.expectEqual(@as(usize, 12), sections);
    try t.expect(seen.count() > 1700);
    try t.expect(seen.contains("#️⃣"));
}

test "busca sem acento" {
    const t = std.testing;
    var b: [32]u8 = undefined;
    try t.expectEqualStrings("coracao", fold(&b, "Coração"));
    try t.expectEqualStrings("oculos", fold(&b, "ÓCULOS"));
    try t.expectEqualStrings("cafe", fold(&b, "cafe\u{301}"));
    try t.expectEqualStrings("nino", fold(&b, "niño"));
    try t.expectEqualStrings("❤️", fold(&b, "❤️"));
    try t.expectEqualStrings("coracao", byEmoji("❤️").?.match(fold(&b, "coraç")).?.name);
}

test "comparar e procurar emojis" {
    const t = std.testing;
    try t.expect(same("❤️", "❤"));
    try t.expect(same("\u{200C}🇧", "🇧"));
    try t.expect(!same("❤️", "🧡"));
    try t.expect(!same("👍", "👍👍"));
    try t.expectEqualStrings("chorando-de-rir", byEmoji("😂").?.name());
    try t.expectEqualStrings("❤️", byEmoji("❤").?.emoji);
    try t.expect(byEmoji("joy") == null);
    try t.expect(byEmoji("") == null);
    try t.expect(isSequence("🧑‍🚀") and !isSequence("😂"));
    try t.expect(needsSeparator("🇧") and !needsSeparator("🇧🇷") and !needsSeparator("😂"));
    const zap = byEmoji("⚡").?;
    try t.expectEqualStrings("zap", zap.match("za").?.name);
    try t.expect(zap.match("joy") == null);
    // acha em qualquer idioma e mostra no da interface
    const dog = byEmoji("🐶").?;
    try t.expectEqualStrings("perro", dog.match("perro").?.name);
    i18n.set(.en);
    defer i18n.set(.pt);
    try t.expectEqualStrings("dog-face", dog.name());
    try t.expectEqualStrings("cachorro", dog.match("cachorro").?.name);
}

test "reações prontas aparecem antes, mesmo com zero" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var m: model.Message = .{ ._id = "1", .channel = "c", .author = "u", .reactions = &.{
        .{ .emoji = "🔥", .users = &.{"A"} },
        .{ .emoji = "🍕", .users = &.{ "A", "B" } },
    } };
    try std.testing.expectEqual(@as(usize, 2), (try shown(arena.allocator(), &m)).len);
    m.interactions = .{ .reactions = &.{ "🍔", "🍕" } };
    const l = try shown(arena.allocator(), &m);
    try std.testing.expectEqual(@as(usize, 3), l.len);
    try std.testing.expectEqualStrings("🍔", l[0].emoji);
    try std.testing.expectEqual(@as(usize, 0), l[0].users.len);
    try std.testing.expectEqual(@as(usize, 2), l[1].users.len);
    try std.testing.expectEqualStrings("🔥", l[2].emoji);
}
