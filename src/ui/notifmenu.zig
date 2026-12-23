//! Menu de notificações de um servidor ou canal: nível (padrão, todas, só menções, nada) e silenciar
//! por um tempo. A escolha vai para as configurações sincronizadas, então
//! vale em qualquer cliente do Stoat.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const Rect = @import("grid.zig").Rect;
const Color = @import("../theme/color.zig").Color;
const prefs = @import("../notif_prefs.zig");
const sys = @import("../util/sys.zig");

pub const Target = enum { server, channel };

pub const Menu = struct {
    target: Target = .server,
    id_buf: [32]u8 = undefined,
    id_len: u8 = 0,
    sel: u8 = 0,
    ax: i32 = 0,
    ay: i32 = 0,

    pub fn id(m: *const Menu) []const u8 {
        return m.id_buf[0..m.id_len];
    }
};

const Item = union(enum) {
    level: ?prefs.Level,
    mute: ?i64, // minutos; null = até reativar
    unmute: void,
};

const durations = [_]struct { min: ?i64, label: []const u8 }{
    .{ .min = 15, .label = "Silenciar por 15 minutos" },
    .{ .min = 60, .label = "Silenciar por 1 hora" },
    .{ .min = 180, .label = "Silenciar por 3 horas" },
    .{ .min = 480, .label = "Silenciar por 8 horas" },
    .{ .min = 1440, .label = "Silenciar por 24 horas" },
    .{ .min = null, .label = "Silenciar até eu reativar" },
};

const max_items = 4 + durations.len;

pub fn open(app: *App, target: Target, id: []const u8, ax: i32, ay: i32) void {
    if (id.len == 0 or id.len > 32) return;
    app.closeOverlay();
    const m = &app.nmenu;
    m.target = target;
    @memcpy(m.id_buf[0..id.len], id);
    m.id_len = @intCast(id.len);
    m.sel = 0;
    m.ax = ax;
    m.ay = ay;
    app.openOverlay(.notif_menu);
}

fn currentMute(app: *App) ?prefs.Mute {
    const m = &app.nmenu;
    const now = sys.nowMs();
    return switch (m.target) {
        .server => app.store.notif.serverMute(m.id(), now),
        .channel => app.store.notif.channelMute(m.id(), now),
    };
}

fn items(app: *App, buf: *[max_items]Item) []const Item {
    var n: usize = 0;
    for ([_]?prefs.Level{ null, .all, .mention, .none }) |l| {
        buf[n] = .{ .level = l };
        n += 1;
    }
    if (currentMute(app) != null) {
        buf[n] = .unmute;
        n += 1;
    } else for (durations) |d| {
        buf[n] = .{ .mute = d.min };
        n += 1;
    }
    return buf[0..n];
}

/// Nível escolhido aqui (null = padrão) e o que o padrão daria.
fn chosen(app: *App) struct { set: ?prefs.Level, inherited: prefs.Level } {
    const m = &app.nmenu;
    const p = &app.store.notif;
    return switch (m.target) {
        .server => .{ .set = p.server.get(m.id()), .inherited = prefs.default_server },
        .channel => blk: {
            const ch = app.store.channels.get(m.id());
            const inh: prefs.Level = if (ch) |cc| (if (cc.server) |sid| p.serverLevel(sid) else .all) else .all;
            break :blk .{ .set = p.channel.get(m.id()), .inherited = inh };
        },
    };
}

fn label(app: *App, a: std.mem.Allocator, it: Item) []const u8 {
    return switch (it) {
        .level => |l| if (l) |x| switch (x) {
            .all => i18n.tr("Todas as mensagens"),
            .mention => i18n.tr("Só menções"),
            .none => i18n.tr("Nada"),
        } else i18n.allocPrint(a, "Padrão ({s})", .{chosen(app).inherited.label()}) catch i18n.tr("Padrão"),
        .mute => |min| for (durations) |d| {
            if (d.min == min) break i18n.dyn(d.label);
        } else i18n.tr("Silenciar"),
        .unmute => blk: {
            const mu = currentMute(app) orelse break :blk i18n.tr("Reativar");
            const u = mu.until orelse break :blk i18n.tr("Reativar (silenciado até reativar)");
            const lt = sys.localTime(@intCast(@max(u, 0)));
            break :blk i18n.allocPrint(a, "Reativar (silenciado até {d:0>2}:{d:0>2})", .{ lt.hour, lt.min }) catch i18n.tr("Reativar");
        },
    };
}

fn title(app: *App) []const u8 {
    const m = &app.nmenu;
    return switch (m.target) {
        .server => if (app.store.server(m.id())) |sv| sv.name else i18n.tr("servidor"),
        .channel => if (app.store.channels.get(m.id())) |ch| app.store.channelName(ch) else i18n.tr("canal"),
    };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const m = &app.nmenu;
    const a = app.fa();
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    if (m.sel >= its.len) m.sel = @intCast(its.len - 1);
    const sep_row: usize = 4; // linha em branco entre nível e silêncio
    const h: i32 = @as(i32, @intCast(its.len)) + 4;
    const b = g.bounds();
    const w: i32 = @min(44, b.w);
    const x = std.math.clamp(m.ax, b.x, b.x + b.w - w - 1);
    const y = std.math.clamp(m.ay, b.y, b.y + b.h - h - 1);
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    g.occlude(.{ .x = r.x, .y = r.y, .w = r.w + 1, .h = r.h + 1 });
    g.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w, .h = r.h }, t.get(.background).mix(Color.black, 120));
    const ttl = i18n.allocPrint(a, "notificações · {s}", .{title(app)}) catch i18n.tr("notificações");
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = ttl[0..@min(ttl.len, 60)], .title_fg = t.get(.accent) });
    const inner = r.inset(1);
    const bg = t.get(.secondary_background);
    const ch = chosen(app);
    var ry = inner.y;
    for (its, 0..) |it, i| {
        if (i == sep_row) ry += 1;
        const sel = i == m.sel;
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, rbg);
        if (sel) _ = g.text(inner.x, ry, t.glyph(.selected), .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        // marca do nível atual
        const mark = switch (it) {
            .level => |l| if ((l == null and ch.set == null) or (l != null and ch.set != null and l.? == ch.set.?)) "●" else "○",
            else => " ",
        };
        _ = g.text(inner.x + 2, ry, mark, .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        const fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground);
        _ = g.text(inner.x + 4, ry, label(app, a, it), .{ .fg = fg, .bg = rbg, .style = .{ .bold = sel }, .max = inner.w - 4 });
        app.addHit(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, .{ .menu_item = @intCast(i) });
        ry += 1;
    }
    _ = g.text(inner.x, inner.y + inner.h - 1, i18n.tr("↑↓ · Enter · Esc fecha"), .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = inner.w });
}

fn activate(app: *App, it: Item) void {
    const m = &app.nmenu;
    const gpa = app.gpa;
    var idb: [32]u8 = undefined;
    const id = idb[0..m.id_len];
    @memcpy(id, m.id());
    const p = &app.store.notif;
    const r = switch (it) {
        .level => |l| switch (m.target) {
            .server => p.setServer(gpa, id, l),
            .channel => p.setChannel(gpa, id, l),
        },
        .mute => |min| blk: {
            const mu: prefs.Mute = .{ .until = if (min) |x| sys.nowMs() + x * 60_000 else null };
            break :blk switch (m.target) {
                .server => p.muteServer(gpa, id, mu),
                .channel => p.muteChannel(gpa, id, mu),
            };
        },
        .unmute => switch (m.target) {
            .server => p.muteServer(gpa, id, null),
            .channel => p.muteChannel(gpa, id, null),
        },
    };
    r catch return app.setNotice("sem memória para mudar as notificações", .{}, true);
    app.saveNotifPrefs();
    // nível: deixa o menu aberto para ver a marca; silêncio fecha
    switch (it) {
        .level => {},
        else => app.closeOverlay(),
    }
    app.setNotice("notificações: {s}", .{label(app, app.fa(), it)}, false);
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, &ib);
    const m = &app.nmenu;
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
