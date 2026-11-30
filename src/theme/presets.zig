//! Presets embutidos. Os dois primeiros são exatamente os temas do Revite;
//! os demais são paletas populares de terminal adaptadas.
const std = @import("std");
const theme = @import("theme.zig");
const color = @import("color.zig");
const Theme = theme.Theme;
const Color = color.Color;

fn hex(comptime s: []const u8) Color {
    return color.parse(s) catch @compileError("cor inválida: " ++ s);
}

/// Paleta compacta usada para montar os presets de terminal.
const Pal = struct {
    name: []const u8,
    light: bool = false,
    bg0: Color, // lista de servidores (mais escuro)
    bg1: Color, // listas / painéis laterais
    bg2: Color, // área do chat
    bg3: Color, // cabeçalhos, input, blocos
    fg: Color,
    fg2: Color,
    fg3: Color, // texto apagado
    accent: Color,
    red: Color,
    yellow: Color,
    green: Color,
    blue: Color,
    purple: Color,
    border: ?Color = null,
    border_style: theme.BorderStyle = .rounded,
    prompt: []const u8 = "❯",
};

fn fromPal(p: Pal) Theme {
    var t: Theme = .{};
    t.name.set(p.name);
    t.author.set("toca");
    t.light = p.light;
    const r = &t.revite;
    r.set(.accent, p.accent);
    r.set(.background, p.bg0);
    r.set(.foreground, p.fg);
    r.set(.block, p.bg3);
    r.set(.message_box, p.bg3);
    r.set(.mention, .{ .r = p.yellow.r, .g = p.yellow.g, .b = p.yellow.b, .a = 28 });
    r.set(.success, p.green);
    r.set(.warning, p.yellow);
    r.set(.@"error", p.red);
    r.set(.hover, .{ .r = p.fg.r, .g = p.fg.g, .b = p.fg.b, .a = 14 });
    r.set(.scrollbar_thumb, p.accent);
    r.set(.scrollbar_track, Color.transparent);
    r.set(.primary_background, p.bg2);
    r.set(.primary_header, p.bg3);
    r.set(.secondary_background, p.bg1);
    r.set(.secondary_foreground, p.fg2);
    r.set(.secondary_header, p.bg1);
    r.set(.tertiary_background, p.bg3);
    r.set(.tertiary_foreground, p.fg3);
    r.set(.tooltip, p.bg0);
    r.set(.status_online, p.green);
    r.set(.status_away, p.yellow);
    r.set(.status_focus, p.blue);
    r.set(.status_busy, p.red);
    r.set(.status_streaming, p.purple);
    r.set(.status_invisible, p.fg3);
    if (p.border) |b| t.tui.set(.border, b);
    t.border = p.border_style;
    t.glyphs.getPtr(.prompt).set(p.prompt);
    return t;
}

/// Os temas oficiais do Revite, no formato JSON do próprio Revite
/// (passam pelo mesmo importador usado para arquivos do usuário).
pub const revite_dark_json =
    \\{"accent":"#FD6671","background":"#191919","foreground":"#F6F6F6","block":"#2D2D2D",
    \\"message-box":"#363636","mention":"rgba(251, 255, 0, 0.06)","success":"#65E572",
    \\"warning":"#FAA352","tooltip":"#000000","error":"#ED4245","hover":"rgba(0, 0, 0, 0.1)",
    \\"scrollbar-thumb":"#CA525A","scrollbar-track":"transparent","primary-background":"#242424",
    \\"primary-header":"#363636","secondary-background":"#1E1E1E","secondary-foreground":"#C8C8C8",
    \\"secondary-header":"#2D2D2D","tertiary-background":"#4D4D4D","tertiary-foreground":"#848484",
    \\"status-online":"#3ABF7E","status-away":"#F39F00","status-focus":"#4799F0","status-busy":"#F84848",
    \\"status-streaming":"#977EFF","status-invisible":"#A5A5A5","light":false}
;
pub const revite_light_json =
    \\{"accent":"#FD6671","background":"#F6F6F6","foreground":"#000000","block":"#414141",
    \\"message-box":"#F1F1F1","mention":"rgba(251, 255, 0, 0.40)","success":"#65E572",
    \\"warning":"#FAA352","tooltip":"#FFF","error":"#ED4245","hover":"rgba(0, 0, 0, 0.2)",
    \\"scrollbar-thumb":"#CA525A","scrollbar-track":"transparent","primary-background":"#FFFFFF",
    \\"primary-header":"#F1F1F1","secondary-background":"#F1F1F1","secondary-foreground":"#1f1f1f",
    \\"secondary-header":"#F1F1F1","tertiary-background":"#4D4D4D","tertiary-foreground":"#3a3a3a",
    \\"status-online":"#3ABF7E","status-away":"#F39F00","status-focus":"#4799F0","status-busy":"#F84848",
    \\"status-streaming":"#977EFF","status-invisible":"#A5A5A5","light":true}
;

const pals = blk: {
    @setEvalBranchQuota(100_000);
    break :blk [_]Pal{
    .{
        .name = "Opencode",
        .bg0 = hex("#0a0a0a"),
        .bg1 = hex("#0f0f0f"),
        .bg2 = hex("#0a0a0a"),
        .bg3 = hex("#1e1e1e"),
        .fg = hex("#eeeeee"),
        .fg2 = hex("#c8c8c8"),
        .fg3 = hex("#808080"),
        .accent = hex("#fab283"),
        .red = hex("#e06c75"),
        .yellow = hex("#f5a742"),
        .green = hex("#7fd88f"),
        .blue = hex("#5c9cf5"),
        .purple = hex("#9d7cd8"),
        .border = hex("#484848"),
        .border_style = .single,
        .prompt = "▌",
    },
    .{
        .name = "Tokyo Night",
        .bg0 = hex("#16161e"),
        .bg1 = hex("#16161e"),
        .bg2 = hex("#1a1b26"),
        .bg3 = hex("#292e42"),
        .fg = hex("#c0caf5"),
        .fg2 = hex("#a9b1d6"),
        .fg3 = hex("#565f89"),
        .accent = hex("#7aa2f7"),
        .red = hex("#f7768e"),
        .yellow = hex("#e0af68"),
        .green = hex("#9ece6a"),
        .blue = hex("#7dcfff"),
        .purple = hex("#bb9af7"),
        .border = hex("#3b4261"),
    },
    .{
        .name = "Catppuccin Mocha",
        .bg0 = hex("#11111b"),
        .bg1 = hex("#181825"),
        .bg2 = hex("#1e1e2e"),
        .bg3 = hex("#313244"),
        .fg = hex("#cdd6f4"),
        .fg2 = hex("#bac2de"),
        .fg3 = hex("#6c7086"),
        .accent = hex("#cba6f7"),
        .red = hex("#f38ba8"),
        .yellow = hex("#f9e2af"),
        .green = hex("#a6e3a1"),
        .blue = hex("#89b4fa"),
        .purple = hex("#b4befe"),
        .border = hex("#45475a"),
    },
    .{
        .name = "Gruvbox",
        .bg0 = hex("#1d2021"),
        .bg1 = hex("#1d2021"),
        .bg2 = hex("#282828"),
        .bg3 = hex("#3c3836"),
        .fg = hex("#ebdbb2"),
        .fg2 = hex("#d5c4a1"),
        .fg3 = hex("#928374"),
        .accent = hex("#fe8019"),
        .red = hex("#fb4934"),
        .yellow = hex("#fabd2f"),
        .green = hex("#b8bb26"),
        .blue = hex("#83a598"),
        .purple = hex("#d3869b"),
        .border = hex("#504945"),
        .border_style = .single,
    },
    .{
        .name = "Nord",
        .bg0 = hex("#2e3440"),
        .bg1 = hex("#2e3440"),
        .bg2 = hex("#3b4252"),
        .bg3 = hex("#434c5e"),
        .fg = hex("#eceff4"),
        .fg2 = hex("#d8dee9"),
        .fg3 = hex("#7b88a1"),
        .accent = hex("#88c0d0"),
        .red = hex("#bf616a"),
        .yellow = hex("#ebcb8b"),
        .green = hex("#a3be8c"),
        .blue = hex("#81a1c1"),
        .purple = hex("#b48ead"),
        .border = hex("#4c566a"),
    },
    .{
        .name = "Arasaka",
        .bg0 = hex("#070708"),
        .bg1 = hex("#0b0b0d"),
        .bg2 = hex("#0e0e11"),
        .bg3 = hex("#1a0a0e"),
        .fg = hex("#ece8e1"),
        .fg2 = hex("#bdb6ad"),
        .fg3 = hex("#6b6670"),
        .accent = hex("#ff1f3d"),
        .red = hex("#ff1f3d"),
        .yellow = hex("#ffb000"),
        .green = hex("#3cffa0"),
        .blue = hex("#00e5ff"),
        .purple = hex("#b026ff"),
        .border = hex("#4a0d18"),
        .border_style = .heavy,
        .prompt = "▶",
    },
    .{
        .name = "Phosphor",
        .bg0 = hex("#030803"),
        .bg1 = hex("#040a04"),
        .bg2 = hex("#050c05"),
        .bg3 = hex("#0b1a0b"),
        .fg = hex("#33ff66"),
        .fg2 = hex("#29cc52"),
        .fg3 = hex("#1a7a33"),
        .accent = hex("#66ff99"),
        .red = hex("#ff5555"),
        .yellow = hex("#ccff33"),
        .green = hex("#33ff66"),
        .blue = hex("#33ffcc"),
        .purple = hex("#99ff66"),
        .border = hex("#145c26"),
        .border_style = .ascii,
        .prompt = ">",
    },
};
};

pub const Preset = struct { name: []const u8, theme: Theme };

/// Monta a lista de presets embutidos (chamado uma vez no início).
pub fn builtin(gpa: std.mem.Allocator) ![pals.len + 2]Preset {
    var out: [pals.len + 2]Preset = undefined;
    const base: Theme = .{};
    var dark = (try Theme.importJson(gpa, revite_dark_json, &base)).theme;
    dark.name.set("Revite Dark");
    dark.author.set("Revolt/Stoat");
    var light = (try Theme.importJson(gpa, revite_light_json, &base)).theme;
    light.name.set("Revite Light");
    light.author.set("Revolt/Stoat");
    out[0] = .{ .name = "Revite Dark", .theme = dark };
    out[1] = .{ .name = "Revite Light", .theme = light };
    for (pals, 0..) |p, i| out[i + 2] = .{ .name = p.name, .theme = fromPal(p) };
    return out;
}

/// Tema padrão na primeira execução.
pub fn defaultTheme(gpa: std.mem.Allocator) Theme {
    const all = builtin(gpa) catch return .{};
    return all[2].theme; // Opencode
}

test "presets carregam sem chaves ignoradas" {
    const base: Theme = .{};
    const r = try Theme.importJson(std.testing.allocator, revite_dark_json, &base);
    try std.testing.expectEqual(@as(u32, 0), r.skipped);
    const all = try builtin(std.testing.allocator);
    try std.testing.expectEqualStrings("Arasaka", all[7].name);
}
