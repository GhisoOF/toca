//! Configurações do servidor (ServerSettings do for-web), começando pelo que
//! modera: Visão geral, Convites (ManageServer) e Banimentos (BanMembers).
//! Listas vêm do worker (GET /servers/{id}/invites e /bans); revogar e
//! desbanir pedem Enter duas vezes.
const std = @import("std");
const c = @import("c");
const App = @import("../app.zig").App;
const views = @import("views.zig");
const width = @import("width.zig");
const model = @import("../net/model.zig");
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");

pub const Tab = enum(u8) { overview, invites, bans };

pub const Ban = struct { user: []const u8, name: []const u8, reason: []const u8 };
pub const Invite = struct { code: []const u8, creator: []const u8, channel: []const u8, uses: u64 };

pub const State = struct {
    arena: ?std.heap.ArenaAllocator = null,
    server_buf: [32]u8 = undefined,
    server_len: u8 = 0,
    tab: Tab = .overview,
    sel: usize = 0,
    /// 1º Enter num item: arma a ação; o 2º executa
    armed: bool = false,
    loading: bool = false,
    bans: []Ban = &.{},
    invites: []Invite = &.{},

    pub fn server(s: *const State) []const u8 {
        return s.server_buf[0..s.server_len];
    }

    pub fn deinit(s: *State) void {
        if (s.arena) |*a| a.deinit();
        s.arena = null;
        s.bans = &.{};
        s.invites = &.{};
    }
};

fn allowed(app: *App, tab: Tab) bool {
    const sid = app.sset.server();
    const p = perms.server(&app.store, sid, app.store.self_id, sys.nowMs());
    return switch (tab) {
        .overview => true,
        .invites => perms.has(p, .manage_server),
        .bans => perms.has(p, .ban_members),
    };
}

pub fn open(app: *App, server_id: []const u8) void {
    if (server_id.len == 0 or server_id.len > 32) return;
    app.closeOverlay();
    const s = &app.sset;
    s.deinit();
    s.* = .{};
    @memcpy(s.server_buf[0..server_id.len], server_id);
    s.server_len = @intCast(server_id.len);
    app.openOverlay(.server_settings);
}

fn setTab(app: *App, tab: Tab) void {
    const s = &app.sset;
    s.tab = tab;
    s.sel = 0;
    s.armed = false;
    switch (tab) {
        .overview => {},
        .invites => request(app, .fetch_invites, ""),
        .bans => request(app, .fetch_bans, ""),
    }
}

fn request(app: *App, op: @import("../worker.zig").AdminOp, arg: []const u8) void {
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .server_admin = .{ .op = op, .server = a.dupe(u8, app.sset.server()) catch return, .arg = a.dupe(u8, arg) catch return } };
    app.worker.submit(j);
    app.sset.loading = true;
}

/// Dados que chegaram do worker (thread principal): copia para o arena próprio.
pub fn onBans(app: *App, server_id: []const u8, list: model.BanList) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, server_id, s.server())) return;
    const a = freshArenaImpl(s, app) orelse return;
    var out: std.ArrayList(Ban) = .empty;
    for (list.bans) |b| {
        var name: []const u8 = b._id.user;
        for (list.users) |u| if (std.mem.eql(u8, u._id, b._id.user)) {
            name = std.fmt.allocPrint(a, "{s}#{s}", .{ u.username, u.discriminator }) catch u.username;
        };
        out.append(a, .{ .user = a.dupe(u8, b._id.user) catch continue, .name = a.dupe(u8, name) catch continue, .reason = a.dupe(u8, b.reason orelse "") catch "" }) catch {};
    }
    s.bans = out.items;
    s.loading = false;
    if (s.sel >= s.bans.len) s.sel = s.bans.len -| 1;
}

pub fn onInvites(app: *App, server_id: []const u8, list: []const model.ServerInvite) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, server_id, s.server())) return;
    const a = freshArenaImpl(s, app) orelse return;
    var out: std.ArrayList(Invite) = .empty;
    for (list) |iv| out.append(a, .{
        .code = a.dupe(u8, iv._id) catch continue,
        .creator = a.dupe(u8, iv.creator) catch "",
        .channel = a.dupe(u8, iv.channel) catch "",
        .uses = iv.uses orelse 0,
    }) catch {};
    s.invites = out.items;
    s.loading = false;
    if (s.sel >= s.invites.len) s.sel = s.invites.len -| 1;
}

fn freshArenaImpl(s: *State, app: *App) ?std.mem.Allocator {
    if (s.arena) |*ar| ar.deinit();
    s.arena = std.heap.ArenaAllocator.init(app.gpa);
    s.bans = &.{};
    s.invites = &.{};
    return s.arena.?.allocator();
}

fn rows(app: *App) usize {
    return switch (app.sset.tab) {
        .overview => 0,
        .invites => app.sset.invites.len,
        .bans => app.sset.bans.len,
    };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const s = &app.sset;
    const sv = app.store.server(s.server()) orelse return app.closeOverlay();
    const title = std.fmt.allocPrint(a, "configurações · {s}", .{sv.name[0..@min(sv.name.len, 40)]}) catch "configurações";
    const inner = views.overlayBox(app, @min(84, g.w - 4), @min(26, g.h - 4), title);
    const dim = t.get(.tertiary_foreground);
    const fg = t.get(.foreground);
    g.cursor = null;
    // abas (só as permitidas)
    var x = inner.x;
    for ([_]Tab{ .overview, .invites, .bans }) |tab| {
        if (!allowed(app, tab)) continue;
        const name = switch (tab) {
            .overview => " Visão geral ",
            .invites => " Convites ",
            .bans => " Banimentos ",
        };
        const on = tab == s.tab;
        x += g.text(x, inner.y, name, .{ .fg = if (on) t.get(.background) else t.get(.secondary_foreground), .bg = if (on) t.get(.accent) else t.get(.block), .style = .{ .bold = on } }) + 1;
    }
    var y = inner.y + 2;
    const body_h = inner.h - 4;
    switch (s.tab) {
        .overview => {
            const owner = app.store.displayName(sv.owner, sv._id);
            const lines = [_][2][]const u8{
                .{ "Nome", sv.name },
                .{ "Dono", owner },
                .{ "Membros", std.fmt.allocPrint(a, "~{d}", .{sv.approximate_member_count}) catch "" },
                .{ "Canais", std.fmt.allocPrint(a, "{d}", .{sv.channels.len}) catch "" },
                .{ "Cargos", std.fmt.allocPrint(a, "{d}", .{sv.roles.len}) catch "" },
                .{ "ID", sv._id },
            };
            for (lines) |ln| {
                _ = g.text(inner.x, y, ln[0], .{ .fg = dim, .style = .{ .bold = true } });
                _ = g.text(inner.x + 12, y, ln[1], .{ .fg = fg, .max = inner.w - 12 });
                y += 1;
            }
            y += 1;
            _ = g.text(inner.x, y, "Descrição", .{ .fg = dim, .style = .{ .bold = true } });
            y += 1;
            const d = sv.description orelse "(sem descrição)";
            var it = std.mem.splitScalar(u8, d, '\n');
            while (it.next()) |l| {
                if (y >= inner.y + inner.h - 2) break;
                _ = g.text(inner.x, y, l, .{ .fg = fg, .max = inner.w });
                y += 1;
            }
            y += 1;
            if (y < inner.y + inner.h - 2) {
                const p = perms.server(&app.store, sv._id, app.store.self_id, sys.nowMs());
                const yes = struct {
                    fn f(b: bool) []const u8 {
                        return if (b) "sim" else "não";
                    }
                }.f;
                const mine = std.fmt.allocPrint(a, "Você pode: gerenciar {s} · expulsar {s} · banir {s} · castigar {s} · convidar {s}", .{
                    yes(perms.has(p, .manage_server)), yes(perms.has(p, .kick_members)), yes(perms.has(p, .ban_members)), yes(perms.has(p, .timeout_members)), yes(perms.has(p, .invite_others)),
                }) catch "";
                _ = g.text(inner.x, y, mine, .{ .fg = dim, .max = inner.w });
            }
        },
        .invites, .bans => {
            const n = rows(app);
            if (s.loading and n == 0) {
                _ = g.text(inner.x, y, "carregando…", .{ .fg = dim, .style = .{ .italic = true } });
            } else if (n == 0) {
                _ = g.text(inner.x, y, if (s.tab == .bans) "ninguém banido" else "nenhum convite", .{ .fg = dim, .style = .{ .italic = true } });
            }
            // rolagem simples: mantém o selecionado visível
            const vis: usize = @intCast(@max(1, body_h - 1));
            const first = if (s.sel >= vis) s.sel - vis + 1 else 0;
            var i = first;
            while (i < n and i < first + vis) : (i += 1) {
                const sel = i == s.sel;
                const rbg = if (sel) t.tuiColor(.selection_bg) else null;
                if (rbg) |b| g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, b);
                const line = if (s.tab == .bans) blk: {
                    const b = s.bans[i];
                    break :blk std.fmt.allocPrint(a, "{s}  {s}", .{ b.name, if (b.reason.len > 0) b.reason else "(sem motivo)" }) catch "";
                } else blk: {
                    const iv = s.invites[i];
                    const who = app.store.displayName(iv.creator, sv._id);
                    const chn = if (app.store.channels.get(iv.channel)) |ch| app.store.channelName(ch) else "?";
                    break :blk std.fmt.allocPrint(a, "{s}  por {s} · #{s} · {d} uso(s)", .{ iv.code, who, chn, iv.uses }) catch "";
                };
                _ = g.text(inner.x + 1, y, line, .{ .fg = if (sel) fg else t.get(.secondary_foreground), .bg = rbg, .style = .{ .bold = sel }, .max = inner.w - 1 });
                app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .list_item = i });
                y += 1;
            }
        },
    }
    const hint: []const u8 = switch (s.tab) {
        .overview => "←→ aba · Esc fecha",
        .invites => if (s.armed) "Enter de novo REVOGA o convite · Esc cancela" else "←→ aba · ↑↓ · Enter revoga · c copia o código · Esc",
        .bans => if (s.armed) "Enter de novo DESBANE · Esc cancela" else "←→ aba · ↑↓ · Enter desbane · Esc",
    };
    _ = g.text(inner.x, inner.y + inner.h - 1, hint, .{ .fg = if (s.armed) t.get(.@"error") else dim, .max = inner.w });
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const s = &app.sset;
    const n = rows(app);
    switch (key) {
        c.SDLK_LEFT, c.SDLK_RIGHT => {
            var tab = s.tab;
            var tries: u8 = 0;
            while (tries < 3) : (tries += 1) {
                const v: u8 = @backingInt(tab);
                tab = @fromBackingInt(@intCast(if (key == c.SDLK_RIGHT) (v + 1) % 3 else (v + 2) % 3));
                if (allowed(app, tab)) break;
            }
            setTab(app, tab);
        },
        c.SDLK_UP => {
            s.sel -|= 1;
            s.armed = false;
        },
        c.SDLK_DOWN => {
            if (s.sel + 1 < n) s.sel += 1;
            s.armed = false;
        },
        c.SDLK_RETURN, c.SDLK_KP_ENTER => if (n > 0 and s.sel < n) {
            if (!s.armed) {
                s.armed = true;
                return;
            }
            s.armed = false;
            switch (s.tab) {
                .bans => request(app, .unban, s.bans[s.sel].user),
                .invites => request(app, .revoke_invite, s.invites[s.sel].code),
                .overview => {},
            }
        },
        else => {},
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    const s = &app.sset;
    if (s.tab == .invites and std.mem.eql(u8, txt, "c") and s.sel < s.invites.len) {
        var zb: [64]u8 = undefined;
        const code = s.invites[s.sel].code;
        if (code.len >= zb.len) return;
        @memcpy(zb[0..code.len], code);
        zb[code.len] = 0;
        _ = c.SDL_SetClipboardText(&zb);
        app.setNotice("código do convite copiado: {s}", .{code}, false);
    }
}

pub fn click(app: *App, i: usize) void {
    app.sset.sel = i;
    app.sset.armed = false;
}
