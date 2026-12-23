//! Emojis unicode que o Stoat aceita: tabela (emoji e nomes curtos), categorias
//! do seletor e o que compara/procura. Sem estado nem desenho — o seletor está
//! em emojipicker.zig e o autocompletar de `:nome` em complete.zig.
const std = @import("std");
const model = @import("../net/model.zig");
const width = @import("width.zig");
const matchScore = @import("complete.zig").matchScore;

/// Gerada do for-web (ver o cabeçalho do arquivo).
const tsv = @embedFile("../data/emoji.tsv");

/// Reações diferentes por mensagem (`message_reactions` do Revolt.toml).
pub const max_reactions = 20;

pub const Item = struct {
    emoji: []const u8,
    /// nomes curtos separados por espaço; o primeiro é o principal
    names: []const u8,

    pub fn name(it: Item) []const u8 {
        return it.names[0 .. std.mem.findScalar(u8, it.names, ' ') orelse it.names.len];
    }

    pub const Match = struct { name: []const u8, score: u8 };

    /// O nome que melhor casa com a busca (null = nenhum).
    pub fn match(it: Item, q: []const u8) ?Match {
        var best: ?Match = null;
        var names = std.mem.splitScalar(u8, it.names, ' ');
        while (names.next()) |n| if (matchScore(n, q)) |s| if (best == null or s < best.?.score) {
            best = .{ .name = n, .score = s };
        };
        return best;
    }
};

pub const Iter = struct {
    lines: std.mem.SplitIterator(u8, .scalar),

    pub fn next(self: *Iter) ?Item {
        while (self.lines.next()) |line| {
            if (line.len == 0 or line[0] == '#') continue;
            const tab = std.mem.findScalar(u8, line, '\t') orelse continue;
            return .{ .emoji = line[0..tab], .names = line[tab + 1 ..] };
        }
        return null;
    }
};

pub fn iter() Iter {
    return .{ .lines = std.mem.splitScalar(u8, tsv, '\n') };
}

/// A tabela não traz categorias, mas segue uma ordem fixa: cada uma vai do
/// `first` dela até o da seguinte.
pub const categories = [_]struct { title: []const u8, first: []const u8 }{
    .{ .title = "Rostos e corações", .first = "😀" },
    .{ .title = "Pessoas e mãos", .first = "🫂" },
    .{ .title = "Natureza", .first = "💐" },
    .{ .title = "Comida e bebida", .first = "🍓" },
    .{ .title = "Viagem e lugares", .first = "🛑" },
    .{ .title = "Atividades", .first = "🎉" },
    .{ .title = "Objetos", .first = "📱" },
    .{ .title = "Símbolos", .first = "🔴" },
    .{ .title = "Bandeiras", .first = "🏁" },
};

/// Sem os seletores invisíveis: ❤️ e ❤ são o mesmo emoji (o backend também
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

/// Letra regional sozinha (🇧): no texto, duas seguidas virariam bandeira. O
/// for-web põe um U+200C antes para separar.
pub fn needsSeparator(e: []const u8) bool {
    const cp = width.firstCp(e) orelse return false;
    return cp >= 0x1F1E6 and cp <= 0x1F1FF and e.len == 4;
}

pub fn hasUser(users: []const []const u8, id: []const u8) bool {
    for (users) |u| if (std.mem.eql(u8, u, id)) return true;
    return false;
}

/// Reações na ordem de exibição: primeiro as que o autor deixou prontas
/// (mesmo com zero), depois as outras — como no Reactions.tsx do for-web.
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

test "a tabela tem todas as categorias, na ordem" {
    var it = iter();
    var cat: usize = 0;
    var n: usize = 0;
    while (it.next()) |x| {
        if (cat < categories.len and std.mem.eql(u8, x.emoji, categories[cat].first)) cat += 1;
        // nada antes da primeira categoria
        try std.testing.expect(cat > 0);
        n += 1;
    }
    try std.testing.expectEqual(categories.len, cat);
    try std.testing.expect(n > 1700);
}

test "comparar e procurar emojis" {
    const t = std.testing;
    try t.expect(same("❤️", "❤"));
    try t.expect(same("\u{200C}🇧", "🇧"));
    try t.expect(!same("❤️", "🧡"));
    try t.expect(!same("👍", "👍👍"));
    try t.expectEqualStrings("joy", byEmoji("😂").?.name());
    try t.expectEqualStrings("❤️", byEmoji("❤").?.emoji);
    try t.expect(byEmoji("joy") == null);
    try t.expect(byEmoji("") == null);
    try t.expect(isSequence("🧑‍🚀") and !isSequence("😂"));
    try t.expect(needsSeparator("🇧") and !needsSeparator("🇧🇷") and !needsSeparator("😂"));
    const zap = byEmoji("⚡").?;
    try t.expectEqualStrings("zap", zap.match("za").?.name);
    try t.expect(zap.match("joy") == null);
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
