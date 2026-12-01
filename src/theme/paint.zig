//! "Tinta" de nome: cor sólida ou gradiente CSS (`linear-gradient(...)`),
//! como as cores de cargo do Stoat aceitam. O gradiente é amostrado por
//! caractere (t = 0 no primeiro, 1 no último).
//!
//! Parser restrito: só `linear-gradient`/`repeating-linear-gradient` com
//! direção/ângulo opcional e até 8 paradas de cor (hex/rgb/hsl/nome) com
//! posição opcional em %. Qualquer coisa estranha cai na primeira cor
//! reconhecível (parseLenient) ou em null.
const std = @import("std");
const color = @import("color.zig");
const Color = color.Color;

pub const max_stops = 8;

pub const Stop = struct { c: Color, pos: f32 };

pub const Paint = union(enum) {
    solid: Color,
    gradient: struct { stops: [max_stops]Stop, n: u8 },

    /// Cor no ponto t ∈ [0,1].
    pub fn at(p: Paint, t_in: f32) Color {
        switch (p) {
            .solid => |c| return c,
            .gradient => |g| {
                const t = std.math.clamp(t_in, 0, 1);
                const s = g.stops[0..g.n];
                if (t <= s[0].pos) return s[0].c;
                var i: usize = 1;
                while (i < s.len) : (i += 1) {
                    if (t <= s[i].pos) {
                        const span = s[i].pos - s[i - 1].pos;
                        const f = if (span <= 0) 1.0 else (t - s[i - 1].pos) / span;
                        return lerp(s[i - 1].c, s[i].c, f);
                    }
                }
                return s[s.len - 1].c;
            },
        }
    }

    /// Cor "representativa" (para onde só cabe uma cor).
    pub fn first(p: Paint) Color {
        return switch (p) {
            .solid => |c| c,
            .gradient => |g| g.stops[0].c,
        };
    }

    /// Cor do caractere `i` de `n` (n ≥ 1).
    pub fn forChar(p: Paint, i: usize, n: usize) Color {
        if (n <= 1) return p.at(0);
        return p.at(@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1)));
    }
};

fn lerp(a: Color, b: Color, f: f32) Color {
    const m = struct {
        fn ch(x: u8, y: u8, k: f32) u8 {
            const v = @as(f32, @floatFromInt(x)) + (@as(f32, @floatFromInt(y)) - @as(f32, @floatFromInt(x))) * k;
            return @intFromFloat(std.math.clamp(@round(v), 0, 255));
        }
    };
    return .{ .r = m.ch(a.r, b.r, f), .g = m.ch(a.g, b.g, f), .b = m.ch(a.b, b.b, f), .a = m.ch(a.a, b.a, f) };
}

/// Divide por vírgulas de nível 0 (ignora as de dentro de rgb(...)).
fn splitTop(s: []const u8, out: [][]const u8) usize {
    var n: usize = 0;
    var depth: i32 = 0;
    var start: usize = 0;
    for (s, 0..) |ch, i| switch (ch) {
        '(' => depth += 1,
        ')' => depth -= 1,
        ',' => if (depth == 0) {
            if (n == out.len) return n;
            out[n] = std.mem.trim(u8, s[start..i], " \t\n");
            n += 1;
            start = i + 1;
        },
        else => {},
    };
    if (n < out.len) {
        out[n] = std.mem.trim(u8, s[start..], " \t\n");
        n += 1;
    }
    return n;
}

fn isDirection(s: []const u8) bool {
    return std.mem.startsWith(u8, s, "to ") or std.mem.endsWith(u8, s, "deg") or
        std.mem.endsWith(u8, s, "turn") or std.mem.endsWith(u8, s, "rad");
}

/// "#ff0000 30%" → cor + posição (null se não tiver %).
fn parseStop(s: []const u8) ?struct { c: Color, pos: ?f32 } {
    // a cor é tudo até o último espaço fora de parênteses (se o resto for %)
    var cut = s.len;
    var depth: i32 = 0;
    var i: usize = s.len;
    while (i > 0) {
        i -= 1;
        switch (s[i]) {
            ')' => depth += 1,
            '(' => depth -= 1,
            ' ' => if (depth == 0) {
                cut = i;
                break;
            },
            else => {},
        }
    }
    var pos: ?f32 = null;
    if (cut < s.len) {
        const rest = std.mem.trim(u8, s[cut..], " ");
        if (std.mem.endsWith(u8, rest, "%")) {
            pos = (std.fmt.parseFloat(f32, rest[0 .. rest.len - 1]) catch return null) / 100.0;
        } else cut = s.len; // não era posição: a string inteira é a cor
    }
    const c = color.parse(s[0..cut]) catch return null;
    return .{ .c = c, .pos = pos };
}

/// Interpreta o valor de cor de um cargo (sólida ou gradiente).
pub fn parse(input: []const u8) ?Paint {
    if (input.len == 0 or input.len > 512) return null;
    if (color.parse(input)) |c| return .{ .solid = c } else |_| {}
    const s = std.mem.trim(u8, input, " \t\n;");
    var lower: [512]u8 = undefined;
    const l = std.ascii.lowerString(&lower, s);
    const prefixes = [_][]const u8{ "linear-gradient(", "repeating-linear-gradient(" };
    var body: ?[]const u8 = null;
    for (prefixes) |p| if (std.mem.startsWith(u8, l, p) and std.mem.endsWith(u8, l, ")")) {
        body = l[p.len .. l.len - 1];
    };
    const b = body orelse return if (color.parseLenient(input)) |c| .{ .solid = c } else null;
    var parts: [max_stops + 1][]const u8 = undefined;
    const np = splitTop(b, &parts);
    var g: Paint = .{ .gradient = .{ .stops = undefined, .n = 0 } };
    var positions: [max_stops]?f32 = undefined;
    for (parts[0..np], 0..) |part, idx| {
        if (idx == 0 and isDirection(part)) continue; // ângulo/direção: sempre horizontal no nome
        const st = parseStop(part) orelse continue;
        if (g.gradient.n == max_stops) break;
        g.gradient.stops[g.gradient.n] = .{ .c = st.c, .pos = 0 };
        positions[g.gradient.n] = st.pos;
        g.gradient.n += 1;
    }
    const n = g.gradient.n;
    if (n == 0) return if (color.parseLenient(input)) |c| .{ .solid = c } else null;
    if (n == 1) return .{ .solid = g.gradient.stops[0].c };
    // posições faltando: distribui igualmente (como no CSS) e garante ordem crescente
    var k: usize = 0;
    while (k < n) : (k += 1) {
        const def = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n - 1));
        var p = positions[k] orelse def;
        p = std.math.clamp(p, 0, 1);
        if (k > 0 and p < g.gradient.stops[k - 1].pos) p = g.gradient.stops[k - 1].pos;
        g.gradient.stops[k].pos = p;
    }
    return g;
}

const testing = std.testing;

test "cor sólida e gradiente" {
    try testing.expect(parse("#ff0000").?.first().eql(Color.rgb(255, 0, 0)));
    const g = parse("linear-gradient(90deg, #ff0000, #0000ff)").?;
    try testing.expect(g == .gradient);
    try testing.expect(g.at(0).eql(Color.rgb(255, 0, 0)));
    try testing.expect(g.at(1).eql(Color.rgb(0, 0, 255)));
    const mid = g.at(0.5);
    try testing.expectEqual(@as(u8, 128), mid.r);
    try testing.expectEqual(@as(u8, 128), mid.b);
}

test "gradiente com posições, rgb() e direção" {
    const g = parse("Linear-Gradient(to right, rgb(255, 0, 0) 0%, #00ff00 25%, blue 100%)").?;
    try testing.expectEqual(@as(u8, 3), g.gradient.n);
    try testing.expect(g.at(0.25).eql(Color.rgb(0, 255, 0)));
    try testing.expect(g.forChar(0, 5).eql(Color.rgb(255, 0, 0)));
    try testing.expect(g.forChar(4, 5).eql(Color.rgb(0, 0, 255)));
    // posições fora de ordem não quebram
    const h = parse("linear-gradient(#fff 80%, #000 20%)").?;
    try testing.expect(h.gradient.stops[1].pos >= h.gradient.stops[0].pos);
}

test "entradas estranhas" {
    try testing.expect(parse("") == null);
    try testing.expect(parse("var(--x)") == null);
    try testing.expect(parse("linear-gradient(") == null);
    try testing.expect(parse("linear-gradient(90deg)") == null);
    try testing.expect(parse("linear-gradient(90deg, #f00)").? == .solid);
    // radial: cai na primeira cor
    try testing.expect(parse("radial-gradient(circle, #00ff00, #000)").?.first().eql(Color.rgb(0, 255, 0)));
    // muitas paradas: só as 8 primeiras
    const many = parse("linear-gradient(#000,#111,#222,#333,#444,#555,#666,#777,#888,#999)").?;
    try testing.expectEqual(@as(u8, max_stops), many.gradient.n);
    var big: [600]u8 = @splat('a');
    try testing.expect(parse(&big) == null);
}
