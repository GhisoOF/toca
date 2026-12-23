//! Meus bots (/bots): os bots dos quais eu sou dono. Lista → ficha do bot
//! (perfil, visibilidade, token, convite) → adicionar a um servidor/grupo.
//!
//! O perfil do bot é editado com a sessão do dono (`PATCH /users/{bot}`). A
//! lista de destinos só tem servidores onde posso gerenciar e avisa que o bot
//! entra sem permissões. Apagar pede a senha da conta.
//!
//! O token é segredo: vive só no arena do evento (zerado em `Event.destroy`),
//! nunca vai para aviso nem log, e só aparece na tela se a pessoa pedir.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const ev = @import("../events.zig");
const views = @import("views.zig");
const model = @import("../net/model.zig");
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");
const BotOp = @import("../worker.zig").BotOp;

pub const Mode = enum { list, detail, add };

/// Campos editados por prompt.
pub const Field = enum { create, username, display_name, bio, avatar, interactions };

pub const Row = enum { username, display_name, bio, avatar, remove_avatar, public, analytics, interactions, token, reset_token, invite_link, copy_id, add, delete };
const all_rows = std.enums.values(Row);

pub const State = struct {
    /// a lista que chegou (dona dos tokens)
    data: ?*ev.Event = null,
    bots: []model.OwnedBot = &.{},
    users: []const model.User = &.{},
    mode: Mode = .list,
    sel: usize = 0,
    row: usize = 0,
    add_sel: usize = 0,
    reveal: bool = false,
    loading: bool = false,
    failed: bool = false,
    /// 1ª tecla numa ação que pede confirmação; a 2ª executa
    armed: bool = false,
    /// bot aberto na ficha (o id sobrevive a uma lista nova)
    id_buf: [32]u8 = undefined,
    id_len: u8 = 0,
    /// bio do bot aberto (`GET /users/{id}/profile`)
    bio: ?[]u8 = null,

    pub fn id(s: *const State) []const u8 {
        return s.id_buf[0..s.id_len];
    }
};

const Target = struct { id: []const u8, name: []const u8, group: bool, has: bool };

fn submit(app: *App, op: BotOp, id: []const u8, body: []const u8, path: []const u8) void {
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .bots = .{ .op = op, .id = a.dupe(u8, id) catch return, .body = a.dupe(u8, body) catch return, .path = a.dupe(u8, path) catch return } };
    app.worker.submit(j);
    if (op != .profile and op != .invite) app.bots.loading = true;
}

pub fn open(app: *App) void {
    app.closeOverlay();
    app.bots = .{};
    submit(app, .list, "", "", "");
    app.openOverlay(.bots);
}

/// Solta a lista (os tokens são zerados em `Event.destroy`).
pub fn free(app: *App) void {
    const st = &app.bots;
    if (st.data) |e| e.destroy(app.gpa);
    if (st.bio) |b| app.gpa.free(b);
    st.* = .{};
}

fn alive(app: *App) bool {
    if (app.overlay == .bots) return true;
    const p = app.prompt orelse return false;
    return app.overlay == .prompt and (p == .bot_field or p == .bot_password);
}

/// Lista nova chegou: a tela fica com o evento.
pub fn apply(app: *App, e: *ev.Event) bool {
    if (!alive(app)) return false;
    const st = &app.bots;
    if (st.data) |old| old.destroy(app.gpa);
    st.data = e;
    st.bots = e.kind.bots_data.bots;
    st.users = e.kind.bots_data.users;
    st.loading = false;
    st.failed = false;
    if (st.sel > st.bots.len) st.sel = st.bots.len;
    // o bot aberto sumiu (apagado): volta para a lista
    if (st.mode != .list and cur(app) == null) {
        st.mode = .list;
        st.reveal = false;
    }
    app.dirty = true;
    return true;
}

pub fn onFailed(app: *App) void {
    app.bots.loading = false;
    if (app.bots.data == null) app.bots.failed = true;
}

pub fn onProfile(app: *App, id: []const u8, bio: ?[]const u8) void {
    const st = &app.bots;
    if (!std.mem.eql(u8, id, st.id())) return;
    if (st.bio) |b| app.gpa.free(b);
    st.bio = if (bio) |b| app.gpa.dupe(u8, b[0..@min(b.len, 2000)]) catch null else null;
}

fn userOf(app: *App, id: []const u8) ?*const model.User {
    for (app.bots.users) |*u| if (std.mem.eql(u8, u._id, id)) return u;
    return null;
}

const Cur = struct { bot: *model.OwnedBot, user: ?*const model.User };

fn cur(app: *App) ?Cur {
    const st = &app.bots;
    for (st.bots) |*b| if (std.mem.eql(u8, b._id, st.id())) return .{ .bot = b, .user = userOf(app, b._id) };
    return null;
}

fn botName(x: Cur) []const u8 {
    return if (x.user) |u| u.name() else x.bot._id;
}

fn openDetail(app: *App, i: usize) void {
    const st = &app.bots;
    if (i >= st.bots.len) return;
    const id = st.bots[i]._id;
    if (id.len == 0 or id.len > st.id_buf.len) return;
    @memcpy(st.id_buf[0..id.len], id);
    st.id_len = @intCast(id.len);
    st.mode = .detail;
    st.row = 0;
    st.reveal = false;
    st.armed = false;
    if (st.bio) |b| app.gpa.free(b);
    st.bio = null;
    submit(app, .profile, id, "", "");
}

/// Onde dá para pôr o bot: servidores em que posso gerenciar e meus grupos.
fn targets(app: *App, bot_id: []const u8) []Target {
    const a = app.fa();
    var out: std.ArrayList(Target) = .empty;
    const now = sys.nowMs();
    for (app.store.servers.items) |*sv| {
        if (!perms.has(perms.server(&app.store, sv._id, app.store.self_id, now), .manage_server)) continue;
        out.append(a, .{ .id = sv._id, .name = sv.name, .group = false, .has = app.store.member(sv._id, bot_id) != null }) catch break;
    }
    var it = app.store.channels.map.valueIterator();
    while (it.next()) |ch| {
        if (ch.kind() != .group) continue;
        var has = false;
        for (ch.recipients orelse &.{}) |r| if (std.mem.eql(u8, r, bot_id)) {
            has = true;
        };
        out.append(a, .{ .id = ch._id, .name = ch.name orelse i18n.tr("grupo"), .group = true, .has = has }) catch break;
    }
    return out.items;
}

fn copy(app: *App, s: []const u8, what: []const u8) void {
    var zb: [2200]u8 = undefined;
    if (s.len == 0 or s.len >= zb.len) return;
    @memcpy(zb[0..s.len], s);
    zb[s.len] = 0;
    _ = c.SDL_SetClipboardText(@ptrCast(&zb));
    std.crypto.secureZero(u8, zb[0..s.len]);
    app.setNotice("{s}{s}", .{ what, i18n.tr(" na área de transferência") }, false);
}

fn inviteLink(app: *App, id: []const u8) []const u8 {
    const base = std.mem.trimEnd(u8, app.app_url orelse "", "/");
    if (base.len == 0) return id;
    return std.fmt.allocPrint(app.fa(), "{s}/bot/{s}", .{ base, id }) catch id;
}

fn activate(app: *App, r: Row) void {
    const st = &app.bots;
    const x = cur(app) orelse return;
    const armed = st.armed;
    st.armed = false;
    switch (r) {
        .username => app.openPrompt(.{ .bot_field = .username }, i18n.tr("Nome de usuário do bot (2 a 32: letras, números, _ . -)"), if (x.user) |u| u.username else ""),
        .display_name => app.openPrompt(.{ .bot_field = .display_name }, i18n.tr("Nome de exibição (2 a 32; vazio volta ao nome de usuário)"), if (x.user) |u| u.display_name orelse "" else ""),
        .bio => app.openPrompt(.{ .bot_field = .bio }, i18n.tr("Bio do bot (até 2000; \\n quebra linha; vazio apaga)"), st.bio orelse ""),
        .avatar => app.openPrompt(.{ .bot_field = .avatar }, i18n.tr("Avatar do bot (caminho da imagem; até 4 MB)"), "~/"),
        .remove_avatar => submit(app, .edit_user, x.bot._id, "{\"remove\":[\"Avatar\"]}", ""),
        .public => submit(app, .edit, x.bot._id, if (x.bot.public) "{\"public\":false}" else "{\"public\":true}", ""),
        .analytics => submit(app, .edit, x.bot._id, if (x.bot.analytics) "{\"analytics\":false}" else "{\"analytics\":true}", ""),
        .interactions => app.openPrompt(.{ .bot_field = .interactions }, i18n.tr("URL de interações (https://…; vazio tira)"), x.bot.interactions_url orelse ""),
        .token => copy(app, x.bot.token, i18n.tr("token copiado")),
        .reset_token => {
            if (!armed) {
                st.armed = true;
                return;
            }
            st.reveal = false;
            submit(app, .edit, x.bot._id, "{\"remove\":[\"Token\"]}", "");
        },
        .invite_link => copy(app, inviteLink(app, x.bot._id), i18n.tr("link de convite copiado")),
        .copy_id => copy(app, x.bot._id, i18n.tr("ID copiado")),
        .add => {
            st.mode = .add;
            st.add_sel = 0;
        },
        .delete => {
            var tb: [120]u8 = undefined;
            const name = botName(x);
            const title = i18n.bufPrint(&tb, "APAGAR \"{s}\" (sem volta): senha da conta ou código 2FA", .{name[0..@min(name.len, 32)]}) catch i18n.tr("APAGAR o bot: senha da conta ou código 2FA");
            app.openPrompt(.bot_password, title, "");
            app.overlay_input.mask = true;
        },
    }
}

/// Senha/código digitado para apagar o bot aberto (vai direto para o job).
pub fn onPassword(app: *App, pw: []const u8) void {
    if (pw.len == 0) return;
    const x = cur(app) orelse return;
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .bots = .{ .op = .delete, .id = a.dupe(u8, x.bot._id) catch return, .secret = a.dupe(u8, pw) catch return } };
    app.worker.submit(j);
    app.bots.loading = true;
    app.setNotice("apagando o bot…", .{}, false);
}

fn validName(s: []const u8) bool {
    const n = std.unicode.utf8CountCodepoints(s) catch return false;
    if (n < 2 or n > 32) return false;
    for (s) |ch| if (ch < 0x80 and !(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '.' or ch == '-')) return false;
    return true;
}

/// Resposta de um prompt desta tela (volta para ela).
pub fn onPrompt(app: *App, f: Field, txt: []const u8) void {
    app.overlay = .bots;
    const a = app.fa();
    const J = std.json.Stringify;
    if (f == .create) {
        if (txt.len == 0) return;
        if (!validName(txt)) return app.setNotice("nome do bot: 2 a 32 caracteres, só letras, números, _ . -", .{}, true);
        return submit(app, .create, "", J.valueAlloc(a, .{ .name = txt }, .{}) catch return, "");
    }
    const x = cur(app) orelse return;
    const id = x.bot._id;
    switch (f) {
        .create => {},
        .username => {
            if (txt.len == 0) return;
            if (!validName(txt)) return app.setNotice("nome de usuário: 2 a 32 caracteres, só letras, números, _ . -", .{}, true);
            submit(app, .edit, id, J.valueAlloc(a, .{ .name = txt }, .{}) catch return, "");
        },
        .display_name => {
            if (txt.len == 0) return submit(app, .edit_user, id, "{\"remove\":[\"DisplayName\"]}", "");
            const n = std.unicode.utf8CountCodepoints(txt) catch 0;
            if (n < 2 or n > 32) return app.setNotice("nome de exibição: 2 a 32 caracteres", .{}, true);
            submit(app, .edit_user, id, J.valueAlloc(a, .{ .display_name = txt }, .{}) catch return, "");
        },
        .bio => {
            if (txt.len == 0) {
                submit(app, .edit_user, id, "{\"remove\":[\"ProfileContent\"]}", "");
            } else {
                const bio = std.mem.replaceOwned(u8, a, txt, "\\n", "\n") catch return;
                if ((std.unicode.utf8CountCodepoints(bio) catch 2001) > 2000) return app.setNotice("bio: até 2000 caracteres", .{}, true);
                submit(app, .edit_user, id, J.valueAlloc(a, .{ .profile = .{ .content = bio } }, .{}) catch return, "");
            }
            // a bio nova não vem na lista: busca de novo
            submit(app, .profile, id, "", "");
        },
        .avatar => {
            const paths_mod = @import("../util/paths.zig");
            const local = (paths_mod.fromFileUri(a, txt) catch null) orelse return;
            const path = paths_mod.expandUser(a, app.paths.home, local) catch return;
            submit(app, .avatar, id, "", path);
        },
        .interactions => {
            if (txt.len == 0) return submit(app, .edit, id, "{\"remove\":[\"InteractionsURL\"]}", "");
            if (!sys.isSafeUrl(txt) or txt.len > 2048) return app.setNotice("URL de interações: precisa ser http(s):// e ter até 2048 caracteres", .{}, true);
            submit(app, .edit, id, J.valueAlloc(a, .{ .interactions_url = txt }, .{}) catch return, "");
        },
    }
}

fn addSelected(app: *App) void {
    const st = &app.bots;
    const x = cur(app) orelse return;
    const ts = targets(app, x.bot._id);
    if (st.add_sel >= ts.len) return;
    const tg = ts[st.add_sel];
    if (tg.has) return app.setNotice("o bot já está em \"{s}\"", .{tg.name[0..@min(tg.name.len, 40)]}, true);
    if (!st.armed) {
        st.armed = true;
        return;
    }
    st.armed = false;
    const a = app.fa();
    const body = if (tg.group)
        std.json.Stringify.valueAlloc(a, .{ .group = tg.id }, .{}) catch return
    else
        std.json.Stringify.valueAlloc(a, .{ .server = tg.id }, .{}) catch return;
    submit(app, .invite, x.bot._id, body, "");
    app.setNotice("adicionando a \"{s}\"…", .{tg.name[0..@min(tg.name.len, 40)]}, false);
    st.mode = .detail;
}

/// Esc: desarma, ou volta um nível. false = fechar a tela.
pub fn back(app: *App) bool {
    const st = &app.bots;
    if (st.armed) {
        st.armed = false;
        return true;
    }
    switch (st.mode) {
        .list => return false,
        .detail => {
            st.mode = .list;
            st.reveal = false;
        },
        .add => st.mode = .detail,
    }
    return true;
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const st = &app.bots;
    const enter = key == c.SDLK_RETURN or key == c.SDLK_KP_ENTER;
    switch (st.mode) {
        .list => {
            const n = st.bots.len + 1; // + "criar"
            switch (key) {
                c.SDLK_UP => st.sel = (st.sel + n - 1) % n,
                c.SDLK_DOWN, c.SDLK_TAB => st.sel = (st.sel + 1) % n,
                else => if (enter) {
                    if (st.sel < st.bots.len) openDetail(app, st.sel) else create(app);
                },
            }
        },
        .detail => switch (key) {
            c.SDLK_UP => {
                st.row = (st.row + all_rows.len - 1) % all_rows.len;
                st.armed = false;
            },
            c.SDLK_DOWN, c.SDLK_TAB => {
                st.row = (st.row + 1) % all_rows.len;
                st.armed = false;
            },
            c.SDLK_DELETE => activate(app, .delete),
            else => if (enter) activate(app, all_rows[st.row]),
        },
        .add => {
            const x = cur(app) orelse return;
            const n = targets(app, x.bot._id).len;
            switch (key) {
                c.SDLK_UP => {
                    if (n > 0) st.add_sel = (st.add_sel + n - 1) % n;
                    st.armed = false;
                },
                c.SDLK_DOWN, c.SDLK_TAB => {
                    if (n > 0) st.add_sel = (st.add_sel + 1) % n;
                    st.armed = false;
                },
                else => if (enter) addSelected(app),
            }
        },
    }
}

fn create(app: *App) void {
    if (app.bot_limit > 0 and app.bots.bots.len >= app.bot_limit) return app.setNotice("limite de {d} bots por conta nesta instância", .{app.bot_limit}, true);
    app.openPrompt(.{ .bot_field = .create }, i18n.tr("Nome de usuário do novo bot (2 a 32: letras, números, _ . -)"), "");
}

fn selectRow(app: *App, r: Row) void {
    for (all_rows, 0..) |x, i| if (x == r) {
        app.bots.row = i;
    };
}

pub fn onText(app: *App, txt: []const u8) void {
    if (txt.len != 1) return;
    const st = &app.bots;
    switch (st.mode) {
        .list => if (txt[0] == 'n') create(app),
        .detail => {
            const r: Row = switch (txt[0]) {
                'r' => {
                    st.reveal = !st.reveal;
                    selectRow(app, .token);
                    return;
                },
                'c' => .token,
                'l' => .invite_link,
                'i' => .copy_id,
                'a' => .add,
                'p' => .public,
                'x' => .delete,
                else => return,
            };
            selectRow(app, r);
            activate(app, r);
        },
        .add => {},
    }
}

pub fn click(app: *App, i: usize, double: bool) void {
    const st = &app.bots;
    st.armed = false;
    switch (st.mode) {
        .list => {
            st.sel = i;
            if (double) {
                if (i < st.bots.len) openDetail(app, i) else create(app);
            }
        },
        .detail => if (i < all_rows.len) {
            st.row = i;
            if (double) activate(app, all_rows[i]);
        },
        .add => {
            st.add_sel = i;
            if (double) {
                st.armed = true; // duplo clique já é a confirmação
                addSelected(app);
            }
        },
    }
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    g.cursor = null;
    switch (app.bots.mode) {
        .list => drawList(app),
        .detail => drawDetail(app),
        .add => drawAdd(app),
    }
}

fn selRow(app: *App, inner: @import("grid.zig").Rect, y: i32, sel: bool, i: usize) void {
    const g = &app.grid;
    const t = &app.theme;
    if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
    if (sel) _ = g.text(inner.x, y, t.glyph(.selected), .{ .fg = t.get(.accent), .max = 1 });
    app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .list_item = i });
}

fn drawList(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.bots;
    const b = g.bounds();
    const dim = t.get(.tertiary_foreground);
    const n = st.bots.len;
    const inner = views.overlayBox(app, @min(84, b.w - 4), @min(b.h - 4, @as(i32, @intCast(n)) + 9), i18n.tr("meus bots"));
    var y = inner.y;
    const head = if (app.bot_limit > 0)
        i18n.allocPrint(a, "{d} de {d} bots", .{ n, app.bot_limit }) catch ""
    else
        i18n.allocPrint(a, "{d} bot(s)", .{n}) catch "";
    _ = g.text(inner.x + 1, y, if (st.loading and st.data == null) i18n.tr("carregando…") else if (st.failed) i18n.tr("não deu para buscar os bots") else head, .{ .fg = if (st.failed) t.get(.@"error") else t.get(.accent), .style = .{ .bold = true } });
    if (st.loading and st.data != null) _ = g.textRight(inner.x + inner.w - 1, y, i18n.tr("atualizando…"), .{ .fg = dim, .style = .{ .italic = true } });
    y += 2;
    const vis: usize = @intCast(@max(1, inner.h - 6));
    const first = if (st.sel < n and st.sel >= vis) st.sel - vis + 1 else if (n > vis and st.sel == n) n - vis else 0;
    var i = first;
    while (i < n and i < first + vis) : (i += 1) {
        const bot = &st.bots[i];
        const u = userOf(app, bot._id);
        const sel = i == st.sel;
        selRow(app, inner, y, sel, i);
        const name = if (u) |x| x.name() else bot._id;
        if (app.media.mode != .off) views.drawThumb(app, inner.x + 2, y, .avatars, if (u) |x| x.avatar else null, bot._id, name);
        const nx = g.text(inner.x + 5, y, name, .{ .fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground), .style = .{ .bold = sel }, .max = 30 });
        if (u) |x| _ = g.text(inner.x + 6 + nx, y, std.fmt.allocPrint(a, "@{s}#{s}", .{ x.username, x.discriminator }) catch "", .{ .fg = dim, .max = inner.w - 22 - nx });
        _ = g.textRight(inner.x + inner.w - 1, y, if (bot.public) i18n.tr("público") else i18n.tr("privado"), .{ .fg = if (bot.public) t.get(.success) else dim });
        y += 1;
    }
    if (n == 0 and !st.loading and !st.failed) {
        _ = g.text(inner.x + 2, y, i18n.tr("você ainda não tem bots"), .{ .fg = dim, .style = .{ .italic = true } });
        y += 1;
    }
    y += 1;
    const csel = st.sel == n;
    selRow(app, inner, y, csel, n);
    _ = g.text(inner.x + 2, y, i18n.tr("+ Criar bot…"), .{ .fg = if (csel) t.get(.foreground) else t.get(.accent), .style = .{ .bold = csel } });
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, &.{ views.act_nav, views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("abre o bot")), views.actCh('n', i18n.tr("cria um bot")), views.act_esc_close });
}

fn section(r: Row) ?[]const u8 {
    return switch (r) {
        .username => i18n.tr("Perfil"),
        .public => i18n.tr("Comportamento"),
        .token => i18n.tr("Token"),
        .invite_link => i18n.tr("Convite"),
        .delete => i18n.tr("Zona de perigo"),
        else => null,
    };
}

fn drawDetail(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.bots;
    const b = g.bounds();
    const dim = t.get(.tertiary_foreground);
    const x = cur(app) orelse {
        st.mode = .list;
        return drawList(app);
    };
    const name = botName(x);
    const title = i18n.allocPrint(a, "bot · {s}", .{name[0..@min(name.len, 40)]}) catch "bot";
    const acts: []const views.Act = if (st.armed) &.{
        .{ .k = "Enter", .label = i18n.tr("de novo: GERA UM TOKEN NOVO (o bot em execução cai)"), .press = .{ .code = c.SDLK_RETURN }, .danger = true },
        views.act_esc_cancel,
    } else &.{
        views.act_nav,                                                                       views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("edita/executa a linha")),
        views.actCh('c', i18n.tr("copia o token")),                                          views.actCh('r', i18n.tr("mostra/esconde o token")),
        views.actCh('l', i18n.tr("copia o convite")),                                        views.actCh('i', i18n.tr("copia o ID")),
        views.actCh('a', i18n.tr("adiciona a servidor/grupo")),
        views.actCh('p', i18n.tr("público/privado")),
        .{ .k = "x", .label = i18n.tr("apaga"), .press = .{ .char = 'x' }, .danger = true }, views.act_esc_back,
    };
    const box_w = @min(96, b.w - 4);
    const act_rows = views.actRows(box_w - 6, acts);
    const inner = views.overlayBox(app, box_w, @min(b.h - 4, 26 + act_rows), title);
    const compact = inner.h < 24 + act_rows; // sem espaço: tira as linhas em branco entre seções
    const label_w = 24;
    var y = inner.y;
    for (all_rows, 0..) |r, i| {
        if (section(r)) |sname| {
            if (i > 0 and !compact) y += 1;
            if (r == .username) {
                if (app.media.mode != .off) views.drawThumb(app, inner.x + 1, y, .avatars, if (x.user) |u| u.avatar else null, x.bot._id, name);
                _ = g.text(inner.x + 4, y, sname, .{ .fg = t.get(.accent), .style = .{ .bold = true } });
                if (st.loading) _ = g.textRight(inner.x + inner.w - 1, y, i18n.tr("salvando…"), .{ .fg = dim, .style = .{ .italic = true } });
            } else _ = g.text(inner.x + 1, y, sname, .{ .fg = if (r == .delete) t.get(.@"error") else t.get(.accent), .style = .{ .bold = true } });
            y += 1;
        }
        if (y >= inner.y + inner.h - act_rows) break;
        const sel = i == st.row;
        selRow(app, inner, y, sel, i);
        const lbl: []const u8 = switch (r) {
            .username => i18n.tr("Nome de usuário"),
            .display_name => i18n.tr("Nome de exibição"),
            .bio => i18n.tr("Bio"),
            .avatar => i18n.tr("Trocar avatar…"),
            .remove_avatar => i18n.tr("Remover avatar"),
            .public => i18n.tr("Público (p)"),
            .analytics => i18n.tr("Estatísticas de uso"),
            .interactions => i18n.tr("URL de interações"),
            .token => i18n.tr("Token"),
            .reset_token => i18n.tr("Gerar token novo…"),
            .invite_link => i18n.tr("Copiar link de convite (l)"),
            .copy_id => i18n.tr("Copiar ID (i)"),
            .add => i18n.tr("Adicionar a servidor/grupo… (a)"),
            .delete => i18n.tr("Apagar o bot… (x)"),
        };
        const wide = r == .invite_link or r == .add or r == .delete or r == .copy_id;
        _ = g.text(inner.x + 2, y, lbl, .{ .fg = if (r == .delete or (r == .reset_token and st.armed and sel)) t.get(.@"error") else if (sel) t.get(.foreground) else t.get(.secondary_foreground), .style = .{ .bold = sel }, .max = if (wide) 34 else label_w });
        const val: []const u8 = switch (r) {
            .username => if (x.user) |u| std.fmt.allocPrint(a, "{s}#{s}", .{ u.username, u.discriminator }) catch "" else "",
            .display_name => if (x.user) |u| u.display_name orelse i18n.tr("(usa o nome de usuário)") else "",
            .bio => if (st.bio) |bio| firstLine(bio) else i18n.tr("(vazia)"),
            .public => if (x.bot.public) i18n.tr("sim — qualquer pessoa pode adicionar") else i18n.tr("não — só você pode adicionar"),
            .analytics => if (x.bot.analytics) i18n.tr("sim") else i18n.tr("não"),
            .interactions => x.bot.interactions_url orelse i18n.tr("(nenhuma)"),
            .token => if (st.reveal) x.bot.token else "••••••••••••••••••••••••",
            .reset_token => i18n.tr("o token atual para de valer e o bot em execução cai"),
            .copy_id => x.bot._id,
            .invite_link => inviteLink(app, x.bot._id),
            .add => "",
            .delete => i18n.tr("pede a senha da conta"),
            .avatar, .remove_avatar => "",
        };
        const vx = inner.x + 2 + @as(i32, if (wide) 35 else label_w + 1);
        _ = g.text(vx, y, val, .{ .fg = if (r == .token and st.reveal) t.get(.foreground) else if (r == .token or r == .reset_token or wide) dim else t.get(.foreground), .max = inner.x + inner.w - 1 - vx });
        y += 1;
    }
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - act_rows, .w = inner.w - 2, .h = act_rows }, acts);
}

fn firstLine(s: []const u8) []const u8 {
    const end = std.mem.findScalar(u8, s, '\n') orelse s.len;
    return s[0..end];
}

fn drawAdd(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.bots;
    const b = g.bounds();
    const dim = t.get(.tertiary_foreground);
    const x = cur(app) orelse {
        st.mode = .list;
        return drawList(app);
    };
    const ts = targets(app, x.bot._id);
    if (st.add_sel >= ts.len) st.add_sel = ts.len -| 1;
    const name = botName(x);
    const title = i18n.allocPrint(a, "adicionar {s} a…", .{name[0..@min(name.len, 32)]}) catch i18n.tr("adicionar a…");
    const inner = views.overlayBox(app, @min(78, b.w - 4), @min(b.h - 4, @as(i32, @intCast(ts.len)) + 8), title);
    var y = inner.y;
    _ = g.text(inner.x + 1, y, i18n.tr("O bot entra sem permissões: depois dê um cargo a ele."), .{ .fg = dim, .max = inner.w - 2 });
    y += 2;
    if (ts.len == 0) _ = g.text(inner.x + 2, y, i18n.tr("nenhum servidor onde você pode gerenciar, e nenhum grupo"), .{ .fg = dim, .style = .{ .italic = true }, .max = inner.w - 3 });
    const vis: usize = @intCast(@max(1, inner.h - 4));
    const first = if (st.add_sel >= vis) st.add_sel - vis + 1 else 0;
    var i = first;
    while (i < ts.len and i < first + vis) : (i += 1) {
        const tg = ts[i];
        const sel = i == st.add_sel;
        selRow(app, inner, y, sel, i);
        _ = g.text(inner.x + 2, y, if (tg.group) i18n.tr("grupo   ") else i18n.tr("servidor"), .{ .fg = dim });
        _ = g.text(inner.x + 12, y, tg.name, .{ .fg = if (tg.has) dim else if (sel) t.get(.foreground) else t.get(.secondary_foreground), .style = .{ .bold = sel and !tg.has }, .max = inner.w - 26 });
        if (tg.has) _ = g.textRight(inner.x + inner.w - 1, y, i18n.tr("já está"), .{ .fg = dim, .style = .{ .italic = true } });
        y += 1;
    }
    const acts: []const views.Act = if (st.armed)
        &.{ .{ .k = "Enter", .label = i18n.tr("de novo: ADICIONA o bot"), .press = .{ .code = c.SDLK_RETURN }, .danger = true }, views.act_esc_cancel }
    else
        &.{ views.act_nav, views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("adiciona")), views.act_esc_back };
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, acts);
}

test "validName segue a regra do servidor" {
    try std.testing.expect(validName("judy_bot"));
    try std.testing.expect(validName("bot.2-x"));
    try std.testing.expect(validName("coração"));
    try std.testing.expect(!validName("a"));
    try std.testing.expect(!validName("com espaço"));
    const long: [33]u8 = @splat('x');
    try std.testing.expect(!validName(&long));
    try std.testing.expect(!validName("bot@casa"));
}
