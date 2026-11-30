//! Markdown mínimo do Stoat → trechos estilizados para a grade.
//! Suporta **negrito**, *itálico*/_itálico_, `código`, ~~riscado~~,
//! ||spoiler||, > citação, ```blocos```, menções <@id>, <#id>, :emoji:,
//! links automáticos e [texto](url). Links mascarados sempre mostram o
//! domínio real ao lado, para evitar links enganosos.
const std = @import("std");

pub const SpanKind = enum { text, code, mention_user, mention_channel, mention_role, emoji, link, spoiler };

pub const Span = struct {
    text: []const u8,
    kind: SpanKind = .text,
    bold: bool = false,
    italic: bool = false,
    strike: bool = false,
    underline: bool = false,
    /// id (menções/emoji) ou url (links)
    ref: []const u8 = "",
};

pub const Line = struct {
    spans: []const Span,
    quote: bool = false,
    code_block: bool = false,
    heading: bool = false,
};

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
    var in_code = false;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "```")) {
            in_code = !in_code;
            // ```lang na abertura: não mostra a linha
            const rest = trimmed[3..];
            if (in_code and rest.len > 0 and std.mem.findScalar(u8, rest, '`') != null) {
                // ```código``` numa linha só
                const inner = std.mem.trimEnd(u8, rest, "`");
                const spans = try a.alloc(Span, 1);
                spans[0] = .{ .text = inner, .kind = .code };
                try lines.append(a, .{ .spans = spans, .code_block = true });
                in_code = false;
            }
            continue;
        }
        if (in_code) {
            const spans = try a.alloc(Span, 1);
            spans[0] = .{ .text = std.mem.trimEnd(u8, raw, "\r"), .kind = .code };
            try lines.append(a, .{ .spans = spans, .code_block = true });
            continue;
        }
        var line = raw;
        var quote = false;
        var heading = false;
        if (std.mem.startsWith(u8, line, "> ")) {
            quote = true;
            line = line[2..];
        } else if (std.mem.eql(u8, line, ">")) {
            quote = true;
            line = "";
        }
        if (std.mem.startsWith(u8, line, "# ") or std.mem.startsWith(u8, line, "## ") or std.mem.startsWith(u8, line, "### ")) {
            heading = true;
            line = std.mem.trimStart(u8, line, "# ");
        }
        try lines.append(a, .{ .spans = try inline_(a, line), .quote = quote, .heading = heading });
    }
    return lines.items;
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
        if (rest[0] == '\\' and rest.len > 1 and std.mem.findScalar(u8, "*_~`|\\<[>:", rest[1]) != null) {
            try flush(&out, a, s[start..i], st);
            start = i + 1;
            i += 2;
            continue;
        }
        if (std.mem.startsWith(u8, rest, "**")) {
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
            // "_" só conta como itálico na fronteira de palavra
            const boundary = rest[0] == '*' or i == 0 or !std.ascii.isAlphanumeric(s[i - 1]);
            if (boundary) {
                try flush(&out, a, s[start..i], st);
                st.italic = !st.italic;
                i += 1;
                start = i;
                continue;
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
