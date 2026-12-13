//! Autocompletar do campo de mensagem: @usuário, %cargo, #canal e :emoji:.
//! Mesmas regras do for-web (`codeMirrorAutoCompleteSource.ts`): o gatilho
//! precisa estar no começo de uma palavra, só abre com 2+ caracteres depois
//! dele e nunca dentro de código.
//!
//! O campo do toca é texto puro, então o que entra nele é legível (`@Ana`,
//! `#geral`, `:sol:`) e a troca pelo formato do fio (`<@id>`, `<#id>`,
//! `<%id>`, `:id:`) acontece no envio, com a tabela `Mapping` (`expand`).
const std = @import("std");
const model = @import("../net/model.zig");
const Store = @import("../store.zig").Store;
const commands = @import("../commands.zig");

/// Tabela de emojis unicode (gerada do for-web; ver o cabeçalho do arquivo).
const emoji_tsv = @embedFile("../data/emoji.tsv");

pub const max_items = 8;
/// a lista de comandos (/) mostra mais itens
pub const max_command_items = 12;
const top_cap = 12;
/// Caracteres depois do gatilho para abrir a lista (o for-web exige 2).
pub const min_query = 2;

pub const Kind = enum { user, role, channel, emoji, command };

pub const Token = struct {
    /// posição do gatilho (@ % # :) no texto
    start: usize,
    /// fim do token (o cursor)
    end: usize,
    kind: Kind,
    query: []const u8,
};

pub const Item = struct {
    kind: Kind,
    /// o que a lista mostra (`@Ana`, `#geral`, `:joy:`)
    label: []const u8,
    /// texto à direita (usuario#1234, o emoji…)
    detail: []const u8 = "",
    /// o que entra no campo
    insert: []const u8,
    /// formato do fio (null: `insert` já é o final, ex. emoji unicode)
    raw: ?[]const u8 = null,
    /// id do usuário/cargo/emoji (cor e imagem na lista)
    ref: []const u8 = "",
    score: u8 = 0,
    /// comando de barra (kind .command)
    cmd: ?commands.Command = null,
    /// ordem no registro (desempate dos comandos)
    order: u16 = 0,
};

/// Texto legível inserido pelo autocompletar → formato do fio.
pub const Mapping = struct { display: []u8, raw: []u8 };

fn isWordByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b >= 0x80;
}

/// Caracteres aceitos dentro do token (o for-web usa `[\p{L}\w\-+]`).
fn isTokenByte(b: u8) bool {
    return isWordByte(b) or b == '-' or b == '+';
}

/// Cursor dentro de bloco ``` ou de `código` na linha atual?
fn inCode(text: []const u8, cursor: usize) bool {
    const before = text[0..cursor];
    var fences: usize = 0;
    var i: usize = 0;
    while (std.mem.findPos(u8, before, i, "```")) |p| {
        fences += 1;
        i = p + 3;
    }
    if (fences % 2 == 1) return true;
    const line_start = if (std.mem.findScalarLast(u8, before, '\n')) |p| p + 1 else 0;
    var ticks: usize = 0;
    for (before[line_start..]) |b| {
        if (b == '`') ticks += 1;
    }
    return ticks % 2 == 1;
}

/// Token de autocompletar que termina no cursor, se houver.
pub fn findToken(text: []const u8, cursor: usize) ?Token {
    if (cursor > text.len) return null;
    // /comando: a primeira palavra do campo, já a partir da barra sozinha
    if (text.len > 0 and text[0] == '/' and cursor >= 1) {
        const head = text[0..cursor];
        if (std.mem.findAny(u8, head, " \n\t") == null) return .{ .start = 0, .end = cursor, .kind = .command, .query = head[1..] };
    }
    var i = cursor;
    while (i > 0 and isTokenByte(text[i - 1])) i -= 1;
    if (i == 0) return null;
    const trig = text[i - 1];
    const kind: Kind = switch (trig) {
        '@' => .user,
        '%' => .role,
        '#' => .channel,
        ':' => .emoji,
        else => return null,
    };
    const start = i - 1;
    // o gatilho tem que começar uma palavra (`a@b` e `12:30` não abrem)
    if (start > 0 and isWordByte(text[start - 1])) return null;
    const query = text[i..cursor];
    if (query.len < min_query) return null;
    if (inCode(text, cursor)) return null;
    return .{ .start = start, .end = cursor, .kind = kind, .query = query };
}

/// 0 = começa com a busca, 1 = uma palavra dentro começa com ela,
/// 2 = contém; null = não serve. Sem diferença de maiúsculas (ASCII).
fn matchScore(name: []const u8, q: []const u8) ?u8 {
    if (q.len == 0 or name.len < q.len) return null;
    if (std.ascii.startsWithIgnoreCase(name, q)) return 0;
    const pos = std.ascii.findIgnoreCase(name, q) orelse return null;
    const prev = name[pos - 1];
    return if (prev == ' ' or prev == '-' or prev == '_' or prev == '.') 1 else 2;
}

/// Junta os candidatos em ordem (melhor primeiro), no máximo `max_items`.
const Top = struct {
    items: [top_cap]Item = undefined,
    n: usize = 0,
    limit: usize = max_items,

    fn better(x: Item, y: Item) bool {
        if (x.score != y.score) return x.score < y.score;
        if (x.kind == .command and y.kind == .command) return x.order < y.order;
        // emoji do servidor (tem id) antes do unicode de mesma qualidade
        if (x.kind == .emoji and (x.ref.len > 0) != (y.ref.len > 0)) return x.ref.len > 0;
        if (x.label.len != y.label.len) return x.label.len < y.label.len;
        return std.mem.order(u8, x.label, y.label) == .lt;
    }

    fn offer(self: *Top, it: Item) void {
        var pos = self.n;
        while (pos > 0 and better(it, self.items[pos - 1])) pos -= 1;
        if (pos >= self.limit) return;
        var j = @min(self.n, self.limit - 1);
        while (j > pos) : (j -= 1) self.items[j] = self.items[j - 1];
        self.items[pos] = it;
        if (self.n < self.limit) self.n += 1;
    }
};

/// Candidatos para o token. Tudo é copiado para `a` (os textos do store
/// podem mudar depois).
pub fn collect(a: std.mem.Allocator, store: *Store, server_id: ?[]const u8, channel: ?*const model.Channel, tok: Token) ![]Item {
    var top: Top = .{};
    switch (tok.kind) {
        .command => {
            top.limit = max_command_items;
            for (std.enums.values(commands.Command), 0..) |cmd, i| {
                const inf = commands.info(cmd);
                if (inf.slash.len == 0) continue;
                // pelo nome, apelidos ou descrição (barra sozinha: tudo, na ordem)
                var best: ?u8 = if (tok.query.len == 0) 0 else matchScore(inf.slash, tok.query);
                for (inf.aliases) |al| if (matchScore(al, tok.query)) |sc| if (best == null or sc < best.?) {
                    best = sc;
                };
                if (best == null) if (std.ascii.findIgnoreCase(inf.label, tok.query) != null) {
                    best = 3;
                };
                const sc = best orelse continue;
                top.offer(.{ .kind = .command, .label = inf.slash, .detail = inf.key, .insert = inf.slash, .score = sc, .cmd = cmd, .order = @intCast(i) });
            }
        },
        .user => try collectUsers(a, store, server_id, channel, tok.query, &top),
        .role => if (server_id) |sid| if (store.server(sid)) |srv| for (srv.roles) |r| {
            const s = matchScore(r.name, tok.query) orelse continue;
            top.offer(.{ .kind = .role, .label = r.name, .insert = r.name, .ref = r.id, .score = s });
        },
        .channel => {
            var it = store.channels.map.iterator();
            while (it.next()) |e| {
                const ch = e.value_ptr;
                const sid = server_id orelse break;
                const csid = ch.server orelse continue;
                if (!std.mem.eql(u8, csid, sid)) continue;
                const name = ch.name orelse continue;
                const s = matchScore(name, tok.query) orelse continue;
                top.offer(.{ .kind = .channel, .label = name, .insert = name, .ref = ch._id, .score = s });
            }
        },
        .emoji => {
            // do servidor (imagem) e unicode; o do servidor vem antes no empate
            var eit = store.emojis.map.iterator();
            while (eit.next()) |e| {
                const s = matchScore(e.value_ptr.*, tok.query) orelse continue;
                top.offer(.{ .kind = .emoji, .label = e.value_ptr.*, .insert = e.value_ptr.*, .ref = e.key_ptr.*, .score = s });
            }
            var lines = std.mem.splitScalar(u8, emoji_tsv, '\n');
            while (lines.next()) |line| {
                if (line.len == 0 or line[0] == '#') continue;
                const tab = std.mem.findScalar(u8, line, '\t') orelse continue;
                var names = std.mem.splitScalar(u8, line[tab + 1 ..], ' ');
                var best: ?u8 = null;
                var best_name: []const u8 = "";
                while (names.next()) |n| if (matchScore(n, tok.query)) |s| if (best == null or s < best.?) {
                    best = s;
                    best_name = n;
                };
                if (best) |s| top.offer(.{ .kind = .emoji, .label = best_name, .detail = line[0..tab], .insert = line[0..tab], .score = s });
            }
        },
    }
    const out = try a.alloc(Item, top.n);
    for (top.items[0..top.n], out) |src, *dst| dst.* = try finish(a, src);
    return out;
}

fn collectUsers(a: std.mem.Allocator, store: *Store, server_id: ?[]const u8, channel: ?*const model.Channel, q: []const u8, top: *Top) !void {
    _ = a;
    if (server_id) |sid| {
        // membros do servidor: chave "server\x00user"
        var it = store.members.map.iterator();
        while (it.next()) |e| {
            const k = e.key_ptr.*;
            if (k.len <= sid.len or !std.mem.startsWith(u8, k, sid) or k[sid.len] != 0) continue;
            offerUser(store, sid, e.value_ptr._id.user, q, top);
        }
    } else if (channel) |ch| {
        for (ch.recipients orelse &.{}) |uid| offerUser(store, null, uid, q, top);
    }
}

fn offerUser(store: *Store, server_id: ?[]const u8, uid: []const u8, q: []const u8, top: *Top) void {
    const shown = store.displayName(uid, server_id);
    const u = store.users.get(uid);
    var best = matchScore(shown, q);
    if (u) |uu| {
        // também acha pelo username e pelo nome global
        for ([_][]const u8{ uu.username, uu.name() }) |n| if (matchScore(n, q)) |s| {
            if (best == null or s < best.?) best = s;
        };
    }
    const s = best orelse return;
    // o detalhe (username#1234) só aparece se for diferente do nome mostrado
    const detail: []const u8 = if (u) |uu| (if (std.mem.eql(u8, uu.username, shown)) "" else uu.username) else "";
    top.offer(.{ .kind = .user, .label = shown, .detail = detail, .ref = uid, .insert = shown, .score = s });
}

/// Monta os textos finais (com prefixo e formato do fio) em `a`.
fn finish(a: std.mem.Allocator, it: Item) !Item {
    var o = it;
    switch (it.kind) {
        .user => {
            o.label = try std.fmt.allocPrint(a, "@{s}", .{it.label});
            o.insert = o.label;
            o.raw = try std.fmt.allocPrint(a, "<@{s}>", .{it.ref});
            o.detail = try a.dupe(u8, it.detail);
        },
        .role => {
            o.label = try std.fmt.allocPrint(a, "@{s}", .{it.label});
            o.insert = o.label;
            o.raw = try std.fmt.allocPrint(a, "<%{s}>", .{it.ref});
            o.detail = "cargo";
        },
        .channel => {
            o.label = try std.fmt.allocPrint(a, "#{s}", .{it.label});
            o.insert = o.label;
            o.raw = try std.fmt.allocPrint(a, "<#{s}>", .{it.ref});
        },
        .command => {
            o.label = try std.fmt.allocPrint(a, "/{s}", .{it.label});
            o.insert = o.label;
        },
        .emoji => {
            o.label = try std.fmt.allocPrint(a, ":{s}:", .{it.label});
            if (it.detail.len > 0) {
                // unicode: entra o próprio emoji
                o.insert = it.detail;
            } else {
                o.insert = o.label;
                o.raw = try std.fmt.allocPrint(a, ":{s}:", .{it.ref});
                o.detail = "servidor";
            }
        },
    }
    o.ref = try a.dupe(u8, it.ref);
    return o;
}

/// Troca o texto legível inserido pelo autocompletar pelo formato do fio.
/// Só troca em fronteira de palavra (`@ana` não mexe em `@anabela`); os
/// textos mais longos vêm primeiro.
pub fn expand(a: std.mem.Allocator, text: []const u8, maps: []const Mapping) ![]const u8 {
    if (maps.len == 0) return text;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    outer: while (i < text.len) {
        if (i == 0 or !isWordByte(text[i - 1])) {
            var best: ?*const Mapping = null;
            for (maps) |*m| {
                if (!std.mem.startsWith(u8, text[i..], m.display)) continue;
                const after = i + m.display.len;
                const last = m.display[m.display.len - 1];
                if (after < text.len and isWordByte(last) and isWordByte(text[after])) continue;
                if (best == null or m.display.len > best.?.display.len) best = m;
            }
            if (best) |m| {
                try out.appendSlice(a, m.raw);
                i += m.display.len;
                continue :outer;
            }
        }
        try out.append(a, text[i]);
        i += 1;
    }
    return out.items;
}

// ------------------------------------------------------------------ testes

test "token de autocompletar" {
    const t = std.testing;
    try t.expect(findToken("/", 1).?.kind == .command);
    try t.expectEqualStrings("bus", findToken("/bus", 4).?.query);
    try t.expect(findToken("/buscar oi", 10) == null); // já no argumento
    try t.expect(findToken("a /bus", 6) == null); // só no começo do campo
    try t.expect(findToken("oi @an", 6).?.kind == .user);
    try t.expectEqualStrings("an", findToken("oi @an", 6).?.query);
    try t.expect(findToken("oi @a", 5) == null); // curto demais
    try t.expect(findToken("a@bc", 4) == null); // meio de palavra (e-mail)
    try t.expect(findToken("às 12:30", 8) == null);
    try t.expect(findToken("#ger", 4).?.kind == .channel);
    try t.expect(findToken(":thumbs-u", 9).?.kind == .emoji);
    try t.expect(findToken("%mod", 4).?.kind == .role);
    try t.expect(findToken("`@an", 4) == null); // código inline
    try t.expect(findToken("```\n@an", 7) == null); // bloco
    try t.expect(findToken("```x```\n@an", 11) != null);
    try t.expect(findToken("@ana xy", 7) == null); // cursor depois do espaço
}

test "expandir menções no envio" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d1 = "@ana".*;
    var r1 = "<@U1>".*;
    var d2 = "@ana b".*;
    var r2 = "<@U2>".*;
    var d3 = ":sol:".*;
    var r3 = ":E1:".*;
    const maps = [_]Mapping{ .{ .display = &d1, .raw = &r1 }, .{ .display = &d2, .raw = &r2 }, .{ .display = &d3, .raw = &r3 } };
    try std.testing.expectEqualStrings("<@U1> e <@U2>, @anabela :E1:!", try expand(a, "@ana e @ana b, @anabela :sol:!", &maps));
    try std.testing.expectEqualStrings("x@ana", try expand(a, "x@ana", &maps));
}

test "ordem dos candidatos" {
    var top: Top = .{};
    top.offer(.{ .kind = .user, .label = "zanabela", .insert = "", .score = 2 });
    top.offer(.{ .kind = .user, .label = "ana", .insert = "", .score = 0 });
    top.offer(.{ .kind = .user, .label = "anabela", .insert = "", .score = 0 });
    try std.testing.expectEqualStrings("ana", top.items[0].label);
    try std.testing.expectEqualStrings("anabela", top.items[1].label);
    try std.testing.expectEqual(@as(usize, 3), top.n);
    try std.testing.expectEqual(@as(?u8, 1), matchScore("thumbs-up", "up"));
    try std.testing.expectEqual(@as(?u8, null), matchScore("joy", "xyz"));
}

test "emojis unicode da tabela" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var s = Store.init(std.testing.allocator);
    defer s.deinit();
    const items = try collect(arena.allocator(), &s, null, null, findToken(":joy", 4).?);
    try std.testing.expect(items.len > 0);
    try std.testing.expectEqualStrings(":joy:", items[0].label);
    try std.testing.expectEqualStrings("😂", items[0].insert);
    try std.testing.expect(items[0].raw == null);
}

test "comandos no autocompletar" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var st = Store.init(std.testing.allocator);
    defer st.deinit();
    const all = try collect(arena.allocator(), &st, null, null, findToken("/", 1).?);
    try std.testing.expectEqual(@as(usize, max_command_items), all.len);
    const b = try collect(arena.allocator(), &st, null, null, findToken("/bus", 4).?);
    try std.testing.expectEqualStrings("/buscar", b[0].label);
    try std.testing.expectEqual(commands.Command.search, b[0].cmd.?);
}
