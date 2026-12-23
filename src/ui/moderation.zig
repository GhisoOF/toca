//! Diálogos de moderação e de sair do servidor. A ação vai para o worker; o resultado volta
//! como aviso e o estado chega pelo Bonfire (ServerMemberLeave/Update).
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const views = @import("views.zig");
const width = @import("width.zig");
const worker = @import("../worker.zig");

pub const Kind = enum { kick, ban, timeout, untimeout, leave };

const timeouts = [_]struct { secs: u32, label: []const u8 }{
    .{ .secs = 60, .label = "60 segundos" },
    .{ .secs = 300, .label = "5 minutos" },
    .{ .secs = 600, .label = "10 minutos" },
    .{ .secs = 3600, .label = "1 hora" },
    .{ .secs = 86400, .label = "1 dia" },
    .{ .secs = 604800, .label = "1 semana" },
};
const ban_history = [_]struct { secs: u32, label: []const u8 }{
    .{ .secs = 0, .label = "não apagar" },
    .{ .secs = 3600, .label = "última hora" },
    .{ .secs = 21600, .label = "últimas 6 horas" },
    .{ .secs = 86400, .label = "último dia" },
    .{ .secs = 259200, .label = "últimos 3 dias" },
    .{ .secs = 604800, .label = "últimos 7 dias" },
};
pub const max_reason = 1024;

pub const State = struct {
    kind: Kind = .kick,
    server_buf: [32]u8 = undefined,
    server_len: u8 = 0,
    user_buf: [32]u8 = undefined,
    user_len: u8 = 0,
    /// banir: 0 = motivo, 1 = apagar mensagens
    field: u8 = 0,
    /// índice em timeouts / ban_history
    opt: u8 = 0,
    silent: bool = false,

    pub fn server(s: *const State) []const u8 {
        return s.server_buf[0..s.server_len];
    }
    pub fn user(s: *const State) []const u8 {
        return s.user_buf[0..s.user_len];
    }
};

pub fn open(app: *App, kind: Kind, server_id: []const u8, user: []const u8) void {
    if (server_id.len == 0 or server_id.len > 32 or user.len > 32) return;
    app.closeOverlay();
    const s = &app.moder;
    s.* = .{ .kind = kind };
    @memcpy(s.server_buf[0..server_id.len], server_id);
    s.server_len = @intCast(server_id.len);
    @memcpy(s.user_buf[0..user.len], user);
    s.user_len = @intCast(user.len);
    app.openOverlay(.moderate);
}

/// O campo de texto (motivo do banimento) está com o foco?
pub fn typing(app: *App) bool {
    return app.moder.kind == .ban and app.moder.field == 0;
}

fn name(app: *App) []const u8 {
    const s = &app.moder;
    const n = app.store.displayName(s.user(), s.server());
    return n[0..@min(n.len, 48)];
}

fn serverName(app: *App) []const u8 {
    const sv = app.store.server(app.moder.server()) orelse return i18n.tr("o servidor");
    return sv.name[0..@min(sv.name.len, 48)];
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const s = &app.moder;
    const title = switch (s.kind) {
        .kick => i18n.allocPrint(a, "expulsar {s}", .{name(app)}),
        .ban => i18n.allocPrint(a, "banir {s}", .{name(app)}),
        .timeout => i18n.allocPrint(a, "castigar {s}", .{name(app)}),
        .untimeout => i18n.allocPrint(a, "tirar o castigo de {s}", .{name(app)}),
        .leave => i18n.allocPrint(a, "sair de {s}?", .{serverName(app)}),
    } catch "";
    const h: i32 = switch (s.kind) {
        .ban => 9,
        .timeout, .leave => 7,
        else => 5,
    };
    const inner = views.overlayBox(app, @min(66, g.w - 4), h, title);
    var y = inner.y;
    const dim = t.get(.tertiary_foreground);
    const fg = t.get(.foreground);
    const body = switch (s.kind) {
        .kick => i18n.allocPrint(a, "{s} sai do servidor; pode voltar com um convite.", .{name(app)}),
        .ban => i18n.allocPrint(a, "{s} sai e não volta enquanto estiver banido(a).", .{name(app)}),
        .timeout => i18n.allocPrint(a, "{s} não vai poder interagir no servidor até o castigo acabar.", .{name(app)}),
        .untimeout => i18n.allocPrint(a, "O castigo de {s} acaba agora.", .{name(app)}),
        .leave => a.dupe(u8, i18n.tr("Você só volta se alguém te convidar de novo.")),
    } catch "";
    _ = g.text(inner.x, y, body, .{ .fg = fg, .max = inner.w });
    y += 2;
    switch (s.kind) {
        .ban => {
            const sel0 = s.field == 0;
            _ = g.text(inner.x, y, i18n.tr("Motivo"), .{ .fg = if (sel0) t.get(.accent) else dim, .style = .{ .bold = sel0 } });
            app.overlay_input.render(g, .{ .x = inner.x + 19, .y = y, .w = inner.w - 19, .h = 1 }, .{
                .fg = fg,
                .bg = t.tuiColor(.input_bg),
                .placeholder = i18n.tr("opcional (aparece na lista de banidos)"),
                .placeholder_fg = dim,
                .focused = sel0,
            });
            y += 2;
            option(app, inner.x, y, inner.w, i18n.tr("Apagar mensagens"), i18n.dyn(ban_history[s.opt].label), s.field == 1);
        },
        .timeout => option(app, inner.x, y, inner.w, i18n.tr("Duração"), i18n.dyn(timeouts[s.opt].label), true),
        .leave => {
            const box = if (s.silent) "[x]" else "[ ]";
            _ = g.text(inner.x, y, i18n.allocPrint(a, "{s} Não avisar os outros que eu saí (Espaço)", .{box}) catch "", .{ .fg = fg, .style = .{ .bold = s.silent } });
        },
        else => {},
    }
    if (!typing(app)) g.cursor = null;
    const danger = s.kind == .kick or s.kind == .ban or s.kind == .leave;
    const K = views.actKey;
    const ok: views.Act = .{ .k = "Enter", .label = i18n.tr("confirma"), .press = .{ .code = c.SDLK_RETURN }, .danger = danger };
    const acts: []const views.Act = switch (s.kind) {
        .ban => &.{ ok, views.act_esc_cancel, K(c.SDLK_TAB, "Tab", i18n.tr("motivo ↔ apagar mensagens")), K(c.SDLK_LEFT, "←", ""), K(c.SDLK_RIGHT, "→", i18n.tr("opção")) },
        .timeout => &.{ ok, views.act_esc_cancel, K(c.SDLK_LEFT, "←", ""), K(c.SDLK_RIGHT, "→", i18n.tr("duração")) },
        .leave => &.{ ok, views.act_esc_cancel, .{ .k = i18n.tr("Espaço"), .label = i18n.tr("avisar ou não"), .press = .{ .char = ' ' } } },
        else => &.{ ok, views.act_esc_cancel },
    };
    const ar = views.actRows(inner.w, acts);
    _ = views.drawActs(app, .{ .x = inner.x, .y = inner.y + inner.h - ar, .w = inner.w, .h = ar }, acts);
}

fn option(app: *App, x: i32, y: i32, w: i32, lbl: []const u8, val: []const u8, sel: bool) void {
    const g = &app.grid;
    const t = &app.theme;
    _ = g.text(x, y, lbl, .{ .fg = if (sel) t.get(.accent) else t.get(.tertiary_foreground), .style = .{ .bold = sel } });
    const txt = std.fmt.allocPrint(app.fa(), "‹ {s} ›", .{val}) catch "";
    _ = g.text(x + 19, y, txt, .{ .fg = t.get(.foreground), .bg = if (sel) t.tuiColor(.selection_bg) else null, .style = .{ .bold = sel }, .max = w - 19 });
}

pub fn onKey(app: *App, key: c.SDL_Keycode, ctrl: bool) void {
    const s = &app.moder;
    const n_opts: u8 = switch (s.kind) {
        .timeout => timeouts.len,
        .ban => ban_history.len,
        else => 0,
    };
    // no campo de motivo, as setas andam no texto
    if (typing(app)) switch (key) {
        c.SDLK_BACKSPACE => return if (ctrl) app.overlay_input.killWord() else app.overlay_input.backspace(),
        c.SDLK_LEFT => return app.overlay_input.left(),
        c.SDLK_RIGHT => return app.overlay_input.right(),
        c.SDLK_HOME => return app.overlay_input.home(),
        c.SDLK_END => return app.overlay_input.end(),
        else => if (ctrl and key == c.SDLK_v) return app.paste(&app.overlay_input),
    };
    switch (key) {
        c.SDLK_RETURN, c.SDLK_KP_ENTER => confirm(app),
        c.SDLK_UP, c.SDLK_DOWN, c.SDLK_TAB => if (s.kind == .ban) {
            s.field = 1 - s.field;
        },
        c.SDLK_LEFT => if (n_opts > 0) {
            s.opt = if (s.opt == 0) n_opts - 1 else s.opt - 1;
        },
        c.SDLK_RIGHT => if (n_opts > 0) {
            s.opt = if (s.opt + 1 >= n_opts) 0 else s.opt + 1;
        },
        else => {},
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    const s = &app.moder;
    if (typing(app)) {
        if (app.overlay_input.slice().len + txt.len <= max_reason) app.overlay_input.insert(txt);
        return;
    }
    if (s.kind == .leave and std.mem.eql(u8, txt, " ")) s.silent = !s.silent;
}

fn confirm(app: *App) void {
    const s = app.moder;
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    const srv = a.dupe(u8, s.server()) catch return;
    if (s.kind == .leave) {
        j.kind = .{ .leave_server = .{ .server = srv, .name = a.dupe(u8, serverName(app)) catch "", .silent = s.silent } };
    } else {
        const op: worker.ModOp = switch (s.kind) {
            .kick => .kick,
            .ban => .ban,
            .timeout => .timeout,
            else => .untimeout,
        };
        const reason = std.mem.trim(u8, app.overlay_input.slice(), " ");
        j.kind = .{ .moderate = .{
            .op = op,
            .server = srv,
            .user = a.dupe(u8, s.user()) catch return,
            .name = a.dupe(u8, name(app)) catch "",
            .reason = if (s.kind == .ban and reason.len > 0) (a.dupe(u8, reason) catch null) else null,
            .seconds = switch (s.kind) {
                .timeout => timeouts[s.opt].secs,
                .ban => ban_history[s.opt].secs,
                else => 0,
            },
        } };
    }
    app.worker.submit(j);
    app.closeOverlay();
    app.setNotice("{s}…", .{switch (s.kind) {
        .kick => i18n.tr("expulsando"),
        .ban => i18n.tr("banindo"),
        .timeout => i18n.tr("castigando"),
        .untimeout => i18n.tr("tirando o castigo"),
        .leave => i18n.tr("saindo do servidor"),
    }}, false);
}
