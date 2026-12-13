//! Configurações do servidor (ServerSettings do for-web): Visão geral
//! (editável com ManageServer), Canais (ManageChannel), Cargos (ManageRole,
//! com permissões e atribuição a um membro), Emojis (ManageCustomisation),
//! Convites (ManageServer) e Banimentos (BanMembers). Ações destrutivas
//! (revogar, desbanir, apagar) pedem a tecla duas vezes. O estado novo chega
//! pelo Bonfire (ServerUpdate, ChannelCreate, ServerRoleUpdate…).
const std = @import("std");
const c = @import("c");
const App = @import("../app.zig").App;
const views = @import("views.zig");
const width = @import("width.zig");
const model = @import("../net/model.zig");
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");
const Rect = @import("grid.zig").Rect;
const Style = @import("grid.zig").Style;
const Color = @import("../theme/color.zig").Color;

pub const Tab = enum(u8) { overview, channels, roles, emojis, invites, bans };
const tab_count = 6;

/// Campos editados por prompt (o alvo é o item escolhido na aba).
pub const Field = enum { server_name, server_desc, server_icon, channel_new_text, channel_new_voice, channel_name, channel_desc, role_new, role_name, role_colour, emoji_path, emoji_name };

/// Permissões de servidor/cargo (bits de crates/core/permissions, channel.rs).
pub const perm_list = [_]struct { bit: u6, name: []const u8 }{
    .{ .bit = 20, .name = "Ver canais" },
    .{ .bit = 21, .name = "Ler histórico" },
    .{ .bit = 22, .name = "Enviar mensagens" },
    .{ .bit = 26, .name = "Enviar embeds" },
    .{ .bit = 27, .name = "Enviar arquivos" },
    .{ .bit = 29, .name = "Reagir" },
    .{ .bit = 25, .name = "Convidar" },
    .{ .bit = 28, .name = "Mascarar (masquerade)" },
    .{ .bit = 37, .name = "Mencionar todos" },
    .{ .bit = 38, .name = "Mencionar cargos" },
    .{ .bit = 41, .name = "Emojis de fora" },
    .{ .bit = 39, .name = "Ignorar modo lento" },
    .{ .bit = 30, .name = "Voz: conectar" },
    .{ .bit = 31, .name = "Voz: falar" },
    .{ .bit = 36, .name = "Voz: ouvir" },
    .{ .bit = 32, .name = "Voz: vídeo" },
    .{ .bit = 33, .name = "Voz: silenciar membros" },
    .{ .bit = 34, .name = "Voz: ensurdecer membros" },
    .{ .bit = 35, .name = "Voz: mover membros" },
    .{ .bit = 10, .name = "Mudar o próprio apelido" },
    .{ .bit = 12, .name = "Mudar o próprio avatar" },
    .{ .bit = 23, .name = "Gerenciar mensagens" },
    .{ .bit = 11, .name = "Gerenciar apelidos" },
    .{ .bit = 13, .name = "Remover avatares" },
    .{ .bit = 8, .name = "Castigar membros" },
    .{ .bit = 6, .name = "Expulsar membros" },
    .{ .bit = 7, .name = "Banir membros" },
    .{ .bit = 9, .name = "Atribuir cargos" },
    .{ .bit = 0, .name = "Gerenciar canais" },
    .{ .bit = 3, .name = "Gerenciar cargos" },
    .{ .bit = 2, .name = "Gerenciar permissões" },
    .{ .bit = 4, .name = "Gerenciar emojis" },
    .{ .bit = 24, .name = "Gerenciar webhooks" },
    .{ .bit = 40, .name = "Ver registro de auditoria" },
    .{ .bit = 1, .name = "Gerenciar servidor" },
};

pub const EmojiItem = struct { id: []const u8, name: []const u8 };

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
    emojis: []EmojiItem = &.{},
    /// aba Cargos: editando as permissões do cargo escolhido
    perms_mode: bool = false,
    perm_sel: usize = 0,
    /// aba Cargos aberta para um membro: Espaço dá/tira o cargo
    member_buf: [32]u8 = undefined,
    member_len: u8 = 0,
    /// alvo do prompt aberto (canal/cargo/emoji)
    target_buf: [32]u8 = undefined,
    target_len: u8 = 0,

    pub fn server(s: *const State) []const u8 {
        return s.server_buf[0..s.server_len];
    }

    pub fn member(s: *const State) ?[]const u8 {
        return if (s.member_len == 0) null else s.member_buf[0..s.member_len];
    }

    pub fn target(s: *const State) []const u8 {
        return s.target_buf[0..s.target_len];
    }

    pub fn deinit(s: *State) void {
        if (s.arena) |*a| a.deinit();
        s.arena = null;
        s.bans = &.{};
        s.invites = &.{};
        s.emojis = &.{};
    }
};

fn myPerms(app: *App) u64 {
    return perms.server(&app.store, app.sset.server(), app.store.self_id, sys.nowMs());
}

fn allowed(app: *App, tab: Tab) bool {
    const p = myPerms(app);
    // modo "cargos de um membro": só a aba Cargos
    if (app.sset.member() != null) return tab == .roles;
    return switch (tab) {
        .overview => true,
        .channels => perms.has(p, .manage_channel),
        .roles => perms.has(p, .manage_role),
        .emojis => perms.has(p, .manage_customisation),
        .invites => perms.has(p, .manage_server),
        .bans => perms.has(p, .ban_members),
    };
}

/// Abre na aba Cargos para dar/tirar cargos de um membro (menu do membro).
pub fn openMemberRoles(app: *App, server_id: []const u8, uid: []const u8) void {
    if (uid.len == 0 or uid.len > 32) return;
    open(app, server_id);
    const s = &app.sset;
    @memcpy(s.member_buf[0..uid.len], uid);
    s.member_len = @intCast(uid.len);
    s.tab = .roles;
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
    s.perms_mode = false;
    switch (tab) {
        .overview, .channels, .roles => {},
        .emojis => manage(app, .fetch_emojis, "", "", ""),
        .invites => request(app, .fetch_invites, ""),
        .bans => request(app, .fetch_bans, ""),
    }
}

fn manage(app: *App, op: @import("../worker.zig").ManageOp, target: []const u8, body: []const u8, path: []const u8) void {
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .manage = .{
        .op = op,
        .server = a.dupe(u8, app.sset.server()) catch return,
        .target = a.dupe(u8, target) catch return,
        .body = a.dupe(u8, body) catch return,
        .path = a.dupe(u8, path) catch return,
    } };
    app.worker.submit(j);
    if (op == .fetch_emojis) app.sset.loading = true;
}

pub fn onEmojis(app: *App, server_id: []const u8, list: []const model.Emoji) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, server_id, s.server())) return;
    const a = freshArenaImpl(s, app) orelse return;
    var out: std.ArrayList(EmojiItem) = .empty;
    for (list) |e| out.append(a, .{ .id = a.dupe(u8, e._id) catch continue, .name = a.dupe(u8, e.name) catch continue }) catch {};
    s.emojis = out.items;
    s.loading = false;
    if (s.sel >= s.emojis.len) s.sel = s.emojis.len -| 1;
}

/// Canais do servidor na ordem da lista.
fn channelIds(app: *App, a: std.mem.Allocator) []const []const u8 {
    const sv = app.store.server(app.sset.server()) orelse return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    for (sv.channels) |cid| if (app.store.channels.get(cid) != null) out.append(a, cid) catch break;
    return out.items;
}

/// Cargos do mais alto para o mais baixo; o 1º item da aba é o padrão (@everyone).
fn roleList(app: *App, a: std.mem.Allocator) []const model.RoleEntry {
    const sv = app.store.server(app.sset.server()) orelse return &.{};
    const out = a.dupe(model.RoleEntry, sv.roles) catch return &.{};
    std.mem.sort(model.RoleEntry, out, {}, struct {
        fn lt(_: void, x: model.RoleEntry, y: model.RoleEntry) bool {
            return x.rank < y.rank;
        }
    }.lt);
    return out;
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
    s.emojis = &.{};
    return s.arena.?.allocator();
}

fn rows(app: *App) usize {
    if (app.sset.perms_mode) return perm_list.len;
    return switch (app.sset.tab) {
        .overview => 0,
        .channels => channelIds(app, app.fa()).len,
        // cargo padrão + os outros (no modo membro, só os outros)
        .roles => roleList(app, app.fa()).len + @as(usize, if (app.sset.member() == null) 1 else 0),
        .emojis => app.sset.emojis.len,
        .invites => app.sset.invites.len,
        .bans => app.sset.bans.len,
    };
}

/// Cargo da linha `i` (null = o padrão @everyone).
fn roleAt(app: *App, i: usize) ?model.RoleEntry {
    const l = roleList(app, app.fa());
    const off: usize = if (app.sset.member() == null) 1 else 0;
    if (i < off) return null;
    if (i - off >= l.len) return null;
    return l[i - off];
}

fn setTarget(s: *State, id: []const u8) void {
    const n = @min(id.len, s.target_buf.len);
    @memcpy(s.target_buf[0..n], id[0..n]);
    s.target_len = @intCast(n);
}

fn ask(app: *App, f: Field, title: []const u8, initial: []const u8) void {
    app.openPrompt(.{ .server_field = f }, title, initial);
}

/// Resposta de um prompt desta tela (volta para ela depois).
pub fn onPrompt(app: *App, f: Field, txt: []const u8) void {
    const s = &app.sset;
    const a = app.fa();
    app.overlay = .server_settings;
    const J = std.json.Stringify;
    switch (f) {
        .server_name => if (txt.len > 0) manage(app, .edit_server, "", J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .server_desc => manage(app, .edit_server, "", if (txt.len == 0) "{\"remove\":[\"Description\"]}" else J.valueAlloc(a, .{ .description = unescape(a, txt) }, .{}) catch return, ""),
        .server_icon => if (localPath(app, txt)) |p| manage(app, .server_icon, "", "", p),
        .channel_new_text, .channel_new_voice => if (txt.len > 0) manage(app, .create_channel, "", J.valueAlloc(a, .{ .type = if (f == .channel_new_voice) "Voice" else "Text", .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .channel_name => if (txt.len > 0) manage(app, .edit_channel, s.target(), J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .channel_desc => manage(app, .edit_channel, s.target(), if (txt.len == 0) "{\"remove\":[\"Description\"]}" else J.valueAlloc(a, .{ .description = unescape(a, txt) }, .{}) catch return, ""),
        .role_new => if (txt.len > 0) manage(app, .create_role, "", J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .role_name => if (txt.len > 0) manage(app, .edit_role, s.target(), J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .role_colour => manage(app, .edit_role, s.target(), if (txt.len == 0) "{\"remove\":[\"Colour\"]}" else J.valueAlloc(a, .{ .colour = txt[0..@min(txt.len, 128)] }, .{}) catch return, ""),
        .emoji_path => if (localPath(app, txt)) |p| {
            // nome a partir do arquivo: só a-z 0-9 _ (regra do servidor), até 32
            const base = std.fs.path.stem(p);
            var nb: [32]u8 = undefined;
            var n: usize = 0;
            for (base) |ch| {
                if (n == nb.len) break;
                const l = std.ascii.toLower(ch);
                if (std.ascii.isAlphanumeric(l) or l == '_') {
                    nb[n] = l;
                    n += 1;
                } else if (l == '-' or l == ' ') {
                    nb[n] = '_';
                    n += 1;
                }
            }
            manage(app, .create_emoji, if (n > 0) nb[0..n] else "emoji", "", p);
        },
        .emoji_name => {
            for (txt) |ch| if (!(std.ascii.isLower(ch) or std.ascii.isDigit(ch) or ch == '_')) return app.setNotice("nome de emoji: só a-z, 0-9 e _", .{}, true);
            if (txt.len == 0 or txt.len > 32) return;
            manage(app, .rename_emoji, s.target(), J.valueAlloc(a, .{ .name = txt }, .{}) catch return, "");
        },
    }
}

/// O prompt é de uma linha: \n vira quebra.
fn unescape(a: std.mem.Allocator, txt: []const u8) []const u8 {
    const out = std.mem.replaceOwned(u8, a, txt, "\\n", "\n") catch return txt;
    return out[0..@min(out.len, 1024)];
}

fn localPath(app: *App, txt: []const u8) ?[]const u8 {
    const paths_mod = @import("../util/paths.zig");
    const local = (paths_mod.fromFileUri(app.fa(), txt) catch null) orelse return null;
    return paths_mod.expandUser(app.fa(), app.paths.home, local) catch null;
}

/// Liga/desliga o bit `bit` (allow; `deny` para negar) no cargo da linha.
fn togglePerm(app: *App, bit: u6, deny: bool) void {
    const s = &app.sset;
    const sv = app.store.server(s.server()) orelse return;
    const m: u64 = @as(u64, 1) << bit;
    const a = app.fa();
    if (roleAt(app, s.sel)) |r| {
        var al = r.permissions.a;
        var dn = r.permissions.d;
        if (deny) {
            dn ^= m;
            al &= ~m;
        } else {
            al ^= m;
            dn &= ~m;
        }
        manage(app, .role_perms, r.id, std.json.Stringify.valueAlloc(a, .{ .permissions = .{ .allow = al, .deny = dn } }, .{}) catch return, "");
    } else {
        // cargo padrão: só liga/desliga (não existe negar)
        manage(app, .role_perms, "default", std.json.Stringify.valueAlloc(a, .{ .permissions = sv.default_permissions ^ m }, .{}) catch return, "");
    }
}

/// Modo membro: dá/tira o cargo da linha.
fn toggleMemberRole(app: *App) void {
    const s = &app.sset;
    const uid = s.member() orelse return;
    const r = roleAt(app, s.sel) orelse return;
    const m = app.store.member(s.server(), uid) orelse return app.setNotice("membro ainda não carregado", .{}, true);
    const a = app.fa();
    var out: std.ArrayList([]const u8) = .empty;
    var had = false;
    for (m.roles orelse &.{}) |x| {
        if (std.mem.eql(u8, x, r.id)) {
            had = true;
            continue;
        }
        out.append(a, x) catch return;
    }
    if (!had) out.append(a, r.id) catch return;
    const body = if (out.items.len == 0) "{\"remove\":[\"Roles\"]}" else std.json.Stringify.valueAlloc(a, .{ .roles = out.items }, .{}) catch return;
    manage(app, .edit_member, uid, body, "");
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const s = &app.sset;
    const sv = app.store.server(s.server()) orelse return app.closeOverlay();
    const title = if (s.member()) |uid|
        std.fmt.allocPrint(a, "cargos de {s} · {s}", .{ app.store.displayName(uid, sv._id), sv.name[0..@min(sv.name.len, 30)] }) catch "cargos"
    else
        std.fmt.allocPrint(a, "configurações · {s}", .{sv.name[0..@min(sv.name.len, 40)]}) catch "configurações";
    const inner = views.overlayBox(app, @min(90, g.w - 4), @min(30, g.h - 4), title);
    const dim = t.get(.tertiary_foreground);
    g.cursor = null;
    // abas (só as permitidas)
    var x = inner.x;
    for (std.enums.values(Tab)) |tab| {
        if (!allowed(app, tab)) continue;
        const name = switch (tab) {
            .overview => " Visão geral ",
            .channels => " Canais ",
            .roles => " Cargos ",
            .emojis => " Emojis ",
            .invites => " Convites ",
            .bans => " Banimentos ",
        };
        const on = tab == s.tab;
        x += g.text(x, inner.y, name, .{ .fg = if (on) t.get(.background) else t.get(.secondary_foreground), .bg = if (on) t.get(.accent) else t.get(.block), .style = .{ .bold = on } }) + 1;
    }
    var y = inner.y + 2;
    const body_h = inner.h - 4;
    if (s.tab == .overview) {
        drawOverview(app, inner, sv, &y);
    } else {
        const n = rows(app);
        if (s.perms_mode) {
            const who = if (roleAt(app, s.sel)) |r| r.name else "padrão (@everyone)";
            _ = g.text(inner.x, y, std.fmt.allocPrint(a, "Permissões do cargo {s}", .{who}) catch "", .{ .fg = t.get(.accent), .style = .{ .bold = true } });
            y += 1;
        }
        if (s.loading and n == 0) {
            _ = g.text(inner.x, y, "carregando…", .{ .fg = dim, .style = .{ .italic = true } });
        } else if (n == 0) {
            _ = g.text(inner.x, y, switch (s.tab) {
                .bans => "ninguém banido",
                .invites => "nenhum convite",
                .emojis => "nenhum emoji — n envia um (PNG/GIF até 500 KB)",
                else => "vazio",
            }, .{ .fg = dim, .style = .{ .italic = true } });
        }
        const cur_sel = if (s.perms_mode) s.perm_sel else s.sel;
        const vis: usize = @intCast(@max(1, body_h - 1 - @as(i32, if (s.perms_mode) 1 else 0)));
        const first = if (cur_sel >= vis) cur_sel - vis + 1 else 0;
        var i = first;
        while (i < n and i < first + vis) : (i += 1) {
            const sel = i == cur_sel;
            const rbg = if (sel) t.tuiColor(.selection_bg) else null;
            if (rbg) |b| g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, b);
            drawRow(app, inner, sv, i, y, sel, rbg);
            app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .list_item = i });
            y += 1;
        }
    }
    const hint: []const u8 = if (s.armed) switch (s.tab) {
        .invites => "Enter de novo REVOGA o convite · Esc cancela",
        .bans => "Enter de novo DESBANE · Esc cancela",
        else => "x de novo APAGA · Esc cancela",
    } else if (s.perms_mode)
        (if (roleAt(app, s.sel) != null) "↑↓ · Espaço permite · - nega · Esc volta" else "↑↓ · Espaço liga/desliga · Esc volta")
    else if (s.member() != null)
        "↑↓ · Espaço dá/tira o cargo · Esc fecha"
    else switch (s.tab) {
        .overview => if (perms.has(myPerms(app), .manage_server)) "←→ aba · n nome · d descrição · i ícone · Esc fecha" else "←→ aba · Esc fecha",
        .channels => "←→ · ↑↓ · Enter renomeia · d descrição · n novo texto · v novo voz · x apaga",
        .roles => "←→ · ↑↓ · Enter renomeia · c cor · h destaque · p permissões · n novo · x apaga",
        .emojis => "←→ · ↑↓ · Enter renomeia · n envia (arquivo) · x apaga",
        .invites => "←→ aba · ↑↓ · Enter revoga · c copia o código · Esc",
        .bans => "←→ aba · ↑↓ · Enter desbane · Esc",
    };
    _ = g.text(inner.x, inner.y + inner.h - 1, hint, .{ .fg = if (s.armed) t.get(.@"error") else dim, .max = inner.w });
}

fn drawOverview(app: *App, inner: Rect, sv: *model.StoredServer, y: *i32) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const dim = t.get(.tertiary_foreground);
    const fg = t.get(.foreground);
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
        _ = g.text(inner.x, y.*, ln[0], .{ .fg = dim, .style = .{ .bold = true } });
        _ = g.text(inner.x + 12, y.*, ln[1], .{ .fg = fg, .max = inner.w - 12 });
        y.* += 1;
    }
    y.* += 1;
    _ = g.text(inner.x, y.*, "Descrição", .{ .fg = dim, .style = .{ .bold = true } });
    y.* += 1;
    const d = sv.description orelse "(sem descrição)";
    var it = std.mem.splitScalar(u8, d, '\n');
    while (it.next()) |l| {
        if (y.* >= inner.y + inner.h - 3) break;
        _ = g.text(inner.x, y.*, l, .{ .fg = fg, .max = inner.w });
        y.* += 1;
    }
    y.* += 1;
    if (y.* < inner.y + inner.h - 2) {
        const p = myPerms(app);
        const yes = struct {
            fn f(b: bool) []const u8 {
                return if (b) "sim" else "não";
            }
        }.f;
        const mine = std.fmt.allocPrint(a, "Você pode: gerenciar {s} · canais {s} · cargos {s} · emojis {s} · expulsar {s} · banir {s}", .{
            yes(perms.has(p, .manage_server)), yes(perms.has(p, .manage_channel)), yes(perms.has(p, .manage_role)), yes(perms.has(p, .manage_customisation)), yes(perms.has(p, .kick_members)), yes(perms.has(p, .ban_members)),
        }) catch "";
        _ = g.text(inner.x, y.*, mine, .{ .fg = dim, .max = inner.w });
    }
}

fn drawRow(app: *App, inner: Rect, sv: *model.StoredServer, i: usize, y: i32, sel: bool, rbg: ?Color) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const s = &app.sset;
    const fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground);
    const st: Style = .{ .bold = sel };
    if (s.perms_mode) {
        const pm = perm_list[i];
        const m: u64 = @as(u64, 1) << pm.bit;
        const mark: []const u8, const col = if (roleAt(app, s.sel)) |r|
            (if (r.permissions.a & m != 0) .{ "[permite]", t.get(.success) } else if (r.permissions.d & m != 0) .{ "[nega]   ", t.get(.@"error") } else .{ "[herda]  ", t.get(.tertiary_foreground) })
        else if (sv.default_permissions & m != 0) .{ "[sim]    ", t.get(.success) } else .{ "[não]    ", t.get(.tertiary_foreground) };
        _ = g.text(inner.x + 1, y, mark, .{ .fg = col, .bg = rbg });
        _ = g.text(inner.x + 12, y, pm.name, .{ .fg = fg, .bg = rbg, .style = st, .max = inner.w - 12 });
        return;
    }
    switch (s.tab) {
        .overview => {},
        .channels => {
            const cid = channelIds(app, a)[i];
            const ch = app.store.channels.get(cid) orelse return;
            const glyph = if (ch.kind() == .voice) t.glyph(.channel_voice) else t.glyph(.channel_text);
            const line = std.fmt.allocPrint(a, "{s} {s}", .{ glyph, app.store.channelName(ch) }) catch "";
            const nx = g.text(inner.x + 1, y, line, .{ .fg = fg, .bg = rbg, .style = st, .max = 34 });
            if (ch.description) |d| _ = g.text(inner.x + 3 + @max(nx, 30), y, d, .{ .fg = t.get(.tertiary_foreground), .bg = rbg, .max = inner.w - 34 });
        },
        .roles => {
            const r = roleAt(app, i) orelse {
                _ = g.text(inner.x + 1, y, "@everyone (permissões padrão)", .{ .fg = fg, .bg = rbg, .style = st });
                return;
            };
            var cx = inner.x + 1;
            if (s.member()) |uid| {
                const has = blk: {
                    const m = app.store.member(sv._id, uid) orelse break :blk false;
                    for (m.roles orelse &.{}) |x| if (std.mem.eql(u8, x, r.id)) break :blk true;
                    break :blk false;
                };
                cx += g.text(cx, y, if (has) "[x] " else "[ ] ", .{ .fg = t.get(.accent), .bg = rbg });
            }
            const paint = views.parsePaint(r.colour) orelse views.Paint{ .solid = fg };
            cx += views.drawPainted(g, cx, y, r.name, paint, .{ .fg = fg, .bg = rbg, .style = st, .max = 32 });
            const info = std.fmt.allocPrint(a, "{s}{s}", .{ if (r.hoist) "destacado · " else "", r.colour orelse "sem cor" }) catch "";
            _ = g.textRight(inner.x + inner.w - 1, y, info, .{ .fg = t.get(.tertiary_foreground), .bg = rbg, .max = 40 });
        },
        .emojis => {
            const e = s.emojis[i];
            switch (app.media.lookup(.emojis, e.id)) {
                .ready => |r| g.image(.{ .key = r.key, .rect = .{ .x = inner.x + 1, .y = y, .w = 2, .h = 1 } }),
                else => {},
            }
            _ = g.text(inner.x + 4, y, std.fmt.allocPrint(a, ":{s}:", .{e.name}) catch "", .{ .fg = fg, .bg = rbg, .style = st });
        },
        .invites => {
            const iv = s.invites[i];
            const who = app.store.displayName(iv.creator, sv._id);
            const chn = if (app.store.channels.get(iv.channel)) |ch| app.store.channelName(ch) else "?";
            _ = g.text(inner.x + 1, y, std.fmt.allocPrint(a, "{s}  por {s} · #{s} · {d} uso(s)", .{ iv.code, who, chn, iv.uses }) catch "", .{ .fg = fg, .bg = rbg, .style = st, .max = inner.w - 1 });
        },
        .bans => {
            const b = s.bans[i];
            _ = g.text(inner.x + 1, y, std.fmt.allocPrint(a, "{s}  {s}", .{ b.name, if (b.reason.len > 0) b.reason else "(sem motivo)" }) catch "", .{ .fg = fg, .bg = rbg, .style = st, .max = inner.w - 1 });
        },
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const s = &app.sset;
    const n = rows(app);
    if (s.perms_mode) switch (key) {
        c.SDLK_ESCAPE => {
            s.perms_mode = false;
            return;
        },
        c.SDLK_UP => return {
            s.perm_sel -|= 1;
        },
        c.SDLK_DOWN => return {
            if (s.perm_sel + 1 < perm_list.len) s.perm_sel += 1;
        },
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => return togglePerm(app, perm_list[s.perm_sel].bit, false),
        else => return,
    };
    switch (key) {
        c.SDLK_LEFT, c.SDLK_RIGHT => {
            var tab = s.tab;
            var tries: u8 = 0;
            while (tries < tab_count) : (tries += 1) {
                const v: u8 = @backingInt(tab);
                tab = @fromBackingInt(@intCast(if (key == c.SDLK_RIGHT) (v + 1) % tab_count else (v + tab_count - 1) % tab_count));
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
        c.SDLK_SPACE => if (s.member() != null) toggleMemberRole(app),
        c.SDLK_RETURN, c.SDLK_KP_ENTER => if (n > 0 and s.sel < n) {
            if (s.member() != null) return toggleMemberRole(app);
            switch (s.tab) {
                .channels => {
                    const cid = channelIds(app, app.fa())[s.sel];
                    setTarget(s, cid);
                    const ch = app.store.channels.get(cid) orelse return;
                    ask(app, .channel_name, "Nome do canal", app.store.channelName(ch));
                },
                .roles => if (roleAt(app, s.sel)) |r| {
                    setTarget(s, r.id);
                    ask(app, .role_name, "Nome do cargo", r.name);
                },
                .emojis => {
                    setTarget(s, s.emojis[s.sel].id);
                    ask(app, .emoji_name, "Nome do emoji (a-z, 0-9, _)", s.emojis[s.sel].name);
                },
                .bans, .invites => {
                    if (!s.armed) {
                        s.armed = true;
                        return;
                    }
                    s.armed = false;
                    if (s.tab == .bans) request(app, .unban, s.bans[s.sel].user) else request(app, .revoke_invite, s.invites[s.sel].code);
                },
                .overview => {},
            }
        },
        else => {},
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    const s = &app.sset;
    if (txt.len != 1) return;
    const ch = txt[0];
    if (s.perms_mode) {
        if (ch == '-' and roleAt(app, s.sel) != null) togglePerm(app, perm_list[s.perm_sel].bit, true);
        return;
    }
    if (s.member() != null) return;
    const n = rows(app);
    switch (s.tab) {
        .overview => if (perms.has(myPerms(app), .manage_server)) {
            const sv = app.store.server(s.server()) orelse return;
            switch (ch) {
                'n' => ask(app, .server_name, "Nome do servidor", sv.name),
                'd' => ask(app, .server_desc, "Descrição (\\n quebra linha; vazio apaga)", sv.description orelse ""),
                'i' => ask(app, .server_icon, "Ícone do servidor (caminho; até 2,5 MB)", "~/"),
                else => {},
            }
        },
        .channels => switch (ch) {
            'n' => ask(app, .channel_new_text, "Nome do novo canal de texto", ""),
            'v' => ask(app, .channel_new_voice, "Nome do novo canal de voz", ""),
            'd' => if (s.sel < n) {
                const cid = channelIds(app, app.fa())[s.sel];
                setTarget(s, cid);
                const c2 = app.store.channels.get(cid) orelse return;
                ask(app, .channel_desc, "Descrição do canal (vazio apaga)", c2.description orelse "");
            },
            'x' => if (s.sel < n) {
                if (!s.armed) {
                    s.armed = true;
                    return;
                }
                s.armed = false;
                manage(app, .delete_channel, channelIds(app, app.fa())[s.sel], "", "");
            },
            else => {},
        },
        .roles => {
            const r = roleAt(app, s.sel);
            switch (ch) {
                'n' => ask(app, .role_new, "Nome do novo cargo", ""),
                'p' => {
                    s.perms_mode = true;
                    s.perm_sel = 0;
                },
                'c' => if (r) |x| {
                    setTarget(s, x.id);
                    ask(app, .role_colour, "Cor (#hex, nome CSS ou linear-gradient(…); vazio tira)", x.colour orelse "");
                },
                'h' => if (r) |x| manage(app, .edit_role, x.id, if (x.hoist) "{\"hoist\":false}" else "{\"hoist\":true}", ""),
                'x' => if (r) |x| {
                    if (!s.armed) {
                        s.armed = true;
                        return;
                    }
                    s.armed = false;
                    manage(app, .delete_role, x.id, "", "");
                },
                else => {},
            }
        },
        .emojis => switch (ch) {
            'n' => ask(app, .emoji_path, "Imagem do emoji (caminho; o nome vem do arquivo)", "~/"),
            'x' => if (s.sel < n) {
                if (!s.armed) {
                    s.armed = true;
                    return;
                }
                s.armed = false;
                manage(app, .delete_emoji, s.emojis[s.sel].id, "", "");
            },
            else => {},
        },
        .invites => if (ch == 'c' and s.sel < s.invites.len) {
            var zb: [64]u8 = undefined;
            const code = s.invites[s.sel].code;
            if (code.len >= zb.len) return;
            @memcpy(zb[0..code.len], code);
            zb[code.len] = 0;
            _ = c.SDL_SetClipboardText(&zb);
            app.setNotice("código do convite copiado: {s}", .{code}, false);
        },
        .bans => {},
    }
}

pub fn click(app: *App, i: usize) void {
    if (app.sset.perms_mode) {
        app.sset.perm_sel = i;
        return;
    }
    app.sset.sel = i;
    app.sset.armed = false;
}
