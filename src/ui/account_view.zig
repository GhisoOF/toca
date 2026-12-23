//! Minha conta (/conta, paleta ou F4): perfil — nome de exibição, bio,
//! avatar, texto de status — e sessões (listar, renomear, encerrar uma ou
//! todas as outras). Encerrar pede a senha: ela vira um ticket de MFA
//! (`PUT /auth/mfa/ticket`) no worker e é apagada da memória.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const ev = @import("../events.zig");
const views = @import("views.zig");
const SessionInfo = @import("../net/api.zig").Client.SessionInfo;

pub const Row = union(enum) { display_name, bio, avatar, remove_avatar, status_text, session: usize, end_others };

pub const State = struct {
    sel: usize = 0,
    sessions_ev: ?*ev.Event = null,
    sessions: []const SessionInfo = &.{},
    loading: bool = false,
    /// sessão alvo do prompt (renomear / encerrar); vazio = todas as outras
    target: [32]u8 = undefined,
    target_len: usize = 0,

    pub fn targetId(s: *const State) ?[]const u8 {
        return if (s.target_len == 0) null else s.target[0..s.target_len];
    }
};

pub fn open(app: *App) void {
    app.closeOverlay();
    const st = &app.account;
    st.sel = 0;
    st.loading = true;
    // bio atual: o mesmo pedido do perfil (o evento só guarda se profile_user bate)
    app.loadOwnProfile();
    if (app.worker.newJob()) |j| {
        j.kind = .sessions;
        app.worker.submit(j);
    } else |_| {}
    app.openOverlay(.account);
}

pub fn free(app: *App) void {
    const st = &app.account;
    if (st.sessions_ev) |e| e.destroy(app.gpa);
    st.sessions_ev = null;
    st.sessions = &.{};
}

/// Lista de sessões chegou (fica com o evento).
pub fn apply(app: *App, e: *ev.Event) bool {
    if (app.overlay != .account) return false;
    free(app);
    app.account.sessions_ev = e;
    app.account.sessions = e.kind.sessions_data;
    app.account.loading = false;
    app.dirty = true;
    return true;
}

fn rows(app: *App, buf: []Row) []Row {
    var n: usize = 0;
    for ([_]Row{ .display_name, .bio, .avatar, .remove_avatar, .status_text }) |r| {
        buf[n] = r;
        n += 1;
    }
    for (app.account.sessions, 0..) |_, i| {
        if (n + 1 >= buf.len) break;
        buf[n] = .{ .session = i };
        n += 1;
    }
    if (app.account.sessions.len > 1) {
        buf[n] = .end_others;
        n += 1;
    }
    return buf[0..n];
}

fn isCurrent(app: *App, s: SessionInfo) bool {
    const cur = app.session orelse return false;
    return std.mem.eql(u8, cur.session._id, s._id);
}

fn setTarget(app: *App, id: ?[]const u8) void {
    const st = &app.account;
    st.target_len = 0;
    const x = id orelse return;
    if (x.len > st.target.len) return;
    @memcpy(st.target[0..x.len], x);
    st.target_len = x.len;
}

fn activate(app: *App, r: Row) void {
    const me = app.store.me();
    switch (r) {
        .display_name => app.openPrompt(.display_name, i18n.tr("Nome de exibição (2 a 32; vazio volta ao username)"), if (me) |u| u.display_name orelse "" else ""),
        .bio => app.openPrompt(.bio, i18n.tr("Bio (até 2000; \\n vira quebra de linha; vazio apaga)"), app.profile_bio orelse ""),
        .avatar => app.openPrompt(.avatar_path, i18n.tr("Imagem do avatar (caminho; até 4 MB)"), "~/"),
        .remove_avatar => app.submitEditMe("{\"remove\":[\"Avatar\"]}"),
        .status_text => app.openPrompt(.status_text, i18n.tr("Texto de status"), if (me) |u| (if (u.status) |s| s.text orelse "" else "") else ""),
        .session => |i| if (i < app.account.sessions.len) {
            setTarget(app, app.account.sessions[i]._id);
            app.openPrompt(.session_name, i18n.tr("Novo nome da sessão"), app.account.sessions[i].name);
        },
        .end_others => {
            setTarget(app, null);
            app.openPasswordPrompt(i18n.tr("Senha para encerrar todas as outras sessões"));
        },
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    var buf: [64]Row = undefined;
    const rs = rows(app, &buf);
    const st = &app.account;
    switch (key) {
        c.SDLK_UP => st.sel = (st.sel + rs.len - 1) % rs.len,
        c.SDLK_DOWN, c.SDLK_TAB => st.sel = (st.sel + 1) % rs.len,
        c.SDLK_RETURN, c.SDLK_KP_ENTER => activate(app, rs[@min(st.sel, rs.len - 1)]),
        c.SDLK_DELETE => onText(app, "x"),
        else => {},
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    if (txt.len != 1) return;
    var buf: [64]Row = undefined;
    const rs = rows(app, &buf);
    const r = rs[@min(app.account.sel, rs.len - 1)];
    switch (txt[0]) {
        'x' => switch (r) {
            .session => |i| if (i < app.account.sessions.len) {
                const s = app.account.sessions[i];
                if (isCurrent(app, s)) return app.setNotice("esta é a sessão atual (use Sair da conta)", .{}, true);
                setTarget(app, s._id);
                app.openPasswordPrompt(i18n.tr("Senha para encerrar a sessão"));
            },
            else => {},
        },
        else => {},
    }
}

pub fn click(app: *App, i: usize, double: bool) void {
    app.account.sel = i;
    if (double) {
        var buf: [64]Row = undefined;
        const rs = rows(app, &buf);
        if (i < rs.len) activate(app, rs[i]);
    }
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.account;
    g.cursor = null;
    var buf: [64]Row = undefined;
    const rs = rows(app, &buf);
    if (st.sel >= rs.len) st.sel = rs.len - 1;
    const b = g.bounds();
    const inner = views.overlayBox(app, 84, @min(b.h - 4, @as(i32, @intCast(rs.len)) + 9), i18n.tr("minha conta"));
    const me = app.store.me();
    const label_w = 22;
    var y = inner.y;
    _ = g.text(inner.x + 1, y, i18n.tr("Perfil"), .{ .fg = t.get(.accent), .style = .{ .bold = true } });
    if (me) |u| _ = g.textRight(inner.x + inner.w - 1, y, std.fmt.allocPrint(a, "@{s}#{s}", .{ u.username, u.discriminator }) catch "", .{ .fg = t.get(.tertiary_foreground) });
    y += 1;
    for (rs, 0..) |r, i| {
        if (r == .session and r.session == 0) {
            y += 1;
            _ = g.text(inner.x + 1, y, i18n.tr("Sessões"), .{ .fg = t.get(.accent), .style = .{ .bold = true } });
            y += 1;
        }
        if (y >= inner.y + inner.h - 1) break;
        const sel = i == st.sel;
        if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
        if (sel) _ = g.text(inner.x, y, t.glyph(.selected), .{ .fg = t.get(.accent), .max = 1 });
        const fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground);
        const lbl: []const u8 = switch (r) {
            .display_name => i18n.tr("Nome de exibição"),
            .bio => i18n.tr("Bio"),
            .avatar => i18n.tr("Trocar avatar…"),
            .remove_avatar => i18n.tr("Remover avatar"),
            .status_text => i18n.tr("Texto de status"),
            .session => |k| app.account.sessions[k].name,
            .end_others => i18n.tr("Encerrar todas as outras sessões…"),
        };
        _ = g.text(inner.x + 2, y, if (lbl.len > 0) lbl else i18n.tr("(sem nome)"), .{ .fg = if (r == .end_others) t.get(.@"error") else fg, .style = .{ .bold = sel }, .max = if (r == .session) inner.w - 20 else label_w });
        const val: []const u8 = switch (r) {
            .display_name => if (me) |u| u.display_name orelse i18n.tr("(usa o username)") else "",
            .bio => if (app.profile_bio) |bio| bio else i18n.tr("(vazia)"),
            .status_text => if (me) |u| (if (u.status) |s| s.text orelse i18n.tr("(nenhum)") else i18n.tr("(nenhum)")) else "",
            .session => |k| if (isCurrent(app, app.account.sessions[k])) i18n.tr("esta sessão") else i18n.tr("Enter renomeia · x encerra"),
            else => "",
        };
        if (r == .session) {
            _ = g.textRight(inner.x + inner.w - 1, y, val, .{ .fg = if (std.mem.eql(u8, val, i18n.tr("esta sessão"))) t.get(.success) else t.get(.tertiary_foreground) });
        } else _ = g.text(inner.x + 2 + label_w, y, val, .{ .fg = t.get(.foreground), .max = inner.w - label_w - 3 });
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .list_item = i });
        y += 1;
    }
    if (st.loading) _ = g.text(inner.x + 2, y + 1, i18n.tr("carregando sessões…"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, &.{ views.act_nav, views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("edita/renomeia")), views.actCh('x', i18n.tr("encerra a sessão")), views.act_esc_close });
}
