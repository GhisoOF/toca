//! Menu de uma mensagem (botão direito, `m` ou a tecla Menu no modo NORMAL).
//! Cada item mostra o atalho que faz a
//! mesma coisa — e é exatamente a mesma ação: o item "aperta" a tecla do modo
//! NORMAL com a mensagem selecionada.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const Rect = @import("grid.zig").Rect;
const Color = @import("../theme/color.zig").Color;
const model = @import("../net/model.zig");
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");

pub const Item = enum { reply, react, edit, delete, copy, links, images, spoiler, goto_reply, pin, profile, mention, copy_id };
const max_items = std.enums.values(Item).len;

pub const Menu = struct {
    /// índice da mensagem (0 = a mais nova, igual a App.msg_sel)
    idx: usize = 0,
    sel: u8 = 0,
    ax: i32 = 0,
    ay: i32 = 0,
};

pub fn open(app: *App, idx: usize, ax: i32, ay: i32) void {
    app.closeOverlay();
    app.msg_sel = idx;
    app.mmenu = .{ .idx = idx, .ax = ax, .ay = ay };
    app.openOverlay(.msg_menu);
}

fn message(app: *App) ?*const model.Message {
    const msgs = app.currentMessages();
    const i = app.mmenu.idx;
    if (i >= msgs.len) return null;
    return &msgs[msgs.len - 1 - i];
}

fn canManage(app: *App) bool {
    const ch = app.currentChannel() orelse return false;
    const sid = ch.server orelse return false;
    return perms.has(perms.server(&app.store, sid, app.store.self_id, sys.nowMs()), .manage_messages);
}

fn items(app: *App, buf: *[max_items]Item) []const Item {
    const m = message(app) orelse return buf[0..0];
    const mine = std.mem.eql(u8, m.author, app.store.self_id);
    const in_server = if (app.currentChannel()) |ch| ch.server != null else false;
    const content = m.content orelse "";
    const nfiles = if (m.attachments) |at| at.len else 0;
    var n: usize = 0;
    const add = struct {
        fn f(b: *[max_items]Item, k: *usize, it: Item) void {
            b[k.*] = it;
            k.* += 1;
        }
    }.f;
    if (m.system == null) {
        add(buf, &n, .reply);
        add(buf, &n, .react);
    }
    if (mine and m.system == null) add(buf, &n, .edit);
    if (mine or canManage(app)) add(buf, &n, .delete);
    if (content.len > 0) add(buf, &n, .copy);
    if (std.mem.find(u8, content, "http") != null or nfiles > 0) add(buf, &n, .links);
    const has_img = for (m.attachments orelse &.{}) |f| {
        if (f._id.len > 0 and f.imageSize() != null) break true;
    } else false;
    if (has_img and app.media.mode != .off) add(buf, &n, .images);
    if (std.mem.find(u8, content, "||") != null) add(buf, &n, .spoiler);
    if (if (m.replies) |rp| rp.len > 0 else false) add(buf, &n, .goto_reply);
    if (m.system == null and (!in_server or canManage(app))) add(buf, &n, .pin);
    if (m.system == null) {
        add(buf, &n, .profile);
        add(buf, &n, .mention);
    }
    add(buf, &n, .copy_id);
    return buf[0..n];
}

fn label(app: *App, it: Item) []const u8 {
    return switch (it) {
        .reply => i18n.tr("Responder"),
        .react => i18n.tr("Reagir…"),
        .edit => i18n.tr("Editar"),
        .delete => i18n.tr("Apagar…"),
        .copy => i18n.tr("Copiar texto"),
        .links => i18n.tr("Abrir link ou anexo…"),
        .images => i18n.tr("Ver imagem grande"),
        .spoiler => if (message(app)) |m| (if (app.revealed.contains(m._id)) i18n.tr("Esconder spoiler") else i18n.tr("Revelar spoiler")) else i18n.tr("Spoiler"),
        .goto_reply => i18n.tr("Ir à mensagem respondida"),
        .pin => if (message(app)) |m| (if (m.pinned) i18n.tr("Desafixar") else i18n.tr("Fixar")) else i18n.tr("Fixar"),
        .profile => i18n.tr("Perfil do autor"),
        .mention => i18n.tr("Mencionar o autor"),
        .copy_id => i18n.tr("Copiar ID da mensagem"),
    };
}

/// Tecla do modo NORMAL que faz a mesma coisa (null = só pelo menu).
fn key(it: Item) ?[]const u8 {
    return switch (it) {
        .reply => "r",
        .react => "+",
        .edit => "e",
        .delete => "d",
        .copy => "y",
        .links => "o",
        .images => "v",
        .spoiler => "s",
        .goto_reply => "u",
        .pin => "P",
        .profile => "p",
        .mention, .copy_id => null,
    };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const m = &app.mmenu;
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (its.len == 0) return app.closeOverlay();
    if (m.sel >= its.len) m.sel = @intCast(its.len - 1);
    const h: i32 = @as(i32, @intCast(its.len)) + 3;
    const b = g.bounds();
    const w: i32 = @min(36, b.w);
    const x = std.math.clamp(m.ax, b.x, b.x + b.w - w - 1);
    const y = std.math.clamp(m.ay, b.y, b.y + b.h - h - 1);
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    g.occlude(.{ .x = r.x, .y = r.y, .w = r.w + 1, .h = r.h + 1 });
    g.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w, .h = r.h }, t.get(.background).mix(Color.black, 120));
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = i18n.tr("mensagem"), .title_fg = t.get(.accent), .title_right = i18n.tr("atalho") });
    const inner = r.inset(1);
    const bg = t.get(.secondary_background);
    for (its, 0..) |it, i| {
        const ry = inner.y + @as(i32, @intCast(i));
        const sel = i == m.sel;
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, rbg);
        if (sel) _ = g.text(inner.x, ry, t.glyph(.selected), .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        const fg = if (it == .delete) t.get(.@"error") else if (sel) t.get(.foreground) else t.get(.secondary_foreground);
        _ = g.text(inner.x + 2, ry, label(app, it), .{ .fg = fg, .bg = rbg, .style = .{ .bold = sel }, .max = inner.w - 6 });
        if (key(it)) |k| _ = g.textRight(inner.x + inner.w - 1, ry, k, .{ .fg = t.get(.accent), .bg = rbg, .style = .{ .bold = true } });
        app.addHit(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, .{ .menu_item = @intCast(i) });
    }
    _ = g.text(inner.x, inner.y + inner.h - 1, i18n.tr("↑↓ · Enter · Esc fecha"), .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = inner.w });
}

fn activate(app: *App, it: Item) void {
    const idx = app.mmenu.idx;
    app.closeOverlay();
    // a mesma ação da tecla, com a mensagem escolhida no modo NORMAL
    app.mode = .normal;
    app.focus = .messages;
    app.msg_sel = idx;
    if (key(it)) |k| return app.onText(k);
    const m = message(app) orelse return;
    switch (it) {
        .mention => {
            var ub: [32]u8 = undefined;
            const n = @min(m.author.len, ub.len);
            @memcpy(ub[0..n], m.author[0..n]);
            app.mentionUser(ub[0..n]);
        },
        .copy_id => {
            var zb: [33]u8 = undefined;
            const n = @min(m._id.len, 32);
            @memcpy(zb[0..n], m._id[0..n]);
            zb[n] = 0;
            _ = c.SDL_SetClipboardText(&zb);
            app.setNotice("ID da mensagem copiado", .{}, false);
        },
        else => {},
    }
}

pub fn onKey(app: *App, k: c.SDL_Keycode) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (its.len == 0) return;
    const m = &app.mmenu;
    const n: u8 = @intCast(its.len);
    switch (k) {
        c.SDLK_UP => m.sel = if (m.sel == 0) n - 1 else m.sel - 1,
        c.SDLK_DOWN, c.SDLK_TAB => m.sel = if (m.sel + 1 >= n) 0 else m.sel + 1,
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => activate(app, its[@min(m.sel, n - 1)]),
        else => {},
    }
}

/// Com o menu aberto, a tecla de atalho também escolhe o item.
pub fn onText(app: *App, txt: []const u8) void {
    var ib: [max_items]Item = undefined;
    for (items(app, &ib)) |it| if (key(it)) |k| if (std.mem.eql(u8, k, txt)) return activate(app, it);
}

pub fn click(app: *App, idx: u8) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (idx >= its.len) return;
    activate(app, its[idx]);
}
