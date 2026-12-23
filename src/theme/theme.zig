//! Modelo de tema do toca.
//!
//! Um tema tem duas camadas:
//!  * 26 cores gerais, com os nomes do formato de tema do Revite (para importar
//!    e exportar nesse formato);
//!  * extras de TUI (cores de borda/seleção/etc., estilo de borda, glifos,
//!    layout e fonte).
//!
//! Toda a desserialização é estrita: só chaves conhecidas, cores validadas,
//! textos com tamanho limitado e o arquivo inteiro com tamanho máximo.
const std = @import("std");
const i18n = @import("../i18n.zig");
const color = @import("color.zig");
pub const Color = color.Color;

pub const max_file_size = 256 * 1024;

/// String de tamanho fixo (sem alocação, nunca estoura).
pub fn Str(comptime cap: usize) type {
    return struct {
        buf: [cap]u8 = undefined,
        len: u16 = 0,

        const Self = @This();
        pub const capacity = cap;

        pub fn init(s: []const u8) Self {
            var r: Self = .{};
            r.set(s);
            return r;
        }
        /// Copia truncando em fronteira UTF-8 válida.
        pub fn set(self: *Self, s: []const u8) void {
            var n = @min(s.len, cap);
            while (n > 0 and n < s.len and (s[n] & 0xC0) == 0x80) n -= 1;
            @memcpy(self.buf[0..n], s[0..n]);
            self.len = @intCast(n);
        }
        pub fn slice(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }
    };
}

// ---------------------------------------------------------------- variáveis

pub const ReviteVar = enum {
    accent,
    background,
    foreground,
    block,
    message_box,
    mention,
    success,
    warning,
    @"error",
    hover,
    scrollbar_thumb,
    scrollbar_track,
    primary_background,
    primary_header,
    secondary_background,
    secondary_foreground,
    secondary_header,
    tertiary_background,
    tertiary_foreground,
    tooltip,
    status_online,
    status_away,
    status_focus,
    status_busy,
    status_streaming,
    status_invisible,

    /// Nome usado no JSON (com hífen).
    pub fn key(v: ReviteVar) []const u8 {
        return switch (v) {
            inline else => |t| comptime dash(@tagName(t)),
        };
    }
    pub fn label(v: ReviteVar) []const u8 {
        return switch (v) {
            .accent => i18n.tr("Destaque"),
            .background => i18n.tr("Fundo (lista de servidores)"),
            .foreground => i18n.tr("Texto principal"),
            .block => i18n.tr("Blocos de código"),
            .message_box => i18n.tr("Caixa de mensagem"),
            .mention => i18n.tr("Menção (realce)"),
            .success => i18n.tr("Sucesso"),
            .warning => i18n.tr("Aviso"),
            .@"error" => i18n.tr("Erro"),
            .hover => i18n.tr("Hover / linha selecionada"),
            .scrollbar_thumb => i18n.tr("Barra de rolagem (cursor)"),
            .scrollbar_track => i18n.tr("Barra de rolagem (trilho)"),
            .primary_background => i18n.tr("Fundo do chat"),
            .primary_header => i18n.tr("Cabeçalho do chat"),
            .secondary_background => i18n.tr("Fundo das listas"),
            .secondary_foreground => i18n.tr("Texto secundário"),
            .secondary_header => i18n.tr("Cabeçalho das listas"),
            .tertiary_background => i18n.tr("Fundo terciário"),
            .tertiary_foreground => i18n.tr("Texto terciário"),
            .tooltip => i18n.tr("Dica (tooltip)"),
            .status_online => i18n.tr("Status: online"),
            .status_away => i18n.tr("Status: ausente"),
            .status_focus => i18n.tr("Status: foco"),
            .status_busy => i18n.tr("Status: ocupado"),
            .status_streaming => i18n.tr("Status: transmitindo"),
            .status_invisible => i18n.tr("Status: invisível"),
        };
    }
};

/// Cores extras específicas do visual TUI. `null` = derivada das cores gerais.
pub const TuiVar = enum {
    border,
    border_focus,
    title,
    selection_bg,
    selection_fg,
    timestamp,
    link,
    code_fg,
    quote,
    input_bg,
    statusbar_bg,
    statusbar_fg,
    mode_normal,
    mode_insert,
    unread,
    cursor,

    pub fn key(v: TuiVar) []const u8 {
        return switch (v) {
            inline else => |t| comptime dash(@tagName(t)),
        };
    }
    pub fn label(v: TuiVar) []const u8 {
        return switch (v) {
            .border => i18n.tr("Borda"),
            .border_focus => i18n.tr("Borda em foco"),
            .title => i18n.tr("Títulos dos painéis"),
            .selection_bg => i18n.tr("Seleção (fundo)"),
            .selection_fg => i18n.tr("Seleção (texto)"),
            .timestamp => i18n.tr("Horário"),
            .link => i18n.tr("Links"),
            .code_fg => i18n.tr("Código (texto)"),
            .quote => i18n.tr("Citação"),
            .input_bg => i18n.tr("Fundo do input"),
            .statusbar_bg => i18n.tr("Barra de status (fundo)"),
            .statusbar_fg => i18n.tr("Barra de status (texto)"),
            .mode_normal => i18n.tr("Indicador modo NORMAL"),
            .mode_insert => i18n.tr("Indicador modo INSERT"),
            .unread => i18n.tr("Não lido"),
            .cursor => i18n.tr("Cursor"),
        };
    }
};

fn dash(comptime s: []const u8) []const u8 {
    comptime {
        var out: [s.len]u8 = undefined;
        for (s, 0..) |ch, i| out[i] = if (ch == '_') '-' else ch;
        const final = out;
        return &final;
    }
}

pub const BorderStyle = enum {
    single,
    rounded,
    double,
    heavy,
    ascii,
    dashed,
    none,

    pub const Chars = struct { h: u21, v: u21, tl: u21, tr: u21, bl: u21, br: u21, lt: u21, rt: u21 };
    pub fn chars(b: BorderStyle) Chars {
        return switch (b) {
            .single => .{ .h = '─', .v = '│', .tl = '┌', .tr = '┐', .bl = '└', .br = '┘', .lt = '├', .rt = '┤' },
            .rounded => .{ .h = '─', .v = '│', .tl = '╭', .tr = '╮', .bl = '╰', .br = '╯', .lt = '├', .rt = '┤' },
            .double => .{ .h = '═', .v = '║', .tl = '╔', .tr = '╗', .bl = '╚', .br = '╝', .lt = '╠', .rt = '╣' },
            .heavy => .{ .h = '━', .v = '┃', .tl = '┏', .tr = '┓', .bl = '┗', .br = '┛', .lt = '┣', .rt = '┫' },
            .ascii => .{ .h = '-', .v = '|', .tl = '+', .tr = '+', .bl = '+', .br = '+', .lt = '+', .rt = '+' },
            .dashed => .{ .h = '┄', .v = '┆', .tl = '┌', .tr = '┐', .bl = '└', .br = '┘', .lt = '├', .rt = '┤' },
            .none => .{ .h = ' ', .v = ' ', .tl = ' ', .tr = ' ', .bl = ' ', .br = ' ', .lt = ' ', .rt = ' ' },
        };
    }
};

pub const Glyph = enum {
    prompt,
    channel_text,
    channel_voice,
    channel_dm,
    channel_group,
    saved_notes,
    home,
    status_online,
    status_away,
    status_busy,
    status_focus,
    status_invisible,
    unread,
    mention_badge,
    reply,
    edited,
    attachment,
    voice_speaking,
    voice_muted,
    voice_deafened,
    selected,
    scroll_thumb,
    scroll_track,
    typing,

    pub fn key(v: Glyph) []const u8 {
        return switch (v) {
            inline else => |t| comptime dash(@tagName(t)),
        };
    }
    pub fn default(v: Glyph) []const u8 {
        return switch (v) {
            .prompt => "❯",
            .channel_text => "#",
            .channel_voice => "♪",
            .channel_dm => "@",
            .channel_group => "◇",
            .saved_notes => "✎",
            .home => "⌂",
            .status_online => "●",
            .status_away => "◐",
            .status_busy => "⊘",
            .status_focus => "◆",
            .status_invisible => "○",
            .unread => "•",
            .mention_badge => "@",
            .reply => "↳",
            .edited => "(editado)",
            .attachment => "⎘",
            .voice_speaking => "◉",
            .voice_muted => "×",
            .voice_deafened => "∅",
            .selected => "▌",
            .scroll_thumb => "┃",
            .scroll_track => "│",
            .typing => "…",
        };
    }
};

pub const Density = enum { compact, cozy };
pub const TimeFormat = enum { h24, h12, off };
pub const CursorStyle = enum { block, bar, underline };

pub const Layout = struct {
    server_width: u8 = 18,
    channel_width: u8 = 24,
    member_width: u8 = 24,
    show_servers: bool = true,
    show_channels: bool = true,
    show_members: bool = true,
    density: Density = .cozy,
    timestamp: TimeFormat = .h24,
    show_seconds: bool = false,
    group_messages: bool = true,
    gap: u8 = 0,
    padding: u8 = 1,
    panel_titles: bool = true,
    statusbar: bool = true,
    scrollbar: bool = true,
    /// Opacidade da janela em %.
    opacity: u8 = 100,
    cursor: CursorStyle = .bar,
    cursor_blink: bool = true,
    show_blocked: bool = false,
    role_colors: bool = true,
    bold_names: bool = true,
    /// avatares (2×1 células) nas mensagens e na lista de membros
    show_avatars: bool = true,
    /// altura máxima (linhas) de uma imagem anexada mostrada no chat
    image_max_rows: u8 = 12,

    pub const Field = enum {
        server_width,
        channel_width,
        member_width,
        show_servers,
        show_channels,
        show_members,
        density,
        timestamp,
        show_seconds,
        group_messages,
        gap,
        padding,
        panel_titles,
        statusbar,
        scrollbar,
        opacity,
        cursor,
        cursor_blink,
        show_blocked,
        role_colors,
        bold_names,
        show_avatars,
        image_max_rows,
    };
    pub fn fieldLabel(f: Field) []const u8 {
        return switch (f) {
            .server_width => i18n.tr("Largura: servidores"),
            .channel_width => i18n.tr("Largura: canais"),
            .member_width => i18n.tr("Largura: membros"),
            .show_servers => i18n.tr("Mostrar servidores"),
            .show_channels => i18n.tr("Mostrar canais"),
            .show_members => i18n.tr("Mostrar membros"),
            .density => i18n.tr("Densidade das mensagens"),
            .timestamp => i18n.tr("Formato do horário"),
            .show_seconds => i18n.tr("Mostrar segundos"),
            .group_messages => i18n.tr("Agrupar mensagens seguidas"),
            .gap => i18n.tr("Espaço entre painéis"),
            .padding => i18n.tr("Margem interna"),
            .panel_titles => i18n.tr("Títulos nos painéis"),
            .statusbar => i18n.tr("Barra de status"),
            .scrollbar => i18n.tr("Barra de rolagem"),
            .opacity => i18n.tr("Opacidade da janela (%)"),
            .cursor => i18n.tr("Estilo do cursor"),
            .cursor_blink => i18n.tr("Cursor piscando"),
            .show_blocked => i18n.tr("Mostrar msgs de bloqueados"),
            .role_colors => i18n.tr("Cores de cargo nos nomes"),
            .bold_names => i18n.tr("Nomes em negrito"),
            .show_avatars => i18n.tr("Mostrar avatares"),
            .image_max_rows => i18n.tr("Altura máx. de imagens (linhas)"),
        };
    }
    const limits = struct {
        fn range(f: Field) [2]u8 {
            return switch (f) {
                .server_width => .{ 8, 40 },
                .channel_width => .{ 12, 48 },
                .member_width => .{ 12, 48 },
                .gap => .{ 0, 2 },
                .padding => .{ 0, 4 },
                .opacity => .{ 30, 100 },
                .image_max_rows => .{ 3, 40 },
                else => .{ 0, 255 },
            };
        }
    };
    pub fn range(f: Field) [2]u8 {
        return limits.range(f);
    }
};

pub const Font = struct {
    /// Nome para o fontconfig ("JetBrainsMono Nerd Font", "monospace", ...)
    family: Str(96) = Str(96).init("monospace"),
    size: u8 = 15,
    /// Altura da linha em % do tamanho da fonte.
    line_height: u8 = 120,
};

// ---------------------------------------------------------------- tema

pub const Theme = struct {
    name: Str(48) = Str(48).init("Sem nome"),
    author: Str(48) = .{},
    light: bool = false,
    revite: std.EnumArray(ReviteVar, Color) = .initFill(Color.black),
    tui: std.EnumArray(TuiVar, ?Color) = .initFill(null),
    font: Font = .{},
    border: BorderStyle = .rounded,
    glyphs: std.EnumArray(Glyph, Str(16)) = blk: {
        var g: std.EnumArray(Glyph, Str(16)) = undefined;
        for (std.enums.values(Glyph)) |k| g.set(k, Str(16).init(k.default()));
        break :blk g;
    },
    layout: Layout = .{},

    pub fn get(t: *const Theme, v: ReviteVar) Color {
        return t.revite.get(v);
    }
    pub fn glyph(t: *const Theme, g: Glyph) []const u8 {
        return t.glyphs.getPtrConst(g).slice();
    }

    /// Resolve uma cor TUI (explícita ou derivada).
    pub fn tuiColor(t: *const Theme, v: TuiVar) Color {
        if (t.tui.get(v)) |c| return c;
        return t.derived(v);
    }

    pub fn derived(t: *const Theme, v: TuiVar) Color {
        const r = &t.revite;
        const bg = r.get(.primary_background);
        return switch (v) {
            .border => bg.mix(r.get(.tertiary_foreground), 110),
            .border_focus => r.get(.accent),
            .title => r.get(.foreground),
            .selection_bg => bg.mix(r.get(.accent), 50),
            .selection_fg => r.get(.foreground),
            .timestamp => r.get(.tertiary_foreground),
            .link => r.get(.status_focus),
            .code_fg => r.get(.secondary_foreground),
            .quote => r.get(.tertiary_foreground),
            .input_bg => r.get(.message_box).over(bg),
            .statusbar_bg => r.get(.secondary_header).over(r.get(.background)),
            .statusbar_fg => r.get(.secondary_foreground),
            .mode_normal => r.get(.accent),
            .mode_insert => r.get(.success),
            .unread => r.get(.foreground),
            .cursor => r.get(.accent),
        };
    }

    // ------------------------------------------------------------ JSON

    pub const ImportResult = struct {
        theme: Theme,
        /// Quantas chaves foram ignoradas (desconhecidas ou inválidas).
        skipped: u32 = 0,
        /// Era um tema do Revite (formato plano).
        from_revite: bool = false,
        /// O tema do Revite tinha CSS personalizado (não suportado).
        had_css: bool = false,
    };

    pub const ImportError = error{ TooLarge, InvalidJson, NotAnObject, OutOfMemory };

    /// Importa um tema toca **ou** Revite. Campos ausentes ficam com o valor de `base`.
    pub fn importJson(gpa: std.mem.Allocator, data: []const u8, base: *const Theme) ImportError!ImportResult {
        if (data.len > max_file_size) return error.TooLarge;
        var parsed = std.json.parseFromSlice(std.json.Value, gpa, data, .{
            .duplicate_field_behavior = .use_last,
        }) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidJson,
        };
        defer parsed.deinit();
        const root = switch (parsed.value) {
            .object => |o| o,
            else => return error.NotAnObject,
        };
        var res: ImportResult = .{ .theme = base.* };
        const is_toca = if (root.get("format")) |f| (f == .string and std.mem.eql(u8, f.string, "toca-theme")) else false;
        if (is_toca) {
            importToca(&res, root);
        } else {
            res.from_revite = true;
            importRevite(&res, root);
        }
        return res;
    }

    fn importRevite(res: *ImportResult, root: std.json.ObjectMap) void {
        var it = root.iterator();
        while (it.next()) |e| {
            const k = e.key_ptr.*;
            const v = e.value_ptr.*;
            if (std.mem.eql(u8, k, "light")) {
                if (v == .bool) res.theme.light = v.bool else res.skipped += 1;
            } else if (std.mem.eql(u8, k, "monospaceFont")) {
                if (v == .string) res.theme.font.family.set(v.string) else res.skipped += 1;
            } else if (std.mem.eql(u8, k, "css")) {
                if (v == .string and std.mem.trim(u8, v.string, " \n\t\r").len > 0) res.had_css = true;
            } else if (std.mem.eql(u8, k, "font") or std.mem.eql(u8, k, "min-opacity")) {
                // fonte proporcional da UI web — não se aplica a uma grade monoespaçada
            } else if (std.meta.stringToEnum(ReviteVar, undash(k))) |rv| {
                if (v == .string) {
                    if (color.parseLenient(v.string)) |c| res.theme.revite.set(rv, c) else res.skipped += 1;
                } else res.skipped += 1;
            } else res.skipped += 1;
        }
    }

    fn importToca(res: *ImportResult, root: std.json.ObjectMap) void {
        const t = &res.theme;
        if (str(root, "name")) |s| t.name.set(s);
        if (str(root, "author")) |s| t.author.set(s);
        if (root.get("light")) |v| if (v == .bool) {
            t.light = v.bool;
        };
        if (obj(root, "colors")) |cols| {
            var it = cols.iterator();
            while (it.next()) |e| {
                const k = undash(e.key_ptr.*);
                const v = e.value_ptr.*;
                const s = if (v == .string) v.string else {
                    if (v == .null) {
                        if (std.meta.stringToEnum(TuiVar, k)) |tv| t.tui.set(tv, null);
                    } else res.skipped += 1;
                    continue;
                };
                const c = color.parse(s) catch {
                    res.skipped += 1;
                    continue;
                };
                if (std.meta.stringToEnum(ReviteVar, k)) |rv| {
                    t.revite.set(rv, c);
                } else if (std.meta.stringToEnum(TuiVar, k)) |tv| {
                    t.tui.set(tv, c);
                } else res.skipped += 1;
            }
        }
        if (str(root, "border")) |s| {
            if (std.meta.stringToEnum(BorderStyle, s)) |b| t.border = b else res.skipped += 1;
        }
        if (obj(root, "font")) |f| {
            if (str(f, "family")) |s| t.font.family.set(s);
            if (int(f, "size")) |n| t.font.size = @intCast(std.math.clamp(n, 8, 48));
            if (int(f, "line_height")) |n| t.font.line_height = @intCast(std.math.clamp(n, 90, 200));
        }
        if (obj(root, "glyphs")) |g| {
            var it = g.iterator();
            while (it.next()) |e| {
                const gk = std.meta.stringToEnum(Glyph, undash(e.key_ptr.*)) orelse {
                    res.skipped += 1;
                    continue;
                };
                const v = e.value_ptr.*;
                if (v != .string or !safeGlyph(v.string)) {
                    res.skipped += 1;
                    continue;
                }
                t.glyphs.getPtr(gk).set(v.string);
            }
        }
        if (obj(root, "layout")) |l| {
            var it = l.iterator();
            while (it.next()) |e| {
                const f = std.meta.stringToEnum(Layout.Field, undash(e.key_ptr.*)) orelse {
                    res.skipped += 1;
                    continue;
                };
                if (!setLayoutField(&t.layout, f, e.value_ptr.*)) res.skipped += 1;
            }
        }
    }

    /// Exporta no formato completo do toca.
    pub fn exportToca(t: *const Theme, gpa: std.mem.Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(gpa);
        errdefer aw.deinit();
        var s: std.json.Stringify = .{ .writer = &aw.writer, .options = .{ .whitespace = .indent_2 } };
        var hb: [9]u8 = undefined;
        try s.beginObject();
        try s.objectField("format");
        try s.write("toca-theme");
        try s.objectField("version");
        try s.write(@as(u32, 1));
        try s.objectField("name");
        try s.write(t.name.slice());
        try s.objectField("author");
        try s.write(t.author.slice());
        try s.objectField("light");
        try s.write(t.light);
        try s.objectField("colors");
        try s.beginObject();
        for (std.enums.values(ReviteVar)) |v| {
            try s.objectField(v.key());
            try s.write(t.revite.get(v).toHex(&hb));
        }
        for (std.enums.values(TuiVar)) |v| {
            try s.objectField(v.key());
            if (t.tui.get(v)) |c| try s.write(c.toHex(&hb)) else try s.write(null);
        }
        try s.endObject();
        try s.objectField("border");
        try s.write(@tagName(t.border));
        try s.objectField("font");
        try s.beginObject();
        try s.objectField("family");
        try s.write(t.font.family.slice());
        try s.objectField("size");
        try s.write(t.font.size);
        try s.objectField("line_height");
        try s.write(t.font.line_height);
        try s.endObject();
        try s.objectField("glyphs");
        try s.beginObject();
        for (std.enums.values(Glyph)) |g| {
            try s.objectField(g.key());
            try s.write(t.glyph(g));
        }
        try s.endObject();
        try s.objectField("layout");
        try s.beginObject();
        inline for (comptime std.enums.values(Layout.Field)) |fld| {
            try s.objectField(comptime dash(@tagName(fld)));
            const val = @field(t.layout, @tagName(fld));
            switch (@typeInfo(@TypeOf(val))) {
                .@"enum" => try s.write(@tagName(val)),
                else => try s.write(val),
            }
        }
        try s.endObject();
        try s.endObject();
        try aw.writer.writeByte('\n');
        return aw.toOwnedSlice();
    }

    /// Exporta só o que o formato Revite tem.
    pub fn exportRevite(t: *const Theme, gpa: std.mem.Allocator) ![]u8 {
        var aw: std.Io.Writer.Allocating = .init(gpa);
        errdefer aw.deinit();
        var s: std.json.Stringify = .{ .writer = &aw.writer, .options = .{ .whitespace = .indent_2 } };
        var hb: [9]u8 = undefined;
        try s.beginObject();
        for (std.enums.values(ReviteVar)) |v| {
            try s.objectField(v.key());
            try s.write(t.revite.get(v).toHex(&hb));
        }
        try s.objectField("light");
        try s.write(t.light);
        try s.objectField("monospaceFont");
        try s.write(t.font.family.slice());
        try s.objectField("css");
        try s.write("");
        try s.endObject();
        try aw.writer.writeByte('\n');
        return aw.toOwnedSlice();
    }
};

// ---------------------------------------------------------------- helpers

pub fn setLayoutField(l: *Layout, f: Layout.Field, v: std.json.Value) bool {
    switch (f) {
        inline else => |tag| {
            const name = @tagName(tag);
            const T = @TypeOf(@field(l.*, name));
            switch (@typeInfo(T)) {
                .bool => {
                    if (v != .bool) return false;
                    @field(l.*, name) = v.bool;
                },
                .int => {
                    if (v != .integer) return false;
                    const r = Layout.range(tag);
                    @field(l.*, name) = @intCast(std.math.clamp(v.integer, r[0], r[1]));
                },
                .@"enum" => {
                    if (v != .string) return false;
                    @field(l.*, name) = std.meta.stringToEnum(T, v.string) orelse return false;
                },
                else => return false,
            }
        },
    }
    return true;
}

/// Glifos: 1..16 bytes de UTF-8 válido, sem caracteres de controle nem bidi.
pub fn safeGlyph(s: []const u8) bool {
    if (s.len == 0 or s.len > 16) return false;
    if (!std.unicode.utf8ValidateSlice(s)) return false;
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0)) return false;
        if ((cp >= 0x202a and cp <= 0x202e) or (cp >= 0x2066 and cp <= 0x2069)) return false;
    }
    return true;
}

var undash_buf: [64]u8 = undefined;
/// "message-box" -> "message_box" (para casar com os nomes dos enums).
/// Não reentrante; o resultado vale até a próxima chamada.
fn undash(k: []const u8) []const u8 {
    if (k.len > undash_buf.len) return "";
    for (k, 0..) |ch, i| undash_buf[i] = if (ch == '-') '_' else ch;
    return undash_buf[0..k.len];
}

fn str(o: std.json.ObjectMap, k: []const u8) ?[]const u8 {
    const v = o.get(k) orelse return null;
    return if (v == .string) v.string else null;
}
fn obj(o: std.json.ObjectMap, k: []const u8) ?std.json.ObjectMap {
    const v = o.get(k) orelse return null;
    return if (v == .object) v.object else null;
}
fn int(o: std.json.ObjectMap, k: []const u8) ?i64 {
    const v = o.get(k) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f) and @abs(f) < 1e9) @intFromFloat(f) else null,
        else => null,
    };
}

// ---------------------------------------------------------------- testes

test "importa tema do Revite e ignora o desconhecido" {
    const gpa = std.testing.allocator;
    const revite =
        \\{"accent":"#FD6671","background":"#191919","mention":"rgba(251, 255, 0, 0.06)",
        \\ "scrollbar-track":"transparent","light":false,"monospaceFont":"JetBrains Mono",
        \\ "css":".x{color:red}","hover":"linear-gradient(#111111,#222222)","bogus":"#fff",
        \\ "warning":"url(evil)"}
    ;
    const base: Theme = .{};
    const r = try Theme.importJson(gpa, revite, &base);
    try std.testing.expect(r.from_revite);
    try std.testing.expect(r.had_css);
    try std.testing.expectEqual(@as(u32, 2), r.skipped);
    try std.testing.expect(r.theme.get(.accent).eql(Color.rgb(0xfd, 0x66, 0x71)));
    try std.testing.expect(r.theme.get(.hover).eql(Color.rgb(0x11, 0x11, 0x11)));
    try std.testing.expectEqualStrings("JetBrains Mono", r.theme.font.family.slice());
}

test "toca roundtrip" {
    const gpa = std.testing.allocator;
    var t: Theme = .{};
    t.name.set("Teste");
    t.revite.set(.accent, Color.rgb(1, 2, 3));
    t.tui.set(.border, Color.rgb(9, 9, 9));
    t.border = .heavy;
    t.layout.density = .compact;
    t.layout.server_width = 30;
    t.glyphs.getPtr(.prompt).set(">");
    const out = try t.exportToca(gpa);
    defer gpa.free(out);
    const base: Theme = .{};
    const r = try Theme.importJson(gpa, out, &base);
    try std.testing.expect(!r.from_revite);
    try std.testing.expectEqual(@as(u32, 0), r.skipped);
    try std.testing.expectEqualStrings("Teste", r.theme.name.slice());
    try std.testing.expect(r.theme.get(.accent).eql(Color.rgb(1, 2, 3)));
    try std.testing.expect(r.theme.tui.get(.border).?.eql(Color.rgb(9, 9, 9)));
    try std.testing.expect(r.theme.tui.get(.link) == null);
    try std.testing.expectEqual(BorderStyle.heavy, r.theme.border);
    try std.testing.expectEqual(Density.compact, r.theme.layout.density);
    try std.testing.expectEqual(@as(u8, 30), r.theme.layout.server_width);
    try std.testing.expectEqualStrings(">", r.theme.glyph(.prompt));
}

test "validação: glifos perigosos e limites" {
    try std.testing.expect(!safeGlyph("\x1b[31m"));
    try std.testing.expect(!safeGlyph("a\u{202e}b"));
    try std.testing.expect(safeGlyph("❯"));
    const gpa = std.testing.allocator;
    const base: Theme = .{};
    const r = try Theme.importJson(gpa,
        \\{"format":"toca-theme","layout":{"server-width":250,"opacity":5,"density":"xx"},"glyphs":{"prompt":"\u001b"}}
    , &base);
    try std.testing.expectEqual(@as(u8, 40), r.theme.layout.server_width);
    try std.testing.expectEqual(@as(u8, 30), r.theme.layout.opacity);
    try std.testing.expectEqual(@as(u32, 2), r.skipped);
    try std.testing.expectError(error.InvalidJson, Theme.importJson(gpa, "{nope", &base));
    try std.testing.expectError(error.NotAnObject, Theme.importJson(gpa, "[1]", &base));
}

test "Str trunca em fronteira utf8" {
    var s = Str(4).init("ação");
    try std.testing.expect(std.unicode.utf8ValidateSlice(s.slice()));
    s.set("abcdef");
    try std.testing.expectEqualStrings("abcd", s.slice());
}
