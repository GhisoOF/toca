//! Amigos: abas Amigos, Pedidos e Bloqueados.
//! Enter abre a DM (ou aceita o pedido), `x` desfaz/recusa/cancela/desbloqueia,
//! `b` bloqueia, `n` manda pedido por nome#1234, Espaço marca amigos e `g`
//! cria um grupo com os marcados. O estado chega pelo Bonfire (UserRelationship).
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const model = @import("../net/model.zig");
const views = @import("views.zig");
const width = @import("width.zig");
const RelOp = @import("../net/api.zig").Client.RelOp;

pub const Tab = enum { friends, pending, blocked };

pub const max_marked = 49; // limite do grupo no servidor (users 0..49)

pub const State = struct {
    tab: Tab = .friends,
    sel: usize = 0,
    marked: [max_marked][32]u8 = undefined,
    marked_len: [max_marked]u8 = undefined,
    marked_n: usize = 0,

    fn isMarked(s: *const State, id: []const u8) ?usize {
        for (0..s.marked_n) |i| if (std.mem.eql(u8, s.marked[i][0..s.marked_len[i]], id)) return i;
        return null;
    }
};

pub fn open(app: *App) void {
    app.closeOverlay();
    app.friends.sel = 0;
    app.friends.marked_n = 0;
    app.openOverlay(.friends);
}

fn rel(u: *const model.User) []const u8 {
    return u.relationship orelse "None";
}

fn inTab(tab: Tab, u: *const model.User) bool {
    const r = rel(u);
    const eq = std.mem.eql;
    return switch (tab) {
        .friends => eq(u8, r, "Friend"),
        .pending => eq(u8, r, "Incoming") or eq(u8, r, "Outgoing"),
        .blocked => eq(u8, r, "Blocked"),
    };
}

fn online(u: *const model.User) bool {
    if (!(u.online orelse false)) return false;
    const st = u.status orelse return true;
    const p = st.presence orelse return true;
    return !std.mem.eql(u8, p, "Invisible");
}

/// Usuários da aba, em ordem: online antes, depois por nome; nos pedidos,
/// recebidos antes de enviados.
fn list(app: *App, a: std.mem.Allocator, tab: Tab) []*model.User {
    var out: std.ArrayList(*model.User) = .empty;
    var it = app.store.users.map.iterator();
    while (it.next()) |e| if (inTab(tab, e.value_ptr)) out.append(a, e.value_ptr) catch break;
    std.mem.sort(*model.User, out.items, {}, struct {
        fn lt(_: void, x: *model.User, y: *model.User) bool {
            const ix = std.mem.eql(u8, rel(x), "Incoming");
            const iy = std.mem.eql(u8, rel(y), "Incoming");
            if (ix != iy) return ix;
            if (online(x) != online(y)) return online(x);
            return std.ascii.lessThanIgnoreCase(x.name(), y.name());
        }
    }.lt);
    return out.items;
}

pub fn counts(app: *App) [3]usize {
    var n: [3]usize = .{ 0, 0, 0 };
    var it = app.store.users.map.iterator();
    while (it.next()) |e| for (std.enums.values(Tab), 0..) |tab, i| {
        if (inTab(tab, e.value_ptr)) n[i] += 1;
    };
    return n;
}

/// Pedidos recebidos (para o aviso na lista de DMs).
pub fn incoming(app: *App) usize {
    var n: usize = 0;
    var it = app.store.users.map.iterator();
    while (it.next()) |e| {
        if (std.mem.eql(u8, rel(e.value_ptr), "Incoming")) n += 1;
    }
    return n;
}

fn selected(app: *App) ?*model.User {
    const l = list(app, app.fa(), app.friends.tab);
    if (l.len == 0) return null;
    return l[@min(app.friends.sel, l.len - 1)];
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const st = &app.friends;
    const n = list(app, app.fa(), st.tab).len;
    switch (key) {
        c.SDLK_LEFT => {
            st.tab = if (st.tab == .friends) .blocked else @fromBackingInt(@intCast(@backingInt(st.tab) - 1));
            st.sel = 0;
        },
        c.SDLK_RIGHT, c.SDLK_TAB => {
            st.tab = if (st.tab == .blocked) .friends else @fromBackingInt(@intCast(@backingInt(st.tab) + 1));
            st.sel = 0;
        },
        c.SDLK_UP => if (n > 0) {
            st.sel = (st.sel + n - 1) % n;
        },
        c.SDLK_DOWN => if (n > 0) {
            st.sel = (st.sel + 1) % n;
        },
        c.SDLK_RETURN, c.SDLK_KP_ENTER => activate(app),
        c.SDLK_DELETE => onText(app, "x"),
        else => {},
    }
}

fn activate(app: *App) void {
    const u = selected(app) orelse return;
    const r = rel(u);
    if (std.mem.eql(u8, r, "Incoming")) return app.relate(.accept, u._id, u.username);
    if (std.mem.eql(u8, r, "Friend")) {
        var ib: [32]u8 = undefined;
        const id = ib[0..@min(u._id.len, 32)];
        @memcpy(id, u._id[0..id.len]);
        app.closeOverlay();
        app.openDmWith(id);
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    if (txt.len != 1) return;
    const st = &app.friends;
    switch (txt[0]) {
        'n', '+' => app.openPrompt(.add_friend, i18n.tr("Pedido de amizade (nome#1234)"), ""),
        'g' => {
            if (st.marked_n == 0) return app.setNotice("marque amigos com Espaço antes de criar o grupo", .{}, true);
            app.openPrompt(.group_name, i18n.tr("Nome do grupo"), "");
        },
        ' ' => if (selected(app)) |u| {
            if (!std.mem.eql(u8, rel(u), "Friend")) return;
            if (st.isMarked(u._id)) |i| {
                st.marked_n -= 1;
                st.marked[i] = st.marked[st.marked_n];
                st.marked_len[i] = st.marked_len[st.marked_n];
            } else if (st.marked_n < max_marked and u._id.len <= 32) {
                @memcpy(st.marked[st.marked_n][0..u._id.len], u._id);
                st.marked_len[st.marked_n] = @intCast(u._id.len);
                st.marked_n += 1;
            }
        },
        'x' => if (selected(app)) |u| {
            const r = rel(u);
            if (std.mem.eql(u8, r, "Blocked")) return app.relate(.unblock, u._id, u.username);
            app.relate(.remove, u._id, u.username);
        },
        'b' => if (selected(app)) |u| {
            if (!std.mem.eql(u8, rel(u), "Blocked")) app.relate(.block, u._id, u.username);
        },
        else => {},
    }
}

/// Ids marcados para o grupo (copiados em `a`).
pub fn markedIds(app: *App, a: std.mem.Allocator) []const []const u8 {
    const st = &app.friends;
    const out = a.alloc([]const u8, st.marked_n) catch return &.{};
    for (out, 0..) |*o, i| o.* = a.dupe(u8, st.marked[i][0..st.marked_len[i]]) catch "";
    return out;
}

pub fn click(app: *App, i: usize, double: bool) void {
    app.friends.sel = i;
    if (double) activate(app);
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.friends;
    g.cursor = null;
    const b = g.bounds();
    const inner = views.overlayBox(app, 80, @max(10, @min(b.h - 6, 30)), i18n.tr("amigos"));
    const n = counts(app);
    // abas
    var x = inner.x + 1;
    for (std.enums.values(Tab), 0..) |tab, i| {
        const name = switch (tab) {
            .friends => i18n.tr("Amigos"),
            .pending => i18n.tr("Pedidos"),
            .blocked => i18n.tr("Bloqueados"),
        };
        const lbl = std.fmt.allocPrint(a, " {s} ({d}) ", .{ name, n[i] }) catch name;
        const on = tab == st.tab;
        x += g.text(x, inner.y, lbl, .{ .fg = if (on) t.get(.accent) else t.get(.secondary_foreground), .bg = if (on) t.tuiColor(.selection_bg) else null, .style = .{ .bold = on } });
        x += 1;
    }
    const l = list(app, a, st.tab);
    if (st.sel >= l.len and l.len > 0) st.sel = l.len - 1;
    var y = inner.y + 2;
    const max_rows: usize = @intCast(@max(1, inner.h - 4));
    const first = if (st.sel >= max_rows) st.sel + 1 - max_rows else 0;
    if (l.len == 0) _ = g.text(inner.x + 2, y, switch (st.tab) {
        .friends => i18n.tr("nenhum amigo ainda — n manda um pedido (nome#1234)"),
        .pending => i18n.tr("nenhum pedido"),
        .blocked => i18n.tr("ninguém bloqueado"),
    }, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
    for (l[first..@min(l.len, first + max_rows)], first..) |u, i| {
        const sel = i == st.sel;
        if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
        if (sel) _ = g.text(inner.x, y, t.glyph(.selected), .{ .fg = t.get(.accent), .max = 1 });
        var cx = inner.x + 2;
        if (st.tab == .friends) {
            cx += g.text(cx, y, if (st.isMarked(u._id) != null) "[x]" else "[ ]", .{ .fg = t.get(.accent) });
            cx += 1;
        }
        cx += g.text(cx, y, if (online(u)) "●" else "○", .{ .fg = if (online(u)) t.get(.success) else t.get(.tertiary_foreground) });
        cx += 1;
        cx += g.text(cx, y, u.name(), .{ .fg = t.get(.foreground), .style = .{ .bold = sel }, .max = 28 });
        cx += g.text(cx + 1, y, std.fmt.allocPrint(a, "{s}#{s}", .{ u.username, u.discriminator }) catch "", .{ .fg = t.get(.tertiary_foreground), .max = 30 }) + 1;
        const r = rel(u);
        const tag: []const u8 = if (std.mem.eql(u8, r, "Incoming")) i18n.tr("quer ser seu amigo · Enter aceita · x recusa") else if (std.mem.eql(u8, r, "Outgoing")) i18n.tr("pedido enviado · x cancela") else "";
        if (tag.len > 0) _ = g.textRight(inner.x + inner.w - 1, y, tag, .{ .fg = t.get(.warning) });
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .list_item = i });
        y += 1;
    }
    const K = views.actKey;
    const C = views.actCh;
    const tabs = [_]views.Act{ K(c.SDLK_LEFT, "←", ""), K(c.SDLK_RIGHT, "→", i18n.tr("abas")) };
    const acts: []const views.Act = switch (st.tab) {
        .friends => &(tabs ++ [_]views.Act{ K(c.SDLK_RETURN, "Enter", "DM"), views.Act{ .k = i18n.tr("Espaço"), .label = i18n.tr("marca"), .press = .{ .char = ' ' } }, C('g', i18n.tr("grupo com os marcados")), C('x', i18n.tr("desfaz a amizade")), C('b', i18n.tr("bloqueia")), C('n', i18n.tr("novo pedido")), views.act_esc_close }),
        .pending => &(tabs ++ [_]views.Act{ K(c.SDLK_RETURN, "Enter", i18n.tr("aceita")), C('x', i18n.tr("recusa/cancela")), C('b', i18n.tr("bloqueia")), C('n', i18n.tr("novo pedido")), views.act_esc_close }),
        .blocked => &(tabs ++ [_]views.Act{ C('x', i18n.tr("desbloqueia")), C('n', i18n.tr("novo pedido")), views.act_esc_close }),
    };
    const ar = views.actRows(inner.w - 2, acts);
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - ar, .w = inner.w - 2, .h = ar }, acts);
}
