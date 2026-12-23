//! Desenho de todas as telas: boot, login, principal e overlays.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const appm = @import("../app.zig");
const foldermenu = @import("foldermenu.zig");
const folders_mod = @import("../folders.zig");
const App = appm.App;
const theme_mod = @import("../theme/theme.zig");
const Color = @import("../theme/color.zig").Color;
const color_mod = @import("../theme/color.zig");
const grid_mod = @import("grid.zig");
const width = @import("width.zig");
const chips = @import("chips.zig");
const media = @import("media.zig");
const paint_mod = @import("../theme/paint.zig");
const members_mod = @import("members.zig");
const discover = @import("../net/discover.zig");
pub const Paint = paint_mod.Paint;
const voice = @import("../voice/session.zig");
const emoji = @import("emoji.zig");
const markdown = @import("markdown.zig");
const editor = @import("editor.zig");
const model = @import("../net/model.zig");
const textsel = @import("textsel.zig");
const sys = @import("../util/sys.zig");
const commands = @import("../commands.zig");
const Rect = grid_mod.Rect;
const Grid = grid_mod.Grid;
const Style = grid_mod.Style;

pub fn draw(app: *App) void {
    switch (app.screen) {
        .boot => drawBoot(app),
        .login => drawLogin(app),
        .main => drawMain(app),
    }
    switch (app.overlay) {
        .none => {},
        .editor => {
            const g = &app.grid;
            var area = g.bounds();
            if (app.theme.layout.statusbar) _ = area.takeBottom(1);
            const w = std.math.clamp(@divTrunc(area.w * 52, 100), @min(64, area.w), area.w);
            const r = area.takeRight(w);
            g.cursor = null;
            g.occlude(r);
            editor.draw(app, r);
        },
        .switcher, .palette, .links => drawPicker(app),
        .confirm => drawConfirm(app),
        .prompt => drawPrompt(app),
        .help => drawHelp(app),
        .profile => drawProfile(app),
        .audio => @import("audio_settings.zig").draw(app),
        .user_menu => @import("callview.zig").draw(app),
        .moderate => @import("moderation.zig").draw(app),
        .server_menu => @import("servermenu.zig").draw(app),
        .notif_menu => @import("notifmenu.zig").draw(app),
        .msg_menu => @import("msgmenu.zig").draw(app),
        .settings => @import("settings_view.zig").draw(app),
        .search => @import("search_view.zig").draw(app),
        .image_view => @import("imageview.zig").draw(app),
        .folder_menu => @import("foldermenu.zig").draw(app),
        .emoji_picker => @import("emojipicker.zig").draw(app),
        .server_search => @import("server_search.zig").draw(app),
        .friends => @import("friends_view.zig").draw(app),
        .account => @import("account_view.zig").draw(app),
        .bots => @import("bots_view.zig").draw(app),
        .server_settings => @import("serversettings.zig").draw(app),
        .accounts => @import("accounts_view.zig").draw(app),
        .discover => {
            var area = app.grid.bounds();
            if (app.theme.layout.statusbar) _ = area.takeBottom(1);
            drawDiscover(app, area);
        },
    }
    // prompts abertos por cima do editor continuam mostrando o editor
    if (app.overlay == .prompt and app.ed.return_to_editor) {}
}

// ================================================================ boot

const logo = [_][]const u8{
    "▀█▀ █▀█ █▀▀ ▄▀█",
    " █  █▄█ █▄▄ █▀█",
};

fn drawLogo(app: *App, cx: i32, y: i32) void {
    const g = &app.grid;
    for (logo, 0..) |l, i| {
        const w: i32 = @intCast(width.strWidth(l));
        _ = g.text(cx - @divTrunc(w, 2), y + @as(i32, @intCast(i)), l, .{ .fg = app.theme.get(.accent), .style = .{ .bold = true } });
    }
}

fn drawBoot(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    g.clear(t.get(.primary_background));
    const b = g.bounds();
    const cy = @divTrunc(b.h, 2) - 2;
    drawLogo(app, @divTrunc(b.w, 2), cy);
    const st: []const u8 = switch (app.conn_state) {
        .offline => i18n.tr("carregando configuração da instância…"),
        .connecting => i18n.tr("conectando ao Stoat…"),
        .authenticating => i18n.tr("autenticando…"),
        .ready => i18n.tr("pronto"),
        .reconnecting => i18n.tr("reconectando…"),
    };
    const spin = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏";
    const frame_i: usize = @intCast(@mod(@divTrunc(sys.monoMs(), 120), 10));
    var it: width.Iter = .{ .s = spin };
    var k: usize = 0;
    var cp: u21 = ' ';
    while (it.next()) |x| : (k += 1) if (k == frame_i) {
        cp = x;
    };
    const w: i32 = @intCast(width.strWidth(st) + 2);
    const x = @divTrunc(b.w - w, 2);
    g.put(x, cy + 4, cp, t.get(.accent), null, .{});
    _ = g.text(x + 2, cy + 4, st, .{ .fg = t.get(.tertiary_foreground) });
    if (app.conn_info_len > 0) {
        const info = app.conn_info[0..app.conn_info_len];
        _ = g.text(@divTrunc(b.w - @as(i32, @intCast(width.strWidth(info))), 2), cy + 5, info, .{ .fg = t.get(.@"error") });
    }
    app.dirty = true; // anima o spinner
}

// ================================================================ login

fn drawLogin(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    g.clear(t.get(.primary_background));
    const b = g.bounds();
    const box_h: i32 = if (app.login_ticket != null) 19 else 16;
    const r = b.centered(56, box_h);
    drawLogo(app, r.x + @divTrunc(r.w, 2), r.y - 3);
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = i18n.tr("entrar no Stoat"), .title_fg = t.get(.accent) });
    const labels = [_][]const u8{ i18n.tr("Instância (API)"), i18n.tr("E-mail"), i18n.tr("Senha"), i18n.tr("Código 2FA / recuperação") };
    const n: usize = if (app.login_ticket != null) 4 else 3;
    var y = r.y + 2;
    for (labels[0..n], 0..) |l, i| {
        const sel = app.login_sel == i;
        _ = g.text(r.x + 3, y, l, .{ .fg = if (sel) t.get(.accent) else t.get(.secondary_foreground), .style = .{ .bold = sel } });
        const fr: Rect = .{ .x = r.x + 3, .y = y + 1, .w = r.w - 6, .h = 1 };
        g.put(fr.x - 2, fr.y, if (sel) '▌' else ' ', t.get(.accent), null, .{});
        app.login_fields[i].render(g, fr, .{
            .fg = t.get(.foreground),
            .bg = t.tuiColor(.input_bg),
            .placeholder = switch (i) {
                0 => "https://stoat.chat/api",
                1 => i18n.tr("voce@exemplo.com"),
                2 => "••••••••",
                else => "123456",
            },
            .placeholder_fg = t.get(.tertiary_foreground),
            .focused = sel,
        });
        app.addHit(.{ .x = r.x, .y = y, .w = r.w, .h = 2 }, .{ .login_field = @intCast(i) });
        y += 3;
    }
    if (app.login_error_len > 0) {
        const lines = grid_mod.wrap(app.fa(), app.login_error[0..app.login_error_len], @intCast(r.w - 6)) catch &.{};
        for (lines, 0..) |ln, i| _ = g.text(r.x + 3, y + @as(i32, @intCast(i)), ln, .{ .fg = t.get(.warning) });
    } else if (app.login_busy) {
        _ = g.text(r.x + 3, y, i18n.tr("entrando…"), .{ .fg = t.get(.tertiary_foreground) });
    }
    const keys: []const u8 = if (app.cur.slot != 0)
        i18n.tr("Enter entra · Esc desiste · Alt+A troca de conta")
    else if (@import("../accounts.zig").count(app) > 1)
        i18n.tr("Tab/↑↓ campos · Enter entrar · Alt+A troca de conta")
    else
        i18n.tr("Tab/↑↓ campos · Enter entrar · Ctrl+Q sair");
    _ = g.text(r.x + 3, r.y + r.h - 2, keys, .{ .fg = t.get(.tertiary_foreground), .max = r.w - 6 });
    const foot = if (app.cur.slot == 0)
        i18n.tr("o token fica em ~/.local/share/toca/session.json (0600) — a senha nunca é salva")
    else
        i18n.tr("conta extra: token em ~/.local/share/toca/contas/ (0600), senha nunca salva");
    _ = g.text(@divTrunc(b.w - @as(i32, @intCast(width.strWidth(foot))), 2), r.y + r.h + 1, foot, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
}

// ================================================================ principal

fn parseColour(s: ?[]const u8) ?Color {
    const v = s orelse return null;
    return color_mod.parseLenient(v);
}

pub fn parsePaint(s: ?[]const u8) ?Paint {
    return paint_mod.parse(s orelse return null);
}

/// Tinta do nome de um usuário no servidor (cargo com cor/gradiente).
pub fn memberPaint(app: *App, uid: []const u8, server_id: ?[]const u8) ?Paint {
    if (!app.theme.layout.role_colors) return null;
    return parsePaint(app.store.roleColour(uid, server_id));
}

/// Texto com a tinta (gradiente: uma cor por caractere). Devolve a largura.
pub fn drawPainted(g: *grid_mod.Grid, x: i32, y: i32, s: []const u8, p: Paint, o: grid_mod.Grid.TextOpts) i32 {
    if (p == .solid) {
        var oo = o;
        oo.fg = p.solid;
        return g.text(x, y, s, oo);
    }
    const n = width.strWidth(s);
    var it: width.Iter = .{ .s = s };
    var cx = x;
    var i: usize = 0;
    while (true) {
        const before = it.i;
        const cp = it.next() orelse break;
        const w: i32 = width.width(cp);
        if (o.max) |mx| if (cx + w > x + mx) break;
        var oo = o;
        oo.fg = p.forChar(i, n);
        oo.max = null;
        cx += g.text(cx, y, s[before..it.i], oo);
        i += @intCast(w);
    }
    return cx - x;
}

fn statusColor(app: *App, u: ?*model.User) Color {
    const t = &app.theme;
    const usr = u orelse return t.get(.status_invisible);
    if (!(usr.online orelse false)) return t.get(.status_invisible);
    const p = if (usr.status) |s| s.presence orelse "Online" else "Online";
    if (std.mem.eql(u8, p, "Idle")) return t.get(.status_away);
    if (std.mem.eql(u8, p, "Busy")) return t.get(.status_busy);
    if (std.mem.eql(u8, p, "Focus")) return t.get(.status_focus);
    if (std.mem.eql(u8, p, "Invisible")) return t.get(.status_invisible);
    return t.get(.status_online);
}

fn statusGlyph(app: *App, u: ?*model.User) []const u8 {
    const t = &app.theme;
    const usr = u orelse return t.glyph(.status_invisible);
    if (!(usr.online orelse false)) return t.glyph(.status_invisible);
    const p = if (usr.status) |s| s.presence orelse "Online" else "Online";
    if (std.mem.eql(u8, p, "Idle")) return t.glyph(.status_away);
    if (std.mem.eql(u8, p, "Busy")) return t.glyph(.status_busy);
    if (std.mem.eql(u8, p, "Focus")) return t.glyph(.status_focus);
    if (std.mem.eql(u8, p, "Invisible")) return t.glyph(.status_invisible);
    return t.glyph(.status_online);
}

fn panelBox(app: *App, r: Rect, title: ?[]const u8, focused: bool, bgv: theme_mod.ReviteVar) Rect {
    const t = &app.theme;
    const g = &app.grid;
    const bg = t.get(bgv).over(t.get(.background));
    if (t.border == .none) {
        g.fill(r, bg);
        if (t.layout.panel_titles) if (title) |ti| {
            _ = g.text(r.x + 1, r.y, ti, .{ .fg = if (focused) t.get(.accent) else t.tuiColor(.title), .style = .{ .bold = true }, .max = r.w - 2 });
        };
        var inner = r;
        _ = inner.takeTop(1);
        return inner.insetX(@min(t.layout.padding, 1));
    }
    g.box(r, .{
        .border = t.border,
        .fg = if (focused) t.tuiColor(.border_focus) else t.tuiColor(.border),
        .bg = bg,
        .title = if (t.layout.panel_titles) title else null,
        .title_fg = if (focused) t.get(.accent) else t.tuiColor(.title),
    });
    return r.inset(1).insetX(@max(0, @as(i32, t.layout.padding) - 1));
}

fn drawMain(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const L = &t.layout;
    var area = g.bounds();
    g.clear(t.get(.background));
    if (L.statusbar) drawStatus(app, area.takeBottom(1));
    const gap: i32 = L.gap;
    const wide_enough = area.w >= 90;
    // tela cheia do vídeo: só a área da call
    if (app.call_focus and app.focus == .voice_panel) return drawChat(app, area);
    if (L.show_servers) {
        const r = area.takeLeft(L.server_width);
        drawServers(app, r);
        _ = area.takeLeft(gap);
    }
    if (L.show_channels and area.w > 60) {
        const r = area.takeLeft(L.channel_width);
        drawChannels(app, r);
        _ = area.takeLeft(gap);
    }
    if (L.show_members and wide_enough) {
        const r = area.takeRight(L.member_width);
        drawMembers(app, r);
        _ = area.takeRight(gap);
    }
    drawChat(app, area);
}

fn drawServers(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const inner = panelBox(app, r, i18n.tr("servidores"), app.focus == .servers, .background);
    var y = inner.y;
    // silenciado (canal ou servidor) não conta como não lido
    const now = sys.nowMs();
    // DMs
    {
        const sel = app.sel_server == null;
        if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
        g.put(inner.x, y, if (sel) '▌' else ' ', t.get(.accent), null, .{});
        var unread = false;
        var it = app.store.channels.map.iterator();
        var mentions: u32 = 0;
        while (it.next()) |e| {
            const ch = e.value_ptr;
            if (ch.server != null) continue;
            // só o que aparece na lista: DM fechada (active=false) some dela e
            // não teria como ser lida
            if (ch.kind() == .group or (ch.kind() == .dm and (ch.active orelse false))) {
                if (app.store.notif.isMuted(ch, now)) continue;
                if (app.store.isUnread(ch)) unread = true;
                mentions += app.store.mentions(ch._id);
            }
        }
        // pedidos de amizade recebidos: marca própria (♥N), separada das menções
        const requests = @import("friends_view.zig").incoming(app);
        var lb: [64]u8 = undefined;
        const l = i18n.bufPrint(&lb, "{s} Mensagens", .{t.glyph(.home)}) catch i18n.tr("DMs");
        _ = g.text(inner.x + 2, y, l, .{ .fg = if (sel or unread) t.get(.foreground) else t.get(.secondary_foreground), .style = .{ .bold = sel or unread }, .max = inner.w - 4 });
        var right = inner.x + inner.w - 1;
        if (mentions > 0) {
            badge(app, right, y, mentions);
            right -= 3;
        }
        if (requests > 0) {
            var rb: [16]u8 = undefined;
            _ = g.textRight(right, y, std.fmt.bufPrint(&rb, "♥{d}", .{@min(requests, 99)}) catch "♥", .{ .fg = t.get(.accent), .style = .{ .bold = true } });
        }
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .server = null });
        y += 1;
    }
    g.hline(inner.x, y, inner.w, t.border.chars().h, t.tuiColor(.border));
    y += 1;
    // pastas e ordem (folders.zig); o número de Alt+N
    // segue a ordem da coluna
    var pos: usize = 0;
    for (foldermenu.entries(app)) |e| {
        if (y >= inner.y + inner.h) break;
        switch (e) {
            .server => |i| {
                drawServerRow(app, inner, y, i, pos, null);
                pos += 1;
                y += 1;
            },
            .folder => |f| {
                const fo = &app.store.sidebar.folders.items[f.idx];
                drawFolderRow(app, inner, y, f.idx, fo, f.servers, now);
                y += 1;
                if (fo.collapsed) {
                    pos += f.servers.len;
                    continue;
                }
                const col = foldermenu.colour(app, fo);
                for (f.servers) |i| {
                    if (y >= inner.y + inner.h) break;
                    drawServerRow(app, inner, y, i, pos, col);
                    pos += 1;
                    y += 1;
                }
            },
        }
    }
}

/// Não lidas e menções de um servidor (silenciado não conta).
fn serverUnread(app: *App, s: *const model.StoredServer, now: i64) struct { unread: bool, mentions: u32, muted: bool } {
    const muted = app.store.notif.serverMute(s._id, now) != null;
    var unread = false;
    var mentions: u32 = 0;
    if (!muted) for (s.channels) |cid| if (app.store.channels.get(cid)) |ch| {
        if (app.store.notif.isMuted(ch, now)) continue;
        if (app.store.isUnread(ch)) unread = true;
        mentions += app.store.mentions(cid);
    };
    return .{ .unread = unread, .mentions = mentions, .muted = muted };
}

/// Linha de um servidor. `guide`: cor da pasta em que ele está (desenha a
/// barra da pasta e recua um espaço); `pos`: posição na coluna (Alt+N).
fn drawServerRow(app: *App, inner: Rect, y: i32, i: usize, pos: usize, guide: ?Color) void {
    const g = &app.grid;
    const t = &app.theme;
    const s = &app.store.servers.items[i];
    const sel = app.sel_server == i;
    if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
    g.put(inner.x, y, if (sel) '▌' else ' ', t.get(.accent), null, .{});
    const ind: i32 = if (guide != null) 1 else 0;
    if (guide) |gc| g.put(inner.x + 1, y, '│', gc, null, .{});
    const u = serverUnread(app, s, sys.nowMs());
    const thumbs = t.layout.show_avatars and app.media.mode != .off;
    if (thumbs) {
        // ícone 2×1 (ou iniciais) no lugar do número
        drawThumb(app, inner.x + 1 + ind, y, .icons, s.icon, s._id, s.name);
    } else {
        var nb: [8]u8 = undefined;
        const num = if (pos < 9) std.fmt.bufPrint(&nb, "{d}", .{pos + 1}) catch "" else " ";
        _ = g.text(inner.x + 1 + ind, y, num, .{ .fg = t.get(.tertiary_foreground) });
    }
    const name_x: i32 = (if (thumbs) @as(i32, 4) else 3) + ind;
    _ = g.text(inner.x + name_x, y, s.name, .{
        .fg = if (sel or u.unread) t.get(.foreground) else if (u.muted) t.get(.tertiary_foreground) else t.get(.secondary_foreground),
        .style = .{ .bold = sel or u.unread },
        .max = inner.w - name_x - @as(i32, if (u.mentions > 0) 3 else 0),
    });
    if (u.mentions > 0) badge(app, inner.x + inner.w - 1, y, u.mentions) else if (u.unread) g.put(inner.x + inner.w - 1, y, width.firstCp(t.glyph(.unread)) orelse '*', t.tuiColor(.unread), null, .{});
    app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .server = i });
}

/// Linha da pasta: ▾/▸, nome na cor dela, quantos servidores e a soma de
/// menções. Recolhida com o servidor aberto dentro: fica marcada.
fn drawFolderRow(app: *App, inner: Rect, y: i32, idx: usize, f: *const folders_mod.Folder, servers: []const usize, now: i64) void {
    const g = &app.grid;
    const t = &app.theme;
    const col = foldermenu.colour(app, f);
    var unread = false;
    var mentions: u32 = 0;
    var holds_sel = false;
    for (servers) |i| {
        const u = serverUnread(app, &app.store.servers.items[i], now);
        unread = unread or u.unread;
        mentions += u.mentions;
        if (app.sel_server == i) holds_sel = true;
    }
    const sel = holds_sel and f.collapsed;
    if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
    g.put(inner.x, y, if (sel) '▌' else ' ', t.get(.accent), null, .{});
    _ = g.text(inner.x + 1, y, if (f.collapsed) "▸" else "▾", .{ .fg = col, .style = .{ .bold = true } });
    var nb: [16]u8 = undefined;
    const count = std.fmt.bufPrint(&nb, " {d}", .{servers.len}) catch "";
    const name = if (f.name.len > 0) f.name else i18n.tr("pasta");
    const right_w: i32 = if (mentions > 0) 3 else if (unread and f.collapsed) 1 else 0;
    const used = g.text(inner.x + 3, y, name, .{ .fg = col, .style = .{ .bold = true }, .max = inner.w - 3 - right_w - @as(i32, @intCast(count.len)) });
    _ = g.text(inner.x + 3 + used, y, count, .{ .fg = t.get(.tertiary_foreground) });
    // expandida, cada servidor mostra o próprio; recolhida, a pasta resume
    if (f.collapsed) {
        if (mentions > 0) badge(app, inner.x + inner.w - 1, y, mentions) else if (unread) g.put(inner.x + inner.w - 1, y, width.firstCp(t.glyph(.unread)) orelse '*', t.tuiColor(.unread), null, .{});
    }
    app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .folder = idx });
}

fn badge(app: *App, right: i32, y: i32, n: u32) void {
    var b: [8]u8 = undefined;
    const s = std.fmt.bufPrint(&b, "{d}", .{@min(n, 99)}) catch "!";
    _ = app.grid.textRight(right + 1, y, s, .{ .fg = Color.white, .bg = app.theme.get(.@"error"), .style = .{ .bold = true } });
}

fn channelGlyph(app: *App, ch: *const model.Channel) []const u8 {
    const t = &app.theme;
    return switch (ch.kind()) {
        .voice => t.glyph(.channel_voice),
        .dm => t.glyph(.channel_dm),
        .group => t.glyph(.channel_group),
        .saved => t.glyph(.saved_notes),
        else => t.glyph(.channel_text),
    };
}

fn drawChannels(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const title = if (app.currentServer()) |s| s.name else i18n.tr("mensagens diretas");
    const inner = panelBox(app, r, title, app.focus == .channels, .secondary_background);
    const a = app.fa();
    const Row = union(enum) { cat: []const u8, chan: *model.Channel, voice_user: []const u8 };
    var rows: std.ArrayList(Row) = .empty;
    if (app.currentServer()) |s| {
        const srows = app.store.serverChannelRows(a, s) catch &.{};
        for (srows) |sr| switch (sr) {
            .category => |cat| rows.append(a, .{ .cat = cat }) catch {},
            .channel => |ch| {
                rows.append(a, .{ .chan = ch }) catch {};
                if (ch.kind() == .voice) if (app.store.voice.get(ch._id)) |ps| for (ps.*) |p| rows.append(a, .{ .voice_user = p.id }) catch {};
            },
        };
    } else {
        const dms = app.store.directChannels(a) catch &.{};
        for (dms) |ch| rows.append(a, .{ .chan = ch }) catch {};
    }
    const vis: usize = @intCast(@max(0, inner.h));
    const max_scroll: i32 = @intCast(rows.items.len -| vis);
    app.chan_scroll = std.math.clamp(app.chan_scroll, 0, max_scroll);
    var y = inner.y;
    for (rows.items[@intCast(app.chan_scroll)..]) |row| {
        if (y >= inner.y + inner.h) break;
        switch (row) {
            .cat => |cat| {
                var lb: [96]u8 = undefined;
                const up = std.ascii.upperString(&lb, cat[0..@min(cat.len, lb.len)]);
                _ = g.text(inner.x, y, up, .{ .fg = t.get(.tertiary_foreground), .style = .{ .bold = true }, .max = inner.w });
            },
            .chan => |ch| {
                const sel = if (app.sel_channel) |id| std.mem.eql(u8, id, ch._id) else false;
                const in_voice = if (app.voice_channel) |vc| std.mem.eql(u8, vc, ch._id) else false;
                const muted = app.store.notif.isMuted(ch, sys.nowMs());
                const unread = !muted and app.store.isUnread(ch);
                const mentions = if (muted) 0 else app.store.mentions(ch._id);
                if (sel or in_voice) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
                if (sel) g.put(inner.x - 1, y, width.firstCp(t.glyph(.selected)) orelse '>', t.get(.accent), null, .{});
                var x = inner.x;
                if (ch.kind() == .dm) {
                    var other: ?*model.User = null;
                    for (ch.recipients orelse &.{}) |rid| if (!std.mem.eql(u8, rid, app.store.self_id)) {
                        other = app.store.users.get(rid);
                    };
                    x += g.text(x, y, statusGlyph(app, other), .{ .fg = statusColor(app, other) });
                } else {
                    const gcol = if (!in_voice) t.get(.tertiary_foreground) else if (app.voice_connected) t.get(.success) else t.get(.warning);
                    x += g.text(x, y, channelGlyph(app, ch), .{ .fg = gcol });
                }
                x += 1;
                // estado da voz à direita do nome: "conectando…" / "falhou"
                const failed = if (app.voice_error_channel) |ec| std.mem.eql(u8, ec, ch._id) else false;
                const tag: ?[]const u8 = if (in_voice and !app.voice_connected) i18n.tr("conectando…") else if (failed) i18n.tr("falhou") else null;
                const tag_w: i32 = if (tag) |tg| @intCast(width.strWidth(tg) + 2) else 0;
                const name = app.store.channelName(ch);
                _ = g.text(x, y, name, .{
                    .fg = if (sel or unread) t.get(.foreground) else if (muted) t.get(.tertiary_foreground) else t.get(.secondary_foreground),
                    .style = .{ .bold = unread or sel },
                    .max = inner.x + inner.w - x - tag_w - @as(i32, if (mentions > 0) 3 else 0),
                });
                if (tag) |tg| _ = g.textRight(inner.x + inner.w - 1, y, tg, .{ .fg = if (failed) t.get(.@"error") else t.get(.warning) });
                if (mentions > 0) badge(app, inner.x + inner.w - 1, y, mentions);
                app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .channel = a.dupe(u8, ch._id) catch "" });
            },
            .voice_user => |uid| {
                const speaking = app.voice_speaking.contains(uid);
                const gl = if (speaking) t.glyph(.voice_speaking) else "·";
                var x = inner.x + 2;
                x += g.text(x, y, gl, .{ .fg = if (speaking) t.get(.success) else t.get(.tertiary_foreground) });
                const sid = if (app.currentServer()) |s| s._id else null;
                if (sid) |id| app.requestMember(id, uid);
                app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .participant = uid });
                _ = g.text(x + 1, y, app.store.displayName(uid, sid), .{ .fg = t.get(.secondary_foreground), .max = inner.x + inner.w - x - 1 });
            },
        }
        y += 1;
    }
}

fn drawMembers(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const inner = panelBox(app, r, i18n.tr("membros"), app.focus == .members, .secondary_background);
    var list: std.ArrayList(members_mod.Entry) = .empty;
    const srv = app.currentServer();
    const sid: ?[]const u8 = if (srv) |s| s._id else null;
    if (srv) |s| {
        var it = app.store.members.map.iterator();
        while (it.next()) |e| {
            const m = e.value_ptr;
            if (!std.mem.eql(u8, m._id.server, s._id)) continue;
            const u = app.store.users.get(m._id.user);
            const online = if (u) |x| (x.online orelse false) and !std.mem.eql(u8, if (x.status) |st| st.presence orelse "" else "", "Invisible") else false;
            const hr = app.store.hoistRole(m._id.user, s._id);
            list.append(a, .{
                .id = m._id.user,
                .name = app.store.displayName(m._id.user, s._id),
                .online = online,
                .hoist_id = if (hr) |x| x.id else null,
                .hoist_rank = if (hr) |x| x.rank else 0,
            }) catch {};
        }
    } else if (app.currentChannel()) |ch| {
        for (ch.recipients orelse &.{}) |rid| {
            const u = app.store.users.get(rid);
            list.append(a, .{ .id = rid, .name = app.store.displayName(rid, null), .online = if (u) |x| x.online orelse false else false }) catch {};
        }
    }
    const rows = members_mod.build(a, list.items) catch return;
    const vis: usize = @intCast(@max(0, inner.h));
    app.member_scroll = std.math.clamp(app.member_scroll, 0, @as(i32, @intCast(rows.len -| vis)));
    var y = inner.y;
    for (rows[@intCast(app.member_scroll)..]) |row| {
        if (y >= inner.y + inner.h) break;
        switch (row) {
            .header => |h| {
                // cabeçalho do grupo: nome do cargo na cor (ou gradiente) dele
                var hb: [96]u8 = undefined;
                switch (h.group) {
                    .role => |rid| {
                        var name: []const u8 = "?";
                        var p: Paint = .{ .solid = t.get(.tertiary_foreground) };
                        if (srv) |s| for (s.roles) |rl| if (std.mem.eql(u8, rl.id, rid)) {
                            name = rl.name;
                            if (parsePaint(rl.colour)) |rp| p = rp;
                        };
                        var ub: [64]u8 = undefined;
                        const up = upperAscii(&ub, name);
                        const label = std.fmt.bufPrint(&hb, "{s} — {d}", .{ up, h.count }) catch "";
                        _ = drawPainted(g, inner.x, y, label, p, .{ .fg = p.first(), .style = .{ .bold = true }, .max = inner.w });
                    },
                    .online, .offline => {
                        const label = std.fmt.bufPrint(&hb, "{s} — {d}", .{ if (h.group == .online) i18n.tr("online") else i18n.tr("offline"), h.count }) catch "";
                        _ = g.text(inner.x, y, label, .{ .fg = t.get(.tertiary_foreground), .style = .{ .bold = true } });
                    },
                }
            },
            .member => |idx| {
                const e = list.items[idx];
                const u = app.store.users.get(e.id);
                var x = inner.x;
                if (t.layout.show_avatars and app.media.mode != .off) {
                    drawThumb(app, x, y, .avatars, avatarFile(app, e.id, sid), e.id, e.name);
                    x += 2;
                }
                x += g.text(x, y, statusGlyph(app, u), .{ .fg = statusColor(app, u) });
                x += 1;
                const base: Color = if (e.online) t.get(.foreground) else t.get(.tertiary_foreground);
                const p: Paint = if (sid) |s| memberPaint(app, e.id, s) orelse .{ .solid = base } else .{ .solid = base };
                x += drawPainted(g, x, y, e.name, p, .{ .fg = base, .max = inner.x + inner.w - x, .style = .{ .dim = !e.online } });
                if (u) |usr| if (usr.bot != null) {
                    _ = g.text(x + 1, y, "bot", .{ .fg = t.get(.accent), .max = inner.x + inner.w - x - 1 });
                };
                app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .member = e.id });
            },
        }
        y += 1;
    }
}

/// Maiúsculas para cabeçalhos de grupo: ASCII e Latin-1 (á→Á, ç→Ç…);
/// outros alfabetos passam como estão.
fn upperAscii(buf: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    var it: width.Iter = .{ .s = s };
    while (it.next()) |cp0| {
        var cp = cp0;
        if (cp < 128) {
            cp = std.ascii.toUpper(@intCast(cp));
        } else if (cp >= 0xE0 and cp <= 0xFE and cp != 0xF7) cp -= 0x20;
        var tmp: [8]u8 = undefined;
        const u = width.encode(cp, &tmp) catch continue;
        if (n + u.len > buf.len) break;
        @memcpy(buf[n..][0..u.len], u);
        n += u.len;
    }
    return buf[0..n];
}

// ---------------------------------------------------------------- chat

/// `img`: chave de uma imagem pronta que ocupa as colunas do texto (só espaços).
/// `deco`: enfeite visual (barra de citação) que não entra no texto copiado.
/// `hit`: o que o clique neste trecho faz (senão, seleciona a mensagem).
const Seg = struct { text: []const u8, fg: Color, bg: ?Color = null, style: Style = .{}, img: ?[]const u8 = null, deco: bool = false, hit: ?*const appm.HitAction = null };
/// Faixa de um anexo de imagem: esta linha mostra a faixa `band` de `bands`.
const ImgRow = struct { key: ?[]const u8, cols: i32, band: u16, bands: u16, n: u16 = 0 };
/// `wrap`: a linha continua na próxima por quebra automática (copiar junta
/// de volta: `.space` comeu um espaço na quebra, `.glue` cortou uma palavra).
const VRow = struct { segs: []const Seg, indent: i32 = 0, bg: ?Color = null, gap: bool = false, img: ?ImgRow = null, wrap: Wrap = .none };
const Wrap = enum { none, space, glue };

/// Monta linhas visuais (com quebra de palavra) a partir de segmentos.
const RowBuilder = struct {
    a: std.mem.Allocator,
    w: i32,
    indent: i32,
    rows: std.ArrayList(VRow) = .empty,
    cur: std.ArrayList(Seg) = .empty,
    col: i32 = 0,
    row_bg: ?Color = null,

    fn newline(self: *RowBuilder) void {
        self.rows.append(self.a, .{ .segs = self.cur.items, .indent = self.indent, .bg = self.row_bg }) catch {};
        self.cur = .empty;
        self.col = 0;
    }

    /// Quebra automática (a linha não acabou de verdade).
    fn wrapLine(self: *RowBuilder, kind: Wrap) void {
        self.newline();
        if (self.rows.items.len > 0) self.rows.items[self.rows.items.len - 1].wrap = kind;
    }

    fn avail(self: *const RowBuilder) i32 {
        return self.w - self.indent - self.col;
    }

    fn push(self: *RowBuilder, s: Seg) void {
        var rest = s.text;
        while (rest.len > 0) {
            // próxima "palavra" (incluindo espaços à frente)
            var end: usize = 0;
            while (end < rest.len and rest[end] == ' ') end += 1;
            while (end < rest.len and rest[end] != ' ' and rest[end] != '\n') end += 1;
            if (end == 0) end = 1;
            if (rest[0] == '\n') {
                self.newline();
                rest = rest[1..];
                continue;
            }
            const word = rest[0..end];
            const ww: i32 = @intCast(width.strWidth(word));
            const full = self.w - self.indent;
            if (ww <= self.avail()) {
                self.cur.append(self.a, .{ .text = word, .fg = s.fg, .bg = s.bg, .style = s.style, .deco = s.deco }) catch {};
                self.col += ww;
                rest = rest[end..];
            } else if (ww <= full and self.col > 0) {
                const trimmed = std.mem.trimStart(u8, rest, " ");
                self.wrapLine(if (trimmed.len != rest.len) .space else .glue);
                rest = trimmed;
            } else {
                // palavra maior que a linha: quebra por caractere
                var it: width.Iter = .{ .s = word };
                var cut: usize = 0;
                var acc: i32 = 0;
                while (true) {
                    const before = it.i;
                    const cp = it.next() orelse break;
                    const cw: i32 = width.width(cp);
                    if (acc + cw > self.avail()) {
                        cut = before;
                        break;
                    }
                    acc += cw;
                    cut = it.i;
                }
                if (cut == 0) {
                    if (self.col == 0) cut = std.unicode.utf8ByteSequenceLength(word[0]) catch 1 else {
                        self.wrapLine(.glue);
                        continue;
                    }
                }
                self.cur.append(self.a, .{ .text = word[0..cut], .fg = s.fg, .bg = s.bg, .style = s.style, .deco = s.deco }) catch {};
                self.col += acc;
                rest = rest[cut..];
                if (rest.len > 0 and rest[0] == '\n') self.newline() else self.wrapLine(.glue);
            }
        }
    }

    /// Imagem pequena inline (avatar/emoji): `cols` colunas, sem quebra no meio.
    fn pushImage(self: *RowBuilder, key: []const u8, cols: i32, bg: ?Color) void {
        if (cols > self.avail() and self.col > 0) self.newline();
        const sp = "        "[0..@intCast(@min(cols, 8))];
        self.cur.append(self.a, .{ .text = sp, .fg = Color.black, .bg = bg, .img = key }) catch {};
        self.col += cols;
    }

    /// Bloco de `rows` linhas para um anexo de imagem (key null = reservado/carregando).
    fn imageRows(self: *RowBuilder, key: ?[]const u8, cols: i32, rows: i32, n: u16) void {
        if (self.cur.items.len > 0) self.newline();
        var i: i32 = 0;
        while (i < rows) : (i += 1) self.rows.append(self.a, .{
            .segs = &.{},
            .indent = self.indent,
            .img = .{ .key = key, .cols = cols, .band = @intCast(i), .bands = @intCast(rows), .n = n },
        }) catch {};
    }

    /// Texto curto (nome) com tinta: gradiente vira um segmento por caractere.
    fn pushPainted(self: *RowBuilder, text: []const u8, p: Paint, style: Style) void {
        if (p == .solid) return self.push(.{ .text = text, .fg = p.solid, .style = style });
        const n = width.strWidth(text);
        var it: width.Iter = .{ .s = text };
        var i: usize = 0;
        while (true) {
            const before = it.i;
            const cp = it.next() orelse break;
            self.push(.{ .text = text[before..it.i], .fg = p.forChar(i, n), .style = style });
            i += width.width(cp);
        }
    }

    fn finish(self: *RowBuilder) []VRow {
        if (self.cur.items.len > 0 or self.rows.items.len == 0) self.newline();
        return self.rows.items;
    }
};

pub fn fmtTime(app: *App, buf: []u8, id: []const u8) []const u8 {
    const L = &app.theme.layout;
    if (L.timestamp == .off) return "";
    const ms = model.ulidTimestamp(id) orelse return "";
    const lt = sys.localTime(ms);
    const now = sys.localTime(@intCast(sys.nowMs()));
    const today = lt.yday == now.yday and lt.year == now.year;
    var w: std.Io.Writer = .fixed(buf);
    if (!today) w.print("{d:0>2}/{d:0>2} ", .{ lt.day, lt.mon }) catch {};
    if (L.timestamp == .h12) {
        const h12 = if (lt.hour % 12 == 0) 12 else lt.hour % 12;
        w.print("{d:>2}:{d:0>2}", .{ h12, lt.min }) catch {};
        if (L.show_seconds) w.print(":{d:0>2}", .{lt.sec}) catch {};
        w.writeAll(if (lt.hour < 12) "a" else "p") catch {};
    } else {
        w.print("{d:0>2}:{d:0>2}", .{ lt.hour, lt.min }) catch {};
        if (L.show_seconds) w.print(":{d:0>2}", .{lt.sec}) catch {};
    }
    return w.buffered();
}

pub fn authorName(app: *App, m: *const model.Message, server_id: ?[]const u8) []const u8 {
    if (m.masquerade) |mq| if (mq.name) |n| return n;
    if (m.webhook) |wh| return wh.name;
    return app.store.displayName(m.author, server_id);
}

fn authorPaint(app: *App, m: *const model.Message, server_id: ?[]const u8) Paint {
    if (m.masquerade) |mq| if (parsePaint(mq.colour)) |p| return p;
    if (memberPaint(app, m.author, server_id)) |p| return p;
    return .{ .solid = authorColor(app, m, server_id) };
}

fn authorColor(app: *App, m: *const model.Message, server_id: ?[]const u8) Color {
    const t = &app.theme;
    if (m.masquerade) |mq| if (parseColour(mq.colour)) |col| return col;
    if (t.layout.role_colors) if (parseColour(app.store.roleColour(m.author, server_id))) |col| return col;
    if (std.mem.eql(u8, m.author, app.store.self_id)) return t.get(.accent);
    return t.get(.foreground);
}

pub fn systemText(app: *App, a: std.mem.Allocator, s: model.SystemMessage, server_id: ?[]const u8) []const u8 {
    const who = if (s.id) |id| app.store.displayName(id, server_id) else i18n.tr("alguém");
    const by = if (s.by) |id| app.store.displayName(id, server_id) else i18n.tr("alguém");
    const t = s.type;
    const eq = std.mem.eql;
    const r = if (eq(u8, t, "text")) std.fmt.allocPrint(a, "{s}", .{s.content orelse ""}) else if (eq(u8, t, "user_joined")) i18n.allocPrint(a, "→ {s} entrou", .{who}) else if (eq(u8, t, "user_left")) i18n.allocPrint(a, "← {s} saiu", .{who}) else if (eq(u8, t, "user_kicked")) i18n.allocPrint(a, "{s} foi expulso", .{who}) else if (eq(u8, t, "user_banned")) i18n.allocPrint(a, "{s} foi banido", .{who}) else if (eq(u8, t, "user_added")) i18n.allocPrint(a, "{s} adicionou {s}", .{ by, who }) else if (eq(u8, t, "user_remove")) i18n.allocPrint(a, "{s} removeu {s}", .{ by, who }) else if (eq(u8, t, "channel_renamed")) i18n.allocPrint(a, "{s} renomeou o canal para {s}", .{ by, s.name orelse "?" }) else if (eq(u8, t, "message_pinned")) i18n.allocPrint(a, "{s} fixou uma mensagem", .{by}) else if (eq(u8, t, "call_started")) i18n.allocPrint(a, "{s} iniciou uma chamada", .{by}) else std.fmt.allocPrint(a, "[{s}]", .{t});
    return r catch "";
}

// ---------------------------------------------------------------- imagens

/// Avatar do usuário (o do servidor tem prioridade sobre o global).
pub fn avatarFile(app: *App, uid: []const u8, server_id: ?[]const u8) ?model.File {
    if (server_id) |sid| if (app.store.member(sid, uid)) |m| if (m.avatar) |f| return f;
    if (app.store.users.get(uid)) |u| return u.avatar;
    return null;
}

/// Cor estável (por id) para o bloco de iniciais quando não há imagem.
pub fn idColour(id: []const u8) Color {
    const pal = [_]Color{ .rgb(0x5b, 0x6e, 0xe1), .rgb(0xe1, 0x6b, 0x5b), .rgb(0x3b, 0xa5, 0x7a), .rgb(0xc7, 0x8b, 0x2a), .rgb(0x9b, 0x59, 0xb6), .rgb(0x2a, 0x9d, 0xc7), .rgb(0xc7, 0x4a, 0x8a), .rgb(0x6b, 0x7f, 0x3a) };
    var h: u32 = 2166136261;
    for (id) |b| h = (h ^ b) *% 16777619;
    return pal[h % pal.len];
}

/// Até 2 iniciais em maiúsculas (ASCII; outros alfabetos usam a 1ª letra).
pub fn initials(buf: *[8]u8, name: []const u8) []const u8 {
    var n: usize = 0;
    var take_next = true;
    var it: width.Iter = .{ .s = name };
    while (true) {
        const before = it.i;
        const cp = it.next() orelse break;
        if (cp == ' ' or cp == '-' or cp == '_') {
            take_next = true;
            continue;
        }
        const letter = if (cp < 128) std.ascii.isAlphanumeric(@intCast(cp)) else width.width(cp) == 1;
        if (!letter) {
            take_next = true;
            continue;
        }
        if (take_next) {
            const s = name[before..it.i];
            if (n + s.len > buf.len) break;
            @memcpy(buf[n..][0..s.len], s);
            if (s.len == 1) buf[n] = std.ascii.toUpper(buf[n]);
            n += s.len;
            if (n >= 2 or s.len > 1) break;
        }
        take_next = false;
    }
    if (n == 0) return "?";
    return buf[0..n];
}

/// Desenha um quadradinho 2×1: a imagem se estiver pronta, senão as iniciais.
pub fn drawThumb(app: *App, x: i32, y: i32, tag: @import("../media/service.zig").Tag, file: ?model.File, id: []const u8, name: []const u8) void {
    const g = &app.grid;
    if (file) |f| switch (app.media.lookup(tag, f._id)) {
        .ready => |r| {
            g.fill(.{ .x = x, .y = y, .w = 2, .h = 1 }, app.theme.get(.primary_background));
            g.image(.{ .key = r.key, .rect = .{ .x = x, .y = y, .w = 2, .h = 1 } });
            return;
        },
        else => {},
    };
    var ib: [8]u8 = undefined;
    const ini = initials(&ib, name);
    const col = idColour(id);
    g.fill(.{ .x = x, .y = y, .w = 2, .h = 1 }, col);
    _ = g.text(x + @as(i32, if (width.strWidth(ini) == 1) 1 else 0), y, ini, .{ .fg = col.contrasting(), .bg = col, .style = .{ .bold = true }, .max = 2 });
}

/// Segmento de avatar para o cabeçalho da mensagem (imagem ou iniciais).
fn pushAvatar(app: *App, rb: *RowBuilder, m: *const model.Message, server_id: ?[]const u8, name: []const u8) void {
    const file = if (m.masquerade == null) avatarFile(app, m.author, server_id) else null;
    if (file) |f| switch (app.media.lookup(.avatars, f._id)) {
        .ready => |r| return rb.pushImage(r.key, 2, null),
        else => {},
    };
    var ib: [8]u8 = undefined;
    const ini = rb.a.dupe(u8, initials(&ib, name)) catch "?";
    const col = idColour(m.author);
    const txt = if (width.strWidth(ini) == 1) std.fmt.allocPrint(rb.a, " {s}", .{ini}) catch " ?" else ini;
    rb.push(.{ .text = txt, .fg = col.contrasting(), .bg = col, .style = .{ .bold = true } });
}

/// Anexo de imagem inline (depois da linha com o nome do arquivo).
fn layoutImage(app: *App, rb: *RowBuilder, f: *const model.File, n: u16) void {
    const t = &app.theme;
    const dim = t.get(.tertiary_foreground);
    const sz = f.imageSize() orelse return;
    const cells = media.attachmentCells(sz.w, sz.h, app.font.cell_w, app.font.cell_h, t.layout.image_max_rows, rb.w - rb.indent - 1);
    if (cells.rows == 0) return;
    switch (app.media.lookup(.attachments, f._id)) {
        .ready => |r| rb.imageRows(r.key, cells.cols, cells.rows, n),
        .loading => {
            // reserva o espaço (a tela não pula quando a imagem chega)
            rb.imageRows(null, cells.cols, cells.rows, n);
        },
        .failed => |why| {
            rb.push(.{ .text = i18n.allocPrint(rb.a, "  ▫ imagem não exibida: {s}", .{why}) catch "", .fg = dim, .style = .{ .italic = true } });
            rb.newline();
        },
        .hidden => {
            rb.push(.{ .text = i18n.tr("  ▸ imagem oculta — v ou clique para ver"), .fg = t.get(.accent), .style = .{ .italic = true } });
            rb.newline();
        },
        .off => {},
    }
}

/// Spoilers da mensagem sendo montada estão revelados (`s` no modo NORMAL).
/// Estado do frame: layoutMessage liga/desliga antes dos spans.
var spoilers_open = false;

fn layoutMessage(app: *App, rb: *RowBuilder, m: *const model.Message, server_id: ?[]const u8, header: bool, ts_w: i32) void {
    spoilers_open = app.revealed.contains(m._id);
    defer spoilers_open = false;
    const t = &app.theme;
    const a = rb.a;
    const fg = t.get(.foreground);
    const dim = t.get(.tertiary_foreground);
    const compact = t.layout.density == .compact;
    // avatar 2×1 + espaço antes do nome (modo confortável); o corpo alinha com o nome
    const avatars = t.layout.show_avatars and !compact and app.media.mode != .off;
    const body_indent: i32 = if (avatars) 3 else 2;
    var tb: [32]u8 = undefined;

    // resposta
    if (m.replies) |reps| if (reps.len > 0) {
        rb.indent = if (compact) ts_w + 1 else body_indent;
        const ref = app.store.message(m.channel, reps[0]);
        rb.push(.{ .text = t.glyph(.reply), .fg = dim });
        if (ref) |rm| {
            rb.push(.{ .text = " ", .fg = dim });
            rb.pushPainted(authorName(app, rm, server_id), authorPaint(app, rm, server_id), .{ .bold = true, .dim = true });
            const preview = rm.content orelse i18n.tr("[anexo]");
            const first = plainInline(app, a, preview[0..@min(preview.len, std.mem.findScalar(u8, preview, '\n') orelse preview.len)], server_id);
            const room = @max(4, rb.avail() - 2);
            rb.push(.{ .text = " ", .fg = dim });
            const cut = truncateCols(first, @intCast(room));
            rb.push(.{ .text = cut, .fg = dim, .style = .{ .italic = true } });
        } else rb.push(.{ .text = i18n.tr(" mensagem fora do histórico carregado"), .fg = dim, .style = .{ .italic = true } });
        rb.newline();
    };

    if (m.system) |s| {
        rb.indent = 0;
        rb.push(.{ .text = fmtTime(app, &tb, m._id), .fg = t.tuiColor(.timestamp) });
        rb.push(.{ .text = "  ", .fg = dim });
        rb.push(.{ .text = systemText(app, a, s, server_id), .fg = dim, .style = .{ .italic = true } });
        rb.newline();
        return;
    }

    const name = authorName(app, m, server_id);
    const npaint = authorPaint(app, m, server_id);
    if (compact) {
        rb.indent = 0;
        const ts = fmtTime(app, &tb, m._id);
        rb.push(.{ .text = a.dupe(u8, ts) catch "", .fg = t.tuiColor(.timestamp) });
        if (ts.len > 0) rb.push(.{ .text = " ", .fg = dim });
        rb.pushPainted(name, npaint, .{ .bold = t.layout.bold_names });
        rb.push(.{ .text = " ", .fg = dim });
        rb.indent = ts_w + 1;
    } else if (header) {
        rb.indent = 0;
        if (avatars) {
            pushAvatar(app, rb, m, server_id, name);
            rb.push(.{ .text = " ", .fg = dim });
        }
        rb.pushPainted(name, npaint, .{ .bold = t.layout.bold_names });
        if (app.store.users.get(m.author)) |u| if (u.bot != null) rb.push(.{ .text = " [bot]", .fg = t.get(.accent) });
        if (m.masquerade != null) rb.push(.{ .text = i18n.tr(" [mascarado]"), .fg = dim });
        rb.push(.{ .text = "  ", .fg = dim });
        rb.push(.{ .text = a.dupe(u8, fmtTime(app, &tb, m._id)) catch "", .fg = t.tuiColor(.timestamp) });
        rb.newline();
        rb.indent = body_indent;
    } else rb.indent = body_indent;
    if (m.pinned) rb.push(.{ .text = i18n.tr("[fixada] "), .fg = t.get(.warning) });

    const body_fg = if (m.pending) dim else if (m.failed) t.get(.@"error") else fg;
    if (m.content) |content| if (content.len > 0) {
        const lines = markdown.parse(a, content) catch &.{};
        pushMarkdown(app, rb, lines, body_fg, server_id, .{});
        if (m.edited != null) {
            rb.push(.{ .text = " ", .fg = dim });
            rb.push(.{ .text = i18n.dyn(t.glyph(.edited)), .fg = dim, .style = .{ .italic = true } });
        }
        if (m.failed) rb.push(.{ .text = i18n.tr(" ✗ não enviada"), .fg = t.get(.@"error") });
        rb.newline();
        rb.row_bg = null;
    } else if (compact) rb.newline() else {} else if (compact) rb.newline();

    var n_img: u16 = 0;
    for (m.attachments orelse &.{}) |f| {
        var sb: [32]u8 = undefined;
        rb.push(.{ .text = t.glyph(.attachment), .fg = t.get(.accent) });
        rb.push(.{ .text = " ", .fg = dim });
        rb.push(.{ .text = f.filename, .fg = t.tuiColor(.link), .style = .{ .underline = true } });
        if (f.size > 0) rb.push(.{ .text = std.fmt.allocPrint(a, "  {s}", .{sys.fmtSize(&sb, f.size)}) catch "", .fg = dim });
        if (f.content_type.len > 0) rb.push(.{ .text = std.fmt.allocPrint(a, "  {s}", .{f.content_type}) catch "", .fg = dim });
        rb.newline();
        layoutImage(app, rb, &f, n_img);
        // mesma contagem do visualizador (só anexos com id e tamanho de imagem)
        if (f._id.len > 0 and f.imageSize() != null) n_img += 1;
    }
    // só anexo (sem texto): a marca de falha não sairia junto do corpo
    if (m.failed and (m.content == null or m.content.?.len == 0)) {
        rb.push(.{ .text = i18n.tr("✗ não enviada"), .fg = t.get(.@"error") });
        rb.newline();
    }
    for (m.embeds orelse &.{}) |e| {
        if (e.title == null and e.description == null) continue;
        rb.push(.{ .text = "┃ ", .fg = t.get(.accent) });
        if (e.site_name) |sn| rb.push(.{ .text = std.fmt.allocPrint(a, "{s} · ", .{sn}) catch "", .fg = dim });
        if (e.title) |ti| rb.push(.{ .text = ti, .fg = fg, .style = .{ .bold = true } });
        rb.newline();
        if (e.description) |d| {
            // embed de texto (bots) também tem markdown: menções de cargo,
            // usuário e canal, emojis… — mesmo caminho do corpo da mensagem
            const lines = markdown.parse(a, std.mem.trim(u8, d, "\n")) catch &.{};
            pushMarkdown(app, rb, lines, t.get(.secondary_foreground), server_id, .{ .prefix = .{ .text = "┃ ", .fg = t.get(.accent) }, .max_lines = 16 });
            rb.newline();
            rb.row_bg = null;
        }
    }
}

/// Reações embaixo da mensagem: clicar põe ou tira a minha, e o "+" do fim
/// abre o seletor. `idx`: a mensagem como `App.msg_sel`.
fn layoutReactions(app: *App, rb: *RowBuilder, m: *const model.Message, idx: usize) void {
    if (m.system != null) return;
    const list = emoji.shown(rb.a, m) catch return;
    if (list.len == 0) return;
    const t = &app.theme;
    const a = rb.a;
    const bg = t.get(.block).over(t.get(.primary_background));
    const id = a.dupe(u8, m._id) catch return;
    for (list) |r| {
        const mine = emoji.hasUser(r.users, app.store.self_id);
        const fg = if (mine) t.get(.accent) else t.get(.secondary_foreground);
        const hit = a.create(appm.HitAction) catch return;
        hit.* = .{ .reaction = .{ .msg = idx, .id = id, .e = a.dupe(u8, r.emoji) catch return } };
        const base: Seg = .{ .text = " ", .fg = fg, .bg = bg, .style = .{ .bold = mine }, .hit = hit };
        var face = base;
        face.text = r.emoji;
        if (@import("emojipicker.zig").isCustomId(r.emoji)) switch (app.media.lookup(.emojis, r.emoji)) {
            .ready => |im| {
                face.text = "  ";
                face.img = im.key;
            },
            else => face.text = if (app.store.emojis.get(r.emoji)) |x| std.fmt.allocPrint(a, ":{s}:", .{x.name}) catch ":emoji:" else ":emoji:",
        };
        var count = base;
        count.text = std.fmt.allocPrint(a, " {d} ", .{r.users.len}) catch return;
        // a reação vai inteira para a linha de baixo se não couber
        if (rb.col > 0 and segWidth(base) + segWidth(face) + segWidth(count) > rb.avail()) rb.newline();
        for ([_]Seg{ base, face, count }) |sg| pushRaw(rb, sg);
        pushRaw(rb, .{ .text = " ", .fg = fg });
    }
    // mensagem restrita às reações prontas: não há outra para escolher
    if (if (m.interactions) |i| !i.restrict_reactions else true) {
        const hit = a.create(appm.HitAction) catch return;
        hit.* = .{ .react_add = .{ .msg = idx, .id = id } };
        if (rb.avail() < 3) rb.newline();
        pushRaw(rb, .{ .text = " + ", .fg = t.get(.tertiary_foreground), .bg = bg, .hit = hit });
    }
    rb.newline();
}

fn truncateCols(s: []const u8, max: usize) []const u8 {
    var it: width.Iter = .{ .s = s };
    var w: usize = 0;
    while (true) {
        const before = it.i;
        const cp = it.next() orelse return s;
        w += width.width(cp);
        if (w > max) return s[0..before];
    }
}

/// Texto de uma linha sem marcação, para prévias (resposta): menções viram
/// @nome/#canal/@cargo e emojis :nome:, como no corpo da mensagem — senão a
/// prévia mostraria `<%01K…>` cru.
pub fn plainInline(app: *App, a: std.mem.Allocator, src: []const u8, server_id: ?[]const u8) []const u8 {
    const lines = markdown.parse(a, src) catch return src;
    if (lines.len == 0) return src;
    var out: std.ArrayList(u8) = .empty;
    for (lines[0].spans) |sp| {
        const piece: []const u8 = switch (sp.kind) {
            .text, .code, .link, .math => sp.text,
            .timestamp => fmtStamp(a, sp.ref) orelse sp.text,
            .spoiler => "▒▒▒",
            .mention_user => std.fmt.allocPrint(a, "@{s}", .{app.store.displayName(sp.ref, server_id)}) catch sp.text,
            .mention_channel => if (app.store.channels.get(sp.ref)) |ch| std.fmt.allocPrint(a, "#{s}", .{app.store.channelName(ch)}) catch sp.text else sp.text,
            .mention_role => if (roleById(app, sp.ref)) |r| std.fmt.allocPrint(a, "@{s}", .{r.name}) catch sp.text else i18n.tr("@cargo"),
            .emoji => if (app.store.emojis.get(sp.ref)) |n| std.fmt.allocPrint(a, ":{s}:", .{n.name}) catch sp.text else sp.text,
        };
        out.appendSlice(a, piece) catch return src;
    }
    return out.items;
}

fn roleById(app: *App, id: []const u8) ?*const model.RoleEntry {
    const s = app.currentServer() orelse return null;
    for (s.roles) |*r| if (std.mem.eql(u8, r.id, id)) return r;
    return null;
}

const meses = [_][]const u8{ "janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro" };
const dias_semana = [_][]const u8{ "domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado" };

/// <t:N:f> no fuso local (formatos t T d D f F R).
fn fmtStamp(a: std.mem.Allocator, ref: []const u8) ?[]const u8 {
    const st = markdown.timestampRef(ref) orelse return null;
    // fora de 1970..~5000: mostra cru
    if (st.secs < 0 or st.secs > 100_000_000_000) return null;
    const lt = sys.localTime(@as(u64, @intCast(st.secs)) * 1000);
    const mes = i18n.dyn(meses[@min(lt.mon -| 1, 11)]);
    return switch (st.fmt) {
        't' => std.fmt.allocPrint(a, "{d:0>2}:{d:0>2}", .{ lt.hour, lt.min }),
        'T' => std.fmt.allocPrint(a, "{d:0>2}:{d:0>2}:{d:0>2}", .{ lt.hour, lt.min, lt.sec }),
        'd' => std.fmt.allocPrint(a, "{d:0>2}/{d:0>2}/{d}", .{ lt.day, lt.mon, lt.year }),
        'D' => i18n.allocPrint(a, "{d} de {s} de {d}", .{ lt.day, mes, lt.year }),
        'F' => i18n.allocPrint(a, "{s}, {d} de {s} de {d} {d:0>2}:{d:0>2}", .{ i18n.dyn(dias_semana[@min(lt.wday, 6)]), lt.day, mes, lt.year, lt.hour, lt.min }),
        'R' => relTime(a, st.secs - @divTrunc(sys.nowMs(), 1000)),
        else => i18n.allocPrint(a, "{d} de {s} de {d} {d:0>2}:{d:0>2}", .{ lt.day, mes, lt.year, lt.hour, lt.min }),
    } catch null;
}

/// "em 3 dias" / "há 2 horas" (diferença em segundos; positivo = futuro).
fn relTime(a: std.mem.Allocator, diff: i64) ![]const u8 {
    const d: u64 = @abs(diff);
    const U = struct { secs: u64, um: []const u8, varios: []const u8 };
    const units = [_]U{
        .{ .secs = 365 * 86400, .um = i18n.tr("ano"), .varios = i18n.tr("anos") },
        .{ .secs = 30 * 86400, .um = i18n.tr("mês"), .varios = i18n.tr("meses") },
        .{ .secs = 86400, .um = i18n.tr("dia"), .varios = i18n.tr("dias") },
        .{ .secs = 3600, .um = i18n.tr("hora"), .varios = i18n.tr("horas") },
        .{ .secs = 60, .um = i18n.tr("minuto"), .varios = i18n.tr("minutos") },
    };
    for (units) |u| if (d >= u.secs) {
        const n = d / u.secs;
        const unit = if (n == 1) u.um else u.varios;
        return if (diff >= 0) i18n.allocPrint(a, "em {d} {s}", .{ n, unit }) else i18n.allocPrint(a, "há {d} {s}", .{ n, unit });
    };
    return a.dupe(u8, if (diff >= 0) i18n.tr("em alguns segundos") else i18n.tr("agora há pouco"));
}

const MdOpts = struct {
    /// segmento no começo de cada linha visual (ex.: "┃ " dos embeds)
    prefix: ?Seg = null,
    max_lines: usize = std.math.maxInt(usize),
};

/// Linhas de markdown → RowBuilder (mensagens, embeds, perfil, Discover).
/// Não fecha a última linha: quem chama decide (edited, ✗…).
fn pushMarkdown(app: *App, rb: *RowBuilder, lines: []const markdown.Line, body_fg: Color, server_id: ?[]const u8, o: MdOpts) void {
    const t = &app.theme;
    const code_bg = t.get(.block).over(t.get(.primary_background));
    var li: usize = 0;
    var emitted: usize = 0;
    while (li < lines.len) : (li += 1) {
        const ln = lines[li];
        if (emitted >= o.max_lines) {
            rb.newline();
            if (o.prefix) |p| rb.push(p);
            rb.push(.{ .text = "…", .fg = t.get(.tertiary_foreground) });
            return;
        }
        emitted += 1;
        // a linha anterior fecha com o fundo dela; só então troca o fundo
        if (li > 0) rb.newline();
        rb.row_bg = if (ln.code_block) code_bg else null;
        if (o.prefix) |p| rb.push(p);
        if (ln.table) |tb| {
            var end = li;
            while (end < lines.len and lines[end].table == tb) end += 1;
            pushTable(app, rb, lines[li..end], tb, body_fg, server_id, o.prefix);
            li = end - 1;
            continue;
        }
        var q: u8 = 0;
        while (q < ln.quote_depth) : (q += 1) rb.push(.{ .text = "▎ ", .fg = t.tuiColor(.quote), .deco = true });
        if (ln.rule) {
            const n: usize = @intCast(@max(1, @min(rb.avail(), 80)));
            rb.push(.{ .text = repeatStr(rb.a, "─", n), .fg = t.tuiColor(.border) });
            continue;
        }
        if (ln.list != .none) {
            const pad = repeatStr(rb.a, "  ", ln.list_depth);
            const bullets = [_][]const u8{ "•", "◦", "▪" };
            const mk = if (ln.list == .bullet) bullets[ln.list_depth % 3] else ln.marker;
            rb.push(.{ .text = std.fmt.allocPrint(rb.a, "{s}{s} ", .{ pad, mk }) catch "", .fg = t.get(.accent) });
        }
        // títulos 1 e 2 na cor de destaque; todos em negrito
        const fg = if (ln.heading and ln.level <= 2) t.get(.accent) else body_fg;
        for (ln.spans) |sp| pushSpan(app, rb, sp, fg, ln.quote, ln.heading, server_id);
    }
}

fn repeatStr(a: std.mem.Allocator, s: []const u8, n: usize) []const u8 {
    const out = a.alloc(u8, s.len * n) catch return "";
    for (0..n) |k| @memcpy(out[k * s.len ..][0..s.len], s);
    return out;
}

fn segWidth(sg: Seg) i32 {
    return if (sg.img != null) @intCast(sg.text.len) else @intCast(width.strWidth(sg.text));
}

/// Tabela GFM: colunas alinhadas com " │ "; se não couber, as colunas mais
/// largas encolhem e o texto quebra dentro da célula.
fn pushTable(app: *App, rb: *RowBuilder, rows: []const markdown.Line, tb: *const markdown.Table, body_fg: Color, server_id: ?[]const u8, prefix: ?Seg) void {
    const t = &app.theme;
    const a = rb.a;
    const cols = tb.cols;
    const sep = " │ ";
    const dim = t.tuiColor(.border);
    const pw: i32 = if (prefix) |p| segWidth(p) else 0;
    // larguras naturais
    const widths = a.alloc(i32, cols) catch return;
    @memset(widths, 1);
    for (rows) |r| for (r.cells, 0..) |cell, ci| {
        var tmp: RowBuilder = .{ .a = a, .w = 100_000, .indent = 0 };
        for (cell) |sp| pushSpan(app, &tmp, sp, body_fg, false, r.table_header, server_id);
        widths[ci] = @max(widths[ci], tmp.col);
    };
    // cabe na largura disponível? senão encolhe a mais larga, até 4 colunas
    const avail = rb.w - rb.indent - pw - @as(i32, @intCast(3 * (cols - 1)));
    var total: i32 = 0;
    for (widths) |w| total += w;
    while (total > avail) {
        var wi: usize = 0;
        for (widths, 0..) |w, ci| if (w > widths[wi]) {
            wi = ci;
        };
        if (widths[wi] <= 4) break;
        widths[wi] -= 1;
        total -= 1;
    }
    for (rows, 0..) |r, ri| {
        // cada célula vira linhas próprias com a largura da coluna
        const cell_rows = a.alloc([]VRow, cols) catch return;
        var height: usize = 1;
        for (r.cells, 0..) |cell, ci| {
            var cb: RowBuilder = .{ .a = a, .w = widths[ci], .indent = 0 };
            for (cell) |sp| pushSpan(app, &cb, sp, body_fg, false, r.table_header, server_id);
            cell_rows[ci] = cb.finish();
            height = @max(height, cell_rows[ci].len);
        }
        for (0..height) |k| {
            if (ri > 0 or k > 0) {
                rb.newline();
                if (prefix) |p| rb.push(p);
            }
            for (0..cols) |ci| {
                const segs: []const Seg = if (k < cell_rows[ci].len) cell_rows[ci][k].segs else &.{};
                var cw: i32 = 0;
                for (segs) |sg| cw += segWidth(sg);
                const free = @max(0, widths[ci] - cw);
                const left: i32 = switch (tb.aligns[ci]) {
                    .left => 0,
                    .right => free,
                    .center => @divTrunc(free, 2),
                };
                pushRaw(rb, .{ .text = repeatStr(a, " ", @intCast(left)), .fg = body_fg });
                for (segs) |sg| pushRaw(rb, sg);
                pushRaw(rb, .{ .text = repeatStr(a, " ", @intCast(free - left)), .fg = body_fg });
                if (ci + 1 < cols) pushRaw(rb, .{ .text = sep, .fg = dim });
            }
        }
        if (r.table_header) {
            rb.newline();
            if (prefix) |p| rb.push(p);
            for (0..cols) |ci| {
                pushRaw(rb, .{ .text = repeatStr(a, "─", @intCast(widths[ci])), .fg = dim });
                if (ci + 1 < cols) pushRaw(rb, .{ .text = "─┼─", .fg = dim });
            }
        }
    }
}

/// Segmento já medido/quebrado: entra como está (sem nova quebra de palavra).
fn pushRaw(rb: *RowBuilder, sg: Seg) void {
    if (sg.text.len == 0) return;
    rb.cur.append(rb.a, sg) catch return;
    rb.col += segWidth(sg);
}

fn pushSpan(app: *App, rb: *RowBuilder, sp: markdown.Span, body_fg: Color, quote: bool, heading: bool, server_id: ?[]const u8) void {
    const t = &app.theme;
    const a = rb.a;
    const st: Style = .{ .bold = sp.bold or heading, .italic = sp.italic or quote, .strike = sp.strike, .underline = sp.underline };
    switch (sp.kind) {
        .text => rb.push(.{ .text = sp.text, .fg = if (quote) t.tuiColor(.quote) else body_fg, .style = st }),
        .code => rb.push(.{ .text = sp.text, .fg = t.tuiColor(.code_fg), .bg = t.get(.block).over(t.get(.primary_background)) }),
        // fórmula: o texto cru (KaTeX não cabe numa grade), em itálico
        .math => rb.push(.{ .text = sp.text, .fg = t.tuiColor(.code_fg), .bg = t.get(.block).over(t.get(.primary_background)), .style = .{ .italic = true } }),
        .timestamp => rb.push(.{ .text = fmtStamp(a, sp.ref) orelse sp.text, .fg = body_fg, .bg = t.get(.block).over(t.get(.primary_background)) }),
        .spoiler => {
            const bgc = t.get(.tertiary_background);
            // revelado: texto legível sobre o mesmo fundo (continua marcado)
            rb.push(.{ .text = sp.text, .fg = if (spoilers_open) body_fg else bgc, .bg = bgc });
        },
        .mention_user => {
            const me = std.mem.eql(u8, sp.ref, app.store.self_id);
            const name = std.fmt.allocPrint(a, "@{s}", .{app.store.displayName(sp.ref, server_id)}) catch sp.text;
            rb.push(.{ .text = name, .fg = if (me) t.get(.warning) else t.get(.accent), .bg = if (me) t.get(.mention).over(t.get(.primary_background)) else null, .style = .{ .bold = true } });
        },
        .mention_channel => {
            const name = if (app.store.channels.get(sp.ref)) |ch| std.fmt.allocPrint(a, "#{s}", .{app.store.channelName(ch)}) catch sp.text else sp.text;
            rb.push(.{ .text = name, .fg = t.tuiColor(.link), .style = .{ .bold = true } });
        },
        .mention_role => {
            // <%id>: nome e cor (ou gradiente) do cargo
            var name: []const u8 = i18n.tr("@cargo");
            var p: Paint = .{ .solid = t.get(.accent) };
            if (roleById(app, sp.ref)) |r| {
                name = std.fmt.allocPrint(a, "@{s}", .{r.name}) catch name;
                if (parsePaint(r.colour)) |rp| p = rp;
            }
            rb.pushPainted(name, p, .{ .bold = true });
        },
        .emoji => {
            // emoji do servidor como imagem 2×1 (enquanto carrega: :nome:)
            switch (app.media.lookup(.emojis, sp.ref)) {
                .ready => |r| return rb.pushImage(r.key, 2, null),
                else => {},
            }
            const name = if (app.store.emojis.get(sp.ref)) |n| std.fmt.allocPrint(a, ":{s}:", .{n.name}) catch sp.text else ":emoji:";
            rb.push(.{ .text = name, .fg = t.get(.warning) });
        },
        .link => {
            rb.push(.{ .text = sp.text, .fg = t.tuiColor(.link), .style = .{ .underline = true } });
            // link mascarado: mostra o domínio real
            if (!std.mem.eql(u8, sp.text, sp.ref)) {
                const host = markdown.urlHost(sp.ref);
                rb.push(.{ .text = std.fmt.allocPrint(a, " ⟨{s}⟩", .{host}) catch "", .fg = t.get(.tertiary_foreground) });
            }
        },
    }
}

fn drawChat(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const ch = app.currentChannel();
    var title_buf: [128]u8 = undefined;
    const title = if (ch) |cc| std.fmt.bufPrint(&title_buf, "{s} {s}", .{ channelGlyph(app, cc), app.store.channelName(cc) }) catch "" else "toca";
    const topic = if (ch) |cc| cc.description else null;
    const chat_focus = app.focus == .messages or app.focus == .input or app.focus == .voice_panel;
    const bg = t.get(.primary_background);
    var inner: Rect = undefined;
    if (t.border == .none) {
        g.fill(r, bg);
        _ = g.text(r.x + 1, r.y, title, .{ .fg = t.get(.accent), .style = .{ .bold = true } });
        inner = r;
        _ = inner.takeTop(1);
    } else {
        g.box(r, .{
            .border = t.border,
            .fg = if (chat_focus) t.tuiColor(.border_focus) else t.tuiColor(.border),
            .bg = bg,
            .title = title,
            .title_fg = if (chat_focus) t.get(.accent) else t.tuiColor(.title),
            .title_right = if (topic) |tp| truncateCols(tp[0..@min(tp.len, std.mem.findScalar(u8, tp, '\n') orelse tp.len)], @intCast(@max(0, @divTrunc(r.w, 2)))) else null,
        });
        inner = r.inset(1);
    }
    const pad: i32 = t.layout.padding;
    inner = inner.insetX(pad);
    if (ch == null) {
        const msg = i18n.tr("escolha um canal (Ctrl+K)");
        _ = g.text(inner.x + @divTrunc(inner.w - @as(i32, @intCast(msg.len)), 2), inner.y + @divTrunc(inner.h, 2), msg, .{ .fg = t.get(.tertiary_foreground) });
        return;
    }

    // ---- tela da call (Tab no canal de voz): ocupa o chat inteiro
    if (ch.?.kind() == .voice and app.focus == .voice_panel and inner.h >= 8) {
        @import("callview.zig").drawStage(app, inner, ch.?);
        return;
    }

    // ---- painel de voz (canais de voz): topo do chat + separador
    const vrows = voicePanelRows(app, ch.?);
    if (vrows > 0 and inner.h > vrows + 4) {
        const vp = inner.takeTop(vrows);
        drawVoicePanel(app, vp, ch.?);
        const sep = inner.takeTop(1);
        if (t.border != .none) g.separator(r, sep.y, .{ .border = t.border, .fg = if (chat_focus) t.tuiColor(.border_focus) else t.tuiColor(.border) });
    }
    if (!ch.?.hasChat()) {
        const msg = i18n.tr("canal de voz antigo — sem chat de texto");
        _ = g.text(inner.x + @divTrunc(inner.w - @as(i32, @intCast(width.strWidth(msg))), 2), inner.y + @divTrunc(inner.h, 2), msg, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
        return;
    }

    // ---- input
    // botão do seletor de emoji na ponta direita do campo
    const emoji_btn: i32 = if (inner.w >= 40) 4 else 0;
    const in_w = inner.w - 3 - emoji_btn;
    const in_rows: i32 = @intCast(std.math.clamp(app.input.rows(in_w), 1, 8));
    var extra: i32 = 0;
    if (app.reply_to != null or app.editing != null) extra = 1;
    // anexo pendente: linha (arquivo) ou bloco com a prévia (imagem)
    const staged: []const appm.Staged = if (app.editing == null) app.stagedHere() else &.{};
    const any_img = for (staged) |st| {
        if (st.image) break true;
    } else false;
    const st_rows: i32 = if (staged.len == 0) 0 else if (any_img and inner.h >= 18) staged_img_rows else 2;
    var bottom = inner.takeBottom(in_rows + extra + st_rows + 1);
    const typing_row = bottom.takeTop(1);
    // separador
    if (t.border != .none) g.separator(r, typing_row.y, .{ .border = t.border, .fg = if (chat_focus) t.tuiColor(.border_focus) else t.tuiColor(.border) });
    drawTyping(app, .{ .x = typing_row.x, .y = typing_row.y, .w = typing_row.w, .h = 1 });
    if (extra > 0) {
        const er = bottom.takeTop(1);
        if (app.editing != null) {
            _ = g.text(er.x, er.y, i18n.tr("✎ editando mensagem — Enter salva · Esc cancela"), .{ .fg = t.get(.warning) });
        } else if (app.reply_to) |rid| {
            const rm = app.store.message(app.sel_channel.?, rid);
            const who = if (rm) |m| authorName(app, m, if (app.currentServer()) |s| s._id else null) else "?";
            _ = g.text(er.x, er.y, i18n.allocPrint(a, "{s} respondendo a {s}{s} — Esc cancela", .{ t.glyph(.reply), who, if (app.reply_mention) i18n.tr(" (com menção)") else "" }) catch "", .{ .fg = t.get(.accent) });
        }
    }
    if (staged.len > 0) drawStaged(app, bottom.takeTop(st_rows), staged);
    const insert = app.mode == .insert and app.focus == .input;
    const in_bg = t.tuiColor(.input_bg);
    g.fill(bottom, in_bg);
    _ = g.text(bottom.x, bottom.y, t.glyph(.prompt), .{ .fg = if (insert) t.tuiColor(.mode_insert) else t.get(.tertiary_foreground), .style = .{ .bold = true }, .bg = in_bg, .max = 2 });
    var place_buf: [96]u8 = undefined;
    const placeholder = i18n.bufPrint(&place_buf, "mensagem para {s}", .{if (ch) |cc| app.store.channelName(cc) else ""}) catch "";
    app.input.render(g, .{ .x = bottom.x + 2, .y = bottom.y, .w = in_w, .h = in_rows }, .{
        .fg = t.get(.foreground),
        .bg = in_bg,
        .placeholder = placeholder,
        .placeholder_fg = t.get(.tertiary_foreground),
        .focused = insert and app.overlay == .none,
    });
    app.addHit(bottom, .{ .input = {} });
    if (emoji_btn > 0) {
        const bx = bottom.x + bottom.w - emoji_btn;
        _ = g.text(bx + 1, bottom.y, "🙂", .{ .fg = t.get(.foreground), .bg = in_bg });
        app.addHit(.{ .x = bx, .y = bottom.y, .w = emoji_btn, .h = 1 }, .{ .command = .emoji });
    }

    // ---- mensagens
    drawMessages(app, inner);
    // ---- autocompletar: por cima das mensagens, colado no separador
    drawCompletion(app, inner, typing_row.y);
}

const staged_img_rows: i32 = 7;

/// Anexos pendentes acima do campo, lado a lado: prévia (imagem,
/// decodificada no processo isolado), nome, tamanho e o "✕" de cada um.
fn drawStaged(app: *App, r: Rect, list: []const appm.Staged) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const n: i32 = @intCast(list.len);
    const tw = std.math.clamp(@divTrunc(r.w, @max(n, 1)) - 1, 14, 28);
    // com prévia: miniatura em cima, nome embaixo; sem: só a linha dos nomes
    const thumb_h = r.h - 2;
    const name_y = r.y + @max(0, thumb_h);
    for (list, 0..) |st, i| {
        const x = r.x + @as(i32, @intCast(i)) * (tw + 1);
        if (x + 6 > r.x + r.w) break;
        const w = @min(tw, r.x + r.w - x);
        if (thumb_h > 0) {
            var kb: [64]u8 = undefined;
            const k = std.fmt.bufPrint(&kb, "local-{s}", .{st.idSlice()}) catch "";
            const muted: grid_mod.Grid.TextOpts = .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = w };
            if (!st.image) {
                _ = g.text(x, r.y, i18n.tr("(arquivo)"), muted);
            } else switch (app.media.lookupKey(k)) {
                .ready => |im| {
                    const cells = media.attachmentCells(im.w, im.h, app.font.cell_w, app.font.cell_h, thumb_h, w);
                    var row: i32 = 0;
                    while (row < cells.rows) : (row += 1) g.image(.{
                        .key = im.key,
                        .rect = .{ .x = x, .y = r.y + row, .w = cells.cols, .h = 1 },
                        .band = @intCast(row),
                        .bands = @intCast(cells.rows),
                        .total_w = cells.cols,
                    });
                },
                .loading => _ = g.text(x, r.y, i18n.tr("gerando prévia…"), muted),
                .failed => |why| _ = g.text(x, r.y, i18n.allocPrint(a, "sem prévia: {s}", .{why}) catch "", muted),
                else => {},
            }
        }
        var sb: [32]u8 = undefined;
        // tile estreito: só o nome (o tamanho cortaria o nome no meio)
        const label = if (w < 24) st.name else std.fmt.allocPrint(a, "{s} · {s}", .{ st.name, sys.fmtSize(&sb, st.data.len) }) catch "";
        const used = g.text(x, name_y, label, .{ .fg = t.get(.foreground), .style = .{ .bold = true }, .max = @max(0, w - 4) });
        const bx = x + used + 1;
        _ = g.text(bx, name_y, "✕", .{ .fg = t.get(.@"error"), .bg = t.get(.secondary_background), .style = .{ .bold = true } });
        app.addHit(.{ .x = bx - 1, .y = name_y, .w = 3, .h = 1 }, .{ .unstage = i });
    }
    var hb: [128]u8 = undefined;
    const hint = i18n.bufPrint(&hb, "{d}/{d} anexos · Enter envia com o texto · Backspace no campo vazio tira o último", .{ list.len, appm.max_attachments }) catch "";
    _ = g.text(r.x, r.y + r.h - 1, hint, .{ .fg = t.get(.tertiary_foreground), .max = r.w });
}

/// Digitando o argumento de um /comando: uma linha com o que ele espera.
fn drawCommandHint(app: *App, area: Rect, bottom_y: i32) void {
    if (app.mode != .insert or app.focus != .input) return;
    const text = app.input.slice();
    if (text.len < 2 or text[0] != '/') return;
    const sp = std.mem.findScalar(u8, text, ' ') orelse return;
    const cmd = commands.fromSlash(text[1..sp]) orelse return;
    const inf = commands.info(cmd);
    const g = &app.grid;
    const t = &app.theme;
    const line = i18n.allocPrint(app.fa(), " /{s} <{s}> — {s}{s}{s} · Enter executa ", .{ inf.name(), inf.arg orelse i18n.tr("nada"), inf.label, if (inf.key.len > 0) " · " else "", inf.key }) catch return;
    const w: i32 = @intCast(@min(width.strWidth(line), @as(usize, @intCast(@max(area.w, 0)))));
    const r: Rect = .{ .x = area.x, .y = bottom_y - 1, .w = w, .h = 1 };
    g.occlude(r);
    g.fill(r, t.get(.secondary_background));
    _ = g.text(r.x, r.y, line, .{ .fg = t.get(.accent), .bg = t.get(.secondary_background), .max = r.w });
}

/// Lista do autocompletar (@ % # : /) logo acima do campo.
fn drawCompletion(app: *App, area: Rect, bottom_y: i32) void {
    app.refreshCompletion();
    if (!app.completionVisible()) return drawCommandHint(app, area, bottom_y);
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const items = app.comp_items;
    const n: i32 = @intCast(items.len);
    const is_cmd = items.len > 0 and items[0].kind == .command;
    const w: i32 = @min(area.w, @as(i32, if (is_cmd) 100 else 56));
    const h: i32 = n + 2;
    if (area.h < h + 1 or w < 16) return;
    const box: Rect = .{ .x = area.x, .y = bottom_y - h, .w = w, .h = h };
    const bg = t.get(.secondary_background);
    g.occlude(box);
    g.box(box, .{ .border = if (t.border == .none) .single else t.border, .fg = t.tuiColor(.border_focus), .bg = bg, .title = if (is_cmd) i18n.tr("comandos") else i18n.tr("completar"), .title_right = if (is_cmd) i18n.tr("Enter executa · Tab completa · Esc") else i18n.tr("Tab/Enter · Esc"), .bold_title = false });
    const sid = if (app.currentChannel()) |ch| ch.server else null;
    for (items, 0..) |it, i| {
        const y = box.y + 1 + @as(i32, @intCast(i));
        const sel = i == app.comp_sel;
        const row: Rect = .{ .x = box.x + 1, .y = y, .w = box.w - 2, .h = 1 };
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(row, rbg);
        if (sel) g.put(row.x, y, width.firstCp(t.glyph(.selected)) orelse '>', t.get(.accent), rbg, .{});
        var x = row.x + 2;
        const detail_w: i32 = @intCast(@min(width.strWidth(it.detail), 20));
        const max_name = row.w - 4 - detail_w - 3;
        switch (it.kind) {
            .command => {
                const inf = commands.info(it.cmd.?);
                x += g.text(x, y, it.label, .{ .fg = t.get(.accent), .bg = rbg, .style = .{ .bold = true }, .max = 24 });
                if (inf.arg) |ar| x += g.text(x + 1, y, std.fmt.allocPrint(a, "<{s}>", .{ar}) catch "", .{ .fg = t.get(.tertiary_foreground), .bg = rbg, .max = 22 }) + 1;
                const desc_x = @max(x + 2, row.x + @min(30, @divTrunc(row.w, 3)));
                _ = g.text(desc_x, y, inf.label, .{ .fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground), .bg = rbg, .max = row.x + row.w - desc_x - detail_w - 3 });
            },
            .user => {
                drawThumb(app, x, y, .avatars, avatarFile(app, it.ref, sid), it.ref, it.label[1..]);
                x += 3;
                const p = memberPaint(app, it.ref, sid) orelse Paint{ .solid = t.get(.foreground) };
                x += drawPainted(g, x, y, it.label, p, .{ .fg = t.get(.foreground), .bg = rbg, .style = .{ .bold = true }, .max = max_name });
            },
            .role => {
                const role = roleById(app, it.ref);
                const p = if (role) |r| parsePaint(r.colour) orelse Paint{ .solid = t.get(.foreground) } else Paint{ .solid = t.get(.foreground) };
                x += drawPainted(g, x, y, it.label, p, .{ .fg = t.get(.foreground), .bg = rbg, .style = .{ .bold = true }, .max = max_name });
            },
            .channel => {
                x += g.text(x, y, it.label, .{ .fg = t.get(.foreground), .bg = rbg, .max = max_name });
            },
            .emoji => {
                if (it.raw == null) {
                    // unicode: o próprio emoji na frente (coluna fixa: alguns
                    // ocupam 1 célula, outros 2)
                    _ = g.text(x, y, it.detail, .{ .fg = t.get(.foreground), .bg = rbg, .max = 2 });
                    x += 3;
                } else {
                    switch (app.media.lookup(.emojis, it.ref)) {
                        .ready => |r| g.image(.{ .key = r.key, .rect = .{ .x = x, .y = y, .w = 2, .h = 1 } }),
                        else => {},
                    }
                    x += 3;
                }
                x += g.text(x, y, it.label, .{ .fg = t.get(.foreground), .bg = rbg, .max = max_name });
            },
        }
        if (it.detail.len > 0 and !(it.kind == .emoji and it.raw == null)) {
            _ = g.textRight(row.x + row.w - 2, y, it.detail, .{ .fg = t.get(.tertiary_foreground), .bg = rbg, .max = 20 });
        }
        app.addHit(row, .{ .completion = i });
    }
}

/// Barrinha (1 célula) com o nível do microfone em dB.
fn micBar(v: *voice.Session) []const u8 {
    const lvl = v.inLevel();
    const db = if (lvl > 0.0001) 20.0 * std.math.log10(lvl) else -80.0;
    const n: usize = @intFromFloat(std.math.clamp((db + 60.0) / 60.0 * 8.0, 0, 8));
    const bars = [_][]const u8{ " ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" };
    return bars[n];
}

/// Altura do painel de voz no topo do chat (0 = canal não é de voz).
fn voicePanelRows(app: *App, ch: *const model.Channel) i32 {
    _ = app;
    return if (ch.kind() == .voice) 2 else 0;
}

/// Painel de chamada: estado + botão entrar/sair, e os participantes.
fn drawVoicePanel(app: *App, r: Rect, ch: *const model.Channel) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const here = app.inVoiceHere();
    const failed = if (app.voice_error_channel) |ec| std.mem.eql(u8, ec, ch._id) else false;
    const focused = app.focus == .voice_panel;
    const parts: []const model.VoiceParticipant = if (app.store.voice.get(ch._id)) |ps| ps.* else &.{};

    // ---- linha 1: estado à esquerda, botão à direita
    var x = r.x;
    const y = r.y;
    const State = struct { glyph: []const u8, text: []const u8, col: Color, button: []const u8 };
    const st: State = if (here and app.voice_connected)
        .{ .glyph = "●", .text = i18n.tr("na chamada"), .col = t.get(.success), .button = i18n.tr("Sair · Alt+L") }
    else if (here)
        .{ .glyph = "…", .text = i18n.tr("conectando à chamada"), .col = t.get(.warning), .button = i18n.tr("Cancelar · Alt+L") }
    else if (failed)
        .{ .glyph = "✗", .text = app.voice_error orelse i18n.tr("falhou"), .col = t.get(.@"error"), .button = i18n.tr("Tentar de novo · Alt+J") }
    else if (app.voice_channel != null)
        .{ .glyph = t.glyph(.channel_voice), .text = i18n.tr("chamada de voz"), .col = t.get(.tertiary_foreground), .button = i18n.tr("Trocar para cá · Alt+J") }
    else
        .{ .glyph = t.glyph(.channel_voice), .text = i18n.tr("chamada de voz"), .col = t.get(.tertiary_foreground), .button = i18n.tr("Entrar · Alt+J") };

    const btn = std.fmt.allocPrint(a, " {s} ", .{st.button}) catch "";
    const btn_w: i32 = @intCast(width.strWidth(btn));
    const btn_x = r.x + r.w - btn_w;
    // botão da tela da call (cartões, menu dos participantes)
    const call_btn = i18n.tr(" Ver call · Tab ");
    const call_w: i32 = @intCast(width.strWidth(call_btn));
    const call_x = btn_x - call_w - 1;
    const lim = call_x - 1;
    x += g.text(x, y, st.glyph, .{ .fg = st.col, .style = .{ .bold = true } }) + 1;
    x += g.text(x, y, st.text, .{ .fg = st.col, .style = .{ .bold = here or failed }, .max = lim - x });
    if (here and app.voice_connected) {
        if (app.voice_deafened) {
            x += g.text(x, y, i18n.tr(" · ensurdecido"), .{ .fg = t.get(.@"error"), .max = lim - x });
        } else if (app.pttMode()) {
            if (app.voice_ptt_held) {
                x += g.text(x, y, i18n.tr(" · falando"), .{ .fg = t.get(.success), .style = .{ .bold = true }, .max = lim - x });
            } else {
                const hint = i18n.allocPrint(a, " · segure {s} para falar", .{app.cfg.ptt_key}) catch "";
                x += g.text(x, y, hint, .{ .fg = t.get(.tertiary_foreground), .max = lim - x });
            }
        } else if (app.voice_muted) {
            x += g.text(x, y, i18n.tr(" · mudo"), .{ .fg = t.get(.@"error"), .max = lim - x });
        }
        if (app.voice) |v| if (lim - x > 8) {
            x += g.text(x, y, "  mic ", .{ .fg = t.get(.tertiary_foreground) });
            x += g.text(x, y, micBar(v), .{ .fg = if (app.voice_muted) t.get(.tertiary_foreground) else t.get(.success), .bg = t.get(.block) });
        };
    } else if (!here and !failed and parts.len > 0) {
        const n = i18n.allocPrint(a, " · {d} na chamada", .{parts.len}) catch "";
        x += g.text(x, y, n, .{ .fg = t.get(.tertiary_foreground), .max = lim - x });
    }
    // botão: destacado quando o painel tem foco (Enter aciona)
    const btn_bg = if (focused) t.get(.accent) else t.get(.block);
    const btn_fg = if (focused) btn_bg.contrasting() else if (here) t.get(.@"error") else t.get(.accent);
    _ = g.text(btn_x, y, btn, .{ .fg = btn_fg, .bg = btn_bg, .style = .{ .bold = true } });
    app.addHit(.{ .x = btn_x, .y = y, .w = btn_w, .h = 1 }, .{ .voice_toggle = {} });
    if (call_x > r.x + 10) {
        _ = g.text(call_x, y, call_btn, .{ .fg = t.get(.accent), .bg = t.get(.block), .style = .{ .bold = true } });
        app.addHit(.{ .x = call_x, .y = y, .w = call_w, .h = 1 }, .{ .call_button = .stage });
    }
    if (focused) g.put(r.x - 1, y, width.firstCp(t.glyph(.selected)) orelse '>', t.get(.accent), null, .{});

    // ---- linha 2: participantes como chips (quem fala em destaque)
    if (r.h < 2) return;
    const y2 = y + 1;
    if (parts.len == 0) {
        _ = g.text(r.x + 2, y2, i18n.tr("ninguém na chamada"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = r.w - 2 });
        return;
    }
    const server_id = if (app.currentServer()) |s| s._id else null;
    const names = a.alloc([]const u8, parts.len) catch return;
    const widths = a.alloc(usize, parts.len) catch return;
    for (parts, names, widths) |p, *nm, *w| {
        // volume local diferente do normal aparece junto do nome
        const vol = app.userVolume(p.id);
        if (server_id) |sid| app.requestMember(sid, p.id); // nome/cargo de quem só está na call
        const base = app.store.displayName(p.id, server_id);
        nm.* = if (vol == 100) base else std.fmt.allocPrint(a, "{s} {d}%", .{ base[0..@min(base.len, 64)], vol }) catch base;
        w.* = 2 + @min(width.strWidth(nm.*), 24); // glifo + espaço + nome (cortado em 24)
    }
    const avail: usize = @intCast(@max(0, r.w - 2));
    const shown = chips.fit(widths, avail);
    var cx = r.x + 2;
    for (parts[0..shown], names[0..shown], 0..) |p, nm, i| {
        if (i > 0) cx += @intCast(chips.gap);
        const speaking = app.voice_speaking.contains(p.id);
        // escolhido com ←→ no painel: +/- ajusta o volume, 0 silencia
        const chosen = focused and if (@import("callview.zig").selected(app)) |tl| std.mem.eql(u8, tl.uid, p.id) else false;
        const silenced = app.userVolume(p.id) == 0;
        const gl = if (silenced) "×" else if (speaking) t.glyph(.voice_speaking) else "·";
        const bg: ?Color = if (chosen) t.tuiColor(.selection_bg) else null;
        cx += g.text(cx, y2, gl, .{ .fg = if (silenced) t.get(.@"error") else if (speaking) t.get(.success) else t.get(.tertiary_foreground), .bg = bg });
        if (chosen) g.put(cx, y2, ' ', t.get(.foreground), bg, .{});
        cx += 1;
        app.addHit(.{ .x = cx - 2, .y = y2, .w = @intCast(@min(width.strWidth(nm), 24) + 2), .h = 1 }, .{ .participant = p.id });
        cx += g.text(cx, y2, nm, .{
            .fg = if (chosen) t.get(.accent) else if (silenced) t.get(.tertiary_foreground) else if (speaking) t.get(.success) else t.get(.secondary_foreground),
            .bg = bg,
            .style = .{ .bold = speaking or chosen, .strike = silenced },
            .max = 24,
        });
    }
    if (shown < parts.len) {
        if (shown > 0) cx += @intCast(chips.gap);
        _ = g.text(cx, y2, std.fmt.allocPrint(a, "+{d}", .{parts.len - shown}) catch "", .{ .fg = t.get(.tertiary_foreground) });
    }
}

fn drawTyping(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const ch = app.sel_channel orelse return;
    const typing = app.store.typingIn(ch, sys.nowMs());
    var names: std.ArrayList(u8) = .empty;
    const a = app.fa();
    var n: usize = 0;
    for (typing) |ty| {
        if (std.mem.eql(u8, ty.user, app.store.self_id)) continue;
        if (n > 0) names.appendSlice(a, ", ") catch {};
        if (n == 3) {
            names.appendSlice(a, i18n.tr("e outros")) catch {};
            break;
        }
        names.appendSlice(a, app.store.displayName(ty.user, if (app.currentServer()) |s| s._id else null)) catch {};
        n += 1;
    }
    if (n == 0) return;
    const s = i18n.allocPrint(a, " {s} {s} digitando ", .{ t.glyph(.typing), names.items }) catch return;
    _ = g.text(r.x + 1, r.y, s, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = r.w - 2 });
}

/// Coluna onde acaba o texto da linha (o recuo conta).
fn rowEndCol(row: VRow) i32 {
    if (row.gap or row.img != null) return 0;
    var n: i32 = row.indent;
    for (row.segs) |sg| n += @intCast(@min(width.strWidth(sg.text), 4096));
    return n;
}

/// Coluna onde o texto copiável começa: depois do recuo, do avatar/barra de
/// citação e do espaço que vem logo após eles (não pinta o enfeite).
fn rowTextCol(row: VRow) i32 {
    var n: i32 = row.indent;
    var after_skip = false;
    for (row.segs) |sg| {
        const w: i32 = @intCast(@min(width.strWidth(sg.text), 4096));
        if (sg.img != null or sg.deco) {
            n += w;
            after_skip = true;
            continue;
        }
        if (!after_skip) return n;
        const lead: i32 = @intCast(sg.text.len - std.mem.trimStart(u8, sg.text, " ").len);
        n += lead;
        if (lead < sg.text.len) return n;
    }
    return n;
}

/// Ponto da seleção (id da mensagem) → posição nas mensagens montadas.
fn resolveTextPoint(msgs: []const model.Message, blocks: anytype, p: textsel.Point) ?textsel.Pos {
    for (blocks) |b| if (std.mem.eql(u8, msgs[b.idx]._id, p.id())) {
        if (b.rows.len == 0) return null;
        return .{ .msg = b.idx, .row = @intCast(@min(p.row, b.rows.len - 1)), .col = p.col };
    };
    return null;
}

/// Monta o texto do trecho selecionado (da mais antiga para a mais nova) e
/// põe na área de transferência e na seleção primária (botão do meio).
/// Linhas quebradas automaticamente voltam a ser uma linha só.
fn copyTextSelection(app: *App, blocks: anytype, sr: [2]textsel.Pos) void {
    const a = app.fa();
    var out: std.ArrayList(u8) = .empty;
    var pieces: std.ArrayList(textsel.Piece) = .empty;
    var bi = blocks.len;
    while (bi > 0) {
        bi -= 1;
        const b = blocks[bi];
        if (b.idx < sr[0].msg or b.idx > sr[1].msg) continue;
        for (b.rows, 0..) |row, k| {
            const cr = textsel.rowRange(sr[0], sr[1], b.idx, @intCast(k)) orelse continue;
            if (row.img != null) continue;
            pieces.clearRetainingCapacity();
            for (row.segs) |sg| pieces.append(a, .{ .text = sg.text, .skip = sg.img != null or sg.deco }) catch return;
            textsel.appendRange(a, &out, row.indent, pieces.items, cr.c0, cr.c1) catch return;
            const last = b.idx == sr[1].msg and k == sr[1].row;
            if (last) break;
            switch (row.wrap) {
                .space => {
                    textsel.trimLineEnd(&out);
                    out.append(a, ' ') catch return;
                },
                .glue => {},
                .none => {
                    textsel.trimLineEnd(&out);
                    out.append(a, '\n') catch return;
                },
            }
        }
    }
    textsel.trimLineEnd(&out);
    while (out.items.len > 0 and out.items[out.items.len - 1] == '\n') out.items.len -= 1;
    if (out.items.len == 0) return;
    const n = std.unicode.utf8CountCodepoints(out.items) catch out.items.len;
    out.append(a, 0) catch return;
    const z: [*:0]const u8 = @ptrCast(out.items.ptr);
    _ = c.SDL_SetClipboardText(z);
    _ = c.SDL_SetPrimarySelectionText(z);
    app.setNotice("copiado: {d} caractere{s}", .{ n, if (n == 1) "" else "s" }, false);
}

fn dashes(a: std.mem.Allocator, n: i32) []const u8 {
    if (n <= 0) return "";
    var out: std.ArrayList(u8) = .empty;
    for (0..@intCast(@min(n, 300))) |_| out.appendSlice(a, "─") catch break;
    return out.items;
}

fn drawMessages(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const msgs = app.currentMessages();
    const server_id = if (app.currentServer()) |s| s._id else null;
    const cm = if (app.sel_channel) |id| app.store.messages.get(id) else null;
    if (msgs.len == 0) {
        const s = if (cm != null and cm.?.loading) i18n.tr("carregando…") else i18n.tr("nenhuma mensagem ainda — diga oi!");
        _ = g.text(r.x + @divTrunc(r.w - @as(i32, @intCast(width.strWidth(s))), 2), r.y + @divTrunc(r.h, 2), s, .{ .fg = t.get(.tertiary_foreground) });
        return;
    }
    var tb: [32]u8 = undefined;
    const ts_w: i32 = @intCast(width.strWidth(fmtTime(app, &tb, msgs[msgs.len - 1]._id)));
    const text_w = r.w - 1 - @as(i32, if (t.layout.scrollbar) 1 else 0);
    // monta de baixo para cima até preencher a tela + rolagem
    const Block = struct { rows: []VRow, idx: usize };
    var blocks: std.ArrayList(Block) = .empty;
    var total: i32 = 0;
    const need: i32 = r.h + app.scroll + 1;
    var i = msgs.len;
    var all_loaded = true;
    while (i > 0) {
        i -= 1;
        const m = &msgs[i];
        if (!t.layout.show_blocked) if (app.store.users.get(m.author)) |u| if (u.isBlocked()) continue;
        const prev = if (i > 0) &msgs[i - 1] else null;
        var header = true;
        if (t.layout.group_messages and prev != null and m.system == null and prev.?.system == null and (m.replies == null or m.replies.?.len == 0)) {
            const same = std.mem.eql(u8, prev.?.author, m.author) and std.meta.eql(m.masquerade == null, prev.?.masquerade == null);
            const t1 = model.ulidTimestamp(prev.?._id) orelse 0;
            const t2 = model.ulidTimestamp(m._id) orelse 0;
            if (same and t2 >= t1 and t2 - t1 < 7 * 60 * 1000) header = false;
        }
        // autor sem membro no cache (offline/fora do Ready): busca sob demanda
        if (server_id) |sid| if (m.system == null and m.masquerade == null) app.requestMember(sid, m.author);
        var rb: RowBuilder = .{ .a = a, .w = text_w, .indent = 0 };
        layoutMessage(app, &rb, m, server_id, header, ts_w);
        layoutReactions(app, &rb, m, msgs.len - 1 - i);
        var rows = rb.finish();
        // separador "novas" antes da primeira mensagem não lida
        if (app.unreadMarkFor(app.sel_channel)) |mark| {
            const newer = model.ulidLess(mark, m._id);
            const prev_old = if (prev) |p| !model.ulidLess(mark, p._id) else true;
            if (newer and prev_old and !std.mem.eql(u8, m.author, app.store.self_id)) {
                const line = i18n.allocPrint(a, "──── novas mensagens {s}", .{dashes(a, text_w - 22)}) catch i18n.tr("──── novas");
                var with_div = a.alloc(VRow, rows.len + 1) catch rows;
                if (with_div.len == rows.len + 1) {
                    const segs: []Seg = a.alloc(Seg, 1) catch &.{};
                    if (segs.len == 1) segs[0] = .{ .text = line, .fg = t.get(.@"error"), .style = .{ .bold = true } };
                    with_div[0] = .{ .segs = segs };
                    @memcpy(with_div[1..], rows);
                    rows = with_div;
                }
            }
        }
        // linha em branco entre grupos (modo confortável)
        if (header and t.layout.density == .cozy and i > 0) {
            var with_gap = a.alloc(VRow, rows.len + 1) catch rows;
            if (with_gap.len == rows.len + 1) {
                with_gap[0] = .{ .segs = &.{}, .gap = true };
                @memcpy(with_gap[1..], rows);
                rows = with_gap;
            }
        }
        blocks.append(a, .{ .rows = rows, .idx = i }) catch break;
        total += @intCast(rows.len);
        if (total >= need + 40) {
            all_loaded = false;
            break;
        }
    }
    if (all_loaded and cm != null and cm.?.has_more and !cm.?.loading and total <= need) {
        // não há conteúdo para encher a tela: puxa mais histórico
        if (!msgs[0].pending) app.requestHistory(app.sel_channel.?, msgs[0]._id);
    }
    app.max_scroll = @max(0, total - r.h);
    app.scroll = @min(app.scroll, app.max_scroll);

    // seleção mudou pelo teclado: garante que a mensagem esteja visível
    if (app.reveal_sel) if (app.msg_sel) |sel| {
        var acc: i32 = 0;
        for (blocks.items) |b| {
            const h: i32 = @intCast(b.rows.len);
            if (msgs.len - 1 - b.idx == sel) {
                if (acc < app.scroll) app.scroll = acc;
                if (acc + h > app.scroll + r.h) app.scroll = @min(app.max_scroll, acc + h - r.h);
                break;
            }
            acc += h;
        }
    };
    app.reveal_sel = false;

    // seleção de texto do mouse: pontos resolvidos nas mensagens montadas
    app.msg_area = .{ .x = r.x + 1, .y = r.y, .w = text_w, .h = r.h };
    const ts = &app.tsel;
    if (!std.mem.eql(u8, ts.channel(), app.sel_channel orelse "")) ts.clear();
    const sel_range: ?[2]textsel.Pos = if (ts.active) blk: {
        const pa = resolveTextPoint(msgs, blocks.items, ts.anchor) orelse break :blk null;
        const pb = resolveTextPoint(msgs, blocks.items, ts.head) orelse break :blk null;
        break :blk if (pb.lessThan(pa)) .{ pb, pa } else .{ pa, pb };
    } else null;
    if (ts.copy_pending) {
        ts.copy_pending = false;
        if (sel_range) |sr| copyTextSelection(app, blocks.items, sr);
    }

    var y = r.y + r.h - 1 + app.scroll;
    const selbg = t.tuiColor(.selection_bg);
    for (blocks.items) |b| {
        const is_sel = if (app.msg_sel) |s| msgs.len - 1 - b.idx == s else false;
        const mentioned = blk: {
            for (msgs[b.idx].mentions orelse &.{}) |u| if (std.mem.eql(u8, u, app.store.self_id)) break :blk true;
            break :blk false;
        };
        var k = b.rows.len;
        const block_bottom = y;
        // cliques que ficam por cima do da mensagem: imagem (visualizador) e reações
        var img_hits: std.ArrayList(appm.Hit) = .empty;
        while (k > 0) {
            k -= 1;
            if (y < r.y) break;
            if (y < r.y + r.h) {
                const row = b.rows[k];
                const rowbg: ?Color = if (row.gap) null else if (is_sel) selbg else if (mentioned) t.get(.mention).over(t.get(.primary_background)) else row.bg;
                if (rowbg) |rbg| g.fill(.{ .x = r.x, .y = y, .w = text_w + 1, .h = 1 }, rbg);
                if ((is_sel or mentioned) and !row.gap) g.put(r.x, y, width.firstCp(t.glyph(.selected)) orelse '>', if (mentioned and !is_sel) t.get(.warning) else t.get(.accent), null, .{});
                var x = r.x + 1 + row.indent;
                if (row.img) |im| if (im.key) |ik| {
                    g.image(.{ .key = ik, .rect = .{ .x = x, .y = y, .w = im.cols, .h = 1 }, .band = im.band, .bands = im.bands, .total_w = im.cols });
                    img_hits.append(app.fa(), .{ .rect = .{ .x = x, .y = y, .w = im.cols, .h = 1 }, .action = .{ .image = .{ .msg = msgs.len - 1 - b.idx, .n = im.n } } }) catch {};
                } else if (im.band == 0) {
                    _ = g.text(x, y, i18n.tr("carregando imagem…"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = im.cols });
                };
                for (row.segs) |sg| {
                    if (sg.hit) |h| img_hits.append(app.fa(), .{ .rect = .{ .x = x, .y = y, .w = segWidth(sg), .h = 1 }, .action = h.* }) catch {};
                    if (sg.img) |ik| {
                        const cols: i32 = @intCast(sg.text.len);
                        if (sg.bg) |b2| g.fill(.{ .x = x, .y = y, .w = cols, .h = 1 }, b2);
                        if (x + cols <= r.x + 1 + text_w) g.image(.{ .key = ik, .rect = .{ .x = x, .y = y, .w = cols, .h = 1 } });
                        x += cols;
                        continue;
                    }
                    x += g.text(x, y, sg.text, .{ .fg = sg.fg, .bg = sg.bg, .style = sg.style, .max = r.x + 1 + text_w - x, .ellipsis = false });
                }
                app.msg_rows.append(app.gpa, .{ .y = y, .msg = b.idx, .row = @intCast(k) }) catch {};
                // trecho selecionado com o mouse: cores invertidas, só até o fim do texto
                if (sel_range) |sr| if (textsel.rowRange(sr[0], sr[1], b.idx, @intCast(k))) |cr| {
                    var cx = @max(cr.c0, rowTextCol(row));
                    const stop = @min(cr.c1, @min(rowEndCol(row), text_w));
                    while (cx < stop) : (cx += 1) if (g.at(r.x + 1 + cx, y)) |cell| {
                        cell.style.reverse = !cell.style.reverse;
                    };
                };
            }
            y -= 1;
        }
        const top = y + 1;
        const vis_top = @max(top, r.y);
        const vis_bot = @min(block_bottom, r.y + r.h - 1);
        if (vis_bot >= vis_top) app.addHit(.{ .x = r.x, .y = vis_top, .w = text_w + 1, .h = vis_bot - vis_top + 1 }, .{ .message = msgs.len - 1 - b.idx });
        for (img_hits.items) |h| app.addHit(h.rect, h.action);
        if (y < r.y) break;
    }
    if (cm != null and cm.?.loading and app.scroll >= app.max_scroll - 1) {
        _ = g.text(r.x + 2, r.y, i18n.tr(" carregando histórico… "), .{ .fg = t.get(.tertiary_foreground), .bg = t.get(.primary_background), .style = .{ .italic = true } });
    }

    // barra de rolagem
    if (t.layout.scrollbar and app.max_scroll > 0) {
        const sx = r.x + r.w - 1;
        const trackc = t.get(.scrollbar_track).over(t.get(.primary_background));
        const thumbc = t.get(.scrollbar_thumb);
        const content: f32 = @floatFromInt(app.max_scroll + r.h);
        const th: i32 = @max(1, @as(i32, @intFromFloat(@as(f32, @floatFromInt(r.h * r.h)) / content)));
        const pos_from_bottom: f32 = @as(f32, @floatFromInt(app.scroll)) / @as(f32, @floatFromInt(app.max_scroll));
        const ty = r.y + @as(i32, @intFromFloat((1.0 - pos_from_bottom) * @as(f32, @floatFromInt(r.h - th))));
        const track_g = width.firstCp(t.glyph(.scroll_track)) orelse '│';
        const thumb_g = width.firstCp(t.glyph(.scroll_thumb)) orelse '┃';
        var yy = r.y;
        while (yy < r.y + r.h) : (yy += 1) {
            const on = yy >= ty and yy < ty + th;
            g.put(sx, yy, if (on) thumb_g else track_g, if (on) thumbc else t.tuiColor(.border), if (trackc.a > 0) trackc else null, .{});
        }
    }
}

// ---------------------------------------------------------------- status

fn drawStatus(app: *App, r: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const bg = t.tuiColor(.statusbar_bg);
    const fg = t.tuiColor(.statusbar_fg);
    g.fill(r, bg);
    var x = r.x;
    const insert = app.mode == .insert and app.focus == .input;
    const mode_bg = if (insert) t.tuiColor(.mode_insert) else t.tuiColor(.mode_normal);
    x += g.text(x, r.y, if (insert) " INSERT " else " NORMAL ", .{ .fg = mode_bg.contrasting(), .bg = mode_bg, .style = .{ .bold = true } });
    x += 1;
    const st: struct { []const u8, Color } = switch (app.conn_state) {
        .ready => .{ i18n.tr("conectado"), t.get(.success) },
        .connecting, .authenticating => .{ i18n.tr("conectando"), t.get(.warning) },
        .reconnecting => .{ i18n.tr("reconectando"), t.get(.warning) },
        .offline => .{ i18n.tr("offline"), t.get(.@"error") },
    };
    x += g.text(x, r.y, "●", .{ .fg = st[1], .bg = bg });
    x += g.text(x + 1, r.y, st[0], .{ .fg = fg, .bg = bg }) + 2;
    if (app.store.me()) |u| {
        const x0 = x;
        x += g.text(x, r.y, statusGlyph(app, u), .{ .fg = statusColor(app, u), .bg = bg }) + 1;
        x += g.text(x, r.y, u.username, .{ .fg = fg, .bg = bg, .style = .{ .bold = true } });
        x += g.text(x, r.y, std.fmt.allocPrint(a, "#{s}", .{u.discriminator}) catch "", .{ .fg = t.get(.tertiary_foreground), .bg = bg }) + 1;
        // outras contas: menções/não lidas delas (clique abre o seletor)
        x += drawOtherAccounts(app, x, r.y, bg) + 1;
        app.addHit(.{ .x = x0, .y = r.y, .w = x - x0, .h = 1 }, .{ .accounts = {} });
    }
    if (app.voice_channel) |vc| {
        const name = if (app.store.channels.get(vc)) |ch| app.store.channelName(ch) else i18n.tr("voz");
        const vg = if (app.voice_deafened) t.glyph(.voice_deafened) else if (app.voice_muted) t.glyph(.voice_muted) else t.glyph(.voice_speaking);
        const vcol = if (!app.voice_connected) t.get(.warning) else if (app.voice_muted) t.get(.@"error") else t.get(.success);
        const s = std.fmt.allocPrint(a, " {s} {s}{s} ", .{ vg, name, if (!app.voice_connected) i18n.tr(" (conectando)") else if (app.voice_muted) i18n.tr(" (mudo)") else "" }) catch "";
        x += g.text(x, r.y, s, .{ .fg = vcol.contrasting(), .bg = vcol, .style = .{ .bold = true } }) + 1;
        // medidor do microfone + "o servidor te ouve" (vem do LiveKit)
        if (app.voice) |v| {
            x += g.text(x, r.y, "mic ", .{ .fg = t.get(.tertiary_foreground), .bg = bg });
            x += g.text(x, r.y, micBar(v), .{ .fg = if (app.voice_muted) t.get(.tertiary_foreground) else t.get(.success), .bg = t.get(.block) });
            x += 1;
            if (app.voice_speaking.contains(app.store.self_id)) {
                x += g.text(x, r.y, i18n.tr("◉ te ouvindo"), .{ .fg = t.get(.success), .bg = bg }) + 1;
            }
        }
    }
    if (app.voice_channel == null) if (app.voice_error) |ve| {
        // motivo da última falha de voz: fica até a próxima tentativa
        const s = i18n.allocPrint(a, " ✗ voz: {s} ", .{ve}) catch "";
        x += g.text(x, r.y, s, .{ .fg = t.get(.@"error").contrasting(), .bg = t.get(.@"error"), .style = .{ .bold = true }, .max = @divTrunc(r.x + r.w - x, 2) }) + 1;
    };
    // À direita, o único lugar dos atalhos gerais (o resto está no menu, ^P):
    // chaves dos painéis (clique ou Alt+S/H/B; Alt+Z recolhe todos) e três
    // atalhos. Somem se não couberem; o aviso tem prioridade sobre eles.
    const L = &t.layout;
    const Chip = struct { txt: []const u8, on: bool, act: appm.HitAction };
    const chip_list = [_]Chip{
        .{ .txt = i18n.tr("servidores"), .on = L.show_servers, .act = .{ .panel = .servers } },
        .{ .txt = i18n.tr("canais"), .on = L.show_channels, .act = .{ .panel = .channels } },
        .{ .txt = i18n.tr("membros"), .on = L.show_members, .act = .{ .panel = .members } },
    };
    const Hint = struct { txt: []const u8, act: appm.HitAction };
    const hint_list = [_]Hint{
        .{ .txt = i18n.tr("^K ir para"), .act = .{ .command = .switcher } },
        .{ .txt = i18n.tr("^P menu"), .act = .{ .open_palette = {} } },
        .{ .txt = i18n.tr("F1 ajuda"), .act = .{ .command = .help } },
    };
    var hw: i32 = 0;
    for (chip_list) |ch| hw += @as(i32, @intCast(width.strWidth(ch.txt))) + 4;
    for (hint_list) |h| hw += @as(i32, @intCast(width.strWidth(h.txt))) + 2;
    if (app.noticeText()) |n| {
        const room = r.x + r.w - x;
        const reserve: i32 = if (room > hw + 30) hw + 2 else 0;
        x += g.text(x, r.y, n, .{ .fg = if (app.notice.err) t.get(.@"error") else t.get(.accent), .bg = bg, .max = room - reserve - 1 });
    }
    if (x + hw + 1 < r.x + r.w) {
        var hx = r.x + r.w - hw;
        for (chip_list) |ch| {
            const x0 = hx;
            hx += g.text(hx, r.y, if (ch.on) "▣ " else "□ ", .{ .fg = if (ch.on) t.get(.accent) else t.get(.tertiary_foreground), .bg = bg });
            hx += g.text(hx, r.y, ch.txt, .{ .fg = if (ch.on) fg else t.get(.tertiary_foreground), .bg = bg });
            app.addHit(.{ .x = x0, .y = r.y, .w = hx - x0, .h = 1 }, ch.act);
            hx += 2;
        }
        for (hint_list) |h| {
            const hwid = g.text(hx, r.y, h.txt, .{ .fg = t.get(.tertiary_foreground), .bg = bg });
            app.addHit(.{ .x = hx, .y = r.y, .w = hwid, .h = 1 }, h.act);
            hx += hwid + 2;
        }
    }
}

/// "⇄ fulano @2" para cada outra conta com menções (ou "⇄ 1" se só há
/// contas sem novidade). Devolve a largura usada.
fn drawOtherAccounts(app: *App, x0: i32, y: i32, bg: Color) i32 {
    const accounts = @import("../accounts.zig");
    if (accounts.count(app) < 2) return 0;
    const g = &app.grid;
    const t = &app.theme;
    var x = x0;
    var quiet: usize = 0;
    for (app.contas) |maybe| if (maybe) |ct| {
        if (ct == app.cur) continue;
        const b = accounts.badge(ct);
        if (b.mentions == 0 and !b.unread) {
            quiet += 1;
            continue;
        }
        x += g.text(x, y, "⇄ ", .{ .fg = t.get(.tertiary_foreground), .bg = bg });
        x += g.text(x, y, accounts.displayName(ct), .{ .fg = t.get(.secondary_foreground), .bg = bg, .max = 16 });
        if (b.mentions > 0) {
            const s = std.fmt.allocPrint(app.fa(), " @{d} ", .{b.mentions}) catch "";
            x += 1 + g.text(x + 1, y, s, .{ .fg = t.get(.@"error").contrasting(), .bg = t.get(.@"error"), .style = .{ .bold = true } });
        } else x += g.text(x, y, " •", .{ .fg = t.get(.accent), .bg = bg });
        x += 1;
    };
    if (quiet > 0 and x == x0) x += g.text(x, y, std.fmt.allocPrint(app.fa(), "⇄ +{d}", .{quiet}) catch "", .{ .fg = t.get(.tertiary_foreground), .bg = bg });
    return x - x0;
}

// ================================================================ overlays

/// Botão de ação: a tecla (como aparece) e o que ela faz. Clicável quando
/// tem `press`. As dicas das janelas são listas disto: quebram em linhas (nada
/// de "…") e o mouse faz o mesmo que o teclado.
/// `fixed`: o rótulo é uma constante em português; quem desenha traduz.
pub const Act = struct {
    k: []const u8,
    label: []const u8,
    press: ?appm.Press = null,
    danger: bool = false,
    fixed: bool = false,

    fn text(a: Act) []const u8 {
        return if (a.fixed) i18n.dyn(a.label) else a.label;
    }
};

/// Botão de uma letra (a tecla mostrada é a própria letra).
pub fn actCh(comptime ch: u8, label: []const u8) Act {
    return .{ .k = &[1]u8{ch}, .label = label, .press = .{ .char = ch } };
}
pub fn actKey(code: c.SDL_Keycode, k: []const u8, label: []const u8) Act {
    return .{ .k = k, .label = label, .press = .{ .code = code } };
}
pub const act_esc_close: Act = .{ .k = "Esc", .label = "fecha", .press = .{ .code = c.SDLK_ESCAPE }, .fixed = true };
pub const act_esc_back: Act = .{ .k = "Esc", .label = "volta", .press = .{ .code = c.SDLK_ESCAPE }, .fixed = true };
pub const act_esc_cancel: Act = .{ .k = "Esc", .label = "cancela", .press = .{ .code = c.SDLK_ESCAPE }, .fixed = true };
pub const act_enter_again: Act = .{ .k = "Enter", .label = "confirma", .press = .{ .code = c.SDLK_RETURN }, .danger = true, .fixed = true };
pub const act_nav: Act = .{ .k = "↑↓", .label = "escolhe", .fixed = true };

const act_gap = 2;
pub const ActPos = struct { x: i32, row: i32 };

fn actWidth(a: Act) i32 {
    return @intCast(width.strWidth(a.k) + 2 + (if (a.label.len > 0) width.strWidth(a.text()) + 1 else 0));
}

/// Onde cada botão cai numa área de `w` colunas (linha e coluna, a partir de 0).
/// Devolve quantas linhas foram usadas. `out` pode ser null (só medir).
pub fn layoutActs(w: i32, acts: []const Act, out: ?[]ActPos) i32 {
    var x: i32 = 0;
    var row: i32 = 0;
    for (acts, 0..) |a, i| {
        const aw = actWidth(a);
        if (x > 0 and x + aw > w) {
            x = 0;
            row += 1;
        }
        if (out) |o| o[i] = .{ .x = x, .row = row };
        x += aw + act_gap;
    }
    return if (acts.len == 0) 0 else row + 1;
}

pub fn actRows(w: i32, acts: []const Act) i32 {
    return layoutActs(w, acts, null);
}

/// Desenha os botões nas últimas linhas de `area` (de baixo para cima cabem
/// `actRows`) e registra o clique de cada um. Devolve as linhas usadas.
pub fn drawActs(app: *App, area: Rect, acts: []const Act) i32 {
    return drawActsBg(app, area, acts, app.theme.get(.secondary_background));
}

/// Como `drawActs`, sobre um fundo `bg` (limpa as linhas que usa: numa janela
/// estreita os botões sobem uma linha em vez de sumir).
pub fn drawActsBg(app: *App, area: Rect, acts: []const Act, bg: Color) i32 {
    const g = &app.grid;
    const t = &app.theme;
    var pos_buf: [40]ActPos = undefined;
    const list = acts[0..@min(acts.len, pos_buf.len)];
    const pos = pos_buf[0..list.len];
    const rows = layoutActs(area.w, list, pos);
    const y0 = area.y + area.h - rows;
    g.fill(.{ .x = area.x, .y = y0, .w = area.w, .h = rows }, bg);
    for (list, pos) |a, p| {
        const x = area.x + p.x;
        const y = y0 + p.row;
        if (y < area.y) continue;
        const clickable = a.press != null;
        const kfg = if (a.danger) t.get(.background) else if (clickable) t.get(.foreground) else t.get(.tertiary_foreground);
        const kbg: ?Color = if (a.danger) t.get(.@"error") else if (clickable) t.get(.block) else null;
        var cx = x;
        cx += g.text(cx, y, std.fmt.allocPrint(app.fa(), " {s} ", .{a.k}) catch a.k, .{ .fg = kfg, .bg = kbg, .style = .{ .bold = clickable } });
        if (a.label.len > 0) cx += 1 + g.text(cx + 1, y, a.text(), .{ .fg = if (a.danger) t.get(.@"error") else t.get(.tertiary_foreground), .bg = bg });
        if (a.press) |pr| app.addHit(.{ .x = x, .y = y, .w = cx - x, .h = 1 }, .{ .key = pr });
    }
    return rows;
}

test "botões de ação quebram em linhas, sem cortar" {
    const acts = [_]Act{ .{ .k = "Enter", .label = "abre" }, .{ .k = "n", .label = "novo" }, .{ .k = "Esc", .label = "fecha" } };
    // " Enter " + " abre" = 12; " n " + " novo" = 8; " Esc " + " fecha" = 11
    var pos: [3]ActPos = undefined;
    try std.testing.expectEqual(@as(i32, 1), layoutActs(40, &acts, &pos));
    try std.testing.expectEqual(@as(i32, 14), pos[1].x);
    try std.testing.expectEqual(@as(i32, 2), layoutActs(24, &acts, &pos));
    try std.testing.expectEqual(@as(i32, 1), pos[2].row);
    try std.testing.expectEqual(@as(i32, 0), pos[2].x);
    try std.testing.expectEqual(@as(i32, 3), layoutActs(5, &acts, &pos));
    try std.testing.expectEqual(@as(i32, 0), actRows(40, &.{}));
}

pub fn overlayBox(app: *App, w: i32, h: i32, title: []const u8) Rect {
    const g = &app.grid;
    const t = &app.theme;
    const r = g.bounds().centered(w, h);
    g.occlude(.{ .x = r.x, .y = r.y, .w = r.w + 1, .h = r.h + 1 }); // caixa + sombra por cima das imagens
    // sombra
    g.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w, .h = r.h }, t.get(.background).mix(Color.black, 120));
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = title, .title_fg = t.get(.accent) });
    return r.inset(1).insetX(1);
}

fn fuzzy(hay: []const u8, needle: []const u8) ?i32 {
    if (needle.len == 0) return 0;
    var score: i32 = 0;
    var hi: usize = 0;
    var last: ?usize = null;
    for (needle) |nch| {
        const n = std.ascii.toLower(nch);
        while (hi < hay.len and std.ascii.toLower(hay[hi]) != n) hi += 1;
        if (hi >= hay.len) return null;
        if (last) |l| score += if (hi == l + 1) 5 else -@as(i32, @intCast(@min(hi - l, 10)));
        if (hi == 0 or hay[hi - 1] == ' ' or hay[hi - 1] == '-' or hay[hi - 1] == '#') score += 8;
        last = hi;
        hi += 1;
    }
    return score - @as(i32, @intCast(@min(hay.len, 40)));
}

const PickItem = struct { label: []const u8, sub: []const u8 = "", kind: union(enum) { server: ?usize, channel: []const u8, command: appm.App.Command, link: usize }, score: i32 = 0 };

fn pickerItems(app: *App) []PickItem {
    const a = app.fa();
    const q = app.overlay_input.slice();
    var items: std.ArrayList(PickItem) = .empty;
    switch (app.overlay) {
        .switcher => {
            var it = app.store.channels.map.iterator();
            while (it.next()) |e| {
                const ch = e.value_ptr;
                const name = app.store.channelName(ch);
                const srv = if (ch.server) |sid| (if (app.store.server(sid)) |s| s.name else "") else "DM";
                if (ch.kind() == .dm and !(ch.active orelse false)) continue;
                const label = std.fmt.allocPrint(a, "{s} {s}", .{ channelGlyph(app, ch), name }) catch continue;
                const hay = std.fmt.allocPrint(a, "{s} {s}", .{ name, srv }) catch continue;
                const sc = fuzzy(hay, q) orelse continue;
                var bonus: i32 = 0;
                if (app.store.isUnread(ch)) bonus += 3;
                items.append(a, .{ .label = label, .sub = srv, .kind = .{ .channel = ch._id }, .score = sc + bonus }) catch {};
            }
            for (app.store.servers.items, 0..) |s, i| {
                const sc = fuzzy(s.name, q) orelse continue;
                items.append(a, .{ .label = std.fmt.allocPrint(a, "▣ {s}", .{s.name}) catch s.name, .sub = i18n.tr("servidor"), .kind = .{ .server = i }, .score = sc + 2 }) catch {};
            }
        },
        .palette => for (std.enums.values(appm.App.Command)) |cmd| {
            const inf = commands.info(cmd);
            if (inf.slash_only) continue;
            // acha também pelo /nome
            const hay = std.fmt.allocPrint(a, "{s} /{s}", .{ inf.label, inf.name() }) catch inf.label;
            const sc = fuzzy(hay, q) orelse continue;
            const sub = if (inf.key.len > 0 and inf.name().len > 0)
                std.fmt.allocPrint(a, "/{s} · {s}", .{ inf.name(), inf.key }) catch ""
            else if (inf.name().len > 0)
                std.fmt.allocPrint(a, "/{s}", .{inf.name()}) catch ""
            else
                inf.key;
            items.append(a, .{ .label = inf.label, .sub = sub, .kind = .{ .command = cmd }, .score = sc }) catch {};
        },
        .links => for (app.links.items, 0..) |l, i| {
            items.append(a, .{ .label = l, .sub = markdown.urlHost(l), .kind = .{ .link = i }, .score = -@as(i32, @intCast(i)) }) catch {};
        },
        else => {},
    }
    if (q.len > 0 or app.overlay == .switcher) std.mem.sort(PickItem, items.items, {}, struct {
        fn lt(_: void, x: PickItem, y: PickItem) bool {
            return x.score > y.score;
        }
    }.lt);
    return items.items;
}

fn drawPicker(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const title: []const u8 = switch (app.overlay) {
        .switcher => i18n.tr("ir para…"),
        .palette => i18n.tr("comandos"),
        else => i18n.tr("links e anexos da mensagem"),
    };
    const inner = overlayBox(app, @min(84, g.w - 4), @min(26, g.h - 4), title);
    var y = inner.y;
    if (app.overlay != .links) {
        _ = g.text(inner.x, y, t.glyph(.prompt), .{ .fg = t.get(.accent), .style = .{ .bold = true } });
        app.overlay_input.render(g, .{ .x = inner.x + 2, .y = y, .w = inner.w - 2, .h = 1 }, .{
            .fg = t.get(.foreground),
            .placeholder = i18n.tr("digite para filtrar…"),
            .placeholder_fg = t.get(.tertiary_foreground),
        });
        y += 2;
    } else g.cursor = null;
    const items = pickerItems(app);
    if (items.len > 0 and app.overlay_sel >= items.len) app.overlay_sel = items.len - 1;
    const vis: usize = @intCast(@max(1, inner.y + inner.h - y));
    const top = if (app.overlay_sel >= vis) app.overlay_sel - vis + 1 else 0;
    for (items[@min(top, items.len)..], top..) |it, i| {
        if (y >= inner.y + inner.h) break;
        const sel = i == app.overlay_sel;
        if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
        g.put(inner.x, y, if (sel) '▌' else ' ', t.get(.accent), null, .{});
        const used = g.text(inner.x + 2, y, it.label, .{ .fg = if (sel) t.tuiColor(.selection_fg) else t.get(.foreground), .style = .{ .bold = sel }, .max = inner.w - 5 - @as(i32, @intCast(@min(width.strWidth(it.sub), 30))) });
        _ = used;
        if (it.sub.len > 0) _ = g.textRight(inner.x + inner.w, y, truncateCols(it.sub, 30), .{ .fg = if (sel) t.get(.accent) else t.get(.tertiary_foreground) });
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .list_item = i });
        y += 1;
    }
    if (items.len == 0) _ = g.text(inner.x + 2, y, i18n.tr("nada encontrado"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
}

pub fn activatePicker(app: *App) void {
    const items = pickerItems(app);
    if (items.len == 0) return;
    const it = items[@min(app.overlay_sel, items.len - 1)];
    switch (it.kind) {
        .server => |s| {
            app.closeOverlay();
            app.selectServer(s);
        },
        .channel => |id| {
            const dup = app.gpa.dupe(u8, id) catch return;
            defer app.gpa.free(dup);
            app.closeOverlay();
            app.openChannel(dup);
        },
        .command => |cmd| app.runCommand(cmd),
        .link => |i| {
            const url = app.fa().dupe(u8, app.links.items[i]) catch return;
            app.closeOverlay();
            app.confirmOpenUrl(url);
        },
    }
}

fn drawConfirm(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    g.cursor = null;
    const txt = app.confirm_text[0..app.confirm_len];
    const lines = grid_mod.wrap(app.fa(), txt, 60) catch &.{};
    const inner = overlayBox(app, 66, @as(i32, @intCast(lines.len)) + 5, i18n.tr("confirmar"));
    for (lines, 0..) |ln, i| _ = g.text(inner.x + 1, inner.y + @as(i32, @intCast(i)), ln, .{ .fg = t.get(.foreground), .max = inner.w - 2 });
    _ = drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, &.{ actKey(c.SDLK_RETURN, i18n.tr("Enter / s"), i18n.tr("sim")), actKey(c.SDLK_ESCAPE, i18n.tr("Esc / n"), i18n.tr("não")) });
}

fn drawPrompt(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const inner = overlayBox(app, @min(72, g.w - 4), 5, app.prompt_title[0..app.prompt_title_len]);
    _ = g.text(inner.x, inner.y, t.glyph(.prompt), .{ .fg = t.get(.accent), .style = .{ .bold = true } });
    app.overlay_input.render(g, .{ .x = inner.x + 2, .y = inner.y, .w = inner.w - 2, .h = 1 }, .{
        .fg = t.get(.foreground),
        .bg = t.tuiColor(.input_bg),
        .placeholder_fg = t.get(.tertiary_foreground),
    });
    _ = drawActs(app, .{ .x = inner.x, .y = inner.y + 2, .w = inner.w, .h = 1 }, &.{ actKey(c.SDLK_RETURN, "Enter", i18n.tr("confirma")), act_esc_cancel, .{ .k = "Ctrl+V", .label = i18n.tr("cola") } });
}

fn drawProfile(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    g.cursor = null;
    const uid = app.profile_user orelse return;
    const srv = app.currentServer();
    const sid: ?[]const u8 = if (srv) |s| s._id else null;
    const u = app.store.users.get(uid);
    const name = app.store.displayName(uid, sid);
    const roles = if (sid) |s| app.store.memberRoles(a, uid, s) else &.{};
    // bio com o markdown do Stoat (mesmo layout das mensagens; a grade já
    // descarta controle/bidi do texto remoto)
    var bio_rows: []const VRow = &.{};
    if (app.profile_bio) |b| {
        var rb: RowBuilder = .{ .a = a, .w = 58, .indent = 0 };
        const lines = markdown.parse(a, b) catch &.{};
        pushMarkdown(app, &rb, lines, t.get(.foreground), sid, .{});
        bio_rows = rb.finish();
    }
    const role_rows: i32 = if (roles.len > 0) 3 else 0;
    // a bio usa a altura que a janela tiver (bio vai até 2000 caracteres);
    // se ainda assim cortar, a última linha vira "…"
    const fixed: i32 = 4 + 2 + role_rows + 2 + 2 + 4;
    const room: usize = @intCast(@max(3, app.grid.h - fixed));
    const cut = bio_rows.len > room;
    if (cut) {
        const last = room - 1;
        const more: []const Seg = a.dupe(Seg, &.{.{ .text = i18n.tr("… (a bio continua: aumente a janela)"), .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } }}) catch &.{};
        if (a.dupe(VRow, bio_rows[0..room])) |rows2| {
            rows2[last] = .{ .segs = more };
            bio_rows = rows2;
        } else |_| {}
    }
    const nbio: i32 = @intCast(@min(bio_rows.len, room));
    const h: i32 = 4 + 2 + role_rows + 2 + @max(nbio, 1) + 2;
    const inner = overlayBox(app, 64, h + 2, i18n.tr("perfil"));
    var y = inner.y;

    // avatar grande (8×4 células ≈ quadrado) ou iniciais
    const ax = inner.x + 1;
    var drew = false;
    if (avatarFile(app, uid, sid)) |f| switch (app.media.lookup(.avatars, f._id)) {
        .ready => |r| {
            var b: u16 = 0;
            while (b < 4) : (b += 1) g.image(.{ .key = r.key, .rect = .{ .x = ax, .y = y + b, .w = 8, .h = 1 }, .band = b, .bands = 4, .total_w = 8 });
            drew = true;
        },
        else => {},
    };
    if (!drew) {
        var ib: [8]u8 = undefined;
        const col = idColour(uid);
        g.fill(.{ .x = ax, .y = y, .w = 8, .h = 4 }, col);
        const ini = initials(&ib, name);
        _ = g.text(ax + 3, y + 1, ini, .{ .fg = col.contrasting(), .bg = col, .style = .{ .bold = true }, .max = 3 });
    }
    const tx = ax + 10;
    const tw = inner.x + inner.w - tx;
    const p: Paint = (if (sid) |s| memberPaint(app, uid, s) else null) orelse .{ .solid = t.get(.foreground) };
    _ = drawPainted(g, tx, y, name, p, .{ .fg = p.first(), .style = .{ .bold = true }, .max = tw });
    if (u) |usr| {
        _ = g.text(tx, y + 1, std.fmt.allocPrint(a, "@{s}#{s}{s}", .{ usr.username, usr.discriminator, if (usr.bot != null) "  [bot]" else "" }) catch "", .{ .fg = t.get(.tertiary_foreground), .max = tw });
        var x = tx;
        x += g.text(x, y + 2, statusGlyph(app, u), .{ .fg = statusColor(app, u) }) + 1;
        const pres = if (usr.online orelse false) (if (usr.status) |st| st.presence orelse "Online" else "Online") else "Offline";
        x += g.text(x, y + 2, presenceLabel(pres), .{ .fg = t.get(.secondary_foreground) });
        if (usr.status) |st| if (st.text) |stx| if (stx.len > 0) {
            _ = g.text(tx, y + 3, std.fmt.allocPrint(a, "“{s}”", .{stx}) catch "", .{ .fg = t.get(.secondary_foreground), .style = .{ .italic = true }, .max = tw });
        };
    } else _ = g.text(tx, y + 1, i18n.tr("(usuário não carregado)"), .{ .fg = t.get(.tertiary_foreground) });
    y += 5;

    // cargos como chips coloridos
    if (roles.len > 0) {
        _ = g.text(inner.x + 1, y, i18n.tr("CARGOS"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .bold = true } });
        y += 1;
        var x = inner.x + 1;
        const chip_bg = t.get(.block).over(t.get(.secondary_background));
        for (roles) |rl| {
            const w: i32 = @intCast(width.strWidth(rl.name) + 4);
            if (x + w > inner.x + inner.w) break;
            const rp: Paint = parsePaint(rl.colour) orelse .{ .solid = t.get(.secondary_foreground) };
            g.fill(.{ .x = x, .y = y, .w = w - 1, .h = 1 }, chip_bg);
            _ = g.text(x + 1, y, "●", .{ .fg = rp.first(), .bg = chip_bg });
            _ = drawPainted(g, x + 3, y, rl.name, rp, .{ .fg = rp.first(), .bg = chip_bg });
            x += w;
        }
        y += 2;
    }

    _ = g.text(inner.x + 1, y, i18n.tr("SOBRE"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .bold = true } });
    y += 1;
    if (app.profile_loading) {
        _ = g.text(inner.x + 1, y, i18n.tr("carregando…"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
    } else if (nbio == 0) {
        _ = g.text(inner.x + 1, y, i18n.tr("(sem bio)"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
    } else for (bio_rows[0..@intCast(nbio)], 0..) |row, i| {
        var x = inner.x + 1 + row.indent;
        const yy = y + @as(i32, @intCast(i));
        for (row.segs) |sg| {
            if (sg.img) |ik| {
                const cols: i32 = @intCast(sg.text.len);
                g.image(.{ .key = ik, .rect = .{ .x = x, .y = yy, .w = cols, .h = 1 } });
                x += cols;
                continue;
            }
            x += g.text(x, yy, sg.text, .{ .fg = sg.fg, .bg = sg.bg, .style = sg.style, .max = inner.x + inner.w - 1 - x, .ellipsis = false });
        }
    }
    const own = std.mem.eql(u8, uid, app.store.self_id);
    const pacts = [_]Act{ actKey(c.SDLK_RETURN, "Enter", i18n.tr("enviar DM")), act_esc_close };
    _ = drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, if (own) pacts[1..] else &pacts);
}

// ================================================================ Discover

fn activityLabel(a: ?[]const u8) []const u8 {
    const s = a orelse return "";
    if (std.mem.eql(u8, s, "high")) return i18n.tr("muito ativo");
    if (std.mem.eql(u8, s, "medium")) return i18n.tr("ativo");
    if (std.mem.eql(u8, s, "low")) return i18n.tr("pouco ativo");
    if (std.mem.eql(u8, s, "no")) return i18n.tr("parado");
    return "";
}

fn firstLine(s: ?[]const u8) []const u8 {
    const v = s orelse return "";
    return std.mem.trim(u8, v[0 .. std.mem.findScalar(u8, v, '\n') orelse v.len], " \r\t");
}

/// Primeira linha sem a marcação do markdown (para listas de uma linha).
fn plainLine(a: std.mem.Allocator, s: ?[]const u8) []const u8 {
    const line = firstLine(s);
    const lines = markdown.parse(a, line) catch return line;
    if (lines.len == 0) return line;
    var out: std.ArrayList(u8) = .empty;
    for (lines[0].spans) |sp| out.appendSlice(a, sp.text) catch return line;
    return out.items;
}

fn drawDiscover(app: *App, area: Rect) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    g.cursor = null;
    g.occlude(area);
    // a tela cobre tudo: cliques não podem cair nos painéis de baixo
    app.hits.clearRetainingCapacity();
    g.box(area, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.primary_background), .title = "discover", .title_fg = t.get(.accent) });
    var inner = area.inset(1).insetX(1);
    const bg = t.get(.primary_background);

    // ---- abas
    var x = inner.x;
    inline for (.{ discover.Kind.servers, discover.Kind.bots, discover.Kind.themes }) |k| {
        const on = app.disc_tab == k;
        const lbl = std.fmt.allocPrint(a, " {s} ", .{k.label()}) catch "";
        x += g.text(x, inner.y, lbl, .{ .fg = if (on) t.get(.accent).contrasting() else t.get(.secondary_foreground), .bg = if (on) t.get(.accent) else null, .style = .{ .bold = on } }) + 1;
    }
    _ = g.textRight(inner.x + inner.w - 1, inner.y, i18n.tr("Tab aba · ↑↓ escolhe · Enter · F5 recarrega · Ctrl+O navegador · Esc"), .{ .fg = t.get(.tertiary_foreground) });
    _ = inner.takeTop(2);

    // ---- busca
    const sr = inner.takeTop(1);
    _ = g.text(sr.x, sr.y, "⌕", .{ .fg = t.get(.accent), .style = .{ .bold = true } });
    app.overlay_input.render(g, .{ .x = sr.x + 2, .y = sr.y, .w = @min(60, sr.w - 2), .h = 1 }, .{
        .fg = t.get(.foreground),
        .bg = t.tuiColor(.input_bg),
        .placeholder = i18n.tr("buscar por nome, tag ou descrição"),
        .placeholder_fg = t.get(.tertiary_foreground),
        .focused = true,
    });
    const ti = @backingInt(app.disc_tab);
    const ev_opt = app.disc_data[ti];
    if (ev_opt) |e| {
        const tags = e.kind.discover_data.tags;
        if (tags.len > 0) {
            var tx = sr.x + 2;
            const ty = sr.y + 1;
            tx += g.text(tx, ty, i18n.tr("tags: "), .{ .fg = t.get(.tertiary_foreground) });
            for (tags[0..@min(tags.len, 12)]) |tg| {
                if (tx + @as(i32, @intCast(width.strWidth(tg))) + 3 > sr.x + sr.w) break;
                tx += g.text(tx, ty, tg, .{ .fg = t.get(.secondary_foreground) }) + 1;
                tx += g.text(tx, ty, "·", .{ .fg = t.get(.tertiary_foreground) }) + 1;
            }
        }
    }
    _ = inner.takeTop(2);
    if (t.border != .none) g.separator(area, inner.y, .{ .border = t.border, .fg = t.tuiColor(.border_focus) });
    _ = inner.takeTop(1);

    const e = ev_opt orelse {
        const msg: []const u8 = if (app.disc_error[ti]) |err| i18n.allocPrint(a, "não carregou: {s} (F5 tenta de novo)", .{err}) catch i18n.tr("erro") else i18n.tr("carregando do stt.gg…");
        _ = g.text(inner.x + @divTrunc(inner.w - @as(i32, @intCast(width.strWidth(msg))), 2), inner.y + @divTrunc(inner.h, 2), msg, .{ .fg = if (app.disc_error[ti] != null) t.get(.@"error") else t.get(.tertiary_foreground) });
        return;
    };
    const d = e.kind.discover_data;
    const items = app.discoverItems(a);
    if (items.len == 0) {
        _ = g.text(inner.x + 2, inner.y + 1, i18n.tr("nada encontrado"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
        return;
    }
    app.disc_sel = @min(app.disc_sel, items.len - 1);

    // ---- lista (esquerda) e detalhes (direita)
    var list_r = inner;
    const det_w = @max(30, @divTrunc(inner.w * 2, 5));
    const det = list_r.takeRight(det_w);
    _ = list_r.takeRight(1);
    const vis: usize = @intCast(@max(1, list_r.h));
    const first: usize = if (app.disc_sel >= vis) app.disc_sel + 1 - vis else 0;
    var row: usize = 0;
    while (row < vis and first + row < items.len) : (row += 1) {
        const k = first + row;
        const idx = items[k];
        const y = list_r.y + @as(i32, @intCast(row));
        const sel = k == app.disc_sel;
        if (sel) g.fill(.{ .x = list_r.x, .y = y, .w = list_r.w, .h = 1 }, t.tuiColor(.selection_bg));
        var lx = list_r.x;
        const name: []const u8, const extra: []const u8, const desc: []const u8 = switch (app.disc_tab) {
            .servers => blk: {
                const s = d.servers[idx];
                drawThumb(app, lx, y, .icons, s.icon, s._id, s.name);
                break :blk .{ s.name, i18n.allocPrint(a, "{d} membros", .{s.members}) catch "", plainLine(a, s.description) };
            },
            .bots => blk: {
                const b = d.bots[idx];
                drawThumb(app, lx, y, .avatars, b.avatar, b._id, b.username);
                break :blk .{ b.username, i18n.allocPrint(a, "{d} servidores", .{b.servers}) catch "", plainLine(a, if (b.profile) |p| p.content else null) };
            },
            .themes => blk: {
                const th = d.themes[idx];
                // amostra: accent sobre o fundo
                const vars = th.variables;
                const accent = if (vars) |v| (if (v.map.get("accent")) |c2| color_mod.parseLenient(c2) else null) else null;
                const back = if (vars) |v| (if (v.map.get("background")) |c2| color_mod.parseLenient(c2) else null) else null;
                g.fill(.{ .x = lx, .y = y, .w = 2, .h = 1 }, back orelse bg);
                _ = g.text(lx, y, "▐█", .{ .fg = accent orelse t.get(.accent), .bg = back orelse bg });
                break :blk .{ th.name, i18n.allocPrint(a, "de {s}", .{th.creator orelse "?"}) catch "", plainLine(a, th.description) };
            },
        };
        lx += 3;
        lx += g.text(lx, y, name, .{ .fg = t.get(.foreground), .style = .{ .bold = sel }, .max = @min(32, list_r.x + list_r.w - lx) });
        lx += 2;
        lx += g.text(lx, y, extra, .{ .fg = t.get(.tertiary_foreground), .max = list_r.x + list_r.w - lx });
        lx += 2;
        if (lx < list_r.x + list_r.w - 4) _ = g.text(lx, y, desc, .{ .fg = t.get(.secondary_foreground), .max = list_r.x + list_r.w - lx });
    }

    // ---- detalhes
    const idx = items[app.disc_sel];
    var dy = det.y;
    const dx = det.x + 1;
    const dw = det.w - 2;
    var big_key: ?[]const u8 = null;
    var nm: []const u8 = "";
    var sub: []const u8 = "";
    var body: ?[]const u8 = null;
    var tags: []const []const u8 = &.{};
    var action: []const u8 = "";
    var id_for_colour: []const u8 = "";
    switch (app.disc_tab) {
        .servers => {
            const s = d.servers[idx];
            if (s.icon) |f| switch (app.media.lookup(.icons, f._id)) {
                .ready => |r| big_key = r.key,
                else => {},
            };
            nm = s.name;
            sub = i18n.allocPrint(a, "{d} membros{s}{s}", .{ s.members, if (s.activity != null) " · " else "", activityLabel(s.activity) }) catch "";
            body = s.description;
            tags = s.tags;
            action = i18n.tr("Enter: ver convite e entrar");
            id_for_colour = s._id;
        },
        .bots => {
            const b = d.bots[idx];
            if (b.avatar) |f| switch (app.media.lookup(.avatars, f._id)) {
                .ready => |r| big_key = r.key,
                else => {},
            };
            nm = b.username;
            sub = i18n.allocPrint(a, "em {d} servidores", .{b.servers}) catch "";
            body = if (b.profile) |p| p.content else null;
            tags = b.tags;
            action = i18n.tr("Enter: adicionar ao servidor selecionado");
            id_for_colour = b._id;
        },
        .themes => {
            const th = d.themes[idx];
            nm = th.name;
            sub = i18n.allocPrint(a, "de {s}{s}{s}", .{ th.creator orelse "?", if (th.version != null) " · v" else "", th.version orelse "" }) catch "";
            body = th.description;
            tags = th.tags;
            action = i18n.tr("Enter: instalar nos presets e aplicar");
            id_for_colour = th.slug;
        },
    }
    if (app.disc_tab != .themes) {
        if (big_key) |k| {
            var b: u16 = 0;
            while (b < 4) : (b += 1) g.image(.{ .key = k, .rect = .{ .x = dx, .y = dy + b, .w = 8, .h = 1 }, .band = b, .bands = 4, .total_w = 8 });
        } else {
            var ib: [8]u8 = undefined;
            const col = idColour(id_for_colour);
            g.fill(.{ .x = dx, .y = dy, .w = 8, .h = 4 }, col);
            _ = g.text(dx + 3, dy + 1, initials(&ib, nm), .{ .fg = col.contrasting(), .bg = col, .style = .{ .bold = true }, .max = 3 });
        }
        _ = g.text(dx + 10, dy, nm, .{ .fg = t.get(.foreground), .style = .{ .bold = true }, .max = dw - 10 });
        _ = g.text(dx + 10, dy + 1, sub, .{ .fg = t.get(.tertiary_foreground), .max = dw - 10 });
        dy += 5;
    } else {
        _ = g.text(dx, dy, nm, .{ .fg = t.get(.foreground), .style = .{ .bold = true }, .max = dw });
        _ = g.text(dx, dy + 1, sub, .{ .fg = t.get(.tertiary_foreground), .max = dw });
        dy += 3;
        // paleta do tema
        if (d.themes[idx].variables) |v| {
            const keys = [_][]const u8{ "accent", "background", "foreground", "primary-background", "secondary-background", "tertiary-background", "block", "mention", "success", "warning", "error" };
            for (keys) |key| {
                if (dy >= det.y + det.h - 4) break;
                const cv = v.map.get(key) orelse continue;
                const col = color_mod.parseLenient(cv) orelse continue;
                g.fill(.{ .x = dx, .y = dy, .w = 4, .h = 1 }, col);
                _ = g.text(dx + 5, dy, key, .{ .fg = t.get(.secondary_foreground), .max = dw - 5 });
                dy += 1;
            }
            dy += 1;
        }
    }
    if (tags.len > 0) {
        var tx = dx;
        for (tags) |tg| {
            const w: i32 = @intCast(width.strWidth(tg) + 3);
            if (tx + w > dx + dw) break;
            _ = g.text(tx, dy, std.fmt.allocPrint(a, " {s} ", .{tg}) catch "", .{ .fg = t.get(.secondary_foreground), .bg = t.get(.block).over(bg) });
            tx += w;
        }
        dy += 2;
    }
    if (body) |b| {
        var rb: RowBuilder = .{ .a = a, .w = dw, .indent = 0 };
        const lines = markdown.parse(a, b[0..@min(b.len, 3000)]) catch &.{};
        pushMarkdown(app, &rb, lines, t.get(.foreground), null, .{});
        for (rb.finish()) |vr| {
            if (dy >= det.y + det.h - 2) break;
            var bx = dx + vr.indent;
            for (vr.segs) |sg| {
                if (sg.img != null) {
                    bx += @intCast(sg.text.len);
                    continue;
                }
                bx += g.text(bx, dy, sg.text, .{ .fg = sg.fg, .bg = sg.bg, .style = sg.style, .max = dx + dw - bx, .ellipsis = false });
            }
            dy += 1;
        }
    }
    _ = g.text(dx, det.y + det.h - 1, action, .{ .fg = t.get(.accent), .style = .{ .bold = true }, .max = dw });
}

fn presenceLabel(p: []const u8) []const u8 {
    const m = [_][2][]const u8{ .{ "Online", i18n.tr("online") }, .{ "Idle", i18n.tr("ausente") }, .{ "Busy", i18n.tr("ocupado") }, .{ "Focus", i18n.tr("foco") }, .{ "Invisible", i18n.tr("invisível") }, .{ "Offline", i18n.tr("offline") } };
    for (m) |x| if (std.mem.eql(u8, x[0], p)) return x[1];
    return p;
}

fn drawHelp(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    g.cursor = null;
    const rows = [_][2][]const u8{
        .{ "Ctrl+K", i18n.tr("ir para canal/DM/servidor") },
        .{ "Ctrl+P", i18n.tr("menu: todos os comandos (também clicável)") },
        .{ "Alt+A", i18n.tr("contas: trocar, adicionar, abrir noutra janela") },
        .{ i18n.tr("F2 / Ctrl+T"), i18n.tr("editor de temas") },
        .{ "F3 / F4", i18n.tr("áudio / configurações (/audio, /config)") },
        .{ "Alt+↑/↓", i18n.tr("canal anterior/próximo") },
        .{ "Alt+Shift+↑/↓", i18n.tr("servidor anterior/próximo") },
        .{ "Alt+0..9", i18n.tr("DMs / servidor N") },
        .{ "Tab", i18n.tr("input → mensagens → tela da call") },
        .{ "Esc", i18n.tr("modo NORMAL / cancela resposta/edição") },
        .{ i18n.tr("Enter / Shift+Enter"), i18n.tr("enviar / nova linha") },
        .{ i18n.tr("@nome %cargo #canal :emoji:"), i18n.tr("completar (Tab/Enter escolhe, Esc fecha)") },
        .{ i18n.tr("↑ (input vazio)"), i18n.tr("editar sua última mensagem") },
        .{ "PgUp / PgDn", i18n.tr("rolar histórico") },
        .{ i18n.tr("j/k ↑/↓ (NORMAL)"), i18n.tr("selecionar mensagem") },
        .{ "r e d + y o", i18n.tr("responder editar apagar reagir copiar abrir link") },
        .{ "Alt+E  /emoji", i18n.tr("escolher um emoji para a mensagem (botão 🙂 no campo)") },
        .{ i18n.tr("clique numa reação"), i18n.tr("pôr ou tirar a sua (o + escolhe outra)") },
        .{ i18n.tr("v (NORMAL) / clique"), i18n.tr("ver a imagem grande (←/→ outras do canal, o abre o original)") },
        .{ i18n.tr("s  u (NORMAL)"), i18n.tr("revelar spoiler  ir à mensagem respondida") },
        .{ i18n.tr("P (NORMAL)  Ctrl+F"), i18n.tr("fixar/desafixar  buscar (/buscar, /fixadas)") },
        .{ i18n.tr("p (NORMAL) / clique"), i18n.tr("perfil do autor / do membro") },
        .{ i18n.tr("/ (no campo)"), i18n.tr("lista de comandos com atalhos (Enter executa)") },
        .{ i18n.tr("m / botão direito"), i18n.tr("menu da mensagem (mostra a tecla de cada ação)") },
        .{ "J/K  [ ]", i18n.tr("canal / servidor seguinte e anterior") },
        .{ i18n.tr("arrastar o mouse"), i18n.tr("selecionar texto e copiar (Ctrl+C copia de novo)") },
        .{ i18n.tr("Ctrl+O  /anexar"), i18n.tr("anexar (até 5); Enter envia com o texto (Backspace tira)") },
        .{ "Ctrl+V / Ctrl+Shift+V", i18n.tr("colar imagem/arquivo (ou texto) / só texto") },
        .{ "Ctrl+M / Alt+M", i18n.tr("mutar microfone") },
        .{ "Alt+J  Alt+L", i18n.tr("entrar na voz do canal  sair da voz") },
        .{ i18n.tr("Enter (tela da call)"), i18n.tr("menu do participante escolhido") },
        .{ i18n.tr("botão direito"), i18n.tr("menu do participante / membro") },
        .{ i18n.tr("botão direito (canal/servidor)"), i18n.tr("notificações: nível e silenciar") },
        .{ "Alt+D", i18n.tr("ensurdecer") },
        .{ "F3  /audio", i18n.tr("áudio: microfone, saída, ganho, push-to-talk") },
        .{ i18n.tr("←→↑↓ +/- 0 (tela da call)"), i18n.tr("escolher alguém / volume / silenciar") },
        .{ i18n.tr("M  F  X (tela da call)"), i18n.tr("maximizar o cartão / foco nele / voltar à grade") },
        .{ i18n.tr("duplo clique (cartão)"), i18n.tr("maximizar / restaurar") },
        .{ i18n.tr("P (transmitindo)"), i18n.tr("liga/desliga a prévia do que você transmite") },
        .{ "Alt+S  Alt+H  Alt+B", i18n.tr("recolher/mostrar servidores / canais / membros") },
        .{ "Alt+Z", i18n.tr("só o chat (recolhe ou traz de volta todos os painéis)") },
        .{ "Ctrl+Q", i18n.tr("sair") },
    };
    var key_w: usize = 0;
    for (rows) |row| key_w = @max(key_w, width.strWidth(row[0]));
    const desc_x: i32 = @intCast(key_w + 3);
    const inner = overlayBox(app, @min(104, g.w - 4), @min(rows.len + 4, g.h - 2), i18n.tr("atalhos"));
    // janela baixa: rola (overlay_sel = primeira linha à vista)
    const vis: usize = @intCast(@max(1, inner.h - 2));
    const max_top = rows.len -| vis;
    app.overlay_sel = @min(app.overlay_sel, max_top);
    for (rows[app.overlay_sel..][0..@min(vis, rows.len)], 0..) |row, i| {
        const y = inner.y + @as(i32, @intCast(i));
        _ = g.text(inner.x + 1, y, row[0], .{ .fg = t.get(.accent), .style = .{ .bold = true } });
        _ = g.text(inner.x + desc_x, y, row[1], .{ .fg = t.get(.foreground), .max = inner.w - desc_x - 1 });
    }
    const foot = if (max_top > 0) i18n.tr("↑↓ rola · outra tecla fecha") else i18n.tr("qualquer tecla fecha");
    _ = g.text(inner.x + 1, inner.y + inner.h - 1, foot, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
}
