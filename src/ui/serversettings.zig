//! Configurações do servidor: Visão geral (ManageServer), Canais com
//! categorias, ordem e permissões por canal (ManageChannel / ManagePermissions),
//! Cargos com ordem e permissões (ManageRole), Membros (busca, filtro por
//! cargo, moderação), Emojis, Convites e Banimentos. O estado novo chega pelo
//! Bonfire (ServerUpdate, ChannelCreate, ServerRoleUpdate…).
//!
//! Permissões são editadas num rascunho, com um só salvar e aviso ao sair sem
//! salvar. Permissão que eu não tenho e cargo igual/acima do meu ficam à
//! vista, mas travados. Mover cargo/canal/categoria grava na hora. Ações
//! destrutivas pedem a tecla duas vezes; apagar o servidor pede o nome dele e
//! depois a senha.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const views = @import("views.zig");
const width = @import("width.zig");
const model = @import("../net/model.zig");
const catcfg = @import("../catcfg.zig");
const perms = @import("../perms.zig");
const sys = @import("../util/sys.zig");
const moderation = @import("moderation.zig");
const Rect = @import("grid.zig").Rect;
const Style = @import("grid.zig").Style;
const Color = @import("../theme/color.zig").Color;
const ManageOp = @import("../worker.zig").ManageOp;

pub const Tab = enum(u8) { overview, channels, roles, members, emojis, invites, bans, audit };
const tab_count = 8;

/// Campos editados por prompt (o alvo é o item escolhido na aba).
pub const Field = enum { server_name, server_desc, server_icon, server_banner, server_delete, channel_new_text, channel_new_voice, channel_name, channel_desc, channel_slow, category_new, category_name, role_new, role_name, role_colour, emoji_path, emoji_name, filter, member_nick, invite_new, webhook_new, webhook_name, cat_slow };

/// Permissões (os bits do protocolo). `chan`: também
/// vale como regra de um canal.
pub const perm_list = [_]struct { bit: u6, name: []const u8, chan: bool = true }{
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
    .{ .bit = 10, .name = "Mudar o próprio apelido", .chan = false },
    .{ .bit = 12, .name = "Mudar o próprio avatar", .chan = false },
    .{ .bit = 23, .name = "Gerenciar mensagens" },
    .{ .bit = 11, .name = "Gerenciar apelidos", .chan = false },
    .{ .bit = 13, .name = "Remover avatares", .chan = false },
    .{ .bit = 8, .name = "Castigar membros", .chan = false },
    .{ .bit = 6, .name = "Expulsar membros", .chan = false },
    .{ .bit = 7, .name = "Banir membros", .chan = false },
    .{ .bit = 9, .name = "Atribuir cargos", .chan = false },
    .{ .bit = 0, .name = "Gerenciar canais" },
    .{ .bit = 3, .name = "Gerenciar cargos", .chan = false },
    .{ .bit = 2, .name = "Gerenciar permissões" },
    .{ .bit = 4, .name = "Gerenciar emojis", .chan = false },
    .{ .bit = 24, .name = "Gerenciar webhooks" },
    .{ .bit = 40, .name = "Ver registro de auditoria", .chan = false },
    .{ .bit = 1, .name = "Gerenciar servidor", .chan = false },
};

pub const EmojiItem = struct { id: []const u8, name: []const u8 };
pub const Ban = struct { user: []const u8, name: []const u8, reason: []const u8 };
pub const Invite = struct { code: []const u8, creator: []const u8, channel: []const u8, uses: u64, max_uses: u64, expires: []const u8 };

/// Linha do registro de auditoria, já em português (montada quando chega).
pub const AuditItem = struct { id: []const u8, actor: []const u8, text: []const u8, reason: []const u8 };

const SecretOp = @import("../worker.zig").SecretOp;

pub const State = struct {
    arena: ?std.heap.ArenaAllocator = null,
    server_buf: [32]u8 = undefined,
    server_len: u8 = 0,
    tab: Tab = .overview,
    sel: usize = 0,
    /// 1ª tecla numa ação destrutiva arma; a 2ª executa
    armed: bool = false,
    loading: bool = false,
    bans: []Ban = &.{},
    invites: []Invite = &.{},
    emojis: []EmojiItem = &.{},
    /// editando permissões (de um cargo, ou de um cargo num canal): rascunho
    perms_mode: bool = false,
    perm_sel: usize = 0,
    draft_a: u64 = 0,
    draft_d: u64 = 0,
    dirty: bool = false,
    /// aba Canais → permissões do canal `chan`: lista de cargos com regra
    chan_mode: bool = false,
    chan_buf: [32]u8 = undefined,
    chan_len: u8 = 0,
    chan_sel: usize = 0,
    chan_loading: bool = false,
    chan_arena: ?std.heap.ArenaAllocator = null,
    chan_default: model.Override = .{},
    chan_roles: []model.RolePerm = &.{},
    /// "mover para a categoria…": lista de categorias para o canal `chan`
    move_mode: bool = false,
    move_sel: usize = 0,
    /// configuração da categoria `cat`: as regras editadas aqui (a partir das
    /// do primeiro canal) são gravadas em todos os canais dela ao aplicar
    cat_mode: bool = false,
    cat_buf: [32]u8 = undefined,
    cat_len: u8 = 0,
    cat_dirty: bool = false,
    cat_nsfw: ?bool = null,
    cat_slow: ?u32 = null,
    /// Esc com a configuração da categoria alterada: o 2º Esc descarta
    esc_armed: bool = false,
    /// categoria onde o canal novo vai entrar
    new_cat_buf: [32]u8 = undefined,
    new_cat_len: u8 = 0,
    /// aba Canais → webhooks do canal `chan` (os tokens não ficam aqui)
    hook_mode: bool = false,
    hook_sel: usize = 0,
    hooks: []const model.WebhookInfo = &.{},
    /// registro de auditoria: páginas acumuladas no arena próprio
    audit_arena: ?std.heap.ArenaAllocator = null,
    audit: std.ArrayList(AuditItem) = .empty,
    audit_more: bool = false,
    /// aba Cargos aberta para um membro: Espaço dá/tira o cargo
    member_buf: [32]u8 = undefined,
    member_len: u8 = 0,
    /// alvo do prompt aberto (canal/cargo/emoji/membro/categoria)
    target_buf: [32]u8 = undefined,
    target_len: u8 = 0,
    /// depois de mover: a seleção acompanha este id quando a lista nova chega
    follow_buf: [32]u8 = undefined,
    follow_len: u8 = 0,
    /// busca (Membros, Banimentos) e filtro por cargo (Membros)
    filter_buf: [48]u8 = undefined,
    filter_len: u8 = 0,
    role_filter_buf: [32]u8 = undefined,
    role_filter_len: u8 = 0,
    /// o que a senha pedida vai confirmar
    secret_op: SecretOp = .delete_server,

    pub fn server(s: *const State) []const u8 {
        return s.server_buf[0..s.server_len];
    }
    pub fn member(s: *const State) ?[]const u8 {
        return if (s.member_len == 0) null else s.member_buf[0..s.member_len];
    }
    pub fn target(s: *const State) []const u8 {
        return s.target_buf[0..s.target_len];
    }
    pub fn chan(s: *const State) []const u8 {
        return s.chan_buf[0..s.chan_len];
    }
    pub fn cat(s: *const State) []const u8 {
        return s.cat_buf[0..s.cat_len];
    }
    pub fn filter(s: *const State) []const u8 {
        return s.filter_buf[0..s.filter_len];
    }
    pub fn roleFilter(s: *const State) []const u8 {
        return s.role_filter_buf[0..s.role_filter_len];
    }

    pub fn deinit(s: *State) void {
        if (s.arena) |*a| a.deinit();
        if (s.chan_arena) |*a| a.deinit();
        if (s.audit_arena) |*a| a.deinit();
        s.audit_arena = null;
        s.audit = .empty;
        s.hooks = &.{};
        s.arena = null;
        s.chan_arena = null;
        s.bans = &.{};
        s.invites = &.{};
        s.emojis = &.{};
        s.chan_roles = &.{};
    }
};

fn put(buf: []u8, len: *u8, v: []const u8) void {
    const n = @min(v.len, buf.len);
    @memcpy(buf[0..n], v[0..n]);
    len.* = @intCast(n);
}

fn myPerms(app: *App) u64 {
    return perms.server(&app.store, app.sset.server(), app.store.self_id, sys.nowMs());
}

fn isOwner(app: *App) bool {
    const sv = app.store.server(app.sset.server()) orelse return false;
    return std.mem.eql(u8, sv.owner, app.store.self_id);
}

fn myRank(app: *App) i64 {
    return perms.rank(&app.store, app.sset.server(), app.store.self_id);
}

/// Regra do servidor: só mexo em cargo abaixo do meu (o dono mexe em todos).
fn canEditRole(app: *App, r: model.RoleEntry) bool {
    return isOwner(app) or r.rank > myRank(app);
}

/// Posso agir sobre este membro? (nunca em mim nem no dono; rank estrito)
fn canActOn(app: *App, uid: []const u8) bool {
    const sv = app.store.server(app.sset.server()) orelse return false;
    if (std.mem.eql(u8, uid, app.store.self_id) or std.mem.eql(u8, uid, sv.owner)) return false;
    return isOwner(app) or myRank(app) < perms.rank(&app.store, sv._id, uid);
}

fn allowed(app: *App, tab: Tab) bool {
    const p = myPerms(app);
    // modo "cargos de um membro": só a aba Cargos
    if (app.sset.member() != null) return tab == .roles;
    return switch (tab) {
        .overview => true,
        .channels => perms.has(p, .manage_channel) or perms.has(p, .manage_permissions),
        .roles => perms.has(p, .manage_role) or perms.has(p, .manage_permissions),
        .members => perms.has(p, .kick_members) or perms.has(p, .ban_members) or perms.has(p, .timeout_members) or perms.has(p, .assign_roles) or perms.has(p, .manage_nicknames),
        .emojis => perms.has(p, .manage_customisation),
        .invites => perms.has(p, .manage_server),
        .bans => perms.has(p, .ban_members),
        .audit => perms.has(p, .view_audit_logs),
    };
}

/// Abre na aba Cargos para dar/tirar cargos de um membro (menu do membro).
pub fn openMemberRoles(app: *App, server_id: []const u8, uid: []const u8) void {
    if (uid.len == 0 or uid.len > 32) return;
    open(app, server_id);
    const s = &app.sset;
    put(&s.member_buf, &s.member_len, uid);
    s.tab = .roles;
}

pub fn open(app: *App, server_id: []const u8) void {
    if (server_id.len == 0 or server_id.len > 32) return;
    app.closeOverlay();
    const s = &app.sset;
    s.deinit();
    s.* = .{};
    put(&s.server_buf, &s.server_len, server_id);
    app.openOverlay(.server_settings);
}

fn setTab(app: *App, tab: Tab) void {
    const s = &app.sset;
    s.tab = tab;
    s.sel = 0;
    s.armed = false;
    s.perms_mode = false;
    s.chan_mode = false;
    s.cat_mode = false;
    s.move_mode = false;
    s.esc_armed = false;
    s.hook_mode = false;
    s.dirty = false;
    s.follow_len = 0;
    s.filter_len = 0;
    s.role_filter_len = 0;
    switch (tab) {
        .overview, .channels, .roles => {},
        .members => app.requestMembers(s.server()),
        .emojis => manage(app, .fetch_emojis, "", "", ""),
        .invites => request(app, .fetch_invites, ""),
        .bans => request(app, .fetch_bans, ""),
        .audit => {
            if (s.audit_arena) |*ar| ar.deinit();
            s.audit_arena = null;
            s.audit = .empty;
            s.audit_more = false;
            s.loading = true;
            manage(app, .audit_fetch, "", "", "");
        },
    }
}

fn manage(app: *App, op: ManageOp, target: []const u8, body: []const u8, path: []const u8) void {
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

/// Sobreposições do canal chegaram (thread principal): cópia no arena próprio.
pub fn onChannelPerms(app: *App, channel: []const u8, default: model.Override, roles: []const model.RolePerm) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, channel, s.chan())) return;
    if (s.chan_arena) |*ar| ar.deinit();
    s.chan_arena = std.heap.ArenaAllocator.init(app.gpa);
    const a = s.chan_arena.?.allocator();
    s.chan_roles = &.{};
    s.hooks = &.{};
    s.chan_default = default;
    // uma entrada por cargo do servidor (com ou sem regra): a configuração da
    // categoria escreve nelas antes de aplicar
    const sv = app.store.server(s.server()) orelse return;
    const out = a.alloc(model.RolePerm, sv.roles.len) catch return;
    for (sv.roles, 0..) |sr, i| {
        out[i] = .{ .id = a.dupe(u8, sr.id) catch "" };
        for (roles) |r| if (std.mem.eql(u8, r.id, sr.id)) {
            out[i].a = r.a;
            out[i].d = r.d;
        };
    }
    s.chan_roles = out;
    s.chan_loading = false;
}

/// Canal criado com uma categoria escolhida: entra no fim dela.
pub fn onChannelPlaced(app: *App, server_id: []const u8, channel: []const u8, category: []const u8) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, server_id, s.server())) return;
    const a = app.fa();
    const cats = catsDraft(app, a);
    for (cats) |*ct| if (std.mem.eql(u8, ct.id, category)) {
        ct.channels.append(a, a.dupe(u8, channel) catch return) catch return;
        follow(s, channel);
        saveCats(app, cats);
        autoApply(app, category, channel);
        return;
    };
}

/// Categoria (índice) em que o canal está; null = sem categoria.
fn catOfChannel(app: *App, cid: []const u8) ?usize {
    const sv = app.store.server(app.sset.server()) orelse return null;
    for (sv.categories, 0..) |ct, ci| for (ct.channels) |x| if (std.mem.eql(u8, x, cid)) return ci;
    return null;
}

/// Põe o canal `chan` na categoria da linha escolhida (0 = sem categoria).
fn moveToCategory(app: *App) void {
    const s = &app.sset;
    const a = app.fa();
    const cats = catsDraft(app, a);
    const cid = a.dupe(u8, s.chan()) catch return;
    for (cats) |*ct| {
        var i: usize = 0;
        while (i < ct.channels.items.len) {
            if (std.mem.eql(u8, ct.channels.items[i], cid)) _ = ct.channels.orderedRemove(i) else i += 1;
        }
    }
    const dest: ?[]const u8 = if (s.move_sel > 0 and s.move_sel - 1 < cats.len) cats[s.move_sel - 1].id else null;
    if (dest != null) cats[s.move_sel - 1].channels.append(a, cid) catch return;
    s.move_mode = false;
    follow(s, cid);
    saveCats(app, cats);
    if (dest) |d| autoApply(app, d, cid);
}

/// Canais (existentes) da categoria em configuração.
fn catChannels(app: *App, a: std.mem.Allocator) []const []const u8 {
    const sv = app.store.server(app.sset.server()) orelse return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    for (sv.categories) |ct| if (std.mem.eql(u8, ct.id, app.sset.cat())) {
        for (ct.channels) |cid| if (app.store.channels.get(cid) != null) out.append(a, cid) catch break;
    };
    return out.items;
}

fn catTitle(app: *App) []const u8 {
    const sv = app.store.server(app.sset.server()) orelse return "?";
    for (sv.categories) |ct| if (std.mem.eql(u8, ct.id, app.sset.cat())) return ct.title;
    return "?";
}

/// A configuração em edição, no formato guardado (só cargos com regra).
fn currentCfg(app: *App, a: std.mem.Allocator) catcfg.Stored {
    const s = &app.sset;
    var roles: std.ArrayList(model.RolePerm) = .empty;
    for (s.chan_roles) |r| if (r.a != 0 or r.d != 0) roles.append(a, r) catch break;
    return .{ .id = s.cat(), .default = s.chan_default, .roles = roles.items, .nsfw = s.cat_nsfw, .slowmode = s.cat_slow };
}

/// Guarda a configuração da categoria no toca (vale mesmo sem aplicar).
fn saveCfg(app: *App) void {
    const a = app.fa();
    catcfg.save(a, app.io, &app.paths, currentCfg(app, a)) catch |err| app.setNotice("não deu para guardar a configuração da categoria: {s}", .{@errorName(err)}, true);
}

/// Abre a configuração própria da categoria: a guardada, ou vazia.
fn openCategory(app: *App, cat_id: []const u8) void {
    const s = &app.sset;
    const sv = app.store.server(s.server()) orelse return;
    put(&s.cat_buf, &s.cat_len, cat_id);
    if (s.chan_arena) |*ar| ar.deinit();
    s.chan_arena = std.heap.ArenaAllocator.init(app.gpa);
    const a = s.chan_arena.?.allocator();
    s.hooks = &.{};
    s.chan_roles = &.{};
    const cfg = catcfg.load(app.fa(), app.io, &app.paths, cat_id) orelse catcfg.Stored{};
    s.chan_default = cfg.default;
    s.cat_nsfw = cfg.nsfw;
    s.cat_slow = cfg.slowmode;
    const out = a.alloc(model.RolePerm, sv.roles.len) catch return;
    for (sv.roles, 0..) |sr, i| {
        const o = cfg.role(sr.id);
        out[i] = .{ .id = a.dupe(u8, sr.id) catch "", .a = o.a, .d = o.d };
    }
    s.chan_roles = out;
    s.chan_len = 0;
    s.cat_mode = true;
    s.chan_mode = true;
    s.chan_sel = 0;
    s.chan_loading = false;
    s.cat_dirty = false;
    s.esc_armed = false;
}

/// Manda gravar `cfg` nos canais `chans` (um job só no worker).
fn sendConfig(app: *App, cfg: catcfg.Stored, chans: []const []const u8) void {
    const a = app.fa();
    const Rule = struct { role: []const u8, allow: u64, deny: u64 };
    var rules: std.ArrayList(Rule) = .empty;
    rules.append(a, .{ .role = "default", .allow = cfg.default.a, .deny = cfg.default.d }) catch return;
    // cargos iguais/acima do meu o servidor recusaria: ficam como estão.
    // Cargo sem regra na categoria vai como 0/0: fica sem regra no canal.
    for (roleList(app, a)) |r| if (canEditRole(app, r)) {
        const o = cfg.role(r.id);
        rules.append(a, .{ .role = r.id, .allow = o.a, .deny = o.d }) catch return;
    };
    const body = std.json.Stringify.valueAlloc(a, rules.items, .{}) catch return;
    const extra: []const u8 = if (cfg.nsfw != null and cfg.slowmode != null)
        std.fmt.allocPrint(a, "{{\"nsfw\":{},\"slowmode\":{d}}}", .{ cfg.nsfw.?, cfg.slowmode.? }) catch return
    else if (cfg.nsfw) |v|
        std.fmt.allocPrint(a, "{{\"nsfw\":{}}}", .{v}) catch return
    else if (cfg.slowmode) |v|
        std.fmt.allocPrint(a, "{{\"slowmode\":{d}}}", .{v}) catch return
    else
        "";
    manage(app, .category_apply, std.mem.join(a, ",", chans) catch return, body, extra);
}

/// Grava a configuração da categoria em todos os canais dela (depois de confirmar).
pub fn applyCategory(app: *App) void {
    const s = &app.sset;
    const a = app.fa();
    const chans = catChannels(app, a);
    if (chans.len == 0) return app.setNotice("a categoria não tem canais", .{}, true);
    saveCfg(app);
    sendConfig(app, currentCfg(app, a), chans);
    app.setNotice("aplicando a configuração a {d} canal(is)…", .{chans.len}, false);
    s.cat_dirty = false;
}

/// Um canal entrou na categoria: se ela tem configuração guardada, vale para ele.
fn autoApply(app: *App, cat_id: []const u8, cid: []const u8) void {
    if (!perms.has(myPerms(app), .manage_permissions)) return;
    const cfg = catcfg.load(app.fa(), app.io, &app.paths, cat_id) orelse return;
    sendConfig(app, cfg, &.{cid});
    app.setNotice("o canal recebeu a configuração da categoria", .{}, false);
}

fn askApply(app: *App) void {
    const n = catChannels(app, app.fa()).len;
    if (n == 0) return app.setNotice("a categoria não tem canais — mova canais para ela (g no canal); a configuração já fica guardada", .{}, true);
    const title = catTitle(app);
    app.openConfirm(.{ .category_apply = {} }, "Gravar a configuração da categoria \"{s}\" em {d} canal(is)?\n\nEm cada canal, as regras por cargo passam a ser as da categoria.", .{ title[0..@min(title.len, 32)], n });
}

pub fn onWebhooks(app: *App, channel: []const u8, list: []const model.WebhookInfo) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, channel, s.chan())) return;
    if (s.chan_arena) |*ar| ar.deinit();
    s.chan_arena = std.heap.ArenaAllocator.init(app.gpa);
    const a = s.chan_arena.?.allocator();
    s.chan_roles = &.{};
    s.hooks = &.{};
    const out = a.alloc(model.WebhookInfo, list.len) catch return;
    for (list, 0..) |w, i| out[i] = .{ .id = a.dupe(u8, w.id) catch "", .name = a.dupe(u8, w.name) catch "", .creator = a.dupe(u8, w.creator) catch "" };
    s.hooks = out;
    s.chan_loading = false;
    if (s.hook_sel >= out.len) s.hook_sel = out.len -| 1;
}

/// Frase em português para uma ação do registro. Nomes vêm do store quando
/// dá (a pessoa/canal/cargo pode já não existir: aí fica o id ou o nome gravado).
fn auditText(app: *App, a: std.mem.Allocator, sid: []const u8, users: []const model.User, act: model.AuditAction) []const u8 {
    const eq = std.mem.eql;
    const t = act.type;
    const who = struct {
        fn f(ap: *App, s2: []const u8, us: []const model.User, id: ?[]const u8) []const u8 {
            const x = id orelse return i18n.tr("alguém");
            if (ap.store.users.get(x) != null) return ap.store.displayName(x, s2);
            for (us) |u| if (std.mem.eql(u8, u._id, x)) return u.username;
            return x;
        }
    }.f;
    const user = who(app, sid, users, act.user);
    const author = who(app, sid, users, act.author);
    const chan_ = if (act.channel) |cid| (if (app.store.channels.get(cid)) |ch| app.store.channelName(ch) else act.name orelse cid) else "?";
    const role = blk: {
        const rid = act.role orelse break :blk act.name orelse "?";
        if (app.store.server(sid)) |sv| for (sv.roles) |r| if (eq(u8, r.id, rid)) break :blk r.name;
        break :blk act.name orelse rid;
    };
    const name = act.name orelse "?";
    const P = i18n.allocPrint;
    return (if (eq(u8, t, "MessageDelete")) P(a, "apagou uma mensagem de {s} em #{s}", .{ author, chan_ }) //
        else if (eq(u8, t, "MessageBulkDelete")) P(a, "apagou {d} mensagens em #{s}", .{ act.count orelse 0, chan_ }) //
        else if (eq(u8, t, "MessagePin")) P(a, "fixou uma mensagem de {s} em #{s}", .{ author, chan_ }) //
        else if (eq(u8, t, "MessageUnpin")) P(a, "desafixou uma mensagem de {s} em #{s}", .{ author, chan_ }) //
        else if (eq(u8, t, "BanCreate")) P(a, "baniu {s}", .{user}) //
        else if (eq(u8, t, "BanDelete")) P(a, "desbaniu {s}", .{user}) //
        else if (eq(u8, t, "ChannelCreate")) P(a, "criou o canal #{s}", .{name}) //
        else if (eq(u8, t, "ChannelEdit")) P(a, "editou o canal #{s}", .{chan_}) //
        else if (eq(u8, t, "ChannelRolePermissionsEdit")) P(a, "mudou as regras de {s} em #{s}", .{ if (act.role != null and eq(u8, act.role.?, "default")) "@everyone" else role, chan_ }) //
        else if (eq(u8, t, "ChannelDelete")) P(a, "apagou o canal #{s}", .{name}) //
        else if (eq(u8, t, "MemberEdit")) P(a, "editou o membro {s} (apelido, cargos ou castigo)", .{user}) //
        else if (eq(u8, t, "MemberKick")) P(a, "expulsou {s}", .{user}) //
        else if (eq(u8, t, "ServerEdit")) P(a, "editou o servidor", .{}) //
        else if (eq(u8, t, "RoleEdit")) P(a, "editou o cargo {s}", .{role}) //
        else if (eq(u8, t, "RoleCreate")) P(a, "criou o cargo {s}", .{name}) //
        else if (eq(u8, t, "RoleDelete")) P(a, "apagou o cargo {s}", .{name}) //
        else if (eq(u8, t, "RolesReorder")) P(a, "mudou a ordem dos cargos", .{}) //
        else if (eq(u8, t, "InviteCreate")) P(a, "criou o convite {s} para #{s}", .{ act.invite orelse "?", chan_ }) //
        else if (eq(u8, t, "InviteDelete")) P(a, "revogou o convite {s}", .{act.invite orelse "?"}) //
        else if (eq(u8, t, "WebhookCreate")) P(a, "criou o webhook {s} em #{s}", .{ name, chan_ }) //
        else if (eq(u8, t, "WebhookDelete")) P(a, "apagou o webhook {s} em #{s}", .{ name, chan_ }) //
        else if (eq(u8, t, "EmojiCreate")) P(a, "criou o emoji :{s}:", .{name}) //
        else if (eq(u8, t, "EmojiUpdate")) P(a, "renomeou um emoji", .{}) //
        else if (eq(u8, t, "EmojiDelete")) P(a, "apagou o emoji :{s}:", .{name}) //
        else P(a, "{s}", .{t})) catch "?";
}

/// Página do registro chegou: vira frases e entra no fim da lista.
pub fn onAudit(app: *App, server_id: []const u8, data: model.AuditLogs, more: bool, append: bool) void {
    const s = &app.sset;
    if (!std.mem.eql(u8, server_id, s.server()) or s.tab != .audit) return;
    if (!append or s.audit_arena == null) {
        if (s.audit_arena) |*ar| ar.deinit();
        s.audit_arena = std.heap.ArenaAllocator.init(app.gpa);
        s.audit = .empty;
    }
    const a = s.audit_arena.?.allocator();
    for (data.audit_logs) |e| {
        const actor = if (app.store.users.get(e.user) != null) app.store.displayName(e.user, server_id) else blk: {
            for (data.users) |u| if (std.mem.eql(u8, u._id, e.user)) break :blk u.username;
            break :blk e.user;
        };
        s.audit.append(a, .{
            .id = a.dupe(u8, e._id) catch continue,
            .actor = a.dupe(u8, actor) catch continue,
            .text = auditText(app, a, server_id, data.users, e.action),
            .reason = a.dupe(u8, e.reason orelse "") catch "",
        }) catch break;
    }
    s.audit_more = more;
    s.loading = false;
}

/// Entradas que passam pela busca: índices em `audit`.
fn auditRows(app: *App, a: std.mem.Allocator) []const usize {
    const s = &app.sset;
    var out: std.ArrayList(usize) = .empty;
    for (s.audit.items, 0..) |it, i| if (containsFold(it.text, s.filter()) or containsFold(it.actor, s.filter()) or containsFold(it.reason, s.filter())) out.append(a, i) catch break;
    return out.items;
}

// ------------------------------------------------------------ canais e categorias

/// Linha da aba Canais: cabeçalho de categoria ou canal.
const CRow = union(enum) { cat: usize, chan: []const u8 };

/// Sem categoria primeiro (ordem do servidor), depois cada categoria.
fn chanRows(app: *App, a: std.mem.Allocator) []const CRow {
    const sv = app.store.server(app.sset.server()) orelse return &.{};
    var out: std.ArrayList(CRow) = .empty;
    for (sv.channels) |cid| {
        if (app.store.channels.get(cid) == null) continue;
        const in_cat = blk: {
            for (sv.categories) |cat| for (cat.channels) |x| if (std.mem.eql(u8, x, cid)) break :blk true;
            break :blk false;
        };
        if (!in_cat) out.append(a, .{ .chan = cid }) catch break;
    }
    for (sv.categories, 0..) |cat, ci| {
        out.append(a, .{ .cat = ci }) catch break;
        for (cat.channels) |cid| if (app.store.channels.get(cid) != null) out.append(a, .{ .chan = cid }) catch break;
    }
    return out.items;
}

fn chanAt(app: *App, i: usize) ?[]const u8 {
    const rs = chanRows(app, app.fa());
    if (i >= rs.len) return null;
    return switch (rs[i]) {
        .chan => |id| id,
        .cat => null,
    };
}

fn catAt(app: *App, i: usize) ?usize {
    const rs = chanRows(app, app.fa());
    if (i >= rs.len) return null;
    return switch (rs[i]) {
        .cat => |ci| ci,
        .chan => null,
    };
}

/// Categorias editáveis (a lista inteira é regravada a cada mudança).
pub const CatL = struct { id: []const u8, title: []const u8, channels: std.ArrayList([]const u8) = .empty };

fn catsDraft(app: *App, a: std.mem.Allocator) []CatL {
    const sv = app.store.server(app.sset.server()) orelse return &.{};
    const out = a.alloc(CatL, sv.categories.len) catch return &.{};
    for (sv.categories, 0..) |cat, i| {
        out[i] = .{ .id = cat.id, .title = cat.title };
        out[i].channels.appendSlice(a, cat.channels) catch {};
    }
    return out;
}

/// Sobe/desce um canal: dentro da categoria; na borda, passa para a vizinha.
/// Do topo da primeira categoria para cima, fica sem categoria; um canal sem
/// categoria desce para o topo da primeira. false = não há para onde ir.
pub fn moveChannel(a: std.mem.Allocator, cats: []CatL, cid: []const u8, down: bool) !bool {
    for (cats, 0..) |*cat, ci| {
        const k = for (cat.channels.items, 0..) |x, i| {
            if (std.mem.eql(u8, x, cid)) break i;
        } else continue;
        const items = cat.channels.items;
        if (!down) {
            if (k > 0) {
                std.mem.swap([]const u8, &items[k], &items[k - 1]);
            } else {
                _ = cat.channels.orderedRemove(k);
                if (ci > 0) try cats[ci - 1].channels.append(a, cid);
            }
            return true;
        }
        if (k + 1 < items.len) {
            std.mem.swap([]const u8, &items[k], &items[k + 1]);
            return true;
        }
        if (ci + 1 >= cats.len) return false;
        _ = cat.channels.orderedRemove(k);
        try cats[ci + 1].channels.insert(a, 0, cid);
        return true;
    }
    if (!down or cats.len == 0) return false;
    try cats[0].channels.insert(a, 0, cid);
    return true;
}

fn saveCats(app: *App, cats: []const CatL) void {
    const a = app.fa();
    const Out = struct { id: []const u8, title: []const u8, channels: []const []const u8 };
    const out = a.alloc(Out, cats.len) catch return;
    for (cats, 0..) |cat, i| out[i] = .{ .id = cat.id, .title = cat.title, .channels = cat.channels.items };
    const body = if (out.len == 0) "{\"remove\":[\"Categories\"]}" else std.json.Stringify.valueAlloc(a, .{ .categories = out }, .{}) catch return;
    manage(app, .edit_server, "", body, "");
}

fn follow(s: *State, id: []const u8) void {
    put(&s.follow_buf, &s.follow_len, id);
}

/// J/K na aba Canais: move o canal ou a categoria da linha.
fn moveRow(app: *App, down: bool) void {
    const s = &app.sset;
    if (!perms.has(myPerms(app), .manage_channel)) return app.setNotice("precisa de \"Gerenciar canais\" para mudar a ordem", .{}, true);
    const a = app.fa();
    const cats = catsDraft(app, a);
    if (chanAt(app, s.sel)) |cid| {
        const before: ?[]const u8 = if (catOfChannel(app, cid)) |ci| cats[ci].id else null;
        if (!(moveChannel(a, cats, cid, down) catch return)) return;
        follow(s, cid);
        // J/K passou o canal para outra categoria: ele recebe a configuração dela
        for (cats) |ct| for (ct.channels.items) |x| if (std.mem.eql(u8, x, cid)) {
            if (before == null or !std.mem.eql(u8, before.?, ct.id)) autoApply(app, ct.id, cid);
        };
    } else if (catAt(app, s.sel)) |ci| {
        const other = if (down) ci + 1 else if (ci > 0) ci - 1 else return;
        if (other >= cats.len) return;
        std.mem.swap(CatL, &cats[ci], &cats[other]);
        follow(s, cats[other].id);
    } else return;
    saveCats(app, cats);
}

// ------------------------------------------------------------ cargos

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

/// Cargo da linha `i` (null = o padrão @everyone).
fn roleAt(app: *App, i: usize) ?model.RoleEntry {
    const l = roleList(app, app.fa());
    const off: usize = if (app.sset.member() == null) 1 else 0;
    if (i < off) return null;
    if (i - off >= l.len) return null;
    return l[i - off];
}

/// J/K na aba Cargos: troca o cargo com o vizinho e grava a ordem inteira.
fn moveRole(app: *App, down: bool) void {
    const s = &app.sset;
    const a = app.fa();
    const l = roleList(app, a);
    if (s.sel == 0 or s.sel - 1 >= l.len) return;
    const i = s.sel - 1;
    const j = if (down) i + 1 else if (i > 0) i - 1 else return;
    if (j >= l.len) return;
    if (!perms.has(myPerms(app), .manage_role)) return app.setNotice("precisa de \"Gerenciar cargos\" para mudar a ordem", .{}, true);
    if (!canEditRole(app, l[i]) or !canEditRole(app, l[j])) return app.setNotice("só dá para mover cargos abaixo do seu", .{}, true);
    const ids = a.alloc([]const u8, l.len) catch return;
    for (l, 0..) |r, k| ids[k] = r.id;
    std.mem.swap([]const u8, &ids[i], &ids[j]);
    follow(s, l[i].id);
    manage(app, .role_ranks, "", std.json.Stringify.valueAlloc(a, .{ .ranks = ids }, .{}) catch return, "");
}

// ------------------------------------------------------------ permissões (rascunho)

/// O que está sendo editado no modo de permissões.
const Ctx = struct { name: []const u8, a: u64, d: u64, tri: bool, editable: bool, role_id: []const u8 };

fn chanOverride(app: *App, role_id: []const u8) model.Override {
    for (app.sset.chan_roles) |r| if (std.mem.eql(u8, r.id, role_id)) return .{ .a = r.a, .d = r.d };
    return .{};
}

fn permCtx(app: *App) Ctx {
    const s = &app.sset;
    const sv = app.store.server(s.server());
    if (s.chan_mode) {
        if (s.chan_sel == 0) return .{ .name = "@everyone", .a = s.chan_default.a, .d = s.chan_default.d, .tri = true, .editable = true, .role_id = "default" };
        const l = roleList(app, app.fa());
        if (s.chan_sel - 1 >= l.len) return .{ .name = "?", .a = 0, .d = 0, .tri = true, .editable = false, .role_id = "" };
        const r = l[s.chan_sel - 1];
        const o = chanOverride(app, r.id);
        return .{ .name = r.name, .a = o.a, .d = o.d, .tri = true, .editable = canEditRole(app, r), .role_id = r.id };
    }
    if (roleAt(app, s.sel)) |r| return .{ .name = r.name, .a = r.permissions.a, .d = r.permissions.d, .tri = true, .editable = canEditRole(app, r), .role_id = r.id };
    return .{ .name = i18n.tr("padrão (@everyone)"), .a = if (sv) |x| x.default_permissions else 0, .d = 0, .tri = false, .editable = true, .role_id = "default" };
}

/// Índices de perm_list mostrados (no canal, só as que valem para canal).
fn permRows(app: *App) []const usize {
    var out: std.ArrayList(usize) = .empty;
    for (perm_list, 0..) |pm, i| if (!app.sset.chan_mode or pm.chan) out.append(app.fa(), i) catch break;
    return out.items;
}

fn enterPerms(app: *App) void {
    const s = &app.sset;
    if (!perms.has(myPerms(app), .manage_permissions)) return app.setNotice("precisa de \"Gerenciar permissões\"", .{}, true);
    const cx = permCtx(app);
    s.draft_a = cx.a;
    s.draft_d = cx.d;
    s.dirty = false;
    s.armed = false;
    s.perm_sel = 0;
    s.perms_mode = true;
}

/// Espaço: herda → permite → nega (ou liga/desliga no padrão). `-`: nega direto.
fn changePerm(app: *App, deny: bool) void {
    const s = &app.sset;
    const rows_ = permRows(app);
    if (s.perm_sel >= rows_.len) return;
    const cx = permCtx(app);
    if (!cx.editable) return app.setNotice("cargo igual ou acima do seu: só leitura", .{}, true);
    const m: u64 = @as(u64, 1) << perm_list[rows_[s.perm_sel]].bit;
    // regra do servidor: não dá para conceder o que eu não tenho
    if (!isOwner(app) and myPerms(app) & m == 0) return app.setNotice("você não tem essa permissão, então não pode mudá-la", .{}, true);
    s.armed = false;
    if (!cx.tri) {
        s.draft_a ^= m;
    } else if (deny) {
        s.draft_d ^= m;
        s.draft_a &= ~m;
    } else if (s.draft_a & m != 0) {
        s.draft_a &= ~m;
        s.draft_d |= m;
    } else if (s.draft_d & m != 0) {
        s.draft_d &= ~m;
    } else s.draft_a |= m;
    s.dirty = s.draft_a != cx.a or s.draft_d != cx.d;
}

fn savePerms(app: *App) void {
    const s = &app.sset;
    if (!s.dirty) return;
    const cx = permCtx(app);
    const a = app.fa();
    const J = std.json.Stringify;
    const body = if (cx.tri)
        J.valueAlloc(a, .{ .permissions = .{ .allow = s.draft_a, .deny = s.draft_d } }, .{}) catch return
    else
        J.valueAlloc(a, .{ .permissions = s.draft_a }, .{}) catch return;
    if (s.cat_mode) {
        // categoria: a regra fica na configuração; só "aplicar" grava nos canais
        if (std.mem.eql(u8, cx.role_id, "default")) {
            s.chan_default = .{ .a = s.draft_a, .d = s.draft_d };
        } else for (s.chan_roles) |*r| if (std.mem.eql(u8, r.id, cx.role_id)) {
            r.a = s.draft_a;
            r.d = s.draft_d;
        };
        s.cat_dirty = true;
        saveCfg(app);
    } else if (s.chan_mode) manage(app, .channel_perms_set, s.chan(), body, cx.role_id) else manage(app, .role_perms, cx.role_id, body, "");
    s.dirty = false;
    s.armed = false;
    s.perms_mode = false;
}

// ------------------------------------------------------------ membros

const MRow = struct { id: []const u8, name: []const u8 };
const MList = struct { rows: []const MRow, total: usize };

pub fn containsFold(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return true;
    }
    return false;
}

/// Membros carregados do servidor, por nome, com a busca e o filtro de cargo.
fn memberList(app: *App, a: std.mem.Allocator) MList {
    const s = &app.sset;
    const sid = s.server();
    var out: std.ArrayList(MRow) = .empty;
    var total: usize = 0;
    var it = app.store.members.map.iterator();
    while (it.next()) |kv| {
        const key = kv.key_ptr.*;
        if (key.len <= sid.len or !std.mem.startsWith(u8, key, sid) or key[sid.len] != 0) continue;
        total += 1;
        const uid = key[sid.len + 1 ..];
        const m = kv.value_ptr;
        if (s.role_filter_len > 0) {
            const has = for (m.roles orelse &.{}) |r| {
                if (std.mem.eql(u8, r, s.roleFilter())) break true;
            } else false;
            if (!has) continue;
        }
        const name = app.store.displayName(uid, sid);
        if (s.filter_len > 0) {
            const uname = if (app.store.users.get(uid)) |u| u.username else "";
            if (!containsFold(name, s.filter()) and !containsFold(uname, s.filter())) continue;
        }
        out.append(a, .{ .id = uid, .name = name }) catch break;
    }
    std.mem.sort(MRow, out.items, {}, struct {
        fn lt(_: void, x: MRow, y: MRow) bool {
            return std.ascii.lessThanIgnoreCase(x.name, y.name);
        }
    }.lt);
    return .{ .rows = out.items, .total = total };
}

/// Banimentos que passam pela busca (nome ou motivo): índices em `bans`.
fn banRows(app: *App, a: std.mem.Allocator) []const usize {
    const s = &app.sset;
    var out: std.ArrayList(usize) = .empty;
    for (s.bans, 0..) |b, i| if (containsFold(b.name, s.filter()) or containsFold(b.reason, s.filter())) out.append(a, i) catch break;
    return out.items;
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
        .max_uses = iv.max_uses orelse 0,
        .expires = a.dupe(u8, iv.expires orelse "") catch "",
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
    const s = &app.sset;
    if (s.perms_mode) return permRows(app).len;
    if (s.hook_mode) return s.hooks.len;
    if (s.move_mode) return (if (app.store.server(s.server())) |sv| sv.categories.len else 0) + 1;
    if (s.chan_mode) return roleList(app, app.fa()).len + 1;
    return switch (s.tab) {
        .audit => auditRows(app, app.fa()).len,
        .overview => 0,
        .channels => chanRows(app, app.fa()).len,
        // cargo padrão + os outros (no modo membro, só os outros)
        .roles => roleList(app, app.fa()).len + @as(usize, if (s.member() == null) 1 else 0),
        .members => memberList(app, app.fa()).rows.len,
        .emojis => s.emojis.len,
        .invites => s.invites.len,
        .bans => banRows(app, app.fa()).len,
    };
}

fn setTarget(s: *State, id: []const u8) void {
    put(&s.target_buf, &s.target_len, id);
}

fn ask(app: *App, f: Field, title: []const u8, initial: []const u8) void {
    app.openPrompt(.{ .server_field = f }, title, initial);
}

fn askPassword(app: *App, op: SecretOp, comptime fmt: []const u8, args: anytype) void {
    var tb: [160]u8 = undefined;
    app.sset.secret_op = op;
    app.openPrompt(.server_password, i18n.bufPrint(&tb, fmt, args) catch i18n.tr("Senha da conta ou código 2FA"), "");
    app.overlay_input.mask = true;
}

/// Senha/código digitado (vai direto para o job, que o apaga).
pub fn onPassword(app: *App, pw: []const u8) void {
    const s = &app.sset;
    if (pw.len == 0) return;
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .server_secret = .{
        .op = s.secret_op,
        .server = a.dupe(u8, s.server()) catch return,
        .target = a.dupe(u8, s.target()) catch return,
        .secret = a.dupe(u8, pw) catch return,
    } };
    app.worker.submit(j);
    app.setNotice("{s}", .{if (s.secret_op == .delete_server) i18n.tr("apagando o servidor…") else i18n.tr("passando a posse…")}, false);
}

pub const InviteSpec = struct { secs: u64 = 0, uses: u32 = 0 };

/// "7d 10", "1h", "nunca", "" → validade em segundos (0 = nunca) e usos
/// (0 = sem limite). null = não entendi.
pub fn parseInviteSpec(txt: []const u8) ?InviteSpec {
    var out: InviteSpec = .{};
    var it = std.mem.tokenizeAny(u8, txt, " ,·");
    while (it.next()) |tok| {
        if (std.ascii.eqlIgnoreCase(tok, "nunca") or std.ascii.eqlIgnoreCase(tok, "never")) continue;
        const last = tok[tok.len - 1];
        if (last == 'h' or last == 'd' or last == 'm') {
            const n = std.fmt.parseInt(u32, tok[0 .. tok.len - 1], 10) catch return null;
            const unit: u64 = if (last == 'd') 86400 else if (last == 'h') 3600 else 60;
            out.secs = n * unit;
        } else {
            out.uses = std.fmt.parseInt(u32, tok, 10) catch return null;
            if (out.uses > 100) return null;
        }
    }
    // o servidor aceita no máximo 30 dias; folga de 2 min para relógio adiantado
    if (out.secs > 30 * 86400) return null;
    if (out.secs == 30 * 86400) out.secs -= 120;
    return out;
}

/// Canal do convite novo: o aberto (se for deste servidor) ou o primeiro.
fn inviteChannel(app: *App) ?[]const u8 {
    const sv = app.store.server(app.sset.server()) orelse return null;
    if (app.sel_channel) |cur| for (sv.channels) |cid| if (std.mem.eql(u8, cid, cur)) return cid;
    for (sv.channels) |cid| if (app.store.channels.get(cid)) |ch| if (ch.kind() == .text) return cid;
    return null;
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
        .server_banner => if (txt.len == 0) manage(app, .edit_server, "", "{\"remove\":[\"Banner\"]}", "") else if (localPath(app, txt)) |p| manage(app, .server_banner, "", "", p),
        .server_delete => {
            const sv = app.store.server(s.server()) orelse return;
            if (!std.mem.eql(u8, txt, sv.name)) return app.setNotice("o nome não confere — nada foi apagado", .{}, true);
            askPassword(app, .delete_server, "APAGAR o servidor (sem volta): senha da conta ou código 2FA", .{});
        },
        .channel_new_text, .channel_new_voice => if (txt.len > 0) manage(app, .create_channel, "", J.valueAlloc(a, .{ .type = if (f == .channel_new_voice) "Voice" else "Text", .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, s.new_cat_buf[0..s.new_cat_len]),
        .cat_slow => {
            if (txt.len == 0) {
                s.cat_slow = null;
            } else {
                const secs = std.fmt.parseInt(u32, txt, 10) catch return app.setNotice("modo lento: segundos entre mensagens (0 a 21600)", .{}, true);
                if (secs > 21600) return app.setNotice("modo lento: no máximo 21600 segundos (6 h)", .{}, true);
                s.cat_slow = secs;
            }
            s.cat_dirty = true;
            saveCfg(app);
        },
        .channel_name => if (txt.len > 0) manage(app, .edit_channel, s.target(), J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .channel_desc => manage(app, .edit_channel, s.target(), if (txt.len == 0) "{\"remove\":[\"Description\"]}" else J.valueAlloc(a, .{ .description = unescape(a, txt) }, .{}) catch return, ""),
        .channel_slow => {
            const secs = if (txt.len == 0) 0 else std.fmt.parseInt(u32, txt, 10) catch return app.setNotice("modo lento: segundos entre mensagens (0 a 21600)", .{}, true);
            if (secs > 21600) return app.setNotice("modo lento: no máximo 21600 segundos (6 h)", .{}, true);
            manage(app, .edit_channel, s.target(), J.valueAlloc(a, .{ .slowmode = secs }, .{}) catch return, "");
        },
        .category_new => if (txt.len > 0) {
            const cats = catsDraft(app, a);
            const more = a.alloc(CatL, cats.len + 1) catch return;
            @memcpy(more[0..cats.len], cats);
            var rnd: [10]u8 = undefined;
            app.io.random(&rnd);
            const id = a.dupe(u8, &model.ulidNew(@intCast(sys.nowMs()), rnd)) catch return;
            more[cats.len] = .{ .id = id, .title = txt[0..@min(txt.len, 32)] };
            follow(s, id);
            saveCats(app, more);
        },
        .category_name => if (txt.len > 0) {
            const cats = catsDraft(app, a);
            for (cats) |*cat| if (std.mem.eql(u8, cat.id, s.target())) {
                cat.title = txt[0..@min(txt.len, 32)];
            };
            saveCats(app, cats);
        },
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
        .filter => {
            put(&s.filter_buf, &s.filter_len, txt);
            s.sel = 0;
        },
        .member_nick => manage(app, .edit_member, s.target(), if (txt.len == 0) "{\"remove\":[\"Nickname\"]}" else J.valueAlloc(a, .{ .nickname = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .webhook_new => if (txt.len > 0) manage(app, .webhook_create, s.chan(), J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, ""),
        .webhook_name => if (txt.len > 0) manage(app, .webhook_rename, s.chan(), J.valueAlloc(a, .{ .name = txt[0..@min(txt.len, 32)] }, .{}) catch return, s.target()),
        .invite_new => {
            const spec = parseInviteSpec(txt) orelse return app.setNotice("não entendi — exemplos: \"7d 10\" (7 dias, 10 usos), \"1h\", \"nunca\"; até 30d e 100 usos", .{}, true);
            const cid = inviteChannel(app) orelse return app.setNotice("o servidor não tem canal de texto para o convite", .{}, true);
            var w: std.ArrayList(u8) = .empty;
            w.append(a, '{') catch return;
            if (spec.uses > 0) w.appendSlice(a, std.fmt.allocPrint(a, "\"max_uses\":{d}", .{spec.uses}) catch return) catch return;
            if (spec.secs > 0) {
                var ib: [40]u8 = undefined;
                const iso = perms.formatIso(&ib, sys.nowMs() + @as(i64, @intCast(spec.secs)) * 1000) catch return;
                w.appendSlice(a, std.fmt.allocPrint(a, "{s}\"expires\":\"{s}\"", .{ if (spec.uses > 0) "," else "", iso }) catch return) catch return;
            }
            w.append(a, '}') catch return;
            manage(app, .create_invite, cid, w.items, "");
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

/// Modo membro: dá/tira o cargo da linha.
fn toggleMemberRole(app: *App) void {
    const s = &app.sset;
    const uid = s.member() orelse return;
    const r = roleAt(app, s.sel) orelse return;
    if (!canEditRole(app, r)) return app.setNotice("só dá para atribuir cargos abaixo do seu", .{}, true);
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

/// Depois de mover: acha a linha do id seguido e põe a seleção nela.
fn applyFollow(app: *App) void {
    const s = &app.sset;
    if (s.follow_len == 0 or s.perms_mode or s.chan_mode) return;
    const id = s.follow_buf[0..s.follow_len];
    const a = app.fa();
    switch (s.tab) {
        .channels => {
            const sv = app.store.server(s.server()) orelse return;
            for (chanRows(app, a), 0..) |r, i| {
                const rid = switch (r) {
                    .chan => |x| x,
                    .cat => |ci| sv.categories[ci].id,
                };
                if (std.mem.eql(u8, rid, id)) s.sel = i;
            }
        },
        .roles => for (roleList(app, a), 0..) |r, i| {
            if (std.mem.eql(u8, r.id, id)) s.sel = i + 1;
        },
        else => {},
    }
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const s = &app.sset;
    const sv = app.store.server(s.server()) orelse return app.closeOverlay();
    applyFollow(app);
    const title = if (s.member()) |uid|
        i18n.allocPrint(a, "cargos de {s} · {s}", .{ app.store.displayName(uid, sv._id), sv.name[0..@min(sv.name.len, 30)] }) catch i18n.tr("cargos")
    else
        i18n.allocPrint(a, "configurações · {s}", .{sv.name[0..@min(sv.name.len, 40)]}) catch "configurações";
    const inner = views.overlayBox(app, @min(96, g.w - 4), @min(32, g.h - 4), title);
    const dim = t.get(.tertiary_foreground);
    g.cursor = null;
    // abas (só as permitidas)
    var x = inner.x;
    var tab_y = inner.y;
    for (std.enums.values(Tab)) |tab| {
        if (!allowed(app, tab)) continue;
        const name = switch (tab) {
            .overview => i18n.tr(" Visão geral "),
            .channels => i18n.tr(" Canais "),
            .roles => i18n.tr(" Cargos "),
            .members => i18n.tr(" Membros "),
            .emojis => i18n.tr(" Emojis "),
            .invites => i18n.tr(" Convites "),
            .bans => i18n.tr(" Banimentos "),
            .audit => i18n.tr(" Auditoria "),
        };
        const on = tab == s.tab;
        // janela estreita: as abas continuam na linha de baixo (nenhuma cortada)
        if (x > inner.x and x + @as(i32, @intCast(width.strWidth(name))) > inner.x + inner.w) {
            x = inner.x;
            tab_y += 1;
        }
        const tw = g.text(x, tab_y, name, .{ .fg = if (on) t.get(.background) else t.get(.secondary_foreground), .bg = if (on) t.get(.accent) else t.get(.block), .style = .{ .bold = on } });
        app.addHit(.{ .x = x, .y = tab_y, .w = tw, .h = 1 }, .{ .server_tab = @backingInt(tab) });
        x += tw + 1;
    }
    var y = tab_y + 2;
    const acts = actions(app);
    const act_rows = views.actRows(inner.w, acts);
    const body_h = inner.h - 3 - act_rows - (tab_y - inner.y);
    if (s.tab == .overview) {
        drawOverview(app, inner, sv, &y);
    } else {
        const n = rows(app);
        var head_rows: i32 = 0;
        if (s.perms_mode) {
            const cx = permCtx(app);
            const where = if (s.cat_mode) i18n.allocPrint(a, " na categoria {s}", .{catTitle(app)}) catch "" else if (s.chan_mode) i18n.allocPrint(a, " no canal #{s}", .{chanName(app, s.chan())}) catch "" else "";
            _ = g.text(inner.x, y, i18n.allocPrint(a, "Permissões de {s}{s}{s}", .{ cx.name, where, if (!s.dirty) "" else if (s.cat_mode) i18n.tr("  — não guardado") else i18n.tr("  — não salvo") }) catch "", .{ .fg = if (s.dirty) t.get(.warning) else t.get(.accent), .style = .{ .bold = true }, .max = inner.w });
            head_rows = 1;
        } else if (s.hook_mode) {
            _ = g.text(inner.x, y, i18n.allocPrint(a, "Webhooks do canal #{s}{s}", .{ chanName(app, s.chan()), if (s.chan_loading) i18n.tr("  (carregando…)") else "" }) catch "", .{ .fg = t.get(.accent), .style = .{ .bold = true }, .max = inner.w });
            head_rows = 1;
        } else if (s.move_mode) {
            _ = g.text(inner.x, y, i18n.allocPrint(a, "Mover #{s} para…", .{chanName(app, s.chan())}) catch "", .{ .fg = t.get(.accent), .style = .{ .bold = true }, .max = inner.w });
            head_rows = 1;
        } else if (s.cat_mode) {
            const nch = catChannels(app, a).len;
            _ = g.text(inner.x, y, i18n.allocPrint(a, "Configuração própria da categoria {s} · {d} canal(is){s}", .{ catTitle(app), nch, if (s.cat_dirty) i18n.tr("  — mudou, falta aplicar") else "" }) catch "", .{ .fg = if (s.cat_dirty) t.get(.warning) else t.get(.accent), .style = .{ .bold = true }, .max = inner.w });
            const yes_no = struct {
                fn f(v: ?bool) []const u8 {
                    return if (v) |b| (if (b) i18n.tr("marcar todos") else i18n.tr("desmarcar todos")) else i18n.tr("não mexer");
                }
            }.f;
            const slow = if (s.cat_slow) |secs| (i18n.allocPrint(a, "{d} s em todos", .{secs}) catch "") else i18n.tr("não mexer");
            _ = g.text(inner.x, y + 1, i18n.allocPrint(a, "maduro: {s} · modo lento: {s}", .{ yes_no(s.cat_nsfw), slow }) catch "", .{ .fg = t.get(.foreground), .max = inner.w });
            _ = g.text(inner.x, y + 2, i18n.tr("fica guardada neste toca; canal que entrar na categoria a recebe sozinho"), .{ .fg = dim, .max = inner.w });
            head_rows = 3;
        } else if (s.chan_mode) {
            _ = g.text(inner.x, y, i18n.allocPrint(a, "Regras do canal #{s} por cargo{s}", .{ chanName(app, s.chan()), if (s.chan_loading) i18n.tr("  (carregando…)") else "" }) catch "", .{ .fg = t.get(.accent), .style = .{ .bold = true }, .max = inner.w });
            head_rows = 1;
        } else if (s.tab == .members or s.tab == .bans or s.tab == .audit) {
            const count = if (s.tab == .members) blk: {
                const ml = memberList(app, a);
                break :blk std.fmt.allocPrint(a, "{d} / {d}", .{ ml.rows.len, ml.total }) catch "";
            } else if (s.tab == .audit)
                std.fmt.allocPrint(a, "{d} / {d}{s}", .{ n, s.audit.items.len, if (s.audit_more) i18n.tr("+ (m carrega mais antigas)") else "" }) catch ""
            else
                std.fmt.allocPrint(a, "{d} / {d}", .{ n, s.bans.len }) catch "";
            var hx = inner.x + g.text(inner.x, y, count, .{ .fg = t.get(.accent), .style = .{ .bold = true } }) + 2;
            if (s.filter_len > 0) hx += g.text(hx, y, i18n.allocPrint(a, "busca: {s}", .{s.filter()}) catch "", .{ .fg = t.get(.foreground), .max = 40 }) + 2;
            if (s.role_filter_len > 0) for (sv.roles) |r| if (std.mem.eql(u8, r.id, s.roleFilter())) {
                _ = g.text(hx, y, i18n.allocPrint(a, "cargo: {s}", .{r.name}) catch "", .{ .fg = t.get(.foreground), .max = 40 });
            };
            head_rows = 1;
        }
        y += head_rows;
        if (s.loading and n == 0) {
            _ = g.text(inner.x, y, i18n.tr("carregando…"), .{ .fg = dim, .style = .{ .italic = true } });
        } else if (n == 0 and s.hook_mode) {
            if (!s.chan_loading) _ = g.text(inner.x, y, i18n.tr("nenhum webhook neste canal — n cria um"), .{ .fg = dim, .style = .{ .italic = true } });
        } else if (n == 0) {
            _ = g.text(inner.x, y, switch (s.tab) {
                .audit => i18n.tr("nada no registro (ele guarda 30 dias)"),
                .bans => if (s.filter_len > 0) i18n.tr("nenhum banimento com essa busca") else i18n.tr("ninguém banido"),
                .invites => i18n.tr("nenhum convite — n cria um"),
                .emojis => i18n.tr("nenhum emoji — n envia um (PNG/GIF até 500 KB)"),
                .members => i18n.tr("nenhum membro com esse filtro"),
                else => i18n.tr("vazio"),
            }, .{ .fg = dim, .style = .{ .italic = true } });
        }
        const cur_sel = if (s.perms_mode) s.perm_sel else if (s.hook_mode) s.hook_sel else if (s.move_mode) s.move_sel else if (s.chan_mode) s.chan_sel else s.sel;
        const vis: usize = @intCast(@max(1, body_h - 1 - head_rows));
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
    _ = views.drawActs(app, .{ .x = inner.x, .y = inner.y + inner.h - act_rows, .w = inner.w, .h = act_rows }, acts);
}

/// Clique numa aba.
pub fn clickTab(app: *App, t: u8) void {
    const s = &app.sset;
    if (t >= tab_count or s.member() != null) return;
    const tab: Tab = @fromBackingInt(t);
    if (!allowed(app, tab)) return;
    if (s.perms_mode and s.dirty) return app.setNotice("salve (s) ou descarte (Esc) as permissões antes de trocar de aba", .{}, true);
    setTab(app, tab);
}

/// Botões do rodapé: tudo que dá para fazer agora, e só o que eu posso fazer.
/// Cada um vale a tecla que mostra (clicar = apertar).
fn actions(app: *App) []const views.Act {
    const s = &app.sset;
    const p = myPerms(app);
    const A = views.Act;
    const ch = views.actCh;
    const key = views.actKey;
    var l: std.ArrayList(A) = .empty;
    const a = app.fa();
    const add = struct {
        fn f(list: *std.ArrayList(A), al: std.mem.Allocator, items: []const A) void {
            list.appendSlice(al, items) catch {};
        }
    }.f;
    const enter = c.SDLK_RETURN;
    if (s.perms_mode) {
        if (s.armed) {
            add(&l, a, &.{ .{ .k = "Esc", .label = i18n.tr("de novo: DESCARTA as mudanças"), .press = .{ .code = c.SDLK_ESCAPE }, .danger = true }, ch('s', i18n.tr("salva")) });
            return l.items;
        }
        add(&l, a, &.{ views.act_nav, key(c.SDLK_SPACE, i18n.tr("Espaço"), if (permCtx(app).tri) i18n.tr("herda → permite → nega") else i18n.tr("liga/desliga")) });
        if (permCtx(app).tri) add(&l, a, &.{ch('-', i18n.tr("nega"))});
        add(&l, a, &.{ ch('s', if (s.cat_mode) i18n.tr("guarda na categoria (os canais só mudam ao aplicar)") else i18n.tr("salva")), views.act_esc_back });
        return l.items;
    }
    if (s.cat_mode and s.chan_mode and !s.perms_mode) {
        const n_ch = catChannels(app, a).len;
        if (s.esc_armed) {
            add(&l, a, &.{ .{ .k = "Esc", .label = i18n.tr("de novo: DESCARTA a configuração"), .press = .{ .code = c.SDLK_ESCAPE }, .danger = true }, ch('a', i18n.tr("aplica")) });
            return l.items;
        }
        add(&l, a, &.{ views.act_nav, key(enter, "Enter", i18n.tr("edita a regra desse cargo")), ch('m', i18n.tr("maduro")), ch('t', i18n.tr("modo lento")), .{ .k = "a", .label = i18n.allocPrint(a, "aplica a todos os {d} canais", .{n_ch}) catch i18n.tr("aplica"), .press = .{ .char = 'a' } }, views.act_esc_back });
        return l.items;
    }
    if (s.armed) {
        const again: A = if (!s.hook_mode and s.tab == .invites)
            .{ .k = "Enter", .label = i18n.tr("de novo: REVOGA o convite"), .press = .{ .code = enter }, .danger = true }
        else if (!s.hook_mode and s.tab == .bans)
            .{ .k = "Enter", .label = i18n.tr("de novo: DESBANE"), .press = .{ .code = enter }, .danger = true }
        else
            .{ .k = "x", .label = i18n.tr("de novo: APAGA"), .press = .{ .char = 'x' }, .danger = true };
        add(&l, a, &.{ again, views.act_esc_cancel });
        return l.items;
    }
    if (s.move_mode) {
        add(&l, a, &.{ views.act_nav, key(enter, "Enter", i18n.tr("move o canal para a categoria escolhida")), views.act_esc_cancel });
        return l.items;
    }
    if (s.hook_mode) {
        add(&l, a, &.{ views.act_nav, ch('n', i18n.tr("novo (copia a URL)")), ch('c', i18n.tr("copia a URL")), key(enter, "Enter", i18n.tr("renomeia")), ch('x', i18n.tr("apaga")), views.act_esc_back });
        return l.items;
    }
    if (s.chan_mode) {
        add(&l, a, &.{ views.act_nav, key(enter, "Enter", i18n.tr("edita as regras desse cargo no canal")), views.act_esc_back });
        return l.items;
    }
    if (s.member() != null) {
        add(&l, a, &.{ views.act_nav, key(c.SDLK_SPACE, i18n.tr("Espaço"), i18n.tr("dá/tira o cargo")), views.act_esc_close });
        return l.items;
    }
    add(&l, a, &.{ key(c.SDLK_LEFT, "←", ""), key(c.SDLK_RIGHT, "→", i18n.tr("aba")) });
    if (s.tab != .overview) add(&l, a, &.{views.act_nav});
    switch (s.tab) {
        .overview => {
            if (perms.has(p, .manage_server)) add(&l, a, &.{ ch('n', i18n.tr("nome")), ch('d', i18n.tr("descrição")), ch('i', i18n.tr("ícone")), ch('b', i18n.tr("banner")) });
            if (isOwner(app)) add(&l, a, &.{.{ .k = "X", .label = i18n.tr("apaga o servidor"), .press = .{ .char = 'X' }, .danger = true }});
        },
        .channels => {
            const can = perms.has(p, .manage_channel);
            if (can) add(&l, a, &.{ key(enter, "Enter", i18n.tr("renomeia")), ch('d', i18n.tr("descrição")), ch('K', i18n.tr("sobe")), ch('J', i18n.tr("desce")) });
            if (can) add(&l, a, &.{ch('g', i18n.tr("move para uma categoria"))});
            if (perms.has(p, .manage_permissions)) add(&l, a, &.{ch('p', if (catAt(app, s.sel) != null) i18n.tr("configuração da categoria") else i18n.tr("regras por cargo"))});
            if (perms.has(p, .manage_webhooks)) add(&l, a, &.{ch('w', i18n.tr("webhooks"))});
            if (can) add(&l, a, &.{ ch('m', i18n.tr("maduro")), ch('t', i18n.tr("modo lento")), ch('n', i18n.tr("novo canal de texto")), ch('v', i18n.tr("novo canal de voz")), ch('c', i18n.tr("nova categoria")), ch('x', i18n.tr("apaga")) });
        },
        .roles => {
            const can = perms.has(p, .manage_role);
            if (can) add(&l, a, &.{ key(enter, "Enter", i18n.tr("renomeia")), ch('c', i18n.tr("cor")), ch('h', i18n.tr("destaque na lista")) });
            if (perms.has(p, .manage_permissions)) add(&l, a, &.{ch('p', i18n.tr("permissões"))});
            if (can) add(&l, a, &.{ ch('K', i18n.tr("sobe")), ch('J', i18n.tr("desce")), ch('n', i18n.tr("novo cargo")), ch('x', i18n.tr("apaga")) });
        },
        .members => {
            if (perms.has(p, .assign_roles)) add(&l, a, &.{key(enter, "Enter", i18n.tr("cargos"))});
            add(&l, a, &.{ ch('/', i18n.tr("busca")), ch('f', i18n.tr("filtra por cargo")), ch('a', i18n.tr("apelido")) });
            if (perms.has(p, .kick_members)) add(&l, a, &.{ch('k', i18n.tr("expulsa"))});
            if (perms.has(p, .ban_members)) add(&l, a, &.{ch('b', i18n.tr("bane"))});
            if (perms.has(p, .timeout_members)) add(&l, a, &.{ch('t', i18n.tr("castigo"))});
            if (isOwner(app)) add(&l, a, &.{.{ .k = "o", .label = i18n.tr("passa a posse"), .press = .{ .char = 'o' }, .danger = true }});
        },
        .emojis => add(&l, a, &.{ key(enter, "Enter", i18n.tr("renomeia")), ch('n', i18n.tr("envia um arquivo")), ch('x', i18n.tr("apaga")) }),
        .invites => add(&l, a, &.{ ch('n', i18n.tr("novo convite")), key(enter, "Enter", i18n.tr("revoga")), ch('c', i18n.tr("copia o link")) }),
        .bans => add(&l, a, &.{ ch('/', i18n.tr("busca")), key(enter, "Enter", i18n.tr("desbane")) }),
        .audit => {
            add(&l, a, &.{ ch('/', i18n.tr("busca")), ch('r', i18n.tr("recarrega")) });
            if (s.audit_more) add(&l, a, &.{ch('m', i18n.tr("mais antigas"))});
        },
    }
    add(&l, a, &.{if (s.filter_len > 0 or s.role_filter_len > 0) A{ .k = "Esc", .label = i18n.tr("limpa o filtro"), .press = .{ .code = c.SDLK_ESCAPE } } else views.act_esc_close});
    return l.items;
}

fn chanName(app: *App, id: []const u8) []const u8 {
    const ch = app.store.channels.get(id) orelse return "?";
    return app.store.channelName(ch);
}

fn drawOverview(app: *App, inner: Rect, sv: *model.StoredServer, y: *i32) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const dim = t.get(.tertiary_foreground);
    const fg = t.get(.foreground);
    const owner = app.store.displayName(sv.owner, sv._id);
    const lines = [_][2][]const u8{
        .{ i18n.tr("Nome"), sv.name },
        .{ i18n.tr("Dono"), owner },
        .{ i18n.tr("Membros"), std.fmt.allocPrint(a, "~{d}", .{sv.approximate_member_count}) catch "" },
        .{ i18n.tr("Canais"), i18n.allocPrint(a, "{d} em {d} categoria(s)", .{ sv.channels.len, sv.categories.len }) catch "" },
        .{ i18n.tr("Cargos"), std.fmt.allocPrint(a, "{d}", .{sv.roles.len}) catch "" },
        .{ "ID", sv._id },
    };
    for (lines) |ln| {
        _ = g.text(inner.x, y.*, ln[0], .{ .fg = dim, .style = .{ .bold = true } });
        _ = g.text(inner.x + 12, y.*, ln[1], .{ .fg = fg, .max = inner.w - 12 });
        y.* += 1;
    }
    y.* += 1;
    _ = g.text(inner.x, y.*, i18n.tr("Descrição"), .{ .fg = dim, .style = .{ .bold = true } });
    y.* += 1;
    const d = sv.description orelse i18n.tr("(sem descrição)");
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
                return if (b) i18n.tr("sim") else i18n.tr("não");
            }
        }.f;
        const mine = if (isOwner(app)) i18n.tr("Você é o dono: pode tudo.") else i18n.allocPrint(a, "Você pode: gerenciar {s} · canais {s} · cargos {s} · emojis {s} · expulsar {s} · banir {s}", .{
            yes(perms.has(p, .manage_server)), yes(perms.has(p, .manage_channel)), yes(perms.has(p, .manage_role)), yes(perms.has(p, .manage_customisation)), yes(perms.has(p, .kick_members)), yes(perms.has(p, .ban_members)),
        }) catch "";
        _ = g.text(inner.x, y.*, mine, .{ .fg = dim, .max = inner.w });
    }
}

fn popcount(v: u64) u32 {
    return @popCount(v);
}

fn drawRow(app: *App, inner: Rect, sv: *model.StoredServer, i: usize, y: i32, sel: bool, rbg: ?Color) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const s = &app.sset;
    const dim = t.get(.tertiary_foreground);
    const fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground);
    const st: Style = .{ .bold = sel };
    if (s.perms_mode) {
        const pr = permRows(app);
        if (i >= pr.len) return;
        const pm = perm_list[pr[i]];
        const m: u64 = @as(u64, 1) << pm.bit;
        const cx = permCtx(app);
        const locked = !cx.editable or (!isOwner(app) and myPerms(app) & m == 0);
        const mark: []const u8, const col = if (cx.tri)
            (if (s.draft_a & m != 0) .{ i18n.tr("[permite]"), t.get(.success) } else if (s.draft_d & m != 0) .{ i18n.tr("[nega]   "), t.get(.@"error") } else .{ i18n.tr("[herda]  "), dim })
        else if (s.draft_a & m != 0) .{ i18n.tr("[sim]    "), t.get(.success) } else .{ i18n.tr("[não]    "), dim };
        _ = g.text(inner.x + 1, y, mark, .{ .fg = col, .bg = rbg });
        _ = g.text(inner.x + 12, y, i18n.dyn(pm.name), .{ .fg = if (locked) dim else fg, .bg = rbg, .style = st, .max = inner.w - 24 });
        if (locked) _ = g.textRight(inner.x + inner.w - 1, y, i18n.tr("travada"), .{ .fg = dim, .bg = rbg, .style = .{ .italic = true } });
        return;
    }
    if (s.hook_mode) {
        if (i >= s.hooks.len) return;
        const h = s.hooks[i];
        _ = g.text(inner.x + 1, y, h.name, .{ .fg = fg, .bg = rbg, .style = st, .max = 40 });
        _ = g.textRight(inner.x + inner.w - 1, y, i18n.allocPrint(a, "criado por {s}", .{app.store.displayName(h.creator, sv._id)}) catch "", .{ .fg = dim, .bg = rbg, .max = 44 });
        return;
    }
    if (s.move_mode) {
        const here = catOfChannel(app, s.chan());
        const is_cur = if (i == 0) here == null else (here != null and here.? == i - 1);
        const name = if (i == 0) i18n.tr("(sem categoria)") else if (i - 1 < sv.categories.len) sv.categories[i - 1].title else return;
        _ = g.text(inner.x + 1, y, name, .{ .fg = if (i == 0) dim else fg, .bg = rbg, .style = st, .max = inner.w - 20 });
        if (is_cur) _ = g.textRight(inner.x + inner.w - 1, y, i18n.tr("está aqui"), .{ .fg = t.get(.success), .bg = rbg });
        return;
    }
    if (s.chan_mode) {
        const l = roleList(app, a);
        const name: []const u8, const o: model.Override, const colour: ?[]const u8 = if (i == 0)
            .{ "@everyone", s.chan_default, null }
        else if (i - 1 < l.len)
            .{ l[i - 1].name, chanOverride(app, l[i - 1].id), l[i - 1].colour }
        else
            return;
        const paint = views.parsePaint(colour) orelse views.Paint{ .solid = fg };
        _ = views.drawPainted(g, inner.x + 1, y, name, paint, .{ .fg = fg, .bg = rbg, .style = st, .max = 34 });
        const has = o.a != 0 or o.d != 0;
        const info = if (has) i18n.allocPrint(a, "permite {d} · nega {d}", .{ popcount(o.a), popcount(o.d) }) catch "" else i18n.tr("sem regra");
        _ = g.textRight(inner.x + inner.w - 1, y, info, .{ .fg = if (has) t.get(.foreground) else dim, .bg = rbg });
        return;
    }
    switch (s.tab) {
        .overview => {},
        .channels => {
            const rs = chanRows(app, a);
            if (i >= rs.len) return;
            switch (rs[i]) {
                .cat => |ci| {
                    const cat = sv.categories[ci];
                    _ = g.text(inner.x + 1, y, std.fmt.allocPrint(a, "▾ {s}", .{cat.title}) catch "", .{ .fg = t.get(.accent), .bg = rbg, .style = .{ .bold = true }, .max = inner.w - 16 });
                    _ = g.textRight(inner.x + inner.w - 1, y, i18n.allocPrint(a, "{d} canal(is)", .{cat.channels.len}) catch "", .{ .fg = dim, .bg = rbg });
                },
                .chan => |cid| {
                    const ch = app.store.channels.get(cid) orelse return;
                    const glyph = if (ch.kind() == .voice) t.glyph(.channel_voice) else t.glyph(.channel_text);
                    const line = std.fmt.allocPrint(a, "{s} {s}", .{ glyph, app.store.channelName(ch) }) catch "";
                    const nx = g.text(inner.x + 3, y, line, .{ .fg = fg, .bg = rbg, .style = st, .max = 34 });
                    var dx = inner.x + 5 + @max(nx, 30);
                    if (ch.nsfw orelse false) dx += g.text(dx, y, i18n.tr("maduro"), .{ .fg = t.get(.warning), .bg = rbg }) + 1;
                    if (ch.description) |d| _ = g.text(dx, y, d, .{ .fg = dim, .bg = rbg, .max = inner.x + inner.w - dx });
                },
            }
        },
        .roles => {
            const r = roleAt(app, i) orelse {
                _ = g.text(inner.x + 1, y, i18n.tr("@everyone (permissões padrão)"), .{ .fg = fg, .bg = rbg, .style = st });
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
            const info = std.fmt.allocPrint(a, "{s}{s}{s}", .{ if (!canEditRole(app, r)) i18n.tr("travado (acima de você) · ") else "", if (r.hoist) i18n.tr("destacado · ") else "", r.colour orelse i18n.tr("sem cor") }) catch "";
            _ = g.textRight(inner.x + inner.w - 1, y, info, .{ .fg = dim, .bg = rbg, .max = 50 });
        },
        .members => {
            const ml = memberList(app, a).rows;
            if (i >= ml.len) return;
            const uid = ml[i].id;
            const paint = views.parsePaint(app.store.roleColour(uid, sv._id)) orelse views.Paint{ .solid = fg };
            const nx = views.drawPainted(g, inner.x + 1, y, ml[i].name, paint, .{ .fg = fg, .bg = rbg, .style = st, .max = 28 });
            var dx = inner.x + 2 + @max(nx, 20);
            if (app.store.users.get(uid)) |u| dx += g.text(dx, y, std.fmt.allocPrint(a, "@{s}#{s}{s}", .{ u.username, u.discriminator, if (u.bot != null) " [bot]" else "" }) catch "", .{ .fg = dim, .bg = rbg, .max = 28 }) + 2;
            var info: std.ArrayList(u8) = .empty;
            if (std.mem.eql(u8, uid, sv.owner)) info.appendSlice(a, i18n.tr("dono")) catch {};
            if (app.store.member(sv._id, uid)) |m| {
                if (perms.timedOut(m, sys.nowMs())) info.appendSlice(a, if (info.items.len > 0) i18n.tr(" · de castigo") else i18n.tr("de castigo")) catch {};
                for (app.store.memberRoles(a, uid, sv._id)) |r| {
                    if (info.items.len > 0) info.appendSlice(a, " · ") catch {};
                    info.appendSlice(a, r.name) catch {};
                }
            }
            _ = g.textRight(inner.x + inner.w - 1, y, info.items, .{ .fg = dim, .bg = rbg, .max = inner.x + inner.w - 1 - dx });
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
            const uses = if (iv.max_uses > 0) i18n.allocPrint(a, "{d}/{d} usos", .{ iv.uses, iv.max_uses }) catch "" else i18n.allocPrint(a, "{d} uso(s)", .{iv.uses}) catch "";
            const exp = if (iv.expires.len >= 16) i18n.allocPrint(a, " · expira {s} {s} UTC", .{ iv.expires[0..10], iv.expires[11..16] }) catch "" else i18n.tr(" · não expira");
            _ = g.text(inner.x + 1, y, i18n.allocPrint(a, "{s}  por {s} · #{s} · {s}{s}", .{ iv.code, who, chanName(app, iv.channel), uses, exp }) catch "", .{ .fg = fg, .bg = rbg, .style = st, .max = inner.w - 1 });
        },
        .audit => {
            const idx = auditRows(app, a);
            if (i >= idx.len) return;
            const it = s.audit.items[idx[i]];
            var tb: [24]u8 = undefined;
            var x = inner.x + 1;
            x += g.text(x, y, views.fmtTime(app, &tb, it.id), .{ .fg = dim, .bg = rbg, .max = 12 }) + 1;
            x = @max(x, inner.x + 13);
            x += g.text(x, y, it.actor, .{ .fg = t.get(.accent), .bg = rbg, .style = st, .max = 20 }) + 1;
            x += g.text(x, y, it.text, .{ .fg = fg, .bg = rbg, .max = inner.x + inner.w - 1 - x });
            if (it.reason.len > 0 and x + 6 < inner.x + inner.w) _ = g.text(x, y, std.fmt.allocPrint(a, " — {s}", .{it.reason}) catch "", .{ .fg = dim, .bg = rbg, .style = .{ .italic = true }, .max = inner.x + inner.w - 1 - x });
        },
        .bans => {
            const idx = banRows(app, a);
            if (i >= idx.len) return;
            const b = s.bans[idx[i]];
            _ = g.text(inner.x + 1, y, std.fmt.allocPrint(a, "{s}  {s}", .{ b.name, if (b.reason.len > 0) b.reason else i18n.tr("(sem motivo)") }) catch "", .{ .fg = fg, .bg = rbg, .style = st, .max = inner.w - 1 });
        },
    }
}

/// Esc: sai de um nível (rascunho, regras do canal, arma, busca). false = fechar.
pub fn back(app: *App) bool {
    const s = &app.sset;
    if (s.perms_mode) {
        if (s.dirty and !s.armed) {
            s.armed = true;
            return true;
        }
        s.perms_mode = false;
        s.dirty = false;
        s.armed = false;
        return true;
    }
    if (s.armed) {
        s.armed = false;
        return true;
    }
    if (s.hook_mode) {
        s.hook_mode = false;
        return true;
    }
    if (s.move_mode) {
        s.move_mode = false;
        return true;
    }
    if (s.chan_mode) {
        // configuração da categoria mexida e não aplicada: o 2º Esc descarta
        if (s.cat_mode and s.cat_dirty and !s.esc_armed) {
            s.esc_armed = true;
            return true;
        }
        s.chan_mode = false;
        s.cat_mode = false;
        s.cat_dirty = false;
        s.esc_armed = false;
        return true;
    }
    if (s.filter_len > 0 or s.role_filter_len > 0) {
        s.filter_len = 0;
        s.role_filter_len = 0;
        s.sel = 0;
        return true;
    }
    return false;
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const s = &app.sset;
    const n = rows(app);
    const enter = key == c.SDLK_RETURN or key == c.SDLK_KP_ENTER;
    if (s.perms_mode) {
        switch (key) {
            c.SDLK_UP => s.perm_sel -|= 1,
            c.SDLK_DOWN => {
                if (s.perm_sel + 1 < n) s.perm_sel += 1;
            },
            c.SDLK_SPACE => changePerm(app, false),
            else => if (enter) changePerm(app, false),
        }
        return;
    }
    if (s.hook_mode) {
        switch (key) {
            c.SDLK_UP => {
                s.hook_sel -|= 1;
                s.armed = false;
            },
            c.SDLK_DOWN => {
                if (s.hook_sel + 1 < n) s.hook_sel += 1;
                s.armed = false;
            },
            else => if (enter and s.hook_sel < s.hooks.len) {
                setTarget(s, s.hooks[s.hook_sel].id);
                ask(app, .webhook_name, i18n.tr("Nome do webhook"), s.hooks[s.hook_sel].name);
            },
        }
        return;
    }
    if (s.move_mode) {
        switch (key) {
            c.SDLK_UP => s.move_sel -|= 1,
            c.SDLK_DOWN => {
                if (s.move_sel + 1 < n) s.move_sel += 1;
            },
            else => if (enter) moveToCategory(app),
        }
        return;
    }
    if (s.chan_mode) {
        // só a navegação desarma (a tecla A chega aqui antes de virar texto)
        if (key == c.SDLK_UP or key == c.SDLK_DOWN) {
            s.armed = false;
            s.esc_armed = false;
        }
        switch (key) {
            c.SDLK_UP => s.chan_sel -|= 1,
            c.SDLK_DOWN => {
                if (s.chan_sel + 1 < n) s.chan_sel += 1;
            },
            else => if (enter and !s.chan_loading) enterPerms(app),
        }
        return;
    }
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
            s.follow_len = 0;
        },
        c.SDLK_DOWN => {
            if (s.sel + 1 < n) s.sel += 1;
            s.armed = false;
            s.follow_len = 0;
        },
        c.SDLK_SPACE => if (s.member() != null) toggleMemberRole(app),
        c.SDLK_RETURN, c.SDLK_KP_ENTER => if (n > 0 and s.sel < n) {
            if (s.member() != null) return toggleMemberRole(app);
            switch (s.tab) {
                .channels => if (chanAt(app, s.sel)) |cid| {
                    setTarget(s, cid);
                    ask(app, .channel_name, i18n.tr("Nome do canal"), chanName(app, cid));
                } else if (catAt(app, s.sel)) |ci| {
                    const sv = app.store.server(s.server()) orelse return;
                    setTarget(s, sv.categories[ci].id);
                    ask(app, .category_name, i18n.tr("Nome da categoria"), sv.categories[ci].title);
                },
                .roles => if (roleAt(app, s.sel)) |r| {
                    if (!canEditRole(app, r)) return app.setNotice("cargo igual ou acima do seu: só leitura", .{}, true);
                    setTarget(s, r.id);
                    ask(app, .role_name, i18n.tr("Nome do cargo"), r.name);
                },
                .members => {
                    const ml = memberList(app, app.fa()).rows;
                    if (s.sel >= ml.len) return;
                    if (!perms.has(myPerms(app), .assign_roles)) return app.setNotice("precisa de \"Atribuir cargos\"", .{}, true);
                    var ub: [32]u8 = undefined;
                    const uid = ml[s.sel].id;
                    if (uid.len > ub.len) return;
                    @memcpy(ub[0..uid.len], uid);
                    var sb: [32]u8 = undefined;
                    const sid = s.server();
                    @memcpy(sb[0..sid.len], sid);
                    openMemberRoles(app, sb[0..sid.len], ub[0..uid.len]);
                },
                .emojis => {
                    setTarget(s, s.emojis[s.sel].id);
                    ask(app, .emoji_name, i18n.tr("Nome do emoji (a-z, 0-9, _)"), s.emojis[s.sel].name);
                },
                .bans, .invites => {
                    if (!s.armed) {
                        s.armed = true;
                        return;
                    }
                    s.armed = false;
                    if (s.tab == .bans) {
                        const idx = banRows(app, app.fa());
                        if (s.sel < idx.len) request(app, .unban, s.bans[idx[s.sel]].user);
                    } else request(app, .revoke_invite, s.invites[s.sel].code);
                },
                .overview, .audit => {},
            }
        },
        else => {},
    }
}

/// Tecla de ação que pede a mesma tecla duas vezes. true = pode executar.
fn confirmed(s: *State) bool {
    if (!s.armed) {
        s.armed = true;
        return false;
    }
    s.armed = false;
    return true;
}

fn memberAction(app: *App, ch: u8) void {
    const s = &app.sset;
    const p = myPerms(app);
    if (ch == '/') return ask(app, .filter, i18n.tr("Buscar membro (nome ou usuário; vazio limpa)"), s.filter());
    if (ch == 'f') {
        // passa pelos cargos: nenhum → 1º → 2º → … → nenhum
        const l = roleList(app, app.fa());
        var next: usize = 0;
        if (s.role_filter_len > 0) for (l, 0..) |r, i| if (std.mem.eql(u8, r.id, s.roleFilter())) {
            next = i + 1;
        };
        if (next < l.len) put(&s.role_filter_buf, &s.role_filter_len, l[next].id) else s.role_filter_len = 0;
        s.sel = 0;
        return;
    }
    const ml = memberList(app, app.fa()).rows;
    if (s.sel >= ml.len) return;
    var ub: [32]u8 = undefined;
    if (ml[s.sel].id.len > ub.len) return;
    const uid = ub[0..ml[s.sel].id.len];
    @memcpy(uid, ml[s.sel].id);
    var sb: [32]u8 = undefined;
    const sid = sb[0..s.server_len];
    @memcpy(sid, s.server());
    const is_self = std.mem.eql(u8, uid, app.store.self_id);
    switch (ch) {
        'a' => {
            if (!(if (is_self) perms.has(p, .change_nickname) else perms.has(p, .manage_nicknames) and canActOn(app, uid))) return app.setNotice("você não pode mudar o apelido dessa pessoa", .{}, true);
            setTarget(s, uid);
            const cur = if (app.store.member(sid, uid)) |m| m.nickname orelse "" else "";
            ask(app, .member_nick, i18n.tr("Apelido no servidor (vazio tira)"), cur);
        },
        'k', 'b', 't' => {
            const need: perms.Perm = if (ch == 'k') .kick_members else if (ch == 'b') .ban_members else .timeout_members;
            if (!perms.has(p, need) or !canActOn(app, uid)) return app.setNotice("você não pode fazer isso com essa pessoa (cargo igual/acima do seu, dono ou você)", .{}, true);
            const timed = if (app.store.member(sid, uid)) |m| perms.timedOut(m, sys.nowMs()) else false;
            moderation.open(app, if (ch == 'k') .kick else if (ch == 'b') .ban else if (timed) .untimeout else .timeout, sid, uid);
        },
        'o' => {
            if (!isOwner(app)) return;
            if (is_self) return;
            if (app.store.users.get(uid)) |u| if (u.bot != null) return app.setNotice("não dá para passar a posse a um bot", .{}, true);
            setTarget(s, uid);
            const name = app.store.displayName(uid, sid);
            askPassword(app, .transfer_owner, "PASSAR A POSSE para {s} (sem volta): senha ou código 2FA", .{name[0..@min(name.len, 24)]});
        },
        else => {},
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    const s = &app.sset;
    if (txt.len != 1) return;
    const ch = txt[0];
    if (s.perms_mode) {
        switch (ch) {
            '-' => if (permCtx(app).tri) changePerm(app, true),
            's' => savePerms(app),
            else => {},
        }
        return;
    }
    if (s.hook_mode) {
        switch (ch) {
            'n' => ask(app, .webhook_new, i18n.tr("Nome do novo webhook (a URL vai para a área de transferência)"), ""),
            'c' => if (s.hook_sel < s.hooks.len) manage(app, .webhook_copy, s.chan(), "", s.hooks[s.hook_sel].id),
            'x' => if (s.hook_sel < s.hooks.len and confirmed(s)) manage(app, .webhook_delete, s.chan(), "", s.hooks[s.hook_sel].id),
            else => {},
        }
        return;
    }
    if (s.cat_mode and s.chan_mode) {
        s.armed = false;
        s.esc_armed = false;
        switch (ch) {
            // maduro: não mexer → marcar todos → desmarcar todos
            'm' => {
                s.cat_nsfw = if (s.cat_nsfw) |v| (if (v) false else null) else true;
                s.cat_dirty = true;
                saveCfg(app);
            },
            't' => ask(app, .cat_slow, i18n.tr("Modo lento de todos os canais da categoria (segundos; 0 desliga; vazio = não mexer)"), ""),
            'a', 'A' => askApply(app),
            else => {},
        }
        return;
    }
    if (s.move_mode or s.chan_mode or s.member() != null) return;
    const n = rows(app);
    const p = myPerms(app);
    switch (s.tab) {
        .overview => if (perms.has(p, .manage_server)) {
            const sv = app.store.server(s.server()) orelse return;
            switch (ch) {
                'n' => ask(app, .server_name, i18n.tr("Nome do servidor"), sv.name),
                'd' => ask(app, .server_desc, i18n.tr("Descrição (\\n quebra linha; vazio apaga)"), sv.description orelse ""),
                'i' => ask(app, .server_icon, i18n.tr("Ícone do servidor (caminho; até 2,5 MB)"), "~/"),
                'b' => ask(app, .server_banner, i18n.tr("Banner do servidor (caminho; até 6 MB; vazio tira)"), "~/"),
                'X' => if (isOwner(app)) ask(app, .server_delete, i18n.tr("APAGAR o servidor: digite o nome dele para confirmar"), ""),
                else => {},
            }
        },
        .channels => {
            const cid = chanAt(app, s.sel);
            const can = perms.has(p, .manage_channel);
            switch (ch) {
                'J', 'K' => moveRow(app, ch == 'J'),
                'p' => {
                    if (!perms.has(p, .manage_permissions)) return app.setNotice("precisa de \"Gerenciar permissões\"", .{}, true);
                    if (cid) |id| {
                        // canal: as regras dele
                        s.cat_mode = false;
                        put(&s.chan_buf, &s.chan_len, id);
                        s.chan_mode = true;
                        s.chan_sel = 0;
                        s.chan_loading = true;
                        s.chan_default = .{};
                        s.chan_roles = &.{};
                        manage(app, .channel_perms_fetch, id, "", "");
                    } else if (catAt(app, s.sel)) |ci| {
                        // categoria: a configuração própria dela (guardada no toca)
                        const sv = app.store.server(s.server()) orelse return;
                        var ib: [32]u8 = undefined;
                        const cat_id = sv.categories[ci].id;
                        if (cat_id.len > ib.len) return;
                        @memcpy(ib[0..cat_id.len], cat_id);
                        openCategory(app, ib[0..cat_id.len]);
                    }
                },
                'g' => if (cid) |id| {
                    if (!can) return;
                    put(&s.chan_buf, &s.chan_len, id);
                    s.move_mode = true;
                    s.move_sel = if (catOfChannel(app, id)) |ci| ci + 1 else 0;
                },
                'w' => if (cid) |id| {
                    if (!perms.has(p, .manage_webhooks)) return app.setNotice("precisa de \"Gerenciar webhooks\"", .{}, true);
                    put(&s.chan_buf, &s.chan_len, id);
                    s.hook_mode = true;
                    s.hook_sel = 0;
                    s.chan_loading = true;
                    s.hooks = &.{};
                    s.chan_roles = &.{};
                    manage(app, .webhooks_fetch, id, "", "");
                },
                else => if (can) switch (ch) {
                    'n', 'v' => {
                        // nasce na categoria da linha escolhida (ou na do canal escolhido)
                        const sv = app.store.server(s.server()) orelse return;
                        const ci = catAt(app, s.sel) orelse (if (cid) |id| catOfChannel(app, id) else null);
                        s.new_cat_len = 0;
                        if (ci) |k| put(&s.new_cat_buf, &s.new_cat_len, sv.categories[k].id);
                        const where = if (ci) |k| sv.categories[k].title else i18n.tr("sem categoria");
                        var tb: [96]u8 = undefined;
                        const title = i18n.bufPrint(&tb, "Nome do novo canal de {s} (em: {s})", .{ if (ch == 'v') i18n.tr("voz") else i18n.tr("texto"), where[0..@min(where.len, 32)] }) catch i18n.tr("Nome do novo canal");
                        ask(app, if (ch == 'v') .channel_new_voice else .channel_new_text, title, "");
                    },
                    'c' => ask(app, .category_new, i18n.tr("Nome da nova categoria"), ""),
                    'd' => if (cid) |id| {
                        setTarget(s, id);
                        const c2 = app.store.channels.get(id) orelse return;
                        ask(app, .channel_desc, i18n.tr("Descrição do canal (vazio apaga)"), c2.description orelse "");
                    },
                    'm' => if (cid) |id| {
                        const c2 = app.store.channels.get(id) orelse return;
                        manage(app, .edit_channel, id, if (c2.nsfw orelse false) "{\"nsfw\":false}" else "{\"nsfw\":true}", "");
                    },
                    't' => if (cid) |id| {
                        setTarget(s, id);
                        ask(app, .channel_slow, i18n.tr("Modo lento: segundos entre mensagens (0 desliga; até 21600)"), "");
                    },
                    'x' => if (s.sel < n and confirmed(s)) {
                        if (cid) |id| {
                            manage(app, .delete_channel, id, "", "");
                        } else if (catAt(app, s.sel)) |ci| {
                            // os canais da categoria ficam "sem categoria"
                            const cats = catsDraft(app, app.fa());
                            const rest = app.fa().alloc(CatL, cats.len - 1) catch return;
                            var k: usize = 0;
                            for (cats, 0..) |cat, i| if (i != ci) {
                                rest[k] = cat;
                                k += 1;
                            };
                            saveCats(app, rest);
                        }
                    },
                    else => {},
                },
            }
        },
        .roles => {
            const r = roleAt(app, s.sel);
            if (ch == 'J' or ch == 'K') return moveRole(app, ch == 'J');
            if (ch == 'p') return enterPerms(app);
            if (!perms.has(p, .manage_role)) return;
            if (ch == 'n') return ask(app, .role_new, i18n.tr("Nome do novo cargo"), "");
            const x = r orelse return;
            if (ch != 'c' and ch != 'h' and ch != 'x') return;
            if (!canEditRole(app, x)) return app.setNotice("cargo igual ou acima do seu: só leitura", .{}, true);
            switch (ch) {
                'c' => {
                    setTarget(s, x.id);
                    ask(app, .role_colour, i18n.tr("Cor (#hex, nome CSS ou linear-gradient(…); vazio tira)"), x.colour orelse "");
                },
                'h' => manage(app, .edit_role, x.id, if (x.hoist) "{\"hoist\":false}" else "{\"hoist\":true}", ""),
                'x' => if (confirmed(s)) manage(app, .delete_role, x.id, "", ""),
                else => {},
            }
        },
        .members => memberAction(app, ch),
        .emojis => switch (ch) {
            'n' => ask(app, .emoji_path, i18n.tr("Imagem do emoji (caminho; o nome vem do arquivo)"), "~/"),
            'x' => if (s.sel < n and confirmed(s)) manage(app, .delete_emoji, s.emojis[s.sel].id, "", ""),
            else => {},
        },
        .invites => switch (ch) {
            'n' => ask(app, .invite_new, i18n.tr("Convite novo — validade e usos (ex.: 7d 10 · 1h · nunca)"), "7d"),
            'c' => if (s.sel < s.invites.len) {
                var zb: [160]u8 = undefined;
                const code = s.invites[s.sel].code;
                // stt.gg só serve para o stoat.chat; nas outras instâncias vai o link delas
                const base = std.mem.trimEnd(u8, app.app_url orelse "", "/");
                const link = if (std.mem.find(u8, base, "stoat.chat") != null)
                    std.fmt.bufPrintSentinel(&zb, "https://stt.gg/{s}", .{code}, 0) catch return
                else if (base.len > 0)
                    std.fmt.bufPrintSentinel(&zb, "{s}/invite/{s}", .{ base, code }, 0) catch return
                else
                    std.fmt.bufPrintSentinel(&zb, "{s}", .{code}, 0) catch return;
                _ = c.SDL_SetClipboardText(link.ptr);
                app.setNotice("convite copiado: {s}", .{link}, false);
            },
            else => {},
        },
        .bans => if (ch == '/') ask(app, .filter, i18n.tr("Buscar banimento (nome ou motivo; vazio limpa)"), s.filter()),
        .audit => switch (ch) {
            '/' => ask(app, .filter, i18n.tr("Buscar no registro (quem, o quê ou motivo; vazio limpa)"), s.filter()),
            'r' => setTab(app, .audit),
            'm' => if (s.audit_more and !s.loading and s.audit.items.len > 0) {
                s.loading = true;
                manage(app, .audit_fetch, s.audit.items[s.audit.items.len - 1].id, "", "");
            },
            else => {},
        },
    }
}

pub fn click(app: *App, i: usize) void {
    const s = &app.sset;
    if (s.perms_mode) {
        s.perm_sel = i;
        return;
    }
    if (s.hook_mode) {
        s.hook_sel = i;
        s.armed = false;
        return;
    }
    if (s.move_mode) {
        s.move_sel = i;
        return;
    }
    if (s.chan_mode) {
        s.chan_sel = i;
        return;
    }
    s.sel = i;
    s.armed = false;
    s.follow_len = 0;
}

fn testCats(a: std.mem.Allocator, spec: []const []const []const u8) ![]CatL {
    const out = try a.alloc(CatL, spec.len);
    for (spec, 0..) |chs, i| {
        out[i] = .{ .id = "c", .title = "t" };
        try out[i].channels.appendSlice(a, chs);
    }
    return out;
}

test "moveChannel: dentro, entre categorias e para fora" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cats = try testCats(a, &.{ &.{ "a", "b" }, &.{"c"} });
    // dentro da categoria
    try std.testing.expect(try moveChannel(a, cats, "a", true));
    try std.testing.expectEqualStrings("b", cats[0].channels.items[0]);
    // do fim de uma para o topo da próxima
    try std.testing.expect(try moveChannel(a, cats, "a", true));
    try std.testing.expectEqual(@as(usize, 1), cats[0].channels.items.len);
    try std.testing.expectEqualStrings("a", cats[1].channels.items[0]);
    // do topo de uma para o fim da anterior
    try std.testing.expect(try moveChannel(a, cats, "a", false));
    try std.testing.expectEqualStrings("a", cats[0].channels.items[1]);
    // último canal da última categoria não desce
    try std.testing.expect(!try moveChannel(a, cats, "c", true));
    // do topo da primeira para cima: fica sem categoria
    try std.testing.expect(try moveChannel(a, cats, "b", false));
    try std.testing.expectEqual(@as(usize, 1), cats[0].channels.items.len);
    // sem categoria desce para o topo da primeira; não sobe
    try std.testing.expect(!try moveChannel(a, cats, "b", false));
    try std.testing.expect(try moveChannel(a, cats, "b", true));
    try std.testing.expectEqualStrings("b", cats[0].channels.items[0]);
}

test "parseInviteSpec" {
    try std.testing.expectEqual(InviteSpec{ .secs = 7 * 86400, .uses = 10 }, parseInviteSpec("7d 10").?);
    try std.testing.expectEqual(InviteSpec{ .secs = 3600 }, parseInviteSpec("1h").?);
    try std.testing.expectEqual(InviteSpec{}, parseInviteSpec("nunca").?);
    try std.testing.expectEqual(InviteSpec{}, parseInviteSpec("").?);
    try std.testing.expectEqual(InviteSpec{ .secs = 30 * 86400 - 120 }, parseInviteSpec("30d").?);
    try std.testing.expect(parseInviteSpec("31d") == null);
    try std.testing.expect(parseInviteSpec("500") == null);
    try std.testing.expect(parseInviteSpec("abc") == null);
}

test "containsFold" {
    try std.testing.expect(containsFold("Dono do Teste", "dono"));
    try std.testing.expect(containsFold("abc", ""));
    try std.testing.expect(!containsFold("abc", "abcd"));
}
