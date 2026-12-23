//! Tela de configurações gerais (F4, paleta ou /config): o que antes só dava
//! para mudar no config.json, mais atalhos para as telas específicas (tema,
//! áudio, contas, notificações do servidor/canal). Vale na hora e fica salvo.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const views = @import("views.zig");
const width = @import("width.zig");
const media_mod = @import("media.zig");
const config = @import("../config.zig");
const theme = @import("../theme/theme.zig");

pub const Row = enum {
    language,
    // avisos
    notifications,
    notify_sound,
    flash,
    typing,
    // mensagens
    timestamp,
    seconds,
    avatars,
    density,
    // mídia
    media,
    cache,
    // janela (valem ao reabrir)
    renderer,
    video,
    // outras telas
    go_notif_server,
    go_notif_channel,
    go_theme,
    go_audio,
    go_accounts,
    go_friends,
    go_account,
    go_bots,
};
const rows = std.enums.values(Row);

pub const State = struct { sel: usize = 0 };

pub fn open(app: *App) void {
    app.closeOverlay();
    app.settings.sel = 0;
    app.openOverlay(.settings);
}

fn section(row: Row) ?[]const u8 {
    return switch (row) {
        .notifications => i18n.tr("Avisos"),
        .timestamp => i18n.tr("Mensagens"),
        .media => i18n.tr("Mídia"),
        .renderer => i18n.tr("Janela (vale ao reabrir o toca)"),
        .go_notif_server => i18n.tr("Outras telas"),
        else => null,
    };
}

fn label(row: Row) []const u8 {
    return switch (row) {
        .language => i18n.tr("Idioma"),
        .notifications => i18n.tr("Notificações do sistema"),
        .notify_sound => i18n.tr("Som na notificação"),
        .flash => i18n.tr("Piscar a janela em menção"),
        .typing => i18n.tr("Enviar \"digitando…\""),
        .timestamp => i18n.tr("Hora das mensagens"),
        .seconds => i18n.tr("Mostrar segundos"),
        .avatars => i18n.tr("Avatares e ícones"),
        .density => i18n.tr("Densidade"),
        .media => i18n.tr("Imagens"),
        .cache => i18n.tr("Cache de imagens"),
        .renderer => i18n.tr("Desenho"),
        .video => i18n.tr("Driver de vídeo"),
        .go_notif_server => i18n.tr("Notificações do servidor…"),
        .go_notif_channel => i18n.tr("Notificações do canal…"),
        .go_theme => i18n.tr("Tema e cores… (F2)"),
        .go_audio => i18n.tr("Áudio e voz… (F3)"),
        .go_accounts => i18n.tr("Contas… (Alt+A)"),
        .go_friends => i18n.tr("Amigos e bloqueados… (/amigos)"),
        .go_account => i18n.tr("Minha conta: perfil e sessões… (/conta)"),
        .go_bots => i18n.tr("Meus bots… (/bots)"),
    };
}

fn language(app: *const App) []const u8 {
    return app.cfg.language orelse "auto";
}

fn yesNo(b: bool) []const u8 {
    return if (b) i18n.tr("sim") else i18n.tr("não");
}

fn value(app: *App, a: std.mem.Allocator, row: Row) []const u8 {
    const lay = &app.theme.layout;
    return switch (row) {
        .language => if (std.mem.eql(u8, language(app), "auto")) i18n.allocPrint(a, "automático ({s})", .{i18n.nativeName(i18n.lang())}) catch "" else i18n.nativeName(i18n.lang()),
        .notifications => if (!app.cfg.notifications) i18n.tr("não") else if (!app.notifier.available.load(.acquire)) i18n.tr("sim (sem servidor de notificações)") else i18n.tr("sim"),
        .notify_sound => yesNo(app.cfg.notify_sound),
        .flash => yesNo(app.cfg.flash_on_mention),
        .typing => yesNo(app.cfg.send_typing),
        .timestamp => switch (lay.timestamp) {
            .h24 => i18n.tr("24 horas"),
            .h12 => i18n.tr("12 horas (AM/PM)"),
            .off => i18n.tr("não mostrar"),
        },
        .seconds => yesNo(lay.show_seconds),
        .avatars => yesNo(lay.show_avatars),
        .density => if (lay.density == .compact) i18n.tr("compacta") else i18n.tr("confortável"),
        .media => switch (media_mod.Mode.parse(app.cfg.media)) {
            .on => i18n.tr("mostrar"),
            .click => i18n.tr("só ao pedir (v)"),
            .off => i18n.tr("não baixar"),
        },
        .cache => i18n.allocPrint(a, "{d} MB (vale ao reabrir)", .{app.cfg.media_cache_mb}) catch "",
        .renderer => if (std.mem.eql(u8, app.cfg.renderer, "gpu")) i18n.tr("GPU (OpenGL)") else i18n.tr("software (leve)"),
        .video => app.cfg.video,
        else => "",
    };
}

fn isLink(row: Row) bool {
    return @backingInt(row) >= @backingInt(Row.go_notif_server);
}

fn cycleStr(cur: []const u8, opts: []const []const u8, dir: i32) []const u8 {
    const n: i32 = @intCast(opts.len);
    var idx: i32 = 0;
    for (opts, 0..) |o, i| if (std.mem.eql(u8, o, cur)) {
        idx = @intCast(i);
    };
    return opts[@intCast(@mod(idx + dir, n))];
}

fn nextEnum(comptime E: type, cur: E, dir: i32) E {
    const vals = std.enums.values(E);
    const i: i32 = @intCast(@backingInt(cur));
    return vals[@intCast(@mod(i + dir, @as(i32, @intCast(vals.len))))];
}

fn adjust(app: *App, dir: i32) void {
    const row = rows[app.settings.sel];
    const lay = &app.theme.layout;
    var theme_changed = false;
    switch (row) {
        .language => {
            app.cfg.language = cycleStr(language(app), &.{ "auto", "pt", "en", "es" }, dir);
            i18n.set(i18n.fromConfig(language(app), app.env));
        },
        .notifications => {
            app.cfg.notifications = !app.cfg.notifications;
            // ligou e a thread nunca subiu (estava desligado ao abrir o toca)
            if (app.cfg.notifications and app.notifier.thread == null) app.notifier.start();
        },
        .notify_sound => app.cfg.notify_sound = !app.cfg.notify_sound,
        .flash => app.cfg.flash_on_mention = !app.cfg.flash_on_mention,
        .typing => app.cfg.send_typing = !app.cfg.send_typing,
        .timestamp => {
            lay.timestamp = nextEnum(theme.TimeFormat, lay.timestamp, dir);
            theme_changed = true;
        },
        .seconds => {
            lay.show_seconds = !lay.show_seconds;
            theme_changed = true;
        },
        .avatars => {
            lay.show_avatars = !lay.show_avatars;
            theme_changed = true;
        },
        .density => {
            lay.density = if (lay.density == .compact) .cozy else .compact;
            theme_changed = true;
        },
        .media => {
            app.cfg.media = cycleStr(app.cfg.media, &.{ "on", "click", "off" }, dir);
            app.media.mode = media_mod.Mode.parse(app.cfg.media);
        },
        .cache => {
            const v: i64 = @as(i64, app.cfg.media_cache_mb) + dir * 50;
            app.cfg.media_cache_mb = @intCast(std.math.clamp(v, 50, 5000));
        },
        .renderer => app.cfg.renderer = cycleStr(app.cfg.renderer, &.{ "software", "gpu" }, dir),
        .video => app.cfg.video = cycleStr(app.cfg.video, &.{ "auto", "x11", "wayland" }, dir),
        else => return go(app, row),
    }
    app.saveConfig();
    if (theme_changed) config.saveTheme(app.gpa, app.io, &app.paths, &app.theme) catch {};
    app.dirty = true;
}

fn go(app: *App, row: Row) void {
    const notifmenu = @import("notifmenu.zig");
    switch (row) {
        .go_notif_server => if (app.currentServer()) |sv| notifmenu.open(app, .server, sv._id, 30, 6) else app.setNotice("abra um servidor primeiro", .{}, true),
        .go_notif_channel => if (app.sel_channel) |ch| notifmenu.open(app, .channel, ch, 30, 6) else app.setNotice("abra um canal primeiro", .{}, true),
        .go_theme => @import("editor.zig").open(app),
        .go_audio => @import("audio_settings.zig").open(app),
        .go_accounts => @import("accounts_view.zig").open(app),
        .go_friends => @import("friends_view.zig").open(app),
        .go_account => @import("account_view.zig").open(app),
        .go_bots => @import("bots_view.zig").open(app),
        else => {},
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const st = &app.settings;
    switch (key) {
        c.SDLK_UP => st.sel = (st.sel + rows.len - 1) % rows.len,
        c.SDLK_DOWN, c.SDLK_TAB => st.sel = (st.sel + 1) % rows.len,
        c.SDLK_HOME => st.sel = 0,
        c.SDLK_END => st.sel = rows.len - 1,
        c.SDLK_LEFT => if (!isLink(rows[st.sel])) adjust(app, -1),
        c.SDLK_RIGHT => if (!isLink(rows[st.sel])) adjust(app, 1),
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => adjust(app, 1),
        else => {},
    }
}

pub fn click(app: *App, i: u8, double: bool) void {
    if (i >= rows.len) return;
    app.settings.sel = i;
    if (double or isLink(rows[i])) adjust(app, 1);
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.settings;
    g.cursor = null;
    var n_sections: i32 = 0;
    for (rows) |r| {
        if (section(r) != null) n_sections += 1;
    }
    const acts = [_]views.Act{ views.act_nav, views.actKey(c.SDLK_LEFT, "←", ""), views.actKey(c.SDLK_RIGHT, "→", i18n.tr("muda")), views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("muda/abre")), views.act_esc_close, .{ .k = "✓", .label = i18n.tr("salva sozinho no config.json") } };
    const box_w: i32 = @min(76, g.bounds().w - 4);
    const ar = views.actRows(box_w - 6, &acts);
    // linhas do conteúdo: instância + cada linha + 2 por seção
    const total: i32 = 1 + @as(i32, @intCast(rows.len)) + n_sections * 2;
    const inner = views.overlayBox(app, box_w, @min(g.bounds().h - 2, total + 3 + ar), i18n.tr("configurações"));
    const label_w = 28;
    const val_x = inner.x + 1 + label_w;
    const avail = inner.h - 1 - ar;
    // janela baixa: rola para a linha escolhida ficar à vista (nada fica escondido)
    var sel_line: i32 = 1;
    for (rows[0..@min(st.sel + 1, rows.len)], 0..) |r, i| {
        if (section(r) != null) sel_line += 2;
        if (i < st.sel) sel_line += 1;
    }
    const skip: i32 = if (total <= avail) 0 else std.math.clamp(sel_line - avail + 2, 0, total - avail);
    var line: i32 = 0;
    const top = inner.y;
    // instância (só leitura: outra instância é outra conta)
    if (skip == 0) {
        _ = g.text(inner.x + 1, top, i18n.tr("Instância"), .{ .fg = t.get(.tertiary_foreground) });
        _ = g.text(val_x + 2, top, app.cur.instance, .{ .fg = t.get(.secondary_foreground), .max = inner.x + inner.w - val_x - 3 });
    }
    line += 1;
    for (rows, 0..) |row, i| {
        if (section(row)) |sname| {
            line += 1;
            const sy = top + line - skip;
            if (sy >= top and sy < top + avail) _ = g.text(inner.x + 1, sy, sname, .{ .fg = t.get(.accent), .style = .{ .bold = true } });
            line += 1;
        }
        const y = top + line - skip;
        line += 1;
        if (y < top or y >= top + avail) continue;
        const sel = i == st.sel;
        if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
        if (sel) g.put(inner.x, y, width.firstCp(t.glyph(.selected)) orelse '>', t.get(.accent), null, .{});
        // atalhos para outras telas usam a largura toda (nome inteiro, sem "…")
        _ = g.text(inner.x + 2, y, label(row), .{ .fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground), .style = .{ .bold = sel }, .max = if (isLink(row)) inner.w - 3 else label_w - 1 });
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .settings_row = @intCast(i) });
        if (!isLink(row)) {
            const fg = if (sel) t.get(.accent) else t.get(.foreground);
            var x = val_x;
            // as setas da linha escolhida são clicáveis (voltar / avançar o valor)
            if (sel) app.addHit(.{ .x = x, .y = y, .w = 2, .h = 1 }, .{ .key = .{ .code = c.SDLK_LEFT } });
            x += g.text(x, y, if (sel) "◂ " else "  ", .{ .fg = t.get(.accent) });
            x += g.text(x, y, value(app, a, row), .{ .fg = fg, .max = inner.x + inner.w - x - 3 });
            if (sel) {
                _ = g.text(x, y, " ▸", .{ .fg = t.get(.accent) });
                app.addHit(.{ .x = x, .y = y, .w = 2, .h = 1 }, .{ .key = .{ .code = c.SDLK_RIGHT } });
            }
        }
    }
    if (skip > 0) _ = g.textRight(inner.x + inner.w - 1, top, i18n.tr("▲ mais acima"), .{ .fg = t.get(.tertiary_foreground) });
    if (skip + avail < total) _ = g.textRight(inner.x + inner.w - 1, top + avail - 1, i18n.tr("▼ mais abaixo"), .{ .fg = t.get(.tertiary_foreground) });
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - ar, .w = inner.w - 2, .h = ar }, &acts);
}
