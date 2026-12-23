//! Pastas de servidores na coluna da esquerda (folders.zig guarda o estado,
//! sincronizado com a conta). Aqui: as ações que mudam e gravam, o menu da
//! pasta (botão direito ou `m` com a pasta em foco) e os prompts de mover e
//! renomear.
//!
//! - clique na pasta: recolhe/expande
//! - menu do servidor: "Mover para pasta…", "Tirar da pasta", subir/descer
//! - menu da pasta: recolher/expandir, renomear, subir/descer, marcar como
//!   lido, apagar (os servidores ficam no mesmo lugar)
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const Rect = @import("grid.zig").Rect;
const Color = @import("../theme/color.zig").Color;
const folders = @import("../folders.zig");
const sys = @import("../util/sys.zig");

pub const Item = enum { toggle, rename, move_up, move_down, mark_read, delete };
const max_items = std.enums.values(Item).len;
const menu_w = 30;

pub const Menu = struct {
    /// pasta do menu (índice em store.sidebar.folders)
    idx: usize = 0,
    sel: u8 = 0,
    ax: i32 = 0,
    ay: i32 = 0,
    /// servidor do prompt "Mover para pasta…"
    server_buf: [32]u8 = undefined,
    server_len: u8 = 0,

    pub fn server(m: *const Menu) []const u8 {
        return m.server_buf[0..m.server_len];
    }
};

// ---------------------------------------------------------------- estado

/// Ids dos servidores na ordem do store (a lista que folders.zig resolve).
pub fn known(app: *App) []const []const u8 {
    const a = app.fa();
    const out = a.alloc([]const u8, app.store.servers.items.len) catch return &.{};
    for (app.store.servers.items, out) |s, *o| o.* = s._id;
    return out;
}

/// Entradas da coluna (pastas e servidores soltos), no arena do frame.
pub fn entries(app: *App) []const folders.Entry {
    return app.store.sidebar.resolve(app.fa(), known(app)) catch &.{};
}

/// Servidores na ordem da coluna, com o conteúdo das pastas (Alt+1…9,
/// Alt+Shift+↑/↓, [ ]). Índices em store.servers.
pub fn order(app: *App) []const usize {
    return app.store.sidebar.flat(app.fa(), known(app)) catch &.{};
}

/// Grava as duas chaves (o servidor avisa as outras sessões).
fn save(app: *App) void {
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .save_sidebar = .{
        .ordering = app.store.sidebar.orderingJson(a) catch return,
        .folders = app.store.sidebar.foldersJson(a) catch return,
        .ts = sys.nowMs(),
    } };
    app.worker.submit(j);
    app.dirty = true;
}

pub fn toggle(app: *App, idx: usize) void {
    const fs = app.store.sidebar.folders.items;
    if (idx >= fs.len) return;
    fs[idx].collapsed = !fs[idx].collapsed;
    save(app);
}

pub fn promptMove(app: *App, server_id: []const u8) void {
    if (server_id.len == 0 or server_id.len > 32) return;
    const sv = app.store.server(server_id) orelse return;
    const m = &app.fmenu;
    @memcpy(m.server_buf[0..server_id.len], server_id);
    m.server_len = @intCast(server_id.len);
    // título com as pastas que já existem (nome novo cria outra)
    var tb: [96]u8 = undefined;
    var w: std.Io.Writer = .fixed(&tb);
    var nb: [64]u8 = undefined;
    w.writeAll(i18n.bufPrint(&nb, "Pasta para {s}", .{sv.name[0..@min(sv.name.len, 24)]}) catch "") catch {};
    const fs = app.store.sidebar.folders.items;
    if (fs.len > 0) {
        w.writeAll(i18n.tr(" (existentes: ")) catch {};
        for (fs, 0..) |f, i| w.print("{s}{s}", .{ if (i > 0) ", " else "", f.name }) catch break;
        w.writeAll(")") catch {};
    }
    const cur = if (app.store.sidebar.folderOf(server_id)) |i| fs[i].name else "";
    app.openPrompt(.folder_move, w.buffered(), cur);
}

/// `/pasta nome`: move o servidor aberto (sem nome: pergunta).
pub fn command(app: *App, arg: []const u8) void {
    const sv = app.currentServer() orelse return app.setNotice("abra um servidor primeiro", .{}, true);
    promptMove(app, sv._id);
    if (arg.len == 0) return;
    app.closeOverlay();
    onPrompt(app, false, std.mem.trim(u8, arg, " "));
}

pub fn promptRename(app: *App, idx: usize) void {
    const fs = app.store.sidebar.folders.items;
    if (idx >= fs.len) return;
    app.fmenu.idx = idx;
    app.openPrompt(.folder_rename, i18n.tr("Novo nome da pasta"), fs[idx].name);
}

/// Resposta dos prompts (`txt` já sem espaços nas pontas).
pub fn onPrompt(app: *App, rename: bool, txt: []const u8) void {
    if (txt.len == 0) return;
    const sb = &app.store.sidebar;
    const name = txt[0..@min(txt.len, folders.max_name)];
    if (rename) {
        sb.rename(app.gpa, app.fmenu.idx, name) catch return;
        return save(app);
    }
    var idb: [32]u8 = undefined;
    const src = app.fmenu.server();
    const sid = idb[0..src.len];
    @memcpy(sid, src);
    if (app.store.server(sid) == null) return;
    const ks = known(app);
    // nome igual (sem diferenciar maiúsculas) = pasta existente
    for (sb.folders.items, 0..) |f, i| if (std.ascii.eqlIgnoreCase(f.name, name)) {
        if (f.has(sid)) return app.setNotice("já está em {s}", .{f.name}, false);
        sb.addToFolder(app.gpa, ks, i, sid) catch return;
        app.setNotice("movido para a pasta {s}", .{f.name}, false);
        return save(app);
    };
    var ub: [26]u8 = undefined;
    var rnd: [10]u8 = undefined;
    app.io.random(&rnd);
    _ = sb.createFolder(app.gpa, ks, name, sid, folders.ulid(&ub, @intCast(sys.nowMs()), rnd)) catch return;
    app.setNotice("pasta {s} criada", .{name}, false);
    save(app);
}

pub fn removeServer(app: *App, server_id: []const u8) void {
    app.store.sidebar.removeFromFolder(app.gpa, known(app), server_id) catch return;
    save(app);
}

/// Sobe/desce um servidor (dentro da pasta, se estiver numa) ou uma pasta.
pub fn moveEntry(app: *App, id: []const u8, delta: i32) void {
    const moved = app.store.sidebar.move(app.gpa, known(app), id, delta) catch return;
    if (!moved) return app.setNotice("{s}", .{if (delta < 0) i18n.tr("já é o primeiro") else i18n.tr("já é o último")}, false);
    save(app);
}

// ---------------------------------------------------------------- desenho

/// Cor da pasta (qualquer cor CSS; gradiente pega a primeira).
pub fn colour(app: *App, f: *const folders.Folder) Color {
    if (f.colour) |cs| if (@import("../theme/color.zig").parseLenient(cs)) |col| return col;
    return app.theme.get(.accent);
}

// ---------------------------------------------------------------- menu

pub fn open(app: *App, idx: usize, ax: i32, ay: i32) void {
    if (idx >= app.store.sidebar.folders.items.len) return;
    app.closeOverlay();
    app.fmenu.idx = idx;
    app.fmenu.sel = 0;
    app.fmenu.ax = ax;
    app.fmenu.ay = ay;
    app.openOverlay(.folder_menu);
}

fn folder(app: *App) ?*folders.Folder {
    const fs = app.store.sidebar.folders.items;
    return if (app.fmenu.idx < fs.len) &fs[app.fmenu.idx] else null;
}

fn hasUnread(app: *App, f: *const folders.Folder) bool {
    for (f.servers.items) |sid| if (app.store.server(sid)) |sv| for (sv.channels) |cid| if (app.store.channels.get(cid)) |ch| {
        if (app.store.isUnread(ch)) return true;
    };
    return false;
}

fn items(app: *App, buf: *[max_items]Item) []const Item {
    const f = folder(app) orelse return buf[0..0];
    var n: usize = 0;
    for ([_]Item{ .toggle, .rename, .move_up, .move_down, .mark_read, .delete }) |it| {
        if (it == .mark_read and !hasUnread(app, f)) continue;
        buf[n] = it;
        n += 1;
    }
    return buf[0..n];
}

fn label(app: *App, it: Item) []const u8 {
    return switch (it) {
        .toggle => if (folder(app)) |f| (if (f.collapsed) i18n.tr("Expandir") else i18n.tr("Recolher")) else i18n.tr("Recolher"),
        .rename => i18n.tr("Renomear…"),
        .move_up => i18n.tr("Mover para cima"),
        .move_down => i18n.tr("Mover para baixo"),
        .mark_read => i18n.tr("Marcar tudo como lido"),
        .delete => i18n.tr("Apagar pasta"),
    };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const m = &app.fmenu;
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    const f = folder(app) orelse return app.closeOverlay();
    if (its.len == 0) return app.closeOverlay();
    if (m.sel >= its.len) m.sel = @intCast(its.len - 1);
    const h: i32 = @as(i32, @intCast(its.len)) + 3;
    const b = g.bounds();
    const w: i32 = @min(menu_w, b.w);
    const x = std.math.clamp(m.ax, b.x, b.x + b.w - w - 1);
    const y = std.math.clamp(m.ay, b.y, b.y + b.h - h - 1);
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    g.occlude(.{ .x = r.x, .y = r.y, .w = r.w + 1, .h = r.h + 1 });
    g.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w, .h = r.h }, t.get(.background).mix(Color.black, 120));
    const title = i18n.allocPrint(app.fa(), "pasta {s}", .{f.name[0..@min(f.name.len, 30)]}) catch i18n.tr("pasta");
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = title, .title_fg = colour(app, f) });
    const inner = r.inset(1);
    const bg = t.get(.secondary_background);
    for (its, 0..) |it, i| {
        const ry = inner.y + @as(i32, @intCast(i));
        const sel = i == m.sel;
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, rbg);
        if (sel) _ = g.text(inner.x, ry, t.glyph(.selected), .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        const fg = if (it == .delete) t.get(.@"error") else if (sel) t.get(.foreground) else t.get(.secondary_foreground);
        _ = g.text(inner.x + 2, ry, label(app, it), .{ .fg = fg, .bg = rbg, .style = .{ .bold = sel }, .max = inner.w - 2 });
        app.addHit(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, .{ .menu_item = @intCast(i) });
    }
    _ = g.text(inner.x, inner.y + inner.h - 1, i18n.tr("↑↓ · Enter · Esc fecha"), .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = inner.w });
}

fn activate(app: *App, it: Item) void {
    const idx = app.fmenu.idx;
    const f = folder(app) orelse return app.closeOverlay();
    var idb: [64]u8 = undefined;
    const fid = idb[0..@min(f.id.len, idb.len)];
    @memcpy(fid, f.id[0..fid.len]);
    app.closeOverlay();
    switch (it) {
        .toggle => toggle(app, idx),
        .rename => promptRename(app, idx),
        .move_up => moveEntry(app, fid, -1),
        .move_down => moveEntry(app, fid, 1),
        .mark_read => {
            const fs = app.store.sidebar.folders.items;
            if (idx < fs.len) for (fs[idx].servers.items) |sid| app.markServerRead(sid);
        },
        .delete => {
            app.store.sidebar.deleteFolder(app.gpa, known(app), idx) catch return;
            app.setNotice("pasta apagada (os servidores continuam na lista)", .{}, false);
            save(app);
        },
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (its.len == 0) return;
    const m = &app.fmenu;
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
