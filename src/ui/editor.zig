//! Editor de temas embutido (F2 / Ctrl+T): presets, cores Revite, cores
//! TUI, bordas/glifos, layout e fonte — tudo com pré-visualização ao vivo.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const appm = @import("../app.zig");
const App = appm.App;
const theme_mod = @import("../theme/theme.zig");
const Color = @import("../theme/color.zig").Color;
const color_mod = @import("../theme/color.zig");
const grid_mod = @import("grid.zig");
const paths_mod = @import("../util/paths.zig");
const Rect = grid_mod.Rect;

pub const Tab = enum(u8) {
    presets,
    colors,
    tui,
    glyphs,
    layout,
    font,

    pub fn label(t: Tab) []const u8 {
        return switch (t) {
            .presets => i18n.tr("Presets"),
            .colors => i18n.tr("Cores"),
            .tui => i18n.tr("TUI"),
            .glyphs => i18n.tr("Bordas/Glifos"),
            .layout => i18n.tr("Layout"),
            .font => i18n.tr("Fonte"),
        };
    }
};

pub const ColorRef = union(enum) { revite: theme_mod.ReviteVar, tui: theme_mod.TuiVar };

pub const State = struct {
    tab: Tab = .presets,
    sel: [6]usize = .{ 0, 0, 0, 0, 0, 0 },
    scroll: i32 = 0,
    /// canal ativo do slider: 0=H 1=S 2=L 3=A
    channel: u2 = 0,
    return_to_editor: bool = false,
    last_preset: theme_mod.Str(48) = .{},
};

const revite_vars = std.enums.values(theme_mod.ReviteVar);
const tui_vars = std.enums.values(theme_mod.TuiVar);
const glyphs = std.enums.values(theme_mod.Glyph);
const layout_fields = std.enums.values(theme_mod.Layout.Field);

fn itemCount(app: *App, t: Tab) usize {
    return switch (t) {
        .presets => app.library.entries.items.len,
        .colors => revite_vars.len,
        .tui => tui_vars.len,
        .glyphs => glyphs.len + 1,
        .layout => layout_fields.len,
        .font => 3,
    };
}

pub fn open(app: *App) void {
    app.overlay = .editor;
    app.library.reload() catch {};
    app.dirty = true;
}

pub fn setTab(app: *App, t: u8) void {
    if (t < 6) app.ed.tab = @enumFromInt(t);
    app.ed.scroll = 0;
    app.dirty = true;
}

pub fn scroll(app: *App, d: i32) void {
    moveSel(app, d);
}

fn sel(app: *App) *usize {
    return &app.ed.sel[@intFromEnum(app.ed.tab)];
}

fn moveSel(app: *App, d: i32) void {
    const n = itemCount(app, app.ed.tab);
    if (n == 0) return;
    const s = sel(app);
    const v = std.math.clamp(@as(i64, @intCast(s.*)) + d, 0, @as(i64, @intCast(n - 1)));
    s.* = @intCast(v);
}

fn selectedColor(app: *App) ?ColorRef {
    const s = sel(app).*;
    return switch (app.ed.tab) {
        .colors => .{ .revite = revite_vars[@min(s, revite_vars.len - 1)] },
        .tui => .{ .tui = tui_vars[@min(s, tui_vars.len - 1)] },
        else => null,
    };
}

fn getColor(t: *const theme_mod.Theme, r: ColorRef) Color {
    return switch (r) {
        .revite => |v| t.get(v),
        .tui => |v| t.tuiColor(v),
    };
}

fn setColor(app: *App, r: ColorRef, col: Color) void {
    var t = app.theme;
    switch (r) {
        .revite => |v| t.revite.set(v, col),
        .tui => |v| t.tui.set(v, col),
    }
    app.applyTheme(t, true);
}

fn adjustColor(app: *App, r: ColorRef, delta: i32) void {
    const cur = getColor(&app.theme, r);
    var hsl = cur.toHsl();
    var a: i32 = cur.a;
    switch (app.ed.channel) {
        0 => hsl.h = @mod(hsl.h + @as(f32, @floatFromInt(delta)) * 2.0, 360.0),
        1 => hsl.s = std.math.clamp(hsl.s + @as(f32, @floatFromInt(delta)) / 100.0, 0, 1),
        2 => hsl.l = std.math.clamp(hsl.l + @as(f32, @floatFromInt(delta)) / 100.0, 0, 1),
        3 => a = std.math.clamp(a + delta * 3, 0, 255),
    }
    setColor(app, r, Color.fromHsl(hsl, @intCast(a)));
}

fn adjust(app: *App, delta: i32) void {
    if (selectedColor(app)) |r| return adjustColor(app, r, delta);
    var t = app.theme;
    const s = sel(app).*;
    switch (app.ed.tab) {
        .glyphs => if (s == 0) {
            const vals = std.enums.values(theme_mod.BorderStyle);
            const cur: i32 = @intFromEnum(t.border);
            t.border = vals[@intCast(@mod(cur + sgn(delta), @as(i32, @intCast(vals.len))))];
        } else return,
        .layout => {
            const f = layout_fields[s];
            switch (f) {
                inline else => |tag| {
                    const name = @tagName(tag);
                    const T = @TypeOf(@field(t.layout, name));
                    switch (@typeInfo(T)) {
                        .bool => @field(t.layout, name) = !@field(t.layout, name),
                        .int => {
                            const rg = theme_mod.Layout.range(tag);
                            const v: i32 = @field(t.layout, name);
                            @field(t.layout, name) = @intCast(std.math.clamp(v + delta, rg[0], rg[1]));
                        },
                        .@"enum" => {
                            const vals = std.enums.values(T);
                            const cur: i32 = @intCast(@intFromEnum(@field(t.layout, name)));
                            @field(t.layout, name) = vals[@intCast(@mod(cur + sgn(delta), @as(i32, @intCast(vals.len))))];
                        },
                        else => {},
                    }
                },
            }
        },
        .font => switch (s) {
            1 => t.font.size = @intCast(std.math.clamp(@as(i32, t.font.size) + sgn(delta), 8, 48)),
            2 => t.font.line_height = @intCast(std.math.clamp(@as(i32, t.font.line_height) + sgn(delta) * 5, 90, 200)),
            else => return,
        },
        else => return,
    }
    app.applyTheme(t, true);
}

fn sgn(d: i32) i32 {
    return if (d > 0) 1 else if (d < 0) -1 else 0;
}

fn resetItem(app: *App) void {
    var t = app.theme;
    const s = sel(app).*;
    const def: theme_mod.Theme = .{};
    switch (app.ed.tab) {
        .tui => t.tui.set(tui_vars[s], null),
        .glyphs => if (s == 0) {
            t.border = def.border;
        } else {
            const g = glyphs[s - 1];
            t.glyphs.getPtr(g).set(g.default());
        },
        .layout => {
            const f = layout_fields[s];
            switch (f) {
                inline else => |tag| @field(t.layout, @tagName(tag)) = @field(def.layout, @tagName(tag)),
            }
        },
        .font => switch (s) {
            0 => t.font.family = def.font.family,
            1 => t.font.size = def.font.size,
            2 => t.font.line_height = def.font.line_height,
            else => {},
        },
        else => return,
    }
    app.applyTheme(t, true);
}

fn activate(app: *App) void {
    const s = sel(app).*;
    switch (app.ed.tab) {
        .presets => {
            if (s >= app.library.entries.items.len) return;
            const e = app.library.entries.items[s];
            app.applyTheme(e.theme, true);
            app.saved_theme = e.theme;
            app.ed.last_preset = e.theme.name;
            app.setNotice("tema \"{s}\" aplicado", .{e.theme.name.slice()}, false);
        },
        .colors, .tui => {
            const r = selectedColor(app).?;
            var hb: [9]u8 = undefined;
            const cur = getColor(&app.theme, r).toHex(&hb);
            app.openPrompt(.{ .color_hex = r }, i18n.tr("Cor (#rrggbb, #rrggbbaa, rgb(), hsl())"), cur);
        },
        .glyphs => if (s == 0) adjust(app, 1) else {
            const g = glyphs[s - 1];
            app.openPrompt(.{ .glyph = g }, i18n.tr("Glifo (1–16 bytes; vale emoji e Nerd Font)"), app.theme.glyph(g));
        },
        .layout => adjust(app, 1),
        .font => if (s == 0) app.openPrompt(.font_family, i18n.tr("Família da fonte (nome do fontconfig)"), app.theme.font.family.slice()),
    }
}

pub fn onPrompt(app: *App, action: appm.PromptAction, txt: []const u8) void {
    var t = app.theme;
    switch (action) {
        .color_hex => |r| {
            const col = color_mod.parse(txt) catch {
                app.setNotice("cor inválida: {s}", .{txt}, true);
                return;
            };
            setColor(app, r, col);
        },
        .glyph => |g| {
            if (!theme_mod.safeGlyph(txt)) {
                app.setNotice("glifo inválido (vazio, grande demais ou com controle)", .{}, true);
                return;
            }
            t.glyphs.getPtr(g).set(txt);
            app.applyTheme(t, true);
        },
        .font_family => if (txt.len > 0) {
            t.font.family.set(txt);
            app.applyTheme(t, true);
        },
        .preset_save, .preset_rename => {
            if (txt.len == 0) return;
            t.name.set(txt);
            if (t.author.len == 0) t.author.set("eu");
            const f = app.library.save(&t) catch |err| {
                app.setNotice("não salvou: {s}", .{@errorName(err)}, true);
                return;
            };
            app.applyTheme(t, false);
            app.saved_theme = t;
            app.setNotice("preset salvo em themes/{s}", .{f}, false);
            if (app.library.find(txt)) |i| app.ed.sel[0] = i;
        },
        .export_toca, .export_revite => {
            const p = paths_mod.expandUser(app.fa(), app.paths.home, txt) catch {
                app.setNotice("caminho inválido", .{}, true);
                return;
            };
            const fmt: @import("../theme/library.zig").Library.Format = if (action == .export_toca) .toca else .revite;
            app.library.exportFile(&app.theme, p, fmt) catch |err| {
                app.setNotice("não exportou: {s}", .{@errorName(err)}, true);
                return;
            };
            app.setNotice("exportado: {s}", .{p}, false);
        },
        .import_file => {
            const p = paths_mod.expandUser(app.fa(), app.paths.home, txt) catch {
                app.setNotice("caminho inválido", .{}, true);
                return;
            };
            const r = app.library.importFile(p) catch |err| {
                app.setNotice("não importou: {s}", .{@errorName(err)}, true);
                return;
            };
            reportImport(app, r);
        },
        else => {},
    }
}

fn reportImport(app: *App, r: @import("../theme/library.zig").Library.ImportReport) void {
    if (app.library.find(r.theme.name.slice())) |i| app.ed.sel[0] = i;
    app.applyTheme(r.theme, true);
    app.saved_theme = r.theme;
    const kind: []const u8 = if (r.from_revite) "Revite" else "toca";
    if (r.had_css) {
        app.setNotice("importado ({s}) — CSS personalizado ignorado, {d} chaves puladas", .{ kind, r.skipped }, false);
    } else app.setNotice("importado ({s}) — {d} chaves puladas", .{ kind, r.skipped }, false);
}

fn importClipboard(app: *App) void {
    const t = c.SDL_GetClipboardText() orelse return;
    defer c.SDL_free(t);
    const data = std.mem.span(t);
    const r = app.library.importText(data, i18n.tr("importado")) catch |err| {
        app.setNotice("área de transferência não tem um tema válido ({s})", .{@errorName(err)}, true);
        return;
    };
    reportImport(app, r);
}

fn copyJson(app: *App, revite: bool) void {
    const json = (if (revite) app.theme.exportRevite(app.gpa) else app.theme.exportToca(app.gpa)) catch return;
    defer app.gpa.free(json);
    const z = app.fa().dupeSentinel(u8, json, 0) catch return;
    _ = c.SDL_SetClipboardText(z.ptr);
    app.setNotice("JSON do tema copiado ({s})", .{if (revite) i18n.tr("formato Revite") else i18n.tr("formato toca")}, false);
}

fn defaultExportPath(app: *App, buf: []u8, revite: bool) []const u8 {
    var sb: [64]u8 = undefined;
    const slug = paths_mod.slugify(&sb, app.theme.name.slice());
    return std.fmt.bufPrint(buf, "~/{s}.{s}.json", .{ slug, if (revite) "revite-theme" else "toca-theme" }) catch "~/tema.json";
}

pub fn onText(app: *App, txt: []const u8) void {
    if (txt.len != 1) return;
    const ch = txt[0];
    switch (ch) {
        '1'...'6' => return setTab(app, ch - '1'),
        'j' => return moveSel(app, 1),
        'k' => return moveSel(app, -1),
        'h' => return adjust(app, -1),
        'l' => return adjust(app, 1),
        'H' => return adjust(app, -10),
        'L' => return adjust(app, 10),
        ',', '<' => {
            app.ed.channel -%= 1;
            return;
        },
        '.', '>' => {
            app.ed.channel +%= 1;
            return;
        },
        'x' => return resetItem(app),
        'u' => return app.popUndo(),
        else => {},
    }
    if (app.ed.tab != .presets) {
        if (ch == 's') app.openPrompt(.preset_save, i18n.tr("Salvar tema atual como preset (nome)"), app.theme.name.slice());
        return;
    }
    var pb: [128]u8 = undefined;
    switch (ch) {
        's' => app.openPrompt(.preset_save, i18n.tr("Salvar tema atual como preset (nome)"), app.theme.name.slice()),
        'r' => app.openPrompt(.preset_rename, i18n.tr("Novo nome do tema atual"), app.theme.name.slice()),
        'd' => {
            const s = sel(app).*;
            if (s < app.library.entries.items.len) {
                const e = &app.library.entries.items[s];
                if (e.builtin) {
                    app.setNotice("presets embutidos não podem ser apagados", .{}, true);
                } else app.openConfirm(.{ .delete_preset = s }, "Apagar o preset \"{s}\"?", .{e.theme.name.slice()});
            }
        },
        'e' => app.openPrompt(.export_toca, i18n.tr("Exportar (formato toca) para"), defaultExportPath(app, &pb, false)),
        'E' => app.openPrompt(.export_revite, i18n.tr("Exportar (formato Revite) para"), defaultExportPath(app, &pb, true)),
        'i' => app.openPrompt(.import_file, i18n.tr("Importar tema (toca ou Revite) de"), "~/"),
        'v' => importClipboard(app),
        'c' => copyJson(app, false),
        'C' => copyJson(app, true),
        else => {},
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode, ctrl: bool, alt: bool, shift: bool) void {
    _ = alt;
    const step: i32 = if (shift) 10 else 1;
    switch (key) {
        c.SDLK_ESCAPE, c.SDLK_F2 => app.closeOverlay(),
        c.SDLK_TAB => {
            const n: i32 = 6;
            const cur: i32 = @intFromEnum(app.ed.tab);
            setTab(app, @intCast(@mod(cur + (if (shift) @as(i32, -1) else 1), n)));
        },
        c.SDLK_UP => moveSel(app, -1),
        c.SDLK_DOWN => moveSel(app, 1),
        c.SDLK_PAGEUP => moveSel(app, -10),
        c.SDLK_PAGEDOWN => moveSel(app, 10),
        c.SDLK_LEFT => adjust(app, -step),
        c.SDLK_RIGHT => adjust(app, step),
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => activate(app),
        c.SDLK_BACKSPACE, c.SDLK_DELETE => resetItem(app),
        else => if (ctrl) switch (key) {
            c.SDLK_z => app.popUndo(),
            c.SDLK_s => {
                var t = app.theme;
                _ = app.library.save(&t) catch |err| {
                    app.setNotice("não salvou: {s}", .{@errorName(err)}, true);
                    return;
                };
                app.saved_theme = app.theme;
                app.setNotice("preset \"{s}\" salvo", .{t.name.slice()}, false);
            },
            c.SDLK_t => app.closeOverlay(),
            else => {},
        },
    }
}

// ================================================================== desenho

pub fn draw(app: *App, area: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const bg = t.get(.secondary_background);
    const dim = t.get(.tertiary_foreground);
    const accent = t.get(.accent);
    const border = t.tuiColor(.border_focus);
    var title_buf: [96]u8 = undefined;
    const title = i18n.bufPrint(&title_buf, "editor de temas · {s}{s}", .{ t.name.slice(), if (app.themeModified()) " *" else "" }) catch i18n.tr("editor");
    g.box(area, .{ .border = t.border, .fg = border, .bg = bg, .title = title, .title_fg = accent });
    var inner = area.inset(1).insetX(1);

    // abas
    const tabs_row = inner.takeTop(1);
    var x = tabs_row.x;
    for (std.enums.values(Tab), 0..) |tab, i| {
        var lb: [32]u8 = undefined;
        const l = std.fmt.bufPrint(&lb, " {d}:{s} ", .{ i + 1, tab.label() }) catch "";
        const active = tab == app.ed.tab;
        const w = g.text(x, tabs_row.y, l, .{
            .fg = if (active) t.get(.background) else dim,
            .bg = if (active) accent else null,
            .style = .{ .bold = active },
        });
        app.addHit(.{ .x = x, .y = tabs_row.y, .w = w, .h = 1 }, .{ .editor_tab = @intCast(i) });
        x += w + 1;
    }
    _ = inner.takeTop(1);

    // rodapé de ajuda
    const help_h: i32 = 4;
    const help = inner.takeBottom(help_h);
    const detail_h: i32 = if (app.ed.tab == .colors or app.ed.tab == .tui) 7 else 5;
    const detail = inner.takeBottom(detail_h);
    g.hline(detail.x, detail.y, detail.w, t.border.chars().h, t.tuiColor(.border));
    g.hline(help.x, help.y, help.w, t.border.chars().h, t.tuiColor(.border));

    drawList(app, inner);
    drawDetail(app, .{ .x = detail.x, .y = detail.y + 1, .w = detail.w, .h = detail.h - 1 });
    const help_text: []const u8 = switch (app.ed.tab) {
        .presets => i18n.tr("Enter aplicar · s salvar como · r renomear · d apagar · e/E exportar toca/Revite · i importar arquivo · v importar da área de transf. · c/C copiar JSON"),
        .colors, .tui => i18n.tr("←/→ (h/l) ajusta · Shift ×10 · ,/. troca H/S/L/A · Enter digitar cor · x voltar ao automático (TUI) · u desfazer · s salvar preset"),
        .glyphs => i18n.tr("←/→ estilo de borda · Enter editar glifo · x restaurar padrão · u desfazer · s salvar preset"),
        .layout => i18n.tr("←/→ ajusta · Enter/espaço alterna · x restaurar padrão · u desfazer · s salvar preset"),
        .font => i18n.tr("Enter digitar família · ←/→ tamanho/altura de linha · x restaurar · u desfazer"),
    };
    const lines = grid_mod.wrap(app.fa(), help_text, @intCast(@max(1, help.w))) catch &.{};
    for (lines, 0..) |ln, i| {
        if (i + 1 >= help_h) break;
        _ = g.text(help.x, help.y + 1 + @as(i32, @intCast(i)), ln, .{ .fg = dim, .max = help.w });
    }
}

fn swatch(g: *grid_mod.Grid, x: i32, y: i32, col: Color, over: Color) void {
    const solid = if (col.a == 255) col else col.over(over);
    g.put(x, y, ' ', solid, solid, .{});
    g.put(x + 1, y, ' ', solid, solid, .{});
}

fn drawList(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const fg = t.get(.foreground);
    const dim = t.get(.tertiary_foreground);
    const accent = t.get(.accent);
    const selbg = t.tuiColor(.selection_bg);
    const n = itemCount(app, app.ed.tab);
    const s = sel(app).*;
    const h: usize = @intCast(@max(1, r.h));
    var top: usize = 0;
    if (s >= h) top = s - h + 1;
    var row: usize = 0;
    var hb: [9]u8 = undefined;
    while (row < h and top + row < n) : (row += 1) {
        const i = top + row;
        const y = r.y + @as(i32, @intCast(row));
        const is_sel = i == s;
        if (is_sel) g.fill(.{ .x = r.x, .y = y, .w = r.w, .h = 1 }, selbg);
        app.addHit(.{ .x = r.x, .y = y, .w = r.w, .h = 1 }, .{ .list_item = i });
        if (is_sel) g.put(r.x, y, '▌', accent, null, .{});
        const lx = r.x + 2;
        const vx = r.x + @divTrunc(r.w * 3, 5);
        const tfg = if (is_sel) t.tuiColor(.selection_fg) else fg;
        switch (app.ed.tab) {
            .presets => {
                const e = &app.library.entries.items[i];
                _ = g.text(lx, y, e.theme.name.slice(), .{ .fg = tfg, .style = .{ .bold = is_sel }, .max = vx - lx - 1 });
                // mini paleta
                const pal = [_]theme_mod.ReviteVar{ .background, .secondary_background, .primary_background, .foreground, .accent, .success, .warning, .@"error" };
                var px = vx;
                for (pal) |v| {
                    g.put(px, y, '█', e.theme.get(v), null, .{});
                    px += 1;
                }
                _ = g.text(px + 1, y, if (e.builtin) i18n.tr("embutido") else i18n.tr("seu"), .{ .fg = dim, .max = r.x + r.w - px - 1 });
            },
            .colors => {
                const v = revite_vars[i];
                _ = g.text(lx, y, v.label(), .{ .fg = tfg, .max = vx - lx - 1 });
                const col = t.get(v);
                swatch(g, vx, y, col, t.get(.primary_background));
                _ = g.text(vx + 3, y, col.toHex(&hb), .{ .fg = dim });
            },
            .tui => {
                const v = tui_vars[i];
                _ = g.text(lx, y, v.label(), .{ .fg = tfg, .max = vx - lx - 1 });
                const col = t.tuiColor(v);
                swatch(g, vx, y, col, t.get(.primary_background));
                const w = g.text(vx + 3, y, col.toHex(&hb), .{ .fg = dim });
                if (t.tui.get(v) == null) _ = g.text(vx + 4 + w, y, i18n.tr("(auto)"), .{ .fg = dim, .style = .{ .italic = true } });
            },
            .glyphs => {
                if (i == 0) {
                    _ = g.text(lx, y, i18n.tr("Estilo de borda"), .{ .fg = tfg });
                    const bc = t.border.chars();
                    var buf: [64]u8 = undefined;
                    var w: std.Io.Writer = .fixed(&buf);
                    w.print("{u}{u}{u}{u} {s}", .{ bc.tl, bc.h, bc.h, bc.tr, @tagName(t.border) }) catch {};
                    _ = g.text(vx, y, w.buffered(), .{ .fg = accent });
                } else {
                    const gl = glyphs[i - 1];
                    _ = g.text(lx, y, gl.key(), .{ .fg = tfg, .max = vx - lx - 1 });
                    _ = g.text(vx, y, t.glyph(gl), .{ .fg = accent, .max = r.x + r.w - vx });
                }
            },
            .layout => {
                const f = layout_fields[i];
                _ = g.text(lx, y, theme_mod.Layout.fieldLabel(f), .{ .fg = tfg, .max = vx - lx - 1 });
                var vb: [32]u8 = undefined;
                const val = layoutValue(&t.layout, f, &vb);
                _ = g.text(vx, y, val, .{ .fg = accent });
            },
            .font => {
                const labels = [_][]const u8{ i18n.tr("Família"), i18n.tr("Tamanho (px)"), i18n.tr("Altura da linha (%)") };
                _ = g.text(lx, y, labels[i], .{ .fg = tfg });
                var vb: [128]u8 = undefined;
                const val = switch (i) {
                    0 => t.font.family.slice(),
                    1 => std.fmt.bufPrint(&vb, "{d}", .{t.font.size}) catch "",
                    else => std.fmt.bufPrint(&vb, "{d}", .{t.font.line_height}) catch "",
                };
                _ = g.text(vx, y, val, .{ .fg = accent, .max = r.x + r.w - vx });
            },
        }
    }
}

fn layoutValue(l: *const theme_mod.Layout, f: theme_mod.Layout.Field, buf: []u8) []const u8 {
    switch (f) {
        inline else => |tag| {
            const v = @field(l.*, @tagName(tag));
            return switch (@typeInfo(@TypeOf(v))) {
                .bool => if (v) i18n.tr("[x] sim") else i18n.tr("[ ] não"),
                .int => std.fmt.bufPrint(buf, "◂ {d} ▸", .{v}) catch "",
                .@"enum" => std.fmt.bufPrint(buf, "◂ {s} ▸", .{@tagName(v)}) catch "",
                else => "",
            };
        },
    }
}

fn drawDetail(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const fg = t.get(.foreground);
    const dim = t.get(.tertiary_foreground);
    const accent = t.get(.accent);
    if (selectedColor(app)) |ref| {
        const cur = getColor(t, ref);
        const hsl = cur.toHsl();
        const labels = [_][]const u8{ "H", "S", "L", "A" };
        const bar_x = r.x + 4;
        const bar_w = @max(8, r.w - 12);
        var ch: usize = 0;
        while (ch < 4) : (ch += 1) {
            const y = r.y + @as(i32, @intCast(ch));
            const active = app.ed.channel == ch;
            _ = g.text(r.x, y, labels[ch], .{ .fg = if (active) accent else dim, .style = .{ .bold = active } });
            if (active) g.put(r.x + 2, y, '▸', accent, null, .{});
            var i: i32 = 0;
            const frac: f32 = switch (ch) {
                0 => hsl.h / 360.0,
                1 => hsl.s,
                2 => hsl.l,
                else => @as(f32, @floatFromInt(cur.a)) / 255.0,
            };
            const mark: i32 = @intFromFloat(@round(frac * @as(f32, @floatFromInt(bar_w - 1))));
            while (i < bar_w) : (i += 1) {
                const p = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(bar_w - 1));
                const col = switch (ch) {
                    0 => Color.fromHsl(.{ .h = p * 360.0, .s = @max(hsl.s, 0.5), .l = 0.5 }, 255),
                    1 => Color.fromHsl(.{ .h = hsl.h, .s = p, .l = hsl.l }, 255),
                    2 => Color.fromHsl(.{ .h = hsl.h, .s = hsl.s, .l = p }, 255),
                    else => (Color{ .r = cur.r, .g = cur.g, .b = cur.b, .a = @intFromFloat(p * 255) }).over(t.get(.primary_background)),
                };
                g.put(bar_x + i, y, if (i == mark) '┃' else '▄', if (i == mark) fg else col, if (i == mark) col else null, .{});
            }
            var vb: [16]u8 = undefined;
            const val = switch (ch) {
                0 => std.fmt.bufPrint(&vb, "{d:>3}°", .{@as(u32, @intFromFloat(hsl.h))}) catch "",
                1 => std.fmt.bufPrint(&vb, "{d:>3}%", .{@as(u32, @intFromFloat(hsl.s * 100))}) catch "",
                2 => std.fmt.bufPrint(&vb, "{d:>3}%", .{@as(u32, @intFromFloat(hsl.l * 100))}) catch "",
                else => std.fmt.bufPrint(&vb, "{d:>3}", .{cur.a}) catch "",
            };
            _ = g.text(bar_x + bar_w + 1, y, val, .{ .fg = dim });
        }
        // amostra de texto sobre os fundos principais
        const y = r.y + 5;
        var x = r.x;
        const bgs = [_]theme_mod.ReviteVar{ .primary_background, .secondary_background, .background, .message_box };
        for (bgs) |b| {
            const bgc = t.get(b).over(t.get(.primary_background));
            x += g.text(x, y, " Aa ", .{ .fg = cur.over(bgc), .bg = bgc });
        }
        return;
    }
    // amostra geral: um "mini chat" com os elementos que o tema afeta
    const samples = [_]struct { txt: []const u8, col: Color, st: grid_mod.Style }{
        .{ .txt = "12:34", .col = t.tuiColor(.timestamp), .st = .{} },
        .{ .txt = " bia", .col = accent, .st = .{ .bold = true } },
        .{ .txt = i18n.tr("  olá "), .col = fg, .st = .{} },
        .{ .txt = "@judy", .col = t.get(.warning), .st = .{ .bold = true } },
        .{ .txt = i18n.tr(" veja "), .col = fg, .st = .{} },
        .{ .txt = "stoat.chat", .col = t.tuiColor(.link), .st = .{ .underline = true } },
        .{ .txt = " `code`", .col = t.tuiColor(.code_fg), .st = .{} },
    };
    var x = r.x;
    for (samples) |s| x += g.text(x, r.y + 1, s.txt, .{ .fg = s.col, .style = s.st });
    var gx = r.x;
    const sts = [_]theme_mod.Glyph{ .status_online, .status_away, .status_busy, .status_focus, .status_invisible };
    const cols = [_]theme_mod.ReviteVar{ .status_online, .status_away, .status_busy, .status_focus, .status_invisible };
    for (sts, cols) |gl, cc| {
        gx += g.text(gx, r.y + 3, t.glyph(gl), .{ .fg = t.get(cc) });
        gx += 1;
    }
    _ = g.text(gx + 1, r.y + 3, t.glyph(.prompt), .{ .fg = accent, .style = .{ .bold = true } });
}
