//! Tela da call (área do chat de um canal de voz, Tab alterna) e o menu de
//! um participante (botão direito / Enter): volume, silenciar só para mim,
//! perfil, mensagem, mencionar, copiar ID — como o menu de usuário do for-web.
const std = @import("std");
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");
const moderation = @import("moderation.zig");
const c = @import("c");
const appm = @import("../app.zig");
const App = appm.App;
const views = @import("views.zig");
const grid_mod = @import("grid.zig");
const width = @import("width.zig");
const audio_settings = @import("audio_settings.zig");
const model = @import("../net/model.zig");
const media_ui = @import("media.zig");
const Color = @import("../theme/color.zig").Color;
const Rect = grid_mod.Rect;

/// Botões da barra da call.
pub const Button = enum { mic, deafen, audio, join, leave, chat, stage, stop_watch, full, share, camera, preview };

// ================================================================ menu

pub const Item = enum { watch, volume, silence, profile, message, mention, search_msgs, friend, block, copy_id, roles, timeout, untimeout, kick, ban };
const max_items = std.enums.values(Item).len;

/// Estado do menu aberto (o id fica num buffer fixo: sobrevive a frames).
pub const Menu = struct {
    user_buf: [32]u8 = undefined,
    user_len: u8 = 0,
    sel: u8 = 0,
    /// célula onde o menu foi pedido (canto superior esquerdo desejado)
    ax: i32 = 0,
    ay: i32 = 0,
    /// barra de volume do último desenho (para o clique virar porcentagem)
    bar_x: i32 = 0,
    bar_w: i32 = 0,

    pub fn user(m: *const Menu) []const u8 {
        return m.user_buf[0..m.user_len];
    }
};

const bar_cells = 12;
const menu_w = 34;

/// Está numa call que eu também vejo (a do canal aberto ou a que estou)?
fn inCall(app: *App, uid: []const u8) bool {
    for ([_]?[]const u8{ app.sel_channel, app.voice_channel }) |chq| {
        const ch = chq orelse continue;
        const ps = app.store.voice.get(ch) orelse continue;
        for (ps.*) |p| if (std.mem.eql(u8, p.id, uid)) return true;
    }
    return false;
}

fn isSelf(app: *App, uid: []const u8) bool {
    return std.mem.eql(u8, uid, app.store.self_id);
}

/// Itens que fazem sentido para esta pessoa (volume só para quem está na call).
fn items(app: *App, uid: []const u8, buf: *[max_items]Item) []const Item {
    var n: usize = 0;
    const me = isSelf(app, uid);
    // transmissão: só dá para assistir estando na call
    // a própria só enquanto transmite (prévia)
    if ((app.voice != null or app.env.get("TOCA_DEMO_VIDEO") != null) and app.userVideo(uid) != null) {
        buf[n] = .watch;
        n += 1;
    }
    if (!me and inCall(app, uid)) {
        buf[n] = .volume;
        buf[n + 1] = .silence;
        n += 2;
    }
    buf[n] = .profile;
    n += 1;
    if (!me) {
        buf[n] = .message;
        n += 1;
    }
    buf[n] = .mention;
    n += 1;
    // mensagens dele(a) no servidor aberto (server_search.zig)
    if (app.currentServer() != null) {
        buf[n] = .search_msgs;
        n += 1;
    }
    // amizade e bloqueio (bots não têm amigos)
    if (!me) if (app.store.users.get(uid)) |u| {
        if (u.bot == null and !std.mem.eql(u8, u.relationship orelse "", "Blocked") and !std.mem.eql(u8, u.relationship orelse "", "BlockedOther")) {
            buf[n] = .friend;
            n += 1;
        }
        buf[n] = .block;
        n += 1;
    };
    buf[n] = .copy_id;
    n += 1;
    // moderação: só o que o servidor vai aceitar (perms.zig, como o for-web)
    if (app.currentServer()) |sv| {
        const now = sys.nowMs();
        const me_id = app.store.self_id;
        if (perms.has(perms.server(&app.store, sv._id, me_id, now), .assign_roles) and app.store.member(sv._id, uid) != null) {
            buf[n] = .roles;
            n += 1;
        }
        if (perms.canActOn(&app.store, sv._id, me_id, uid, .timeout_members, now)) {
            const m = app.store.member(sv._id, uid);
            buf[n] = if (m != null and perms.timedOut(m.?, now)) .untimeout else .timeout;
            n += 1;
        }
        if (perms.canActOn(&app.store, sv._id, me_id, uid, .kick_members, now)) {
            buf[n] = .kick;
            n += 1;
        }
        if (perms.canActOn(&app.store, sv._id, me_id, uid, .ban_members, now)) {
            buf[n] = .ban;
            n += 1;
        }
    }
    return buf[0..n];
}

pub fn open(app: *App, uid: []const u8, ax: i32, ay: i32) void {
    if (uid.len == 0 or uid.len > 32) return;
    app.closeOverlay();
    const m = &app.umenu;
    @memcpy(m.user_buf[0..uid.len], uid);
    m.user_len = @intCast(uid.len);
    m.sel = 0;
    m.ax = ax;
    m.ay = ay;
    if (app.currentServer()) |s| app.requestMember(s._id, uid);
    app.openOverlay(.user_menu);
}

fn label(app: *App, it: Item, uid: []const u8) []const u8 {
    return switch (it) {
        .watch => if (app.isWatchingUser(uid)) "Parar de assistir" else if (isSelf(app, uid)) "Ver a minha transmissão" else "Assistir transmissão",
        .volume => "Volume",
        .silence => if (app.userVolume(uid) == 0) "Tirar o silêncio" else "Silenciar para mim",
        .profile => "Ver perfil",
        .message => "Mandar mensagem",
        .mention => "Mencionar",
        .search_msgs => "Mensagens no servidor",
        .copy_id => "Copiar ID",
        .friend => blk: {
            const r = if (app.store.users.get(uid)) |u| u.relationship orelse "None" else "None";
            const eq = std.mem.eql;
            break :blk if (eq(u8, r, "Friend")) "Desfazer amizade" else if (eq(u8, r, "Incoming")) "Aceitar pedido de amizade" else if (eq(u8, r, "Outgoing")) "Cancelar pedido de amizade" else "Adicionar amigo";
        },
        .block => if (app.store.users.get(uid)) |u| (if (std.mem.eql(u8, u.relationship orelse "", "Blocked")) "Desbloquear" else "Bloquear") else "Bloquear",
        .roles => "Cargos…",
        .timeout => "Castigar…",
        .untimeout => "Tirar o castigo",
        .kick => "Expulsar…",
        .ban => "Banir…",
    };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const m = &app.umenu;
    const uid = m.user();
    var ib: [max_items]Item = undefined;
    const its = items(app, uid, &ib);
    if (m.sel >= its.len) m.sel = @intCast(its.len - 1);
    const sid: ?[]const u8 = if (app.currentServer()) |s| s._id else null;
    const name = app.store.displayName(uid, sid);

    // perto do clique, sem sair da tela
    const h: i32 = @as(i32, @intCast(its.len)) + 3;
    const b = g.bounds();
    const w: i32 = @min(menu_w, b.w);
    const x = std.math.clamp(m.ax, b.x, b.x + b.w - w - 1);
    const y = std.math.clamp(m.ay, b.y, b.y + b.h - h - 1);
    const r: Rect = .{ .x = x, .y = y, .w = w, .h = h };
    g.occlude(.{ .x = r.x, .y = r.y, .w = r.w + 1, .h = r.h + 1 });
    g.fill(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w, .h = r.h }, t.get(.background).mix(Color.black, 120));
    const title = std.fmt.allocPrint(a, "{s}", .{name[0..@min(name.len, 64)]}) catch "";
    g.box(r, .{ .border = t.border, .fg = t.tuiColor(.border_focus), .bg = t.get(.secondary_background), .title = title, .title_fg = t.get(.accent) });
    const inner = r.inset(1);
    const bg = t.get(.secondary_background);
    for (its, 0..) |it, i| {
        const ry = inner.y + @as(i32, @intCast(i));
        const sel = i == m.sel;
        const rbg = if (sel) t.tuiColor(.selection_bg) else bg;
        g.fill(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, rbg);
        if (sel) _ = g.text(inner.x, ry, t.glyph(.selected), .{ .fg = t.get(.accent), .bg = rbg, .max = 1 });
        const danger = it == .kick or it == .ban;
        const fg = if (danger) t.get(.@"error") else if (sel) t.get(.foreground) else t.get(.secondary_foreground);
        var cx = inner.x + 2;
        cx += g.text(cx, ry, label(app, it, uid), .{ .fg = fg, .bg = rbg, .style = .{ .bold = sel }, .max = inner.w - 2 });
        if (it == .volume) {
            const pct = app.userVolume(uid);
            const bx = inner.x + 10;
            m.bar_x = bx;
            m.bar_w = bar_cells;
            const filled: i32 = @intCast(@min(@as(u32, pct) * bar_cells / audio_settings.max_pct, bar_cells));
            var k: i32 = 0;
            while (k < bar_cells) : (k += 1) {
                const on = k < filled;
                // marca do 100% no meio da barra
                const mid = k == bar_cells / 2;
                g.put(bx + k, ry, if (on) '█' else if (mid) '┊' else '░', if (pct == 0) t.get(.@"error") else if (on) t.get(.accent) else t.get(.tertiary_foreground), rbg, .{});
            }
            const ptxt = std.fmt.allocPrint(a, " {d}%", .{pct}) catch "";
            _ = g.text(bx + bar_cells, ry, ptxt, .{ .fg = fg, .bg = rbg, .max = inner.x + inner.w - bx - bar_cells });
        }
        app.addHit(.{ .x = inner.x, .y = ry, .w = inner.w, .h = 1 }, .{ .menu_item = @intCast(i) });
    }
    const hint = if (its[m.sel] == .volume) "←→ volume · 0 silencia · Esc" else "↑↓ · Enter · Esc fecha";
    _ = g.text(inner.x, inner.y + inner.h - 1, hint, .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = inner.w });
}

fn adjust(app: *App, dir: i32) void {
    const uid = app.umenu.user();
    if (isSelf(app, uid) or !inCall(app, uid)) return;
    app.setUserVolume(uid, audio_settings.stepPct(app.userVolume(uid), dir));
}

fn silence(app: *App) void {
    const uid = app.umenu.user();
    if (isSelf(app, uid)) return;
    app.setUserVolume(uid, if (app.userVolume(uid) == 0) 100 else 0);
}

fn activate(app: *App, it: Item) void {
    // copia: closeOverlay não mexe no menu, mas as ações abaixo podem abrir outro
    var ub: [32]u8 = undefined;
    const src = app.umenu.user();
    const uid = ub[0..src.len];
    @memcpy(uid, src);
    switch (it) {
        .volume => {},
        .watch => {
            app.closeOverlay();
            if (app.isWatchingUser(uid)) app.stopWatching() else app.watchUser(uid);
        },
        .silence => silence(app),
        .profile => app.openProfile(uid),
        .message => {
            app.closeOverlay();
            app.openDmWith(uid);
        },
        .mention => {
            app.closeOverlay();
            app.mentionUser(uid);
        },
        .search_msgs => {
            app.closeOverlay();
            const sv = app.currentServer() orelse return;
            var sb: [32]u8 = undefined;
            const sid = sb[0..@min(sv._id.len, 32)];
            @memcpy(sid, sv._id[0..sid.len]);
            @import("server_search.zig").start(app, sid, uid, "");
        },
        .roles => {
            const sv = app.currentServer() orelse return;
            var sb: [32]u8 = undefined;
            const sid = sb[0..@min(sv._id.len, 32)];
            @memcpy(sid, sv._id[0..sid.len]);
            @import("serversettings.zig").openMemberRoles(app, sid, uid);
        },
        .timeout, .untimeout, .kick, .ban => {
            const sv = app.currentServer() orelse return;
            var sb: [32]u8 = undefined;
            const sid = sb[0..@min(sv._id.len, 32)];
            @memcpy(sid, sv._id[0..sid.len]);
            moderation.open(app, switch (it) {
                .timeout => .timeout,
                .untimeout => .untimeout,
                .kick => .kick,
                else => .ban,
            }, sid, uid);
        },
        .friend, .block => {
            app.closeOverlay();
            const u = app.store.users.get(uid) orelse return;
            const r = u.relationship orelse "None";
            const eq = std.mem.eql;
            const op: @import("../net/api.zig").Client.RelOp = if (it == .block)
                (if (eq(u8, r, "Blocked")) .unblock else .block)
            else if (eq(u8, r, "Friend") or eq(u8, r, "Outgoing"))
                .remove
            else if (eq(u8, r, "Incoming"))
                .accept
            else
                .request;
            var nb: [80]u8 = undefined;
            const name = std.fmt.bufPrint(&nb, "{s}#{s}", .{ u.username[0..@min(u.username.len, 64)], u.discriminator[0..@min(u.discriminator.len, 8)] }) catch return;
            // o pedido vai por nome#1234 (como o for-web); o resto por id
            app.relate(op, if (op == .request) name else uid, name);
        },
        .copy_id => {
            app.closeOverlay();
            var zb: [33]u8 = undefined;
            @memcpy(zb[0..uid.len], uid);
            zb[uid.len] = 0;
            _ = c.SDL_SetClipboardText(&zb);
            app.setNotice("ID copiado: {s}", .{uid}, false);
        },
    }
}

fn current(app: *App) ?Item {
    var ib: [max_items]Item = undefined;
    const its = items(app, app.umenu.user(), &ib);
    if (its.len == 0) return null;
    return its[@min(app.umenu.sel, its.len - 1)];
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    var ib: [max_items]Item = undefined;
    const n = items(app, app.umenu.user(), &ib).len;
    const m = &app.umenu;
    switch (key) {
        c.SDLK_UP => m.sel = if (m.sel == 0) @intCast(n - 1) else m.sel - 1,
        c.SDLK_DOWN, c.SDLK_TAB => m.sel = if (m.sel + 1 >= n) 0 else m.sel + 1,
        c.SDLK_LEFT => if (current(app) == .volume) adjust(app, -1),
        c.SDLK_RIGHT => if (current(app) == .volume) adjust(app, 1),
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => if (current(app)) |it| activate(app, it),
        else => {},
    }
}

/// +/-/0 (por caractere, respeita o layout do teclado).
pub fn onText(app: *App, txt: []const u8) void {
    if (txt.len != 1) return;
    switch (txt[0]) {
        '+', '=' => adjust(app, 1),
        '-' => adjust(app, -1),
        '0' => silence(app),
        else => {},
    }
}

pub fn onWheel(app: *App, dy: i32) void {
    adjust(app, if (dy > 0) 1 else -1);
}

/// Clique num item; na linha do volume, a posição na barra vira a porcentagem.
pub fn click(app: *App, idx: u8, cx: i32) void {
    var ib: [max_items]Item = undefined;
    const its = items(app, app.umenu.user(), &ib);
    if (idx >= its.len) return;
    app.umenu.sel = idx;
    const it = its[idx];
    if (it == .volume) {
        const m = &app.umenu;
        if (cx < m.bar_x or m.bar_w <= 0) return;
        const k = @min(cx - m.bar_x, m.bar_w - 1);
        // célula k vale (k+1)/n do máximo, em passos de 5%
        const raw: u32 = @intCast(@divTrunc((k + 1) * audio_settings.max_pct, m.bar_w));
        app.setUserVolume(m.user(), @intCast(raw / 5 * 5));
        return;
    }
    activate(app, it);
}

// ================================================================ tela da call

const tile_w = 22;
const tile_h_full = 8; // borda + avatar 8×4 + nome + estado
const tile_h_compact = 4; // borda + nome + estado

/// Desenha a tela da call em `r` (miolo da caixa do chat).
pub fn drawStage(app: *App, r: Rect, ch: *const model.Channel) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const parts: []const model.VoiceParticipant = if (app.store.voice.get(ch._id)) |ps| ps.* else &.{};
    const here = app.inVoiceHere();
    const sid: ?[]const u8 = if (app.currentServer()) |s| s._id else null;

    // ---- topo: estado da call
    const st_txt, const st_col = if (here and app.voice_connected)
        .{ "● na chamada", t.get(.success) }
    else if (here)
        .{ "… conectando à chamada", t.get(.warning) }
    else
        .{ "chamada de voz — você não está nela", t.get(.tertiary_foreground) };
    var x = r.x;
    x += g.text(x, r.y, st_txt, .{ .fg = st_col, .style = .{ .bold = here } });
    const cnt = std.fmt.allocPrint(a, " · {d} {s}", .{ parts.len, if (parts.len == 1) "pessoa" else "pessoas" }) catch "";
    x += g.text(x, r.y, cnt, .{ .fg = t.get(.tertiary_foreground), .max = r.x + r.w - x });
    if (app.voice) |v| if (v.screenStats()) |ss| {
        const sh = if (!ss.published)
            std.fmt.allocPrint(a, " · ▣ preparando a transmissão…", .{}) catch ""
        else
            std.fmt.allocPrint(a, " · ▣ transmitindo sua tela {d}×{d}", .{ ss.w, ss.h }) catch "";
        _ = g.text(x, r.y, sh, .{ .fg = t.get(.accent), .style = .{ .bold = true }, .max = r.x + r.w - x });
    };

    // ---- transmissão assistida: vídeo em cima (ou a área toda, em tela cheia)
    const watching = app.watchingAny();
    if (watching and app.video_full) {
        drawVideo(app, .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 1 }, sid);
        return;
    }

    // ---- barra de botões embaixo
    drawBar(app, .{ .x = r.x, .y = r.y + r.h - 1, .w = r.w, .h = 1 }, here);

    var area: Rect = .{ .x = r.x, .y = r.y + 2, .w = r.w, .h = r.h - 4 };
    if (watching and area.h >= tile_h_compact + 8) {
        // cartões numa faixa compacta embaixo do vídeo
        const strip_h = tile_h_compact;
        drawVideo(app, .{ .x = area.x, .y = area.y - 1, .w = area.w, .h = area.h - strip_h }, sid);
        area = .{ .x = area.x, .y = area.y + area.h - strip_h, .w = area.w, .h = strip_h };
    }
    drawTiles(app, area, parts, sid);
}

fn drawTiles(app: *App, area: Rect, parts: []const model.VoiceParticipant, sid: ?[]const u8) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    if (parts.len == 0) {
        const msg = "ninguém na chamada — Alt+J para entrar";
        _ = g.text(area.x + @divTrunc(area.w - @as(i32, @intCast(width.strWidth(msg))), 2), area.y + @divTrunc(area.h, 2), msg, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
        app.call_cols = 1;
        return;
    }
    const gap = 2;
    const cols: i32 = @max(1, @divTrunc(area.w + gap, tile_w + gap));
    const nrows: i32 = @intCast((parts.len + @as(usize, @intCast(cols)) - 1) / @as(usize, @intCast(cols)));
    const th: i32 = if (nrows * (tile_h_full + 1) <= area.h) tile_h_full else tile_h_compact;
    const fit_rows: i32 = @max(1, @divTrunc(area.h + 1, th + 1));
    app.call_cols = cols;
    const max_tiles: usize = @intCast(cols * fit_rows);
    // centraliza a grade na horizontal
    const used_cols: i32 = @intCast(@min(parts.len, @as(usize, @intCast(cols))));
    const x0 = area.x + @divTrunc(area.w - (used_cols * tile_w + (used_cols - 1) * gap), 2);
    if (app.voice_sel) |s| if (s >= parts.len) {
        app.voice_sel = parts.len - 1;
    };
    // rola para manter o escolhido visível
    var first: usize = 0;
    if (app.voice_sel) |s| if (s >= max_tiles) {
        first = (s / @as(usize, @intCast(cols)) - @as(usize, @intCast(fit_rows - 1))) * @as(usize, @intCast(cols));
    };
    for (parts[first..], first..) |p, i| {
        if (i - first >= max_tiles) break;
        const k: i32 = @intCast(i - first);
        const tx = x0 + @mod(k, cols) * (tile_w + gap);
        const ty = area.y + @divTrunc(k, cols) * (th + 1);
        if (sid) |s| app.requestMember(s, p.id);
        const chosen = app.voice_sel != null and app.voice_sel.? == i;
        if (chosen) app.call_anchor = .{ tx + 2, ty + th };
        drawTile(app, .{ .x = tx, .y = ty, .w = tile_w, .h = th }, p, sid, chosen);
        app.addHit(.{ .x = tx, .y = ty, .w = tile_w, .h = th }, .{ .voice_tile = i });
    }
    if (parts.len - first > max_tiles) {
        const more = std.fmt.allocPrint(a, "+{d} (↓)", .{parts.len - first - max_tiles}) catch "";
        _ = g.textRight(area.x + area.w - 1, area.y + area.h - 1, more, .{ .fg = t.get(.tertiary_foreground) });
    }
}

fn drawTile(app: *App, r: Rect, p: model.VoiceParticipant, sid: ?[]const u8, chosen: bool) void {
    const g = &app.grid;
    const t = &app.theme;
    const me = isSelf(app, p.id);
    const speaking = app.voice_speaking.contains(p.id);
    const vol = app.userVolume(p.id);
    const border = if (chosen) t.get(.accent) else if (speaking) t.get(.success) else if (app.userVideo(p.id) != null) t.get(.accent).mix(t.tuiColor(.border), 128) else t.tuiColor(.border);
    g.box(r, .{ .border = t.border, .fg = border, .bg = if (chosen) t.tuiColor(.selection_bg) else t.get(.secondary_background) });
    const inner = r.inset(1);
    const bg = if (chosen) t.tuiColor(.selection_bg) else t.get(.secondary_background);
    const name = app.store.displayName(p.id, sid);
    var y = inner.y;
    if (r.h >= tile_h_full) {
        const ax = inner.x + @divTrunc(inner.w - 8, 2);
        drawAvatar(app, ax, y, p.id, sid, name);
        y += 4;
    }
    // nome centralizado, na cor do cargo
    const nw: i32 = @intCast(@min(width.strWidth(name), @as(usize, @intCast(inner.w))));
    const nx = inner.x + @divTrunc(inner.w - nw, 2);
    const base = if (speaking) t.get(.success) else t.get(.foreground);
    const paint: views.Paint = (if (sid) |s| views.memberPaint(app, p.id, s) else null) orelse .{ .solid = base };
    _ = views.drawPainted(g, nx, y, name, paint, .{ .fg = base, .bg = bg, .style = .{ .bold = speaking or chosen, .strike = vol == 0 and !me }, .max = inner.w });
    y += 1;
    // estado: o meu vem do app; dos outros, volume local e o que transmitem
    var sb: [64]u8 = undefined;
    const st: []const u8, const col: Color = if (me and app.inVoiceHere()) blk: {
        if (app.voice_deafened) break :blk .{ "ensurdecido", t.get(.@"error") };
        if (app.sharingScreen()) break :blk .{ if (app.watching_self) "▶ transmitindo · prévia" else "▶ transmitindo · Enter", t.get(.accent) };
        if (app.cameraOn()) break :blk .{ if (app.watching_self) "◉ câmera · prévia" else "◉ câmera · Enter", t.get(.accent) };
        if (app.voice_muted) break :blk .{ "mudo", t.get(.@"error") };
        break :blk .{ if (speaking) "falando" else "você", if (speaking) t.get(.success) else t.get(.tertiary_foreground) };
    } else if (vol == 0)
        .{ "silenciado para você", t.get(.@"error") }
    else if (app.isWatchingUser(p.id))
        .{ "▶ assistindo", t.get(.accent) }
    else if (app.userVideo(p.id) != null)
        .{ if (app.voice != null) "▶ transmitindo · Enter" else "▶ transmitindo", t.get(.accent) }
    else if (speaking)
        .{ "falando", t.get(.success) }
    else if (p.screensharing)
        .{ "transmitindo a tela", t.get(.accent) }
    else if (vol != 100)
        .{ std.fmt.bufPrint(&sb, "volume {d}%", .{vol}) catch "", t.get(.tertiary_foreground) }
    else
        .{ if (me) "você" else "", t.get(.tertiary_foreground) };
    const sw: i32 = @intCast(@min(width.strWidth(st), @as(usize, @intCast(inner.w))));
    _ = g.text(inner.x + @divTrunc(inner.w - sw, 2), y, st, .{ .fg = col, .bg = bg, .max = inner.w });
}

/// Transmissão assistida: cabeçalho (quem, tamanho, fps, atalhos) e o
/// quadro encaixado no resto da área, centralizado e sem distorcer.
fn drawVideo(app: *App, r: Rect, sid: ?[]const u8) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    if (r.h < 3) return;
    const uid = app.watching_user orelse "";
    const name = app.store.displayName(uid, sid);
    const who = if (app.watching_self) "você (prévia do que os outros veem)" else name[0..@min(name.len, 64)];
    const cam = if (app.watching_self) app.self_kind == .camera else if (app.userVideo(uid)) |vt| vt.source == .camera else false;
    const info = std.fmt.allocPrint(a, "▶ {s} · {s} · {d}×{d} · {d} fps", .{ who, if (cam) "câmera" else "tela", app.media.video_w, app.media.video_h, app.video_fps }) catch "";
    const hint = if (app.video_full) "F sai da tela cheia · X para" else "F tela cheia · X para";
    const hw: i32 = @intCast(width.strWidth(hint));
    _ = g.text(r.x, r.y, info, .{ .fg = t.get(.accent), .style = .{ .bold = true }, .max = r.w - hw - 2 });
    _ = g.text(r.x + r.w - hw, r.y, hint, .{ .fg = t.get(.tertiary_foreground) });
    const vr: Rect = .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 1 };
    g.fill(vr, Color.black);
    if (app.media.video_tex != null) {
        var row: i32 = 0;
        while (row < vr.h) : (row += 1) g.image(.{
            .key = media_ui.video_key,
            .rect = .{ .x = vr.x, .y = vr.y + row, .w = vr.w, .h = 1 },
            .band = @intCast(row),
            .bands = @intCast(vr.h),
            .total_w = vr.w,
            .center = true,
        });
        return;
    }
    const failed = if (app.watchingStream()) |st| st.failed.load(.acquire) else false;
    const msg = if (failed) "o decodificador de vídeo caiu — X e assista de novo" else "carregando a transmissão…";
    const mw: i32 = @intCast(width.strWidth(msg));
    _ = g.text(vr.x + @divTrunc(vr.w - mw, 2), vr.y + @divTrunc(vr.h, 2), msg, .{ .fg = if (failed) t.get(.@"error") else t.get(.tertiary_foreground), .bg = Color.black, .style = .{ .italic = true } });
}

/// Avatar 8×4 (≈ quadrado) ou bloco com as iniciais.
fn drawAvatar(app: *App, x: i32, y: i32, uid: []const u8, sid: ?[]const u8, name: []const u8) void {
    const g = &app.grid;
    if (views.avatarFile(app, uid, sid)) |f| switch (app.media.lookup(.avatars, f._id)) {
        .ready => |r| {
            var b: u16 = 0;
            while (b < 4) : (b += 1) g.image(.{ .key = r.key, .rect = .{ .x = x, .y = y + b, .w = 8, .h = 1 }, .band = b, .bands = 4, .total_w = 8 });
            return;
        },
        else => {},
    };
    var ib: [8]u8 = undefined;
    const col = views.idColour(uid);
    g.fill(.{ .x = x, .y = y, .w = 8, .h = 4 }, col);
    const ini = views.initials(&ib, name);
    _ = g.text(x + 3, y + 1, ini, .{ .fg = col.contrasting(), .bg = col, .style = .{ .bold = true }, .max = 3 });
}

fn drawBar(app: *App, r: Rect, here: bool) void {
    const g = &app.grid;
    const t = &app.theme;
    // `txt`: "Texto · Atalho"; `icon`: palavra curta quando nem o texto cabe;
    // `extra`: tem atalho fácil e some primeiro se faltar espaço
    const Btn = struct { b: Button, txt: []const u8, icon: []const u8, fg: Color, on: bool = false, extra: bool = false };
    var list: [11]Btn = undefined;
    var n: usize = 0;
    if (app.watchingAny()) {
        list[n] = .{ .b = .stop_watch, .txt = "■ Parar · X", .icon = "■ Parar", .fg = t.get(.accent) };
        list[n + 1] = .{ .b = .full, .txt = "Tela cheia · F", .icon = "Cheia", .fg = t.get(.accent), .extra = true };
        n += 2;
    }
    if (here) {
        list[n] = .{ .b = .mic, .txt = if (app.voice_muted) "× Desmutar · Ctrl+M" else "◉ Mutar · Ctrl+M", .icon = if (app.voice_muted) "× Mic" else "◉ Mic", .fg = if (app.voice_muted) t.get(.@"error") else t.get(.foreground), .on = app.voice_muted };
        list[n + 1] = .{ .b = .deafen, .txt = if (app.voice_deafened) "Ouvir · Alt+D" else "Ensurdecer · Alt+D", .icon = if (app.voice_deafened) "Ouvir" else "Surdo", .fg = if (app.voice_deafened) t.get(.@"error") else t.get(.foreground), .on = app.voice_deafened };
        const sharing = app.sharingScreen();
        list[n + 2] = .{ .b = .share, .txt = if (sharing) "■ Parar tela · Alt+T" else if (app.screenOpening()) "Escolhendo…" else "▣ Transmitir tela · Alt+T", .icon = if (sharing) "■ Tela" else "▣ Tela", .fg = t.get(.accent), .on = sharing };
        const cam = app.cameraOn();
        list[n + 3] = .{ .b = .camera, .txt = if (cam) "■ Câmera · Alt+C" else "◉ Câmera · Alt+C", .icon = if (cam) "■ Câm" else "Câm", .fg = t.get(.accent), .on = cam };
        n += 4;
        // transmitindo: liga/desliga a prévia (lembrada no config.json)
        if (sharing or cam) {
            list[n] = .{ .b = .preview, .txt = if (app.cfg.screen_preview) "Prévia: ligada · P" else "Prévia: desligada · P", .icon = "Prévia", .fg = t.get(.secondary_foreground), .on = app.cfg.screen_preview };
            n += 1;
        }
    }
    list[n] = .{ .b = .audio, .txt = "Áudio · F3", .icon = "Áudio", .fg = t.get(.foreground), .extra = true };
    n += 1;
    list[n] = if (here)
        .{ .b = .leave, .txt = "Sair · Alt+L", .icon = "Sair", .fg = t.get(.@"error") }
    else
        .{ .b = .join, .txt = "Entrar · Alt+J", .icon = "Entrar", .fg = t.get(.success) };
    n += 1;
    list[n] = .{ .b = .chat, .txt = "Chat · Tab", .icon = "Chat", .fg = t.get(.secondary_foreground), .extra = true };
    n += 1;
    // o maior nível em que todos cabem: 0 completo, 1 sem atalho, 2 palavra
    // curta, 3 palavra curta sem os botões `extra` (Chat/Áudio/Tela cheia)
    const pick = struct {
        fn f(b: Btn, level: u2) ?[]const u8 {
            return switch (level) {
                0 => b.txt,
                1 => if (std.mem.find(u8, b.txt, " · ")) |i| b.txt[0..i] else b.txt,
                2 => b.icon,
                3 => if (b.extra) null else b.icon,
            };
        }
    }.f;
    var level: u2 = 0;
    var total: i32 = 0;
    while (true) : (level += 1) {
        total = 0;
        for (list[0..n]) |b| if (pick(b, level)) |l| {
            total += @as(i32, @intCast(width.strWidth(l))) + 3;
        };
        if (total <= r.w or level == 3) break;
    }
    var x = r.x + @max(0, @divTrunc(r.w - total, 2));
    const a = app.fa();
    for (list[0..n]) |b| {
        const l = pick(b, level) orelse continue;
        const txt = std.fmt.allocPrint(a, " {s} ", .{l}) catch continue;
        const w: i32 = @intCast(width.strWidth(txt));
        if (x + w > r.x + r.w) break;
        const bg = if (b.on) b.fg else t.get(.block);
        _ = g.text(x, r.y, txt, .{ .fg = if (b.on) bg.contrasting() else b.fg, .bg = bg, .style = .{ .bold = true } });
        app.addHit(.{ .x = x, .y = r.y, .w = w, .h = 1 }, .{ .call_button = b.b });
        x += w + 1;
    }
}

/// Ação de um botão da barra (ou do painel do chat).
pub fn press(app: *App, b: Button) void {
    switch (b) {
        .mic => app.toggleMute(),
        .deafen => app.toggleDeafen(),
        .audio => audio_settings.open(app),
        .join => app.joinVoiceHere(),
        .leave => app.leaveVoice(),
        .chat => app.focusInput(),
        .stage => app.openStage(),
        .stop_watch => app.stopWatching(),
        .full => app.toggleVideoFull(),
        .share => app.toggleScreenShare(),
        .camera => app.toggleCamera(),
        .preview => app.toggleScreenPreview(),
    }
}

/// ←→↑↓ na tela da call (↑↓ pulam uma linha da grade).
pub fn move(app: *App, d: i32) void {
    const ch = app.sel_channel orelse return;
    const n = if (app.store.voice.get(ch)) |ps| ps.len else 0;
    if (n == 0) return;
    const cur: i32 = if (app.voice_sel) |s| @intCast(@min(s, n - 1)) else 0;
    app.voice_sel = @intCast(std.math.clamp(cur + d, 0, @as(i32, @intCast(n - 1))));
}

/// Enter / tecla de menu na tela da call: menu do cartão escolhido.
pub fn openSelected(app: *App) void {
    const ch = app.sel_channel orelse return;
    const ps = app.store.voice.get(ch) orelse return;
    const s = app.voice_sel orelse return;
    if (s >= ps.len) return;
    // logo abaixo do cartão escolhido (posição do último desenho)
    open(app, ps.*[s].id, app.call_anchor[0], app.call_anchor[1]);
}
