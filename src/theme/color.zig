//! Cores RGBA e o parser estrito de cores CSS usado pelos temas.
//! Aceita só formatos conhecidos — qualquer outra coisa é rejeitada
//! (nunca "adivinhamos" uma cor a partir de texto arbitrário).
const std = @import("std");

pub const Color = struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,

    pub const black: Color = .{};
    pub const white: Color = .{ .r = 255, .g = 255, .b = 255 };
    pub const transparent: Color = .{ .a = 0 };

    pub fn rgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b };
    }

    pub fn eql(a: Color, b: Color) bool {
        return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a;
    }

    /// Compõe `top` (com alpha) por cima de `bottom` (opaco).
    pub fn over(top: Color, bottom: Color) Color {
        const a: u32 = top.a;
        const ia: u32 = 255 - a;
        return .{
            .r = @intCast((@as(u32, top.r) * a + @as(u32, bottom.r) * ia) / 255),
            .g = @intCast((@as(u32, top.g) * a + @as(u32, bottom.g) * ia) / 255),
            .b = @intCast((@as(u32, top.b) * a + @as(u32, bottom.b) * ia) / 255),
            .a = 255,
        };
    }

    /// Mistura linear (t em 0..255).
    pub fn mix(a: Color, b: Color, t: u8) Color {
        const tt: u32 = t;
        const it: u32 = 255 - tt;
        return .{
            .r = @intCast((@as(u32, a.r) * it + @as(u32, b.r) * tt) / 255),
            .g = @intCast((@as(u32, a.g) * it + @as(u32, b.g) * tt) / 255),
            .b = @intCast((@as(u32, a.b) * it + @as(u32, b.b) * tt) / 255),
            .a = 255,
        };
    }

    pub fn luminance(c: Color) f32 {
        const lin = struct {
            fn f(v: u8) f32 {
                const x = @as(f32, @floatFromInt(v)) / 255.0;
                return if (x <= 0.03928) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
            }
        }.f;
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
    }

    /// Mesmo critério do Revite (`getContrastingColour`): preto ou branco.
    pub fn contrasting(c: Color) Color {
        return if (c.luminance() > 0.4) black else white;
    }

    /// "#rrggbb" ou "#rrggbbaa" (alpha só quando != 255). Buffer de 9 bytes.
    pub fn toHex(c: Color, buf: *[9]u8) []const u8 {
        const digits = "0123456789abcdef";
        buf[0] = '#';
        const vals = [_]u8{ c.r, c.g, c.b, c.a };
        const n: usize = if (c.a == 255) 3 else 4;
        for (vals[0..n], 0..) |v, i| {
            buf[1 + i * 2] = digits[v >> 4];
            buf[2 + i * 2] = digits[v & 15];
        }
        return buf[0 .. 1 + n * 2];
    }

    // ---- HSL, usado pelos sliders do editor ----
    pub const Hsl = struct { h: f32, s: f32, l: f32 };

    pub fn toHsl(c: Color) Hsl {
        const r = @as(f32, @floatFromInt(c.r)) / 255.0;
        const g = @as(f32, @floatFromInt(c.g)) / 255.0;
        const b = @as(f32, @floatFromInt(c.b)) / 255.0;
        const mx = @max(r, @max(g, b));
        const mn = @min(r, @min(g, b));
        const l = (mx + mn) / 2.0;
        if (mx == mn) return .{ .h = 0, .s = 0, .l = l };
        const d = mx - mn;
        const s = if (l > 0.5) d / (2.0 - mx - mn) else d / (mx + mn);
        var h: f32 = if (mx == r)
            (g - b) / d + (if (g < b) @as(f32, 6) else 0)
        else if (mx == g)
            (b - r) / d + 2
        else
            (r - g) / d + 4;
        h *= 60.0;
        return .{ .h = h, .s = s, .l = l };
    }

    pub fn fromHsl(hsl: Hsl, alpha: u8) Color {
        const h = @mod(hsl.h, 360.0) / 360.0;
        const s = std.math.clamp(hsl.s, 0, 1);
        const l = std.math.clamp(hsl.l, 0, 1);
        if (s == 0) {
            const v: u8 = @intFromFloat(@round(l * 255));
            return .{ .r = v, .g = v, .b = v, .a = alpha };
        }
        const q = if (l < 0.5) l * (1 + s) else l + s - l * s;
        const p = 2 * l - q;
        const hue = struct {
            fn f(pp: f32, qq: f32, t0: f32) f32 {
                var t = t0;
                if (t < 0) t += 1;
                if (t > 1) t -= 1;
                if (t < 1.0 / 6.0) return pp + (qq - pp) * 6 * t;
                if (t < 0.5) return qq;
                if (t < 2.0 / 3.0) return pp + (qq - pp) * (2.0 / 3.0 - t) * 6;
                return pp;
            }
        }.f;
        return .{
            .r = @intFromFloat(@round(hue(p, q, h + 1.0 / 3.0) * 255)),
            .g = @intFromFloat(@round(hue(p, q, h) * 255)),
            .b = @intFromFloat(@round(hue(p, q, h - 1.0 / 3.0) * 255)),
            .a = alpha,
        };
    }
};

pub const ParseError = error{InvalidColor};

fn hexVal(ch: u8) ParseError!u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => error.InvalidColor,
    };
}

fn parseHex(s: []const u8) ParseError!Color {
    const h = s[1..];
    switch (h.len) {
        3, 4 => {
            var v: [4]u8 = .{ 0, 0, 0, 15 };
            for (h, 0..) |ch, i| v[i] = try hexVal(ch);
            return .{ .r = v[0] * 17, .g = v[1] * 17, .b = v[2] * 17, .a = v[3] * 17 };
        },
        6, 8 => {
            var v: [4]u8 = .{ 0, 0, 0, 255 };
            var i: usize = 0;
            while (i < h.len) : (i += 2) v[i / 2] = (try hexVal(h[i])) * 16 + try hexVal(h[i + 1]);
            return .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
        },
        else => return error.InvalidColor,
    }
}

fn parseNumber(s: []const u8, max: f32) ParseError!u8 {
    const t = std.mem.trim(u8, s, " \t");
    if (t.len == 0 or t.len > 16) return error.InvalidColor;
    if (t[t.len - 1] == '%') {
        const v = std.fmt.parseFloat(f32, t[0 .. t.len - 1]) catch return error.InvalidColor;
        return @intFromFloat(@round(std.math.clamp(v, 0, 100) / 100.0 * 255.0));
    }
    const v = std.fmt.parseFloat(f32, t) catch return error.InvalidColor;
    if (std.math.isNan(v)) return error.InvalidColor;
    return @intFromFloat(@round(std.math.clamp(v, 0, max) / max * 255.0));
}

fn parsePercent(s: []const u8) ParseError!f32 {
    const t = std.mem.trimEnd(u8, std.mem.trim(u8, s, " \t"), "%");
    const v = std.fmt.parseFloat(f32, t) catch return error.InvalidColor;
    if (std.math.isNan(v)) return error.InvalidColor;
    return std.math.clamp(v, 0, 100) / 100.0;
}

fn parseFunc(s: []const u8) ParseError!Color {
    const open = std.mem.findScalar(u8, s, '(') orelse return error.InvalidColor;
    if (s[s.len - 1] != ')') return error.InvalidColor;
    const name = std.mem.trim(u8, s[0..open], " ");
    const inner = s[open + 1 .. s.len - 1];
    var parts: [4][]const u8 = undefined;
    var n: usize = 0;
    // aceita "1, 2, 3, .5" e "1 2 3 / .5"
    var it = std.mem.tokenizeAny(u8, inner, ", /");
    while (it.next()) |p| {
        if (n == 4) return error.InvalidColor;
        parts[n] = p;
        n += 1;
    }
    if (n < 3) return error.InvalidColor;
    const is_rgb = std.mem.eql(u8, name, "rgb") or std.mem.eql(u8, name, "rgba");
    const is_hsl = std.mem.eql(u8, name, "hsl") or std.mem.eql(u8, name, "hsla");
    const alpha: u8 = if (n == 4) try parseNumber(parts[3], 1.0) else 255;
    if (is_rgb) {
        return .{
            .r = try parseNumber(parts[0], 255),
            .g = try parseNumber(parts[1], 255),
            .b = try parseNumber(parts[2], 255),
            .a = alpha,
        };
    } else if (is_hsl) {
        const hs = std.mem.trimEnd(u8, parts[0], "deg");
        const h = std.fmt.parseFloat(f32, hs) catch return error.InvalidColor;
        const sv = try parsePercent(parts[1]);
        const lv = try parsePercent(parts[2]);
        return Color.fromHsl(.{ .h = h, .s = sv, .l = lv }, alpha);
    }
    return error.InvalidColor;
}

const named = std.StaticStringMap(Color).initComptime(.{
    .{ "transparent", Color.transparent },
    .{ "black", Color.black },
    .{ "white", Color.white },
    .{ "red", Color.rgb(255, 0, 0) },
    .{ "green", Color.rgb(0, 128, 0) },
    .{ "blue", Color.rgb(0, 0, 255) },
    .{ "yellow", Color.rgb(255, 255, 0) },
    .{ "orange", Color.rgb(255, 165, 0) },
    .{ "purple", Color.rgb(128, 0, 128) },
    .{ "gray", Color.rgb(128, 128, 128) },
    .{ "grey", Color.rgb(128, 128, 128) },
    .{ "cyan", Color.rgb(0, 255, 255) },
    .{ "magenta", Color.rgb(255, 0, 255) },
    .{ "pink", Color.rgb(255, 192, 203) },
});

/// Parser estrito para um único valor de cor CSS.
pub fn parse(input: []const u8) ParseError!Color {
    const s = std.mem.trim(u8, input, " \t\r\n");
    if (s.len == 0 or s.len > 64) return error.InvalidColor;
    if (s[0] == '#') return parseHex(s);
    var lower: [64]u8 = undefined;
    const l = std.ascii.lowerString(&lower, s);
    if (named.get(l)) |c| return c;
    return parseFunc(l);
}

/// Usado só ao importar temas do Revite: valores como
/// `linear-gradient(90deg, #ff0000, #00ff00)` viram a primeira cor
/// encontrada. Devolve null se não houver nenhuma cor reconhecível.
pub fn parseLenient(input: []const u8) ?Color {
    if (parse(input)) |c| return c else |_| {}
    if (input.len > 512) return null;
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        if (input[i] == '#') {
            var j = i + 1;
            while (j < input.len and std.ascii.isHex(input[j])) j += 1;
            if (parse(input[i..j])) |c| return c else |_| {}
        } else if (std.mem.startsWith(u8, input[i..], "rgb") or std.mem.startsWith(u8, input[i..], "hsl")) {
            if (std.mem.findScalarPos(u8, input, i, ')')) |end| {
                if (parse(input[i .. end + 1])) |c| return c else |_| {}
            }
        }
    }
    return null;
}

test "parse hex" {
    const t = std.testing;
    try t.expect((try parse("#FD6671")).eql(Color.rgb(0xfd, 0x66, 0x71)));
    try t.expect((try parse("#FFF")).eql(Color.white));
    try t.expectEqual(@as(u8, 0x80), (try parse("#00000080")).a);
    try t.expectError(error.InvalidColor, parse("#12"));
    try t.expectError(error.InvalidColor, parse("#zzzzzz"));
    try t.expectError(error.InvalidColor, parse("url(javascript:alert(1))"));
}

test "parse rgba e hsl" {
    const t = std.testing;
    const c = try parse("rgba(251, 255, 0, 0.40)");
    try t.expectEqual(@as(u8, 251), c.r);
    try t.expectEqual(@as(u8, 102), c.a);
    try t.expect((try parse("hsl(0, 100%, 50%)")).eql(Color.rgb(255, 0, 0)));
    try t.expect((try parse("transparent")).eql(Color.transparent));
}

test "lenient pega cor de gradiente" {
    const c = parseLenient("linear-gradient(90deg, #ff0000 0%, #00ff00 100%)").?;
    try std.testing.expect(c.eql(Color.rgb(255, 0, 0)));
    try std.testing.expect(parseLenient("var(--accent)") == null);
}

test "hex roundtrip e hsl" {
    var b: [9]u8 = undefined;
    try std.testing.expectEqualStrings("#fd6671", Color.rgb(0xfd, 0x66, 0x71).toHex(&b));
    const c = Color.rgb(12, 200, 99);
    const back = Color.fromHsl(c.toHsl(), 255);
    try std.testing.expect(@abs(@as(i16, back.g) - 200) <= 1);
}
