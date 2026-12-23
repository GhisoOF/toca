//! Menu do servidor (botão direito no ícone, ou a tecla de menu na lista de
//! servidores): marcar como lido, criar
//! convite, configurações, copiar ID e sair. Cada item só aparece para quem
//! pode usá-lo (perms.zig).
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const Rect = @import("grid.zig").Rect;
const Color = @import("../theme/color.zig").Color;
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");
const moderation = @import("moderation.zig");
const foldermenu = @import("foldermenu.zig");

pub const Item = enum { mark_read, notifications, invite, settings, move_folder, leave_folder, move_up, move_down, copy_id, leave };
const max_items = std.enums.values(Item).len;
const menu_w = 30;

pub const Menu = struct {
    server_buf: [32]u8 = undefined,
    server_len: u8 = 0,
    sel: u8 = 0,
    ax: i32 = 0,
    ay: i32 = 0,

    pub fn server(m: *const Menu) []const u8 {
        return m.server_buf[0..m.server_len];
    }
};

/// Algum canal do servidor com mensagem não lida?
fn hasUnread(app: *App, sv: *const @import("../net/model.zig").StoredServer) bool {
    for (sv.channels) |cid| if (app.store.channels.get(cid)) |ch| if (app.store.isUnread(ch)) return true;
    return false;
}

/// Dono ou qualquer permissão de gerenciar (igual ao item "Open server settings").
pub fn canManage(app: *App, server_id: []const u8) bool {
    const p = perms.server(&app.store, server_id, app.store.self_id, sys.nowMs());
    const any = [_]perms.Perm{ .manage_server, .manage_channel, .manage_role, .manage_permissions, .manage_customisation, .manage_nicknames, .manage_webhooks, .kick_members, .ban_members, .assign_roles };
    for (any) |x| if (perms.has(p, x)) return true;
    return false;
}

fn items(app: *App, buf: *[max_items]Item) []const Item {
    const sid = app.smenu.server();
    const sv = app.store.server(sid) orelse return buf[0..0];
    var n: usize = 0;
    if (hasUnread(app, sv)) {
        buf[n] = .mark_read;
        n += 1;
    }
    buf[n] = .notifications;
    n += 1;
    const p = perms.server(&app.store, sid, app.store.self_id, sys.nowMs());
    if (perms.has(p, .invite_others)) {
        buf[n] = .invite;
        n += 1;
    }
    if (canManage(app, sid)) {
        buf[n] = .settings;
        n += 1;
    }
    // pastas e ordem (folders.zig): sincronizadas com a conta
    buf[n] = .move_folder;
    n += 1;
    if (app.store.sidebar.folderOf(sid) != null) {
        buf[n] = .leave_folder;
        n += 1;
    }
    buf[n] = .move_up;
    n += 1;
    buf[n] = .move_down;
    n += 1;
    buf[n] = .copy_id;
    n += 1;
    // o dono não sai: no Stoat ele só pode apagar o servidor
    if (!std.mem.eql(u8, sv.owner, app.store.self_id)) {
        buf[n] = .leave;
        n += 1;
    }
    return buf[0..n];
}

pub fn open(app: *App, server_id: []const u8, ax: i32, ay: i32) void {
    if (server_id.len == 0 or server_id.len > 32) return;
    app.closeOverlay();
    const m = &app.smenu;
    @memcpy(m.server_buf[0..server_id.len], server_id);
    m.server_len = @intCast(server_id.len);
    m.sel = 0;
    m.ax = ax;
    m.ay = ay;
    app.openOverlay(.server_menu);
}

fn label(it: Item) []const u8 {
    return switch (it) {
        .mark_read => i18n.tr("Marcar como lido"),
        .notifications => i18n.tr("Notificações…"),
        .invite => i18n.tr("Criar convite"),
        .settings => i18n.tr("Configurações do servidor"),
        .move_folder => i18n.tr("Mover para pasta…"),
        .leave_folder => i18n.tr("Tirar da pasta"),
        .move_up => i18n.tr("Mover para cima"),
        .move_down => i18n.tr("Mover para baixo"),
        .copy_id => i18n.tr("Copiar ID"),
        .leave => i18n.tr("Sair do servidor…"),
    };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const m = &app.smenu;
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (its.len == 0) return app.closeOverlay();
    if (m.sel >= its.len) m.sel = @intCast(its.len - 1);
    const sv = app.store.server(m.server()) orelse return app.closeOverlay();
    const h: i32 = @as(i32, @intCast(its.len)) + 3;
    const b = g.bounds();
    const w: i32 = @min(menu_w, b.w);
    const x = std.math.clamp(m.ax, b.x, b.x + b.w - w - 1);
    const y = std.math.clamp(m.ay, b.y, b.y + b.h - h - 1);
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    g.occlude(.{ .x = r.x, .y = r.y, .w = r.w + 1, .h = r.h + 1 });
    g.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w, .h = r.h }, t.get(.background).mix(Color.black, 120));
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = sv.name[0..@min(sv.name.len, 40)], .title_fg = t.get(.accent) });
    const inner = r.inset(1);
    const bg = t.get(.secondary_background);
    for (its, 0..) |it, i| {
        const ry = inner.y + @as(i32, @intCast(i));
        const sel = i == m.sel;
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, rbg);
        if (sel) _ = g.text(inner.x, ry, t.glyph(.selected), .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        const fg = if (it == .leave) t.get(.@"error") else if (sel) t.get(.foreground) else t.get(.secondary_foreground);
        _ = g.text(inner.x + 2, ry, label(it), .{ .fg = fg, .bg = rbg, .style = .{ .bold = sel }, .max = inner.w - 2 });
        app.addHit(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, .{ .menu_item = @intCast(i) });
    }
    _ = g.text(inner.x, inner.y + inner.h - 1, i18n.tr("↑↓ · Enter · Esc fecha"), .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = inner.w });
}

fn activate(app: *App, it: Item) void {
    var sb: [32]u8 = undefined;
    const src = app.smenu.server();
    const sid = sb[0..src.len];
    @memcpy(sid, src);
    app.closeOverlay();
    switch (it) {
        .mark_read => app.markServerRead(sid),
        .notifications => @import("notifmenu.zig").open(app, .server, sid, app.smenu.ax, app.smenu.ay),
        .invite => app.createServerInvite(sid),
        .settings => @import("serversettings.zig").open(app, sid),
        .move_folder => foldermenu.promptMove(app, sid),
        .leave_folder => foldermenu.removeServer(app, sid),
        .move_up => foldermenu.moveEntry(app, sid, -1),
        .move_down => foldermenu.moveEntry(app, sid, 1),
        .copy_id => {
            var zb: [33]u8 = undefined;
            @memcpy(zb[0..sid.len], sid);
            zb[sid.len] = 0;
            _ = c.SDL_SetClipboardText(&zb);
            app.setNotice("ID do servidor copiado: {s}", .{sid}, false);
        },
        .leave => moderation.open(app, .leave, sid, ""),
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (its.len == 0) return;
    const m = &app.smenu;
    const n: u8 = @intCast(its.len);
    switch (key) {
        c.SDLK_UP => m.sel = if (m.sel == 0) n - 1 else m.sel - 1,
        c.SDLK_DOWN, c.SDLK_TAB => m.sel = if (m.sel + 1 >= n) 0 else m.sel + 1,
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => activate(app, its[@min(m.sel, n - 1)]),
        else => {},
    }
}

pub fn click(app: *App, idx: u8) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (idx >= its.len) return;
    activate(app, its[idx]);
}
