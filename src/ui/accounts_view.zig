//! Seletor de contas (Alt+A, ou clique no nome na barra de status): trocar de
//! conta nesta janela, abrir uma conta noutra janela (lado a lado), adicionar
//! e remover. Ver accounts.zig.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const accounts = @import("../accounts.zig");
const markdown = @import("markdown.zig");
const views = @import("views.zig");

const Row = union(enum) { conta: *accounts.Conta, add };

fn rows(app: *App, buf: *[accounts.max + 1]Row) []const Row {
    var n: usize = 0;
    for (app.contas) |maybe| if (maybe) |ct| {
        buf[n] = .{ .conta = ct };
        n += 1;
    };
    if (n < accounts.max) {
        buf[n] = .add;
        n += 1;
    }
    return buf[0..n];
}

pub fn open(app: *App) void {
    var rb: [accounts.max + 1]Row = undefined;
    const rs = rows(app, &rb);
    app.acc_sel = 0;
    for (rs, 0..) |r, i| if (r == .conta and r.conta == app.cur) {
        app.acc_sel = @intCast(i);
    };
    app.openOverlay(.accounts);
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    var rb: [accounts.max + 1]Row = undefined;
    const rs = rows(app, &rb);
    if (app.acc_sel >= rs.len) app.acc_sel = @intCast(rs.len - 1);
    const h: i32 = @as(i32, @intCast(rs.len)) * 2 + 5;
    const inner = views.overlayBox(app, @min(70, g.bounds().w - 2), h, i18n.tr("Contas"));
    g.cursor = null;
    const bg = t.get(.secondary_background);
    const a = app.fa();
    for (rs, 0..) |r, i| {
        const y = inner.y + @as(i32, @intCast(i)) * 2;
        const sel = i == app.acc_sel;
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 2 }, rbg);
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 2 }, .{ .menu_item = @intCast(i) });
        if (sel) _ = g.text(inner.x, y, t.glyph(.selected), .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        switch (r) {
            .add => _ = g.text(inner.x + 2, y, i18n.tr("+ Adicionar conta"), .{ .fg = t.get(.accent), .bg = rbg, .style = .{ .bold = sel } }),
            .conta => |ct| {
                const here = ct == app.cur;
                var x = inner.x + 2;
                const st = ct.connState();
                const dot = switch (st) {
                    .ready => t.get(.success),
                    .offline => if (ct.hasSession()) t.get(.@"error") else t.get(.tertiary_foreground),
                    else => t.get(.warning),
                };
                x += g.text(x, y, "●", .{ .fg = dot, .bg = rbg }) + 1;
                x += g.text(x, y, accounts.displayName(ct), .{ .fg = t.get(.foreground), .bg = rbg, .style = .{ .bold = true }, .max = 30 }) + 2;
                if (here) x += g.text(x, y, i18n.tr("(nesta janela)"), .{ .fg = t.get(.accent), .bg = rbg }) + 2;
                const b = accounts.badge(ct);
                if (b.mentions > 0) {
                    const s = std.fmt.allocPrint(a, " @{d} ", .{b.mentions}) catch "";
                    _ = g.text(x, y, s, .{ .fg = t.get(.@"error").contrasting(), .bg = t.get(.@"error"), .style = .{ .bold = true } });
                } else if (b.unread and !here) {
                    _ = g.text(x, y, i18n.tr("não lidas"), .{ .fg = t.get(.secondary_foreground), .bg = rbg });
                }
                const host = markdown.urlHost(ct.instance);
                const sub = std.fmt.allocPrint(a, "{s}{s}", .{ if (host.len > 0) host else ct.instance, if (ct.slot == 0) i18n.tr(" · principal") else "" }) catch "";
                _ = g.text(inner.x + 4, y + 1, sub, .{ .fg = t.get(.tertiary_foreground), .bg = rbg, .max = inner.w - 4 });
            },
        }
    }
    const foot_y = inner.y + inner.h - 2;
    _ = views.drawActsBg(app, .{ .x = inner.x, .y = foot_y, .w = inner.w, .h = 2 }, &.{
        views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("troca nesta janela (sai da call)")), views.actCh('j', i18n.tr("abre noutra janela")),
        views.actCh('a', i18n.tr("adiciona conta")),                                       views.actCh('x', i18n.tr("remove")),
        views.act_esc_close,
    }, bg);
}

fn selected(app: *App) ?Row {
    var rb: [accounts.max + 1]Row = undefined;
    const rs = rows(app, &rb);
    if (rs.len == 0) return null;
    return rs[@min(app.acc_sel, rs.len - 1)];
}

fn activate(app: *App, r: Row) void {
    app.closeOverlay();
    switch (r) {
        .add => accounts.add(app),
        .conta => |ct| accounts.switchTo(app, ct),
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    var rb: [accounts.max + 1]Row = undefined;
    const rs = rows(app, &rb);
    const n: u8 = @intCast(rs.len);
    switch (key) {
        c.SDLK_UP => app.acc_sel = if (app.acc_sel == 0) n - 1 else app.acc_sel - 1,
        c.SDLK_DOWN, c.SDLK_TAB => app.acc_sel = if (app.acc_sel + 1 >= n) 0 else app.acc_sel + 1,
        c.SDLK_RETURN, c.SDLK_KP_ENTER => if (selected(app)) |r| activate(app, r),
        c.SDLK_DELETE => removeSelected(app),
        else => {},
    }
}

/// Letras pelo texto (respeita o layout do teclado).
pub fn onText(app: *App, txt: []const u8) void {
    if (txt.len != 1) return;
    switch (txt[0]) {
        'j', 'J' => if (selected(app)) |r| switch (r) {
            .conta => |ct| {
                app.closeOverlay();
                accounts.openWindow(app, ct);
            },
            .add => {},
        },
        'a', 'A' => activate(app, .add),
        'x', 'X' => removeSelected(app),
        else => {},
    }
}

fn removeSelected(app: *App) void {
    const r = selected(app) orelse return;
    const ct = switch (r) {
        .conta => |x| x,
        .add => return,
    };
    if (ct.slot == 0) {
        // a principal: é o logout de sempre (precisa estar na tela)
        if (app.cur != ct) return app.setNotice("a conta principal só sai pelo logout dela (troque para ela antes)", .{}, true);
        app.openConfirm(.{ .logout = {} }, "Sair da conta principal? A sessão salva será apagada.", .{});
        return;
    }
    app.openConfirm(.{ .remove_account = ct.slot }, "Remover a conta {s} deste toca? Ela sai do login e a sessão salva é apagada.", .{accounts.displayName(ct)});
}

pub fn click(app: *App, idx: u8) void {
    var rb: [accounts.max + 1]Row = undefined;
    const rs = rows(app, &rb);
    if (idx >= rs.len) return;
    app.acc_sel = idx;
    activate(app, rs[idx]);
}
