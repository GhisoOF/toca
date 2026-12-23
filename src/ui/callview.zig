//! Tela da call (área do chat de um canal de voz, Tab alterna) e o menu de
//! um participante (botão direito / Enter): volume, silenciar só para mim,
//! perfil, mensagem, mencionar, copiar ID.
const std = @import("std");
const i18n = @import("../i18n.zig");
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
pub const Button = enum { mic, deafen, audio, join, leave, chat, stage, maximize, focus, share, camera, preview };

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
    // tem vídeo (tela ou câmera): maximizar o cartão na tela da call
    if (app.userTrack(uid, true) != null or app.userTrack(uid, false) != null) {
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
    // moderação: só o que o servidor vai aceitar (perms.zig)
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
        .watch => blk: {
            const screen = app.userTrack(uid, true) != null;
            break :blk if (app.isMaximized(uid, screen)) i18n.tr("Restaurar a grade") else if (screen) i18n.tr("Maximizar a transmissão") else i18n.tr("Maximizar a câmera");
        },
        .volume => i18n.tr("Volume"),
        .silence => if (app.userVolume(uid) == 0) i18n.tr("Tirar o silêncio") else i18n.tr("Silenciar para mim"),
        .profile => i18n.tr("Ver perfil"),
        .message => i18n.tr("Mandar mensagem"),
        .mention => i18n.tr("Mencionar"),
        .search_msgs => i18n.tr("Mensagens no servidor"),
        .copy_id => i18n.tr("Copiar ID"),
        .friend => blk: {
            const r = if (app.store.users.get(uid)) |u| u.relationship orelse "None" else "None";
            const eq = std.mem.eql;
            break :blk if (eq(u8, r, "Friend")) i18n.tr("Desfazer amizade") else if (eq(u8, r, "Incoming")) i18n.tr("Aceitar pedido de amizade") else if (eq(u8, r, "Outgoing")) i18n.tr("Cancelar pedido de amizade") else i18n.tr("Adicionar amigo");
        },
        .block => if (app.store.users.get(uid)) |u| (if (std.mem.eql(u8, u.relationship orelse "", "Blocked")) i18n.tr("Desbloquear") else i18n.tr("Bloquear")) else i18n.tr("Bloquear"),
        .roles => i18n.tr("Cargos…"),
        .timeout => i18n.tr("Castigar…"),
        .untimeout => i18n.tr("Tirar o castigo"),
        .kick => i18n.tr("Expulsar…"),
        .ban => i18n.tr("Banir…"),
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
    const hint = if (its[m.sel] == .volume) i18n.tr("←→ volume · 0 silencia · Esc") else i18n.tr("↑↓ · Enter · Esc fecha");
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
            app.maximizeTile(uid, app.userTrack(uid, true) != null);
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
            // o pedido vai por nome#1234; o resto por id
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
//
// A call é uma grade de cartões: um por pessoa (com a câmera dela dentro,
// se estiver ligada) e um por tela transmitida, separado do cartão de quem
// transmite. Três arranjos:
//   grade      todos do mesmo tamanho;
//   maximizado (M / duplo clique) um cartão grande, os outros numa faixa;
//   foco       (F) só um cartão, na área toda (some até a barra de botões).

/// Um cartão: a pessoa (`screen` = false) ou a tela que ela transmite.
pub const Tile = struct { uid: []const u8, screen: bool };

const tile_min_w = 18;
const tile_h_compact = 4; // borda + nome + estado

/// Cartões da call do canal aberto, na ordem da tela: cada pessoa e, logo
/// depois, a tela dela (se transmite). Memória do frame.
pub fn tiles(app: *App) []const Tile {
    const ch = app.sel_channel orelse return &.{};
    const parts: []const model.VoiceParticipant = if (app.store.voice.get(ch)) |ps| ps.* else &.{};
    var list: std.ArrayList(Tile) = .empty;
    for (parts) |p| {
        list.append(app.fa(), .{ .uid = p.id, .screen = false }) catch break;
        // o Stoat avisa que a pessoa transmite mesmo para quem está fora da call
        const sharing = app.userTrack(p.id, true) != null or (p.screensharing and !isSelf(app, p.id));
        if (sharing) list.append(app.fa(), .{ .uid = p.id, .screen = true }) catch break;
    }
    return list.items;
}

/// Cartão escolhido (←→↑↓ / clique).
pub fn selected(app: *App) ?Tile {
    const ts = tiles(app);
    const s = app.voice_sel orelse return null;
    return if (s < ts.len) ts[s] else null;
}

pub fn selectTile(app: *App, uid: []const u8, screen: bool) void {
    var person: ?usize = null;
    for (tiles(app), 0..) |tl, i| if (std.mem.eql(u8, tl.uid, uid)) {
        if (tl.screen == screen) {
            app.voice_sel = i;
            return;
        }
        if (!tl.screen) person = i;
    };
    if (person) |i| app.voice_sel = i;
}

fn maxIndex(app: *App, ts: []const Tile) ?usize {
    const uid = app.callMaxUid() orelse return null;
    for (ts, 0..) |tl, i| if (tl.screen == app.call_max_screen and std.mem.eql(u8, tl.uid, uid)) return i;
    return null;
}

/// Largura (em células) de um cartão de `h` linhas com miolo 16:9.
fn widthFor(app: *App, h: i32) i32 {
    const body = @max(1, h - 3); // bordas + rodapé
    return @divTrunc(body * app.font.cell_h * 16, 9 * app.font.cell_w) + 2;
}

fn heightFor(app: *App, w: i32) i32 {
    return @divTrunc(@max(1, w - 2) * app.font.cell_w * 9, 16 * app.font.cell_h) + 3;
}

pub const GridFit = struct { cols: i32, tw: i32, th: i32 };

/// A grade que deixa os `n` cartões o maior possível em w×h células, com
/// cartões perto de 16:9 (`cw`/`ch`: pixels da célula). Sem espaço para
/// todos, cai em cartões compactos (o chamador rola).
pub fn fitGrid(n: i32, w: i32, h: i32, cw: i32, ch: i32, max_h: i32) GridFit {
    var best: GridFit = .{ .cols = @max(1, @divTrunc(w + 1, tile_min_w + 1)), .tw = tile_min_w, .th = tile_h_compact };
    var best_score: i32 = 0;
    var cols: i32 = 1;
    while (cols <= n) : (cols += 1) {
        const rows = @divTrunc(n + cols - 1, cols);
        const tw = @divTrunc(w - (cols - 1), cols);
        var th = @min(@divTrunc(h, rows), max_h);
        if (tw < tile_min_w or th < tile_h_compact) continue;
        // encolhe o lado que sobra para o miolo ficar ~16:9
        const ideal_h = @divTrunc((tw - 2) * cw * 9, 16 * ch) + 3;
        th = @min(th, @max(tile_h_compact, ideal_h));
        const ideal_w = @divTrunc(@max(1, th - 3) * ch * 16, 9 * cw) + 2;
        const fw = @max(tile_min_w, @min(tw, ideal_w));
        const score = fw * th;
        if (score > best_score) {
            best_score = score;
            best = .{ .cols = cols, .tw = fw, .th = th };
        }
    }
    return best;
}

test "fitGrid: um cartão ocupa a área, muitos viram grade" {
    const one = fitGrid(1, 100, 30, 9, 18, 100);
    try std.testing.expectEqual(@as(i32, 1), one.cols);
    try std.testing.expect(one.th >= 20 and one.tw <= 100);
    const four = fitGrid(4, 100, 30, 9, 18, 100);
    try std.testing.expectEqual(@as(i32, 2), four.cols);
    try std.testing.expect(four.th * 2 <= 30 and four.tw * 2 + 1 <= 100);
    // sem altura para nada melhor: compacto
    const many = fitGrid(40, 60, 8, 9, 18, 100);
    try std.testing.expectEqual(@as(i32, tile_h_compact), many.th);
}

/// Desenha a tela da call em `r` (miolo da caixa do chat).
pub fn drawStage(app: *App, r: Rect, ch: *const model.Channel) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const parts: []const model.VoiceParticipant = if (app.store.voice.get(ch._id)) |ps| ps.* else &.{};
    const here = app.inVoiceHere();
    const sid: ?[]const u8 = if (app.currentServer()) |s| s._id else null;
    const ts = tiles(app);
    if (app.voice_sel) |s| if (s >= ts.len) {
        app.voice_sel = if (ts.len == 0) null else ts.len - 1;
    };
    const maxi = maxIndex(app, ts);
    // o cartão maximizado sumiu (saiu da call, parou de transmitir): grade
    if (maxi == null and app.call_max_len > 0) app.restoreStage();

    // ---- topo: estado da call
    const st_txt, const st_col = if (here and app.voice_connected)
        .{ i18n.tr("● na chamada"), t.get(.success) }
    else if (here)
        .{ i18n.tr("… conectando à chamada"), t.get(.warning) }
    else
        .{ i18n.tr("chamada de voz — você não está nela"), t.get(.tertiary_foreground) };
    var x = r.x;
    x += g.text(x, r.y, st_txt, .{ .fg = st_col, .style = .{ .bold = here } });
    const cnt = std.fmt.allocPrint(a, " · {d} {s}", .{ parts.len, if (parts.len == 1) i18n.tr("pessoa") else i18n.tr("pessoas") }) catch "";
    x += g.text(x, r.y, cnt, .{ .fg = t.get(.tertiary_foreground), .max = r.x + r.w - x });

    // ---- foco: só o cartão, na área toda
    if (maxi != null and app.call_focus) {
        const hint = i18n.tr(" sair do foco · F ");
        const hw: i32 = @intCast(width.strWidth(hint));
        _ = g.text(r.x + r.w - hw, r.y, hint, .{ .fg = t.get(.accent), .bg = t.get(.block), .style = .{ .bold = true } });
        app.addHit(.{ .x = r.x + r.w - hw, .y = r.y, .w = hw, .h = 1 }, .{ .call_button = .focus });
        app.call_cols = 1;
        drawTile(app, .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 1 }, ts[maxi.?], maxi.?, sid, false);
        return;
    }

    // ---- barra de botões embaixo
    drawBar(app, .{ .x = r.x, .y = r.y + r.h - 1, .w = r.w, .h = 1 }, here);
    const area: Rect = .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 3 };
    if (ts.len == 0) {
        const msg = i18n.tr("ninguém na chamada — Alt+J para entrar");
        _ = g.text(area.x + @divTrunc(area.w - @as(i32, @intCast(width.strWidth(msg))), 2), area.y + @divTrunc(area.h, 2), msg, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
        app.call_cols = 1;
        return;
    }
    if (maxi) |mi| if (ts.len > 1 and area.h >= 12) {
        // maximizado: o cartão em cima, os outros numa faixa embaixo
        const strip_h: i32 = std.math.clamp(@divTrunc(area.h, 4), tile_h_compact, 9);
        drawTile(app, .{ .x = area.x, .y = area.y, .w = area.w, .h = area.h - strip_h }, ts[mi], mi, sid, app.voice_sel != null and app.voice_sel.? == mi);
        drawStrip(app, .{ .x = area.x, .y = area.y + area.h - strip_h, .w = area.w, .h = strip_h }, ts, mi, sid);
        return;
    } else {
        app.call_cols = 1;
        return drawTile(app, area, ts[mi], mi, sid, app.voice_sel != null and app.voice_sel.? == mi);
    };
    drawGrid(app, area, ts, sid);
}

fn anyVideo(app: *App, ts: []const Tile) bool {
    for (ts) |tl| if (tl.screen or app.userTrack(tl.uid, false) != null) return true;
    return false;
}

fn drawGrid(app: *App, area: Rect, ts: []const Tile, sid: ?[]const u8) void {
    const g = &app.grid;
    const t = &app.theme;
    const n: i32 = @intCast(ts.len);
    // só gente sem vídeo: cartões de tamanho de "perfil", não a tela toda
    const fit = fitGrid(n, area.w, area.h, app.font.cell_w, app.font.cell_h, if (anyVideo(app, ts)) area.h else 12);
    const cols = fit.cols;
    app.call_cols = cols;
    const fit_rows: i32 = @max(1, @divTrunc(area.h, fit.th));
    const total_rows = @divTrunc(n + cols - 1, cols);
    // rola por linhas para manter o escolhido visível
    var first_row: i32 = 0;
    if (app.voice_sel) |s| {
        const row = @divTrunc(@as(i32, @intCast(s)), cols);
        if (row >= fit_rows) first_row = row - fit_rows + 1;
    }
    const shown_rows = @min(fit_rows, total_rows - first_row);
    const y0 = area.y + @divTrunc(area.h - shown_rows * fit.th, 2);
    var i: usize = @intCast(first_row * cols);
    while (i < ts.len) : (i += 1) {
        const k: i32 = @as(i32, @intCast(i)) - first_row * cols;
        const row = @divTrunc(k, cols);
        if (row >= fit_rows) break;
        // centraliza cada linha (a última pode ter menos cartões)
        const in_row: i32 = @min(cols, n - (first_row + row) * cols);
        const x0 = area.x + @divTrunc(area.w - (in_row * fit.tw + (in_row - 1)), 2);
        const tr: Rect = .{ .x = x0 + @mod(k, cols) * (fit.tw + 1), .y = y0 + row * fit.th, .w = fit.tw, .h = fit.th };
        drawTile(app, tr, ts[i], i, sid, app.voice_sel != null and app.voice_sel.? == i);
    }
    if (first_row + fit_rows < total_rows) {
        const more = std.fmt.allocPrint(app.fa(), " +{d} ↓ ", .{n - (first_row + fit_rows) * cols}) catch "";
        _ = g.textRight(area.x + area.w - 1, area.y + area.h - 1, more, .{ .fg = t.get(.tertiary_foreground), .bg = t.get(.block) });
    }
}

/// Faixa dos cartões que não estão maximizados (uma linha, rola com ←→).
fn drawStrip(app: *App, r: Rect, ts: []const Tile, skip: usize, sid: ?[]const u8) void {
    const tw: i32 = std.math.clamp(widthFor(app, r.h), tile_min_w, 34);
    const fit: usize = @intCast(@max(1, @divTrunc(r.w + 1, tw + 1)));
    const others = ts.len - 1;
    // posição do escolhido dentro da faixa (o maximizado não conta)
    var first: usize = 0;
    if (app.voice_sel) |s| if (s != skip) {
        const pos = if (s > skip) s - 1 else s;
        if (pos >= fit) first = pos - fit + 1;
    };
    const shown: i32 = @intCast(@min(fit, others - first));
    var x = r.x + @divTrunc(r.w - (shown * tw + (shown - 1)), 2);
    var pos: usize = 0;
    var drawn: usize = 0;
    for (ts, 0..) |tl, i| {
        if (i == skip) continue;
        defer pos += 1;
        if (pos < first) continue;
        if (drawn >= fit) break;
        drawTile(app, .{ .x = x, .y = r.y, .w = tw, .h = r.h }, tl, i, sid, app.voice_sel != null and app.voice_sel.? == i);
        x += tw + 1;
        drawn += 1;
    }
    app.call_cols = 1;
}

/// Estado de alguém na call, para o rodapé do cartão.
fn personStatus(app: *App, p_id: []const u8, buf: *[64]u8) struct { []const u8, Color } {
    const t = &app.theme;
    const me = isSelf(app, p_id);
    const speaking = app.voice_speaking.contains(p_id);
    const vol = app.userVolume(p_id);
    if (me and app.inVoiceHere()) {
        if (app.voice_deafened) return .{ i18n.tr("ensurdecido"), t.get(.@"error") };
        if (app.voice_muted) return .{ i18n.tr("mudo"), t.get(.@"error") };
        return .{ if (speaking) i18n.tr("falando") else i18n.tr("você"), if (speaking) t.get(.success) else t.get(.tertiary_foreground) };
    }
    if (vol == 0) return .{ i18n.tr("silenciado para você"), t.get(.@"error") };
    if (speaking) return .{ i18n.tr("falando"), t.get(.success) };
    if (vol != 100) return .{ i18n.bufPrint(buf, "volume {d}%", .{vol}) catch "", t.get(.tertiary_foreground) };
    return .{ if (me) i18n.tr("você") else "", t.get(.tertiary_foreground) };
}

fn centered(app: *App, r: Rect, y: i32, s: []const u8, fg: Color, bg: Color, italic: bool) void {
    const w: i32 = @intCast(@min(width.strWidth(s), @as(usize, @intCast(@max(0, r.w)))));
    _ = app.grid.text(r.x + @divTrunc(r.w - w, 2), y, s, .{ .fg = fg, .bg = bg, .style = .{ .italic = italic }, .max = r.w });
}

fn drawTile(app: *App, r: Rect, tl: Tile, index: usize, sid: ?[]const u8, chosen: bool) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    if (r.w < 6 or r.h < 3) return;
    if (sid) |s| app.requestMember(s, tl.uid);
    const speaking = !tl.screen and app.voice_speaking.contains(tl.uid);
    const maxed = app.isMaximized(tl.uid, tl.screen);
    const border = if (chosen) t.get(.accent) else if (speaking) t.get(.success) else if (tl.screen) t.get(.accent).mix(t.tuiColor(.border), 128) else t.tuiColor(.border);
    const bg = if (chosen) t.tuiColor(.selection_bg) else t.get(.secondary_background);
    g.box(r, .{ .border = t.border, .fg = border, .bg = bg });
    if (chosen) app.call_anchor = .{ r.x + 2, r.y + r.h };
    app.addHit(r, .{ .voice_tile = index });
    const inner = r.inset(1);
    const name = app.store.displayName(tl.uid, sid);
    const foot_y = inner.y + inner.h - 1;
    const body: Rect = .{ .x = inner.x, .y = inner.y, .w = inner.w, .h = inner.h - 1 };
    const has_track = tl.screen or app.userTrack(tl.uid, false) != null;
    // vídeo só se couber alguma coisa (cartão compacto fica só com o nome)
    const v: appm.TileVideo = if (has_track and body.h >= 2) app.tileVideo(tl.uid, tl.screen, inner.w * app.font.cell_w) else .{};

    if (v.state == .ready) {
        g.fill(body, Color.black);
        var row: i32 = 0;
        while (row < body.h) : (row += 1) g.image(.{
            .key = v.key,
            .rect = .{ .x = body.x, .y = body.y + row, .w = body.w, .h = 1 },
            .band = @intCast(row),
            .bands = @intCast(body.h),
            .total_w = body.w,
            .center = true,
        });
    } else if (has_track and body.h >= 1) {
        const msg, const bad = switch (v.state) {
            .off => .{ i18n.tr("prévia desligada · P liga"), false },
            .need_join => .{ i18n.tr("entre na call para assistir · Alt+J"), false },
            .unsupported => .{ i18n.tr("codec que o toca ainda não mostra (só VP8)"), true },
            .limit => .{ i18n.tr("vídeos demais ao mesmo tempo — maximize este (M)"), true },
            .failed => .{ i18n.tr("o decodificador de vídeo caiu"), true },
            else => .{ if (body.h >= 2) i18n.tr("carregando o vídeo…") else i18n.tr("▶ vídeo"), false },
        };
        g.fill(body, Color.black);
        centered(app, body, body.y + @divTrunc(body.h, 2), msg, if (bad) t.get(.@"error") else t.get(.tertiary_foreground), Color.black, true);
    } else if (body.h >= 4) {
        drawAvatar(app, body.x + @divTrunc(body.w - 8, 2), body.y + @divTrunc(body.h - 4, 2), tl.uid, sid, name);
    }

    // ---- rodapé: quem é e o estado
    if (tl.screen) {
        const extra = if (v.state == .ready and inner.w >= 44) (std.fmt.allocPrint(a, " · {d}×{d} · {d} fps", .{ v.w, v.h, v.fps }) catch "") else "";
        const who = if (isSelf(app, tl.uid)) i18n.tr("sua tela") else (i18n.allocPrint(a, "tela de {s}", .{name[0..@min(name.len, 64)]}) catch i18n.tr("tela"));
        const txt = std.fmt.allocPrint(a, "▣ {s}{s}{s}", .{ who, extra, if (maxed and app.call_focus) i18n.tr(" · em foco") else if (maxed) i18n.tr(" · maximizado") else "" }) catch "";
        centered(app, inner, foot_y, txt, t.get(.accent), bg, false);
        return;
    }
    var sb: [64]u8 = undefined;
    const st, const col = personStatus(app, tl.uid, &sb);
    const base = if (speaking) t.get(.success) else t.get(.foreground);
    const paint: views.Paint = (if (sid) |s| views.memberPaint(app, tl.uid, s) else null) orelse .{ .solid = base };
    const strike = app.userVolume(tl.uid) == 0 and !isSelf(app, tl.uid);
    if (inner.h >= 2 and v.state != .ready and !has_track) {
        // sem vídeo: nome e estado centralizados, um em cada linha
        const nw: i32 = @intCast(@min(width.strWidth(name), @as(usize, @intCast(inner.w))));
        const ny = if (body.h >= 4) foot_y - 1 else inner.y + @divTrunc(inner.h - 2, 2);
        if (body.h >= 4) g.fill(.{ .x = inner.x, .y = foot_y - 1, .w = inner.w, .h = 1 }, bg);
        _ = views.drawPainted(g, inner.x + @divTrunc(inner.w - nw, 2), ny, name, paint, .{ .fg = base, .bg = bg, .style = .{ .bold = speaking or chosen, .strike = strike }, .max = inner.w });
        centered(app, inner, ny + 1, st, col, bg, false);
        return;
    }
    // com vídeo: uma linha só, "nome · estado"
    const cam = if (v.state == .ready) "◉ " else "";
    const total: i32 = @intCast(width.strWidth(cam) + width.strWidth(name) + (if (st.len > 0) width.strWidth(st) + 3 else 0));
    var x = inner.x + @max(0, @divTrunc(inner.w - total, 2));
    const end = inner.x + inner.w;
    x += g.text(x, foot_y, cam, .{ .fg = t.get(.accent), .bg = bg, .max = end - x });
    x += views.drawPainted(g, x, foot_y, name, paint, .{ .fg = base, .bg = bg, .style = .{ .bold = speaking or chosen, .strike = strike }, .max = end - x });
    if (st.len > 0 and end - x > 4) {
        x += g.text(x, foot_y, " · ", .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = end - x });
        _ = g.text(x, foot_y, st, .{ .fg = col, .bg = bg, .max = end - x });
    }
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
    var list: [12]Btn = undefined;
    var n: usize = 0;
    if (selected(app)) |tl| {
        const maxed = app.isMaximized(tl.uid, tl.screen);
        list[n] = .{ .b = .maximize, .txt = if (maxed) i18n.tr("Restaurar · M") else i18n.tr("Maximizar · M"), .icon = if (maxed) i18n.tr("Restaurar") else i18n.tr("Maximizar"), .fg = t.get(.accent), .on = maxed };
        list[n + 1] = .{ .b = .focus, .txt = i18n.tr("Foco · F"), .icon = i18n.tr("Foco"), .fg = t.get(.accent), .extra = true };
        n += 2;
    }
    if (here) {
        list[n] = .{ .b = .mic, .txt = if (app.voice_muted) i18n.tr("× Desmutar · Ctrl+M") else i18n.tr("◉ Mutar · Ctrl+M"), .icon = if (app.voice_muted) i18n.tr("× Mic") else i18n.tr("◉ Mic"), .fg = if (app.voice_muted) t.get(.@"error") else t.get(.foreground), .on = app.voice_muted };
        list[n + 1] = .{ .b = .deafen, .txt = if (app.voice_deafened) i18n.tr("Ouvir · Alt+D") else i18n.tr("Ensurdecer · Alt+D"), .icon = if (app.voice_deafened) i18n.tr("Ouvir") else i18n.tr("Surdo"), .fg = if (app.voice_deafened) t.get(.@"error") else t.get(.foreground), .on = app.voice_deafened };
        const sharing = app.sharingScreen();
        list[n + 2] = .{ .b = .share, .txt = if (sharing) i18n.tr("■ Parar tela · Alt+T") else if (app.screenOpening()) i18n.tr("Escolhendo…") else i18n.tr("▣ Transmitir tela · Alt+T"), .icon = if (sharing) i18n.tr("■ Tela") else i18n.tr("▣ Tela"), .fg = t.get(.accent), .on = sharing };
        const cam = app.cameraOn();
        list[n + 3] = .{ .b = .camera, .txt = if (cam) i18n.tr("■ Câmera · Alt+C") else i18n.tr("◉ Câmera · Alt+C"), .icon = if (cam) i18n.tr("■ Câm") else i18n.tr("Câm"), .fg = t.get(.accent), .on = cam };
        n += 4;
        // transmitindo: liga/desliga a prévia (lembrada no config.json)
        if (sharing or cam) {
            list[n] = .{ .b = .preview, .txt = if (app.cfg.screen_preview) i18n.tr("Prévia: ligada · P") else i18n.tr("Prévia: desligada · P"), .icon = i18n.tr("Prévia"), .fg = t.get(.secondary_foreground), .on = app.cfg.screen_preview };
            n += 1;
        }
    }
    list[n] = .{ .b = .audio, .txt = i18n.tr("Áudio · F3"), .icon = i18n.tr("Áudio"), .fg = t.get(.foreground), .extra = true };
    n += 1;
    list[n] = if (here)
        .{ .b = .leave, .txt = i18n.tr("Sair · Alt+L"), .icon = i18n.tr("Sair"), .fg = t.get(.@"error") }
    else
        .{ .b = .join, .txt = i18n.tr("Entrar · Alt+J"), .icon = i18n.tr("Entrar"), .fg = t.get(.success) };
    n += 1;
    list[n] = .{ .b = .chat, .txt = i18n.tr("Chat · Tab"), .icon = i18n.tr("Chat"), .fg = t.get(.secondary_foreground), .extra = true };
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
        .maximize => if (selected(app)) |tl| app.maximizeTile(tl.uid, tl.screen),
        .focus => if (app.call_focus) app.restoreStage() else if (selected(app)) |tl| app.focusTile(tl.uid, tl.screen),
        .share => app.toggleScreenShare(),
        .camera => app.toggleCamera(),
        .preview => app.toggleScreenPreview(),
    }
}

/// ←→↑↓ na tela da call (↑↓ pulam uma linha da grade).
pub fn move(app: *App, d: i32) void {
    const n = tiles(app).len;
    if (n == 0) return;
    const cur: i32 = if (app.voice_sel) |s| @intCast(@min(s, n - 1)) else 0;
    app.voice_sel = @intCast(std.math.clamp(cur + d, 0, @as(i32, @intCast(n - 1))));
    // em foco, ←→ troca o cartão mostrado
    if (app.call_focus) if (selected(app)) |tl| app.focusTile(tl.uid, tl.screen);
}

/// Enter / tecla de menu na tela da call: menu de quem é o cartão escolhido.
pub fn openSelected(app: *App) void {
    const tl = selected(app) orelse return;
    // logo abaixo do cartão escolhido (posição do último desenho)
    open(app, tl.uid, app.call_anchor[0], app.call_anchor[1]);
}
