//! Markdown do Stoat → trechos estilizados para a grade.
//! O que o for-web desenha (remark + GFM; ver support.stoat.chat,
//! "Formatting your Messages"): **negrito**/__negrito__, *itálico*/_itálico_,
//! `código`, ~~riscado~~, ||spoiler||, > citação (aninhada: > >),
//! ```blocos```, títulos (# a ###### e sublinhados ===/---), listas (- * +
//! e 1.), linha horizontal, tabelas GFM, datas <t:N:f>, $$fórmula$$ (crua:
//! KaTeX não cabe numa grade), menções <@id> <#id> <%id>, :emoji:, links
//! automáticos, <url> e [texto](url). Links mascarados sempre mostram o
//! domínio real ao lado, para evitar links enganosos.
const std = @import("std");

pub const SpanKind = enum { text, code, mention_user, mention_channel, mention_role, emoji, link, spoiler, timestamp, math };

pub const Span = struct {
    text: []const u8,
    kind: SpanKind = .text,
    bold: bool = false,
    italic: bool = false,
    strike: bool = false,
    underline: bool = false,
    /// id (menções/emoji), url (links) ou "segundos:formato" (datas)
    ref: []const u8 = "",
};

pub const ListKind = enum { none, bullet, ordered };
pub const Align = enum { left, center, right };

/// Tabela GFM: as linhas dela apontam para o mesmo `Table`.
pub const Table = struct { cols: usize, aligns: []const Align };

pub const Line = struct {
    spans: []const Span,
    /// citação (`quote_depth` > 0)
    quote: bool = false,
    quote_depth: u8 = 0,
    code_block: bool = false,
    heading: bool = false,
    /// 1..6 quando `heading`
    level: u8 = 0,
    list: ListKind = .none,
    /// "1." etc. nas listas numeradas
    marker: []const u8 = "",
    list_depth: u8 = 0,
    /// linha horizontal (---, ***, ___)
    rule: bool = false,
    /// linha de tabela: uma lista de trechos por célula
    table: ?*const Table = null,
    cells: []const []const Span = &.{},
    table_header: bool = false,
};

/// Limites para texto remoto patológico.
const max_depth = 8;
const max_cols = 16;

pub fn isUrlChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or std.mem.findScalar(u8, "-._~:/?#[]@!$&'()*+,;=%", ch) != null;
}

/// Domínio de uma URL http(s) (para mostrar ao lado de links mascarados).
pub fn urlHost(url: []const u8) []const u8 {
    var s = url;
    if (std.mem.startsWith(u8, s, "https://")) s = s[8..] else if (std.mem.startsWith(u8, s, "http://")) s = s[7..] else return "";
    const end = std.mem.findAny(u8, s, "/?#") orelse s.len;
    var host = s[0..end];
    if (std.mem.findScalarLast(u8, host, '@')) |at| host = host[at + 1 ..];
    if (host.len > 0 and host[0] != '[') {
        if (std.mem.findScalar(u8, host, ':')) |colon| host = host[0..colon];
    }
    return host;
}

pub fn parse(a: std.mem.Allocator, src: []const u8) ![]const Line {
    var lines: std.ArrayList(Line) = .empty;
    var raws: std.ArrayList([]const u8) = .empty;
    var sit = std.mem.splitScalar(u8, src, '\n');
    while (sit.next()) |r| try raws.append(a, std.mem.trimEnd(u8, r, "\r"));
    const src_lines = raws.items;

    var in_code = false;
    var in_math = false;
    var i: usize = 0;
    while (i < src_lines.len) : (i += 1) {
        const raw = src_lines[i];
        const trimmed = std.mem.trim(u8, raw, " \t");
        if (!in_math and std.mem.startsWith(u8, trimmed, "```")) {
            in_code = !in_code;
            // ```lang na abertura: não mostra a linha
            const rest = trimmed[3..];
            if (in_code and rest.len > 0 and std.mem.findScalar(u8, rest, '`') != null) {
                // ```código``` numa linha só
                const inner = std.mem.trimEnd(u8, rest, "`");
                try lines.append(a, .{ .spans = try one(a, .{ .text = inner, .kind = .code }), .code_block = true });
                in_code = false;
            }
            continue;
        }
        if (in_code) {
            try lines.append(a, .{ .spans = try one(a, .{ .text = raw, .kind = .code }), .code_block = true });
            continue;
        }
        // bloco $$ … $$ (fórmula crua, como bloco)
        if (std.mem.eql(u8, trimmed, "$$")) {
            in_math = !in_math;
            continue;
        }
        if (in_math) {
            try lines.append(a, .{ .spans = try one(a, .{ .text = raw, .kind = .math }), .code_block = true });
            continue;
        }

        var line = raw;
        // citação: "> ", ">", "> > ", ">> "
        var depth: u8 = 0;
        while (true) {
            const t2 = std.mem.trimStart(u8, line, " ");
            if (t2.len == 0 or t2[0] != '>' or depth >= max_depth) break;
            depth += 1;
            line = t2[1..];
            if (line.len > 0 and line[0] == ' ') line = line[1..];
        }
        var ln: Line = .{ .spans = &.{}, .quote = depth > 0, .quote_depth = depth };
        const body = std.mem.trim(u8, line, " \t");

        // tabela: cabeçalho + linha separadora (|---|:--:|)
        if (depth == 0 and std.mem.findScalar(u8, body, '|') != null and i + 1 < src_lines.len) {
            if (separatorAligns(a, std.mem.trim(u8, src_lines[i + 1], " \t"))) |aligns| {
                const head = try splitCells(a, body);
                if (head.len == aligns.len) {
                    const tb = try a.create(Table);
                    tb.* = .{ .cols = aligns.len, .aligns = aligns };
                    try lines.append(a, .{ .spans = &.{}, .table = tb, .cells = try cellSpans(a, head, tb.cols), .table_header = true });
                    i += 2;
                    while (i < src_lines.len) : (i += 1) {
                        const row = std.mem.trim(u8, src_lines[i], " \t");
                        if (row.len == 0 or std.mem.findScalar(u8, row, '|') == null) break;
                        try lines.append(a, .{ .spans = &.{}, .table = tb, .cells = try cellSpans(a, try splitCells(a, row), tb.cols) });
                    }
                    i -= 1;
                    continue;
                }
            } else |_| {}
        }

        // título sublinhado: "Texto" seguido de === (1) ou --- (2)
        if (i + 1 < src_lines.len and body.len > 0 and depth == 0 and !isRule(body) and !startsList(body) and body[0] != '#') {
            const nx = std.mem.trim(u8, src_lines[i + 1], " \t");
            if (nx.len > 0 and (allOf(nx, '=') or (allOf(nx, '-') and nx.len >= 2))) {
                ln.heading = true;
                ln.level = if (nx[0] == '=') 1 else 2;
                ln.spans = try inline_(a, body);
                try lines.append(a, ln);
                i += 1;
                continue;
            }
        }
        if (isRule(body)) {
            ln.rule = true;
            try lines.append(a, ln);
            continue;
        }
        // # a ###### (com espaço depois, ou só os #)
        var hashes: usize = 0;
        while (hashes < body.len and body[hashes] == '#') hashes += 1;
        if (hashes >= 1 and hashes <= 6 and (hashes == body.len or body[hashes] == ' ')) {
            ln.heading = true;
            ln.level = @intCast(hashes);
            var txt = std.mem.trim(u8, body[hashes..], " ");
            txt = std.mem.trimEnd(u8, std.mem.trimEnd(u8, txt, "#"), " "); // "## x ##"
            ln.spans = try inline_(a, txt);
            try lines.append(a, ln);
            continue;
        }
        // listas: - * + ou 1. 1) — profundidade pelo recuo (2 espaços por nível)
        const lead = line.len - std.mem.trimStart(u8, line, " ").len;
        if (listItem(body)) |li| {
            ln.list = li.kind;
            ln.marker = li.marker;
            ln.list_depth = @intCast(@min(lead / 2, max_depth));
            ln.spans = try inline_(a, li.rest);
            try lines.append(a, ln);
            continue;
        }
        ln.spans = try inline_(a, line);
        try lines.append(a, ln);
    }
    return lines.items;
}

fn one(a: std.mem.Allocator, sp: Span) ![]const Span {
    const spans = try a.alloc(Span, 1);
    spans[0] = sp;
    return spans;
}

fn allOf(s: []const u8, ch: u8) bool {
    for (std.mem.trimEnd(u8, s, " ")) |c2| if (c2 != ch) return false;
    return s.len > 0;
}

/// ---, ***, ___ (3 ou mais, espaços entre eles valem)
fn isRule(s: []const u8) bool {
    if (s.len < 3) return false;
    const ch = s[0];
    if (ch != '-' and ch != '*' and ch != '_') return false;
    var n: usize = 0;
    for (s) |c2| {
        if (c2 == ch) n += 1 else if (c2 != ' ') return false;
    }
    return n >= 3;
}

fn startsList(s: []const u8) bool {
    return listItem(s) != null;
}

const ListItem = struct { kind: ListKind, marker: []const u8, rest: []const u8 };

fn listItem(s: []const u8) ?ListItem {
    if (s.len >= 2 and (s[0] == '-' or s[0] == '*' or s[0] == '+') and s[1] == ' ')
        return .{ .kind = .bullet, .marker = s[0..1], .rest = std.mem.trimStart(u8, s[2..], " ") };
    var n: usize = 0;
    while (n < s.len and n < 9 and std.ascii.isDigit(s[n])) n += 1;
    if (n > 0 and n + 1 < s.len and (s[n] == '.' or s[n] == ')') and s[n + 1] == ' ')
        return .{ .kind = .ordered, .marker = s[0 .. n + 1], .rest = std.mem.trimStart(u8, s[n + 2 ..], " ") };
    return null;
}

/// "| :--- | :---: | ---: |" → alinhamentos; erro se não for separador.
fn separatorAligns(a: std.mem.Allocator, s: []const u8) ![]const Align {
    if (std.mem.findScalar(u8, s, '-') == null) return error.NotSeparator;
    const cells = try splitCells(a, s);
    if (cells.len == 0) return error.NotSeparator;
    const out = try a.alloc(Align, cells.len);
    for (cells, 0..) |c2, k| {
        const t2 = std.mem.trim(u8, c2, " ");
        if (t2.len == 0) return error.NotSeparator;
        for (t2) |ch| if (ch != '-' and ch != ':') return error.NotSeparator;
        const l = t2[0] == ':';
        const r = t2[t2.len - 1] == ':';
        out[k] = if (l and r) .center else if (r) .right else .left;
    }
    return out;
}

/// Células de uma linha de tabela (| opcional nas pontas; \| é literal).
fn splitCells(a: std.mem.Allocator, row: []const u8) ![]const []const u8 {
    var s = std.mem.trim(u8, row, " \t");
    if (s.len > 0 and s[0] == '|') s = s[1..];
    if (s.len > 0 and s[s.len - 1] == '|' and !(s.len > 1 and s[s.len - 2] == '\\')) s = s[0 .. s.len - 1];
    var out: std.ArrayList([]const u8) = .empty;
    var startc: usize = 0;
    var k: usize = 0;
    var in_code = false;
    while (k < s.len) : (k += 1) {
        if (s[k] == '`') in_code = !in_code;
        if (s[k] == '\\') {
            k += 1;
            continue;
        }
        if (s[k] == '|' and !in_code) {
            if (out.items.len >= max_cols) break;
            try out.append(a, std.mem.trim(u8, s[startc..k], " \t"));
            startc = k + 1;
        }
    }
    if (out.items.len < max_cols) try out.append(a, std.mem.trim(u8, s[startc..], " \t"));
    return out.items;
}

/// Trechos de cada célula, sempre `cols` células (sobra cortada, falta vazia).
fn cellSpans(a: std.mem.Allocator, cells: []const []const u8, cols: usize) ![]const []const Span {
    const out = try a.alloc([]const Span, cols);
    for (out, 0..) |*o, k| o.* = if (k < cells.len) try inline_(a, cells[k]) else &.{};
    return out;
}

const State = struct { bold: bool = false, italic: bool = false, strike: bool = false, spoiler: bool = false };

fn inline_(a: std.mem.Allocator, s: []const u8) ![]const Span {
    var out: std.ArrayList(Span) = .empty;
    var st: State = .{};
    var i: usize = 0;
    var start: usize = 0;
    const flush = struct {
        fn f(o: *std.ArrayList(Span), al: std.mem.Allocator, txt: []const u8, state: State) !void {
            if (txt.len == 0) return;
            try o.append(al, .{
                .text = txt,
                .kind = if (state.spoiler) .spoiler else .text,
                .bold = state.bold,
                .italic = state.italic,
                .strike = state.strike,
            });
        }
    }.f;
    while (i < s.len) {
        const rest = s[i..];
        // código inline
        if (rest[0] == '`') {
            if (std.mem.findScalarPos(u8, s, i + 1, '`')) |e| {
                try flush(&out, a, s[start..i], st);
                try out.append(a, .{ .text = s[i + 1 .. e], .kind = .code });
                i = e + 1;
                start = i;
                continue;
            }
        }
        // escape
        if (rest[0] == '\\' and rest.len > 1 and std.mem.findScalar(u8, "*_~`|\\<[>:#-+.$", rest[1]) != null) {
            try flush(&out, a, s[start..i], st);
            start = i + 1;
            i += 2;
            continue;
        }
        // $$fórmula$$ (crua)
        if (std.mem.startsWith(u8, rest, "$$")) {
            if (std.mem.find(u8, rest[2..], "$$")) |e| if (e > 0) {
                try flush(&out, a, s[start..i], st);
                try out.append(a, .{ .text = rest[2 .. 2 + e], .kind = .math });
                i += e + 4;
                start = i;
                continue;
            };
        }
        // "__" só na fronteira de palavra (nome__de_variavel não é negrito)
        const under_ok = std.mem.startsWith(u8, rest, "__") and (st.bold or i == 0 or !std.ascii.isAlphanumeric(s[i - 1]));
        if (std.mem.startsWith(u8, rest, "__") and !under_ok) {
            i += 2; // literal: o 2º "_" não pode virar itálico
            continue;
        }
        if (std.mem.startsWith(u8, rest, "**") or under_ok) {
            try flush(&out, a, s[start..i], st);
            st.bold = !st.bold;
            i += 2;
            start = i;
            continue;
        }
        if (std.mem.startsWith(u8, rest, "~~")) {
            try flush(&out, a, s[start..i], st);
            st.strike = !st.strike;
            i += 2;
            start = i;
            continue;
        }
        if (std.mem.startsWith(u8, rest, "||")) {
            try flush(&out, a, s[start..i], st);
            st.spoiler = !st.spoiler;
            i += 2;
            start = i;
            continue;
        }
        if ((rest[0] == '*' or rest[0] == '_') and (st.italic or (rest.len > 1 and rest[1] != ' '))) {
            // "_" só conta como itálico na fronteira de palavra: abrindo, olha
            // o caractere de antes; fechando, o de depois (snake_case fica)
            const before_ok = i == 0 or !std.ascii.isAlphanumeric(s[i - 1]);
            const after_ok = rest.len == 1 or !std.ascii.isAlphanumeric(rest[1]);
            const boundary = rest[0] == '*' or (if (st.italic) after_ok else before_ok);
            if (boundary) {
                try flush(&out, a, s[start..i], st);
                st.italic = !st.italic;
                i += 1;
                start = i;
                continue;
            }
        }
        // <t:SEGUNDOS> / <t:SEGUNDOS:f> (formatos t T d D f F R)
        if (std.mem.startsWith(u8, rest, "<t:")) {
            if (std.mem.findScalar(u8, rest, '>')) |e| {
                const inner = rest[3..e];
                if (timestampRef(inner)) |_| {
                    try flush(&out, a, s[start..i], st);
                    try out.append(a, .{ .text = rest[0 .. e + 1], .kind = .timestamp, .ref = inner });
                    i += e + 1;
                    start = i;
                    continue;
                }
            }
        }
        // <https://…>: link sem prévia
        if (std.mem.startsWith(u8, rest, "<https://") or std.mem.startsWith(u8, rest, "<http://")) {
            if (std.mem.findScalar(u8, rest, '>')) |e| {
                const url = rest[1..e];
                var ok = true;
                for (url) |ch| if (!isUrlChar(ch)) {
                    ok = false;
                };
                if (ok) {
                    try flush(&out, a, s[start..i], st);
                    try out.append(a, .{ .text = url, .kind = .link, .ref = url, .underline = true });
                    i += e + 1;
                    start = i;
                    continue;
                }
            }
        }
        // menções <@id> <#id> <%id>
        if (rest[0] == '<' and rest.len > 3 and (rest[1] == '@' or rest[1] == '#' or rest[1] == '%')) {
            if (std.mem.findScalar(u8, rest, '>')) |e| {
                const id = rest[2..e];
                if (id.len > 0 and id.len <= 32 and allAlnum(id)) {
                    try flush(&out, a, s[start..i], st);
                    try out.append(a, .{ .text = rest[0 .. e + 1], .kind = switch (rest[1]) {
                        '@' => .mention_user,
                        '#' => .mention_channel,
                        else => .mention_role,
                    }, .ref = id });
                    i += e + 1;
                    start = i;
                    continue;
                }
            }
        }
        // :emoji_id:
        if (rest[0] == ':' and rest.len > 2) {
            if (std.mem.findScalarPos(u8, rest, 1, ':')) |e| {
                const id = rest[1..e];
                if (id.len >= 20 and id.len <= 32 and allAlnum(id)) {
                    try flush(&out, a, s[start..i], st);
                    try out.append(a, .{ .text = rest[0 .. e + 1], .kind = .emoji, .ref = id });
                    i += e + 1;
                    start = i;
                    continue;
                }
            }
        }
        // [texto](url)
        if (rest[0] == '[') {
            if (std.mem.findScalar(u8, rest, ']')) |cb| {
                if (cb + 1 < rest.len and rest[cb + 1] == '(') {
                    if (std.mem.findScalarPos(u8, rest, cb + 2, ')')) |cp| {
                        const url = rest[cb + 2 .. cp];
                        if (std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://")) {
                            try flush(&out, a, s[start..i], st);
                            try out.append(a, .{ .text = rest[1..cb], .kind = .link, .ref = url, .underline = true });
                            i += cp + 1;
                            start = i;
                            continue;
                        }
                    }
                }
            }
        }
        // url solta
        if (std.mem.startsWith(u8, rest, "https://") or std.mem.startsWith(u8, rest, "http://")) {
            var e: usize = 0;
            while (e < rest.len and isUrlChar(rest[e])) e += 1;
            while (e > 0 and std.mem.findScalar(u8, ".,;:!?)'", rest[e - 1]) != null) e -= 1;
            try flush(&out, a, s[start..i], st);
            try out.append(a, .{ .text = rest[0..e], .kind = .link, .ref = rest[0..e], .underline = true });
            i += e;
            start = i;
            continue;
        }
        i += 1;
    }
    try flush(&out, a, s[start..], st);
    return out.items;
}

pub const Stamp = struct { secs: i64, fmt: u8 };

/// "1786485600" ou "1786485600:t" → segundos e formato ('f' se não vier).
pub fn timestampRef(ref: []const u8) ?Stamp {
    const colon = std.mem.findScalar(u8, ref, ':');
    const num = if (colon) |c2| ref[0..c2] else ref;
    if (num.len == 0 or num.len > 12) return null;
    const secs = std.fmt.parseInt(i64, num, 10) catch return null;
    var f: u8 = 'f';
    if (colon) |c2| {
        const fs = ref[c2 + 1 ..];
        if (fs.len != 1 or std.mem.findScalar(u8, "tTdDfFR", fs[0]) == null) return null;
        f = fs[0];
    }
    return .{ .secs = secs, .fmt = f };
}

fn allAlnum(s: []const u8) bool {
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch)) return false;
    return true;
}

/// Todas as URLs de um texto (para o comando "abrir link").
pub fn collectLinks(a: std.mem.Allocator, src: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const lines = try parse(a, src);
    for (lines) |l| for (l.spans) |sp| if (sp.kind == .link) try out.append(a, sp.ref);
    return out.items;
}

test "markdown" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = try parse(a, "oi **forte** `x` <@01ABCDEF> veja [aqui](https://evil.example/a) e https://stoat.chat/x.");
    const sp = l[0].spans;
    try std.testing.expect(sp[1].bold);
    try std.testing.expectEqual(SpanKind.code, sp[3].kind);
    try std.testing.expectEqual(SpanKind.mention_user, sp[5].kind);
    try std.testing.expectEqualStrings("01ABCDEF", sp[5].ref);
    try std.testing.expectEqualStrings("evil.example", urlHost(sp[7].ref));
    try std.testing.expectEqualStrings("https://stoat.chat/x", sp[9].ref);
    const code = try parse(a, "```zig\nconst x = 1;\n```\n> citação");
    try std.testing.expect(code[0].code_block);
    try std.testing.expect(code[1].quote);
    try std.testing.expectEqualStrings("evil.example", urlHost("https://user@evil.example:443/x"));
    const links = try collectLinks(a, "a https://x.org b [c](http://y.org)");
    try std.testing.expectEqual(@as(usize, 2), links.len);
}

test "markdown: blocos do Stoat" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bio =
        \\Send me DM
        \\
        \\| Category | Content |
        \\| :------- | -------: |
        \\| Server | https://stt.gg/x |
        \\| 12PM | <t:1786485600:t>  |
        \\depois
    ;
    const l = try parse(a, bio);
    try std.testing.expectEqual(@as(usize, 6), l.len);
    try std.testing.expect(l[2].table != null and l[2].table_header);
    try std.testing.expectEqual(@as(usize, 2), l[2].table.?.cols);
    try std.testing.expectEqual(Align.right, l[2].table.?.aligns[1]);
    try std.testing.expectEqual(l[2].table, l[4].table);
    try std.testing.expectEqual(SpanKind.link, l[3].cells[1][0].kind);
    try std.testing.expectEqual(SpanKind.timestamp, l[4].cells[1][0].kind);
    try std.testing.expectEqual(@as(i64, 1786485600), timestampRef(l[4].cells[1][0].ref).?.secs);
    try std.testing.expectEqual(@as(u8, 't'), timestampRef(l[4].cells[1][0].ref).?.fmt);
    try std.testing.expect(l[5].table == null);

    const m = try parse(a, "Título\n===\n## Sub ##\n- um\n  * dois\n3. três\n---\n> > fundo\n__forte__ <https://a.org> $$x^2$$");
    try std.testing.expect(m[0].heading and m[0].level == 1);
    try std.testing.expect(m[1].heading and m[1].level == 2);
    try std.testing.expectEqualStrings("Sub", m[1].spans[0].text);
    try std.testing.expect(m[2].list == .bullet and m[2].list_depth == 0);
    try std.testing.expect(m[3].list == .bullet and m[3].list_depth == 1);
    try std.testing.expect(m[4].list == .ordered);
    try std.testing.expectEqualStrings("3.", m[4].marker);
    try std.testing.expect(m[5].rule);
    try std.testing.expectEqual(@as(u8, 2), m[6].quote_depth);
    try std.testing.expect(m[7].spans[0].bold);
    try std.testing.expectEqual(SpanKind.link, m[7].spans[2].kind);
    try std.testing.expectEqualStrings("https://a.org", m[7].spans[2].ref);
    try std.testing.expectEqual(SpanKind.math, m[7].spans[4].kind);
    // **negrito** no começo não é lista; <t:abc> não é data
    const n = try parse(a, "**a** b\n<t:abc>");
    try std.testing.expect(n[0].list == .none and n[0].spans[0].bold);
    try std.testing.expectEqual(SpanKind.text, n[1].spans[0].kind);
    try std.testing.expect(timestampRef("1:x") == null);
    const it_ = try parse(a, "_itálico_ e snake_case_aqui");
    try std.testing.expect(it_[0].spans[0].italic);
    try std.testing.expectEqualStrings("itálico", it_[0].spans[0].text);
    try std.testing.expect(!it_[0].spans[1].italic);
    const v = try parse(a, "nome__de__var");
    try std.testing.expectEqual(@as(usize, 1), v[0].spans.len);
}
