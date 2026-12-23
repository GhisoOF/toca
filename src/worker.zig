//! Thread de trabalho HTTP: executa chamadas REST em ordem e devolve
//! resultados como eventos para a thread principal.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const api_mod = @import("net/api.zig");
const model = @import("net/model.zig");
const discover = @import("net/discover.zig");
const ev = @import("events.zig");
const Queue = @import("util/queue.zig").Queue;
const Sink = @import("net/bonfire.zig").Sink;

pub const Job = struct {
    arena: std.heap.ArenaAllocator,
    kind: Kind,

    pub const Kind = union(enum) {
        root_config: void,
        login: struct { email: []const u8, password: []u8 },
        login_mfa: struct { ticket: []const u8, code: []u8, recovery: bool },
        logout: void,
        history: struct { channel: []const u8, before: ?[]const u8 },
        members: struct { server: []const u8, online_only: bool },
        /// `file`: caminho a ler; `data`+`filename`: bytes já em memória (colados/confirmados)
        /// `uploads`: anexos já lidos (até 5); `file`: caminho a ler aqui
        send: struct { channel: []const u8, content: []const u8, nonce: []const u8, reply: ?api_mod.Client.Reply, file: ?[]const u8, uploads: []const Upload = &.{} },
        member: struct { server: []const u8, user: []const u8, want_user: bool = false },
        profile: []const u8,
        sync_unreads: void,
        pin: struct { channel: []const u8, id: []const u8, on: bool },
        edit_me: []const u8,
        /// envia a imagem (tag avatars) e põe como avatar
        set_avatar: []const u8,
        sessions: void,
        session_rename: struct { id: []const u8, name: []const u8 },
        /// `id` null = todas menos esta; a senha vira ticket de MFA e é apagada
        session_end: struct { id: ?[]const u8, password: []u8 },
        relate: struct { op: api_mod.Client.RelOp, target: []const u8, name: []const u8 = "" },
        create_group: struct { name: []const u8, users: []const []const u8 },
        search: struct { channel: []const u8, query: []const u8, pinned: bool },
        /// uma página (100) de um canal, filtrada pelo autor (server_search.zig)
        server_search: struct { token: u32, channel: []const u8, author: []const u8, query: ?[]const u8, before: ?[]const u8 },
        /// chave `notifications` de /sync/settings
        fetch_notif: void,
        save_notif: struct { json: []const u8, ts: i64 },
        /// chaves `ordering` e `server-folders` (folders.zig)
        fetch_sidebar: void,
        save_sidebar: struct { ordering: []const u8, folders: []const u8, ts: i64 },
        discover: discover.Kind,
        invite_preview: []const u8,
        invite_join: []const u8,
        bot_preview: []const u8,
        bot_add: struct { bot: []const u8, server: []const u8 },
        /// meus bots (ui/bots_view.zig). `secret`: senha/código para apagar.
        bots: struct { op: BotOp, id: []const u8 = "", body: []const u8 = "", path: []const u8 = "", secret: []u8 = &.{} },
        edit: struct { channel: []const u8, id: []const u8, content: []const u8 },
        delete: struct { channel: []const u8, id: []const u8 },
        react: struct { channel: []const u8, id: []const u8, emoji: []const u8, add: bool },
        ack: struct { channel: []const u8, id: []const u8 },
        status: struct { presence: []const u8, text: ?[]const u8 },
        open_dm: []const u8,
        join_call: struct { channel: []const u8, nodes: []const model.VoiceNode },
        /// moderação (o resultado volta como aviso; o estado chega pelo Bonfire)
        moderate: struct { op: ModOp, server: []const u8, user: []const u8, name: []const u8 = "", reason: ?[]const u8 = null, seconds: u32 = 0 },
        leave_server: struct { server: []const u8, name: []const u8 = "", silent: bool },
        server_admin: struct { op: AdminOp, server: []const u8, arg: []const u8 = "" },
        /// apagar o servidor / passar a posse: a senha vira ticket de MFA
        server_secret: struct { op: SecretOp, server: []const u8, target: []const u8 = "", secret: []u8 },
        manage: struct { op: ManageOp, server: []const u8, target: []const u8 = "", body: []const u8 = "", path: []const u8 = "" },
        ack_server: []const u8,
        create_invite: []const u8,
        set_token: ?[]u8,
        set_autumn: []const u8,
    };

    pub fn alloc(j: *Job) std.mem.Allocator {
        return j.arena.allocator();
    }
};

/// `list` só busca; os outros agem e depois buscam a lista de novo (não há
/// evento de bot no Bonfire). `invite`: `body` = {"server"|"group": id}.
pub const BotOp = enum { list, create, edit, edit_user, avatar, delete, invite, profile };

fn botError(err: anyerror) []const u8 {
    const t = api_mod.Client.lastError();
    const eq = std.mem.eql;
    if (eq(u8, t, "ReachedMaximumBots")) return i18n.tr("você chegou ao limite de bots da conta");
    if (eq(u8, t, "UsernameTaken")) return i18n.tr("esse nome já está em uso");
    if (eq(u8, t, "InvalidUsername")) return i18n.tr("nome não permitido (só letras, números, _ . -)");
    if (eq(u8, t, "FailedValidation")) return i18n.tr("valor inválido (tamanho ou formato)");
    if (eq(u8, t, "InvalidCredentials")) return i18n.tr("senha ou código errado");
    if (eq(u8, t, "BotIsPrivate")) return i18n.tr("o bot é privado");
    if (eq(u8, t, "AlreadyInServer")) return i18n.tr("o bot já está nesse servidor");
    if (eq(u8, t, "AlreadyInGroup")) return i18n.tr("o bot já está nesse grupo");
    if (eq(u8, t, "Banned")) return i18n.tr("o bot está banido desse servidor");
    if (eq(u8, t, "GroupTooLarge")) return i18n.tr("o grupo está cheio");
    return modError(err);
}

fn botsImpl(self: *Worker, a: std.mem.Allocator, op: BotOp, id: []const u8, body: []const u8, path: []const u8, secret: []const u8) !?ev.Kind {
    const api = &self.api;
    var pb: [256]u8 = undefined;
    const p = struct {
        fn f(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
            return std.fmt.bufPrint(buf, fmt, args) catch "";
        }
    }.f;
    switch (op) {
        .list => {},
        .create => {
            api.callQuiet(a, .POST, "/bots/create", body, null) catch |err| return self.botFail(i18n.tr("criar bot"), err);
            self.notice(i18n.tr("bot criado"), "", false);
        },
        .edit => {
            api.callQuiet(a, .PATCH, p(&pb, "/bots/{s}", .{id}), body, null) catch |err| return self.botFail("bot", err);
            self.notice(if (std.mem.find(u8, body, "\"Token\"") != null) i18n.tr("token novo gerado (o antigo parou de valer)") else i18n.tr("bot atualizado"), "", false);
        },
        .edit_user => {
            api.callQuiet(a, .PATCH, p(&pb, "/users/{s}", .{id}), body, null) catch |err| return self.botFail(i18n.tr("perfil do bot"), err);
            self.notice(i18n.tr("perfil do bot atualizado"), "", false);
        },
        .avatar => {
            if (self.autumn.len == 0) return error.UploadUnavailable;
            const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(4_000_000)) catch |err| {
                self.notice(i18n.tr("avatar do bot"), if (err == error.StreamTooLong) i18n.tr("imagem maior que 4 MB") else @errorName(err), true);
                return null;
            };
            const fid = api.uploadTag(a, self.autumn, "avatars", std.fs.path.basename(path), data) catch |err| return self.botFail(i18n.tr("envio do avatar"), err);
            const b = try std.json.Stringify.valueAlloc(a, .{ .avatar = fid }, .{});
            api.callQuiet(a, .PATCH, p(&pb, "/users/{s}", .{id}), b, null) catch |err| return self.botFail(i18n.tr("avatar do bot"), err);
            self.notice(i18n.tr("avatar do bot trocado"), "", false);
        },
        .delete => {
            const ticket = api.mfaTicketAuto(a, secret) catch |err| return self.botFail(i18n.tr("confirmação"), err);
            defer std.crypto.secureZero(u8, ticket);
            api.callQuiet(a, .DELETE, p(&pb, "/bots/{s}", .{id}), null, ticket) catch |err| return self.botFail(i18n.tr("apagar bot"), err);
            self.notice(i18n.tr("bot apagado"), "", false);
        },
        .invite => {
            api.callQuiet(a, .POST, p(&pb, "/bots/{s}/invite", .{id}), body, null) catch |err| return self.botFail(i18n.tr("não adicionou o bot"), err);
            self.notice(i18n.tr("bot adicionado — ele entra sem permissões: dê um cargo a ele"), "", false);
            return null;
        },
        .profile => {
            const pr = api.fetchProfile(a, id) catch return null;
            return .{ .bot_profile = .{ .id = try a.dupe(u8, id), .bio = pr.content } };
        },
    }
    const data = api.ownedBots(a) catch |err| {
        self.notice(i18n.tr("meus bots"), botError(err), true);
        return .{ .bots_failed = {} };
    };
    return .{ .bots_data = data };
}

pub const ModOp = enum { kick, ban, timeout, untimeout };
pub const AdminOp = enum { fetch_bans, fetch_invites, unban, revoke_invite };

/// Gestão do servidor (aba Canais/Cargos/Emojis/Visão geral). `target`: id do
/// canal/cargo/membro/emoji; `body`: JSON pronto; `path`: arquivo local (ícone, emoji).
pub const SecretOp = enum { delete_server, transfer_owner };
pub const ManageOp = enum { category_apply, webhooks_fetch, webhook_create, webhook_copy, webhook_rename, webhook_delete, audit_fetch, edit_server, server_icon, server_banner, role_ranks, channel_perms_fetch, channel_perms_set, create_invite, create_channel, edit_channel, delete_channel, create_role, edit_role, delete_role, role_perms, edit_member, fetch_emojis, create_emoji, rename_emoji, delete_emoji };

/// Executa uma ação de gestão. Devolve o evento a postar (aviso ou lista de
/// emojis) ou null (já avisou o erro).
fn manageImpl(self: *Worker, a: std.mem.Allocator, op: ManageOp, sid: []const u8, target: []const u8, body: []const u8, path: []const u8) !?ev.Kind {
    const api = &self.api;
    var pb: [256]u8 = undefined;
    const p = struct {
        fn f(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
            return std.fmt.bufPrint(buf, fmt, args) catch "";
        }
    }.f;
    const ok: []const u8 = switch (op) {
        .edit_server => blk: {
            _ = api.call(a, .PATCH, p(&pb, "/servers/{s}", .{sid}), body) catch |err| return self.manageFail(i18n.tr("servidor"), err);
            break :blk i18n.tr("servidor atualizado");
        },
        .server_icon => blk: {
            if (self.autumn.len == 0) return error.UploadUnavailable;
            const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(2_500_000)) catch |err| {
                self.notice(i18n.tr("ícone"), if (err == error.StreamTooLong) i18n.tr("imagem maior que 2,5 MB") else @errorName(err), true);
                return null;
            };
            const id = api.uploadTag(a, self.autumn, "icons", std.fs.path.basename(path), data) catch |err| return self.manageFail(i18n.tr("envio do ícone"), err);
            const b = try std.json.Stringify.valueAlloc(a, .{ .icon = id }, .{});
            _ = api.call(a, .PATCH, p(&pb, "/servers/{s}", .{sid}), b) catch |err| return self.manageFail(i18n.tr("ícone"), err);
            break :blk i18n.tr("ícone trocado");
        },
        .audit_fetch => {
            // `target`: id da última entrada já mostrada (página seguinte)
            var ub: [1024]u8 = undefined;
            const u = (if (target.len > 0)
                std.fmt.bufPrint(&ub, "{s}/servers/{s}/audit_logs?limit=100&before={s}", .{ api.base, sid, target })
            else
                std.fmt.bufPrint(&ub, "{s}/servers/{s}/audit_logs?limit=100", .{ api.base, sid })) catch return null;
            const data = api.json(model.AuditLogs, a, .GET, u, null) catch |err| return self.manageFail(i18n.tr("registro de auditoria"), err);
            return .{ .audit_data = .{ .server = try a.dupe(u8, sid), .data = data, .more = data.audit_logs.len >= 100, .append = target.len > 0 } };
        },
        .webhooks_fetch, .webhook_create, .webhook_copy, .webhook_rename, .webhook_delete => {
            // respostas com token: o corpo é zerado e nada disto vai para aviso/log
            switch (op) {
                .webhook_create => {
                    var ub: [1024]u8 = undefined;
                    const u = std.fmt.bufPrint(&ub, "{s}/channels/{s}/webhooks", .{ api.base, target }) catch return null;
                    api.wipe_body = true;
                    defer api.wipe_body = false;
                    const wh = api.json(model.ChannelWebhook, a, .POST, u, body) catch |err| return self.manageFail(i18n.tr("criar webhook"), err);
                    if (wh.token) |tok| {
                        defer std.crypto.secureZero(u8, tok);
                        self.postWebhookUrl(wh.id, tok);
                    }
                },
                .webhook_rename => api.callQuiet(a, .PATCH, p(&pb, "/webhooks/{s}", .{path}), body, null) catch |err| return self.manageFail(i18n.tr("webhook"), err),
                .webhook_delete => api.callQuiet(a, .DELETE, p(&pb, "/webhooks/{s}", .{path}), null, null) catch |err| return self.manageFail(i18n.tr("apagar webhook"), err),
                else => {},
            }
            var ub: [1024]u8 = undefined;
            const u = std.fmt.bufPrint(&ub, "{s}/channels/{s}/webhooks", .{ api.base, target }) catch return null;
            api.wipe_body = true;
            defer api.wipe_body = false;
            const list = api.json([]const model.ChannelWebhook, a, .GET, u, null) catch |err| return self.manageFail(i18n.tr("webhooks"), err);
            defer for (list) |wh| if (wh.token) |tok| std.crypto.secureZero(u8, tok);
            if (op == .webhook_copy) {
                for (list) |wh| if (std.mem.eql(u8, wh.id, path)) {
                    if (wh.token) |tok| self.postWebhookUrl(wh.id, tok);
                };
                return null;
            }
            if (op == .webhook_rename) self.notice(i18n.tr("webhook renomeado"), "", false);
            if (op == .webhook_delete) self.notice(i18n.tr("webhook apagado"), "", false);
            const out = try a.alloc(model.WebhookInfo, list.len);
            for (list, 0..) |wh, i| out[i] = .{ .id = wh.id, .name = wh.name, .creator = wh.creator_id };
            return .{ .webhooks_data = .{ .channel = try a.dupe(u8, target), .list = out } };
        },
        .server_banner => blk: {
            if (self.autumn.len == 0) return error.UploadUnavailable;
            const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(6_000_000)) catch |err| {
                self.notice(i18n.tr("banner"), if (err == error.StreamTooLong) i18n.tr("imagem maior que 6 MB") else @errorName(err), true);
                return null;
            };
            const id = api.uploadTag(a, self.autumn, "banners", std.fs.path.basename(path), data) catch |err| return self.manageFail(i18n.tr("envio do banner"), err);
            const b = try std.json.Stringify.valueAlloc(a, .{ .banner = id }, .{});
            _ = api.call(a, .PATCH, p(&pb, "/servers/{s}", .{sid}), b) catch |err| return self.manageFail(i18n.tr("banner"), err);
            break :blk i18n.tr("banner trocado");
        },
        .role_ranks => blk: {
            _ = api.call(a, .PATCH, p(&pb, "/servers/{s}/roles/ranks", .{sid}), body) catch |err| return self.manageFail(i18n.tr("ordem dos cargos"), err);
            break :blk i18n.tr("ordem dos cargos salva");
        },
        .channel_perms_set, .channel_perms_fetch => {
            if (op == .channel_perms_set) {
                _ = api.call(a, .PUT, p(&pb, "/channels/{s}/permissions/{s}", .{ target, path }), body) catch |err| return self.manageFail(i18n.tr("permissões do canal"), err);
                self.notice(i18n.tr("permissões do canal salvas"), "", false);
            }
            var ub: [1024]u8 = undefined;
            const u = std.fmt.bufPrint(&ub, "{s}/channels/{s}", .{ api.base, target }) catch return null;
            const cp = api.json(model.ChannelPerms, a, .GET, u, null) catch |err| return self.manageFail(i18n.tr("permissões do canal"), err);
            var roles: std.ArrayList(model.RolePerm) = .empty;
            if (cp.role_permissions) |rp| {
                var it = rp.map.iterator();
                while (it.next()) |kv| try roles.append(a, .{ .id = try a.dupe(u8, kv.key_ptr.*), .a = kv.value_ptr.a, .d = kv.value_ptr.d });
            }
            return .{ .channel_perms = .{ .channel = try a.dupe(u8, target), .default = cp.default_permissions orelse .{}, .roles = roles.items } };
        },
        .create_invite => {
            _ = api.call(a, .POST, p(&pb, "/channels/{s}/invites", .{target}), body) catch |err| return self.manageFail(i18n.tr("criar convite"), err);
            self.notice(i18n.tr("convite criado"), "", false);
            const list = api.fetchInvites(a, sid) catch return null;
            return .{ .invites_data = .{ .server = try a.dupe(u8, sid), .data = list } };
        },
        .create_channel => blk: {
            const v = api.call(a, .POST, p(&pb, "/servers/{s}/channels", .{sid}), body) catch |err| return self.manageFail(i18n.tr("criar canal"), err);
            // `path`: categoria onde o canal novo deve entrar (a tela regrava a lista)
            if (path.len > 0 and v == .object) if (v.object.get("_id")) |idv| if (idv == .string) {
                self.notice(i18n.tr("canal criado"), "", false);
                return .{ .channel_placed = .{ .server = try a.dupe(u8, sid), .channel = try a.dupe(u8, idv.string), .category = try a.dupe(u8, path) } };
            };
            break :blk i18n.tr("canal criado");
        },
        .category_apply => {
            // `target`: ids dos canais separados por vírgula; `body`: regras
            // [{role, allow, deny}]; `path`: PATCH extra do canal (maduro, modo lento)
            const Rule = struct { role: []const u8, allow: u64 = 0, deny: u64 = 0 };
            const rules = std.json.parseFromSliceLeaky([]const Rule, a, body, .{ .ignore_unknown_fields = true }) catch return self.manageFail(i18n.tr("configuração da categoria"), error.BadJson);
            var ok_n: u32 = 0;
            var total: u32 = 0;
            var writes: u32 = 0;
            var why: []const u8 = "";
            var it = std.mem.tokenizeScalar(u8, target, ',');
            while (it.next()) |cid| {
                total += 1;
                var ub: [1024]u8 = undefined;
                const u = std.fmt.bufPrint(&ub, "{s}/channels/{s}", .{ api.base, cid }) catch continue;
                // só grava o que está diferente (menos pedidos = menos limite de taxa)
                const cur = self.retry(model.ChannelPerms, a, .GET, u, null) catch |err| {
                    why = try a.dupe(u8, manageError(err));
                    continue;
                };
                var failed = false;
                for (rules) |r| {
                    const now: model.Override = if (std.mem.eql(u8, r.role, "default"))
                        cur.default_permissions orelse .{}
                    else if (cur.role_permissions) |rp| (rp.map.get(r.role) orelse model.Override{}) else .{};
                    if (now.a == r.allow and now.d == r.deny) continue;
                    var ub2: [1024]u8 = undefined;
                    const pu = std.fmt.bufPrint(&ub2, "{s}/channels/{s}/permissions/{s}", .{ api.base, cid, r.role }) catch continue;
                    const pbody = try std.json.Stringify.valueAlloc(a, .{ .permissions = .{ .allow = r.allow, .deny = r.deny } }, .{});
                    _ = self.retry(std.json.Value, a, .PUT, pu, pbody) catch |err| {
                        why = try a.dupe(u8, manageError(err));
                        failed = true;
                        continue;
                    };
                    writes += 1;
                }
                if (path.len > 0) {
                    _ = self.retry(std.json.Value, a, .PATCH, u, path) catch |err| {
                        why = try a.dupe(u8, manageError(err));
                        failed = true;
                    };
                }
                if (!failed) ok_n += 1;
            }
            if (ok_n == total) {
                self.notice(try i18n.allocPrint(a, "configuração aplicada a {d} canal(is) ({d} regra(s) gravada(s))", .{ total, writes }), "", false);
            } else self.notice(try i18n.allocPrint(a, "configuração aplicada a {d} de {d} canais", .{ ok_n, total }), why, true);
            return null;
        },
        .edit_channel => blk: {
            _ = api.call(a, .PATCH, p(&pb, "/channels/{s}", .{target}), body) catch |err| return self.manageFail(i18n.tr("canal"), err);
            break :blk i18n.tr("canal atualizado");
        },
        .delete_channel => blk: {
            _ = api.call(a, .DELETE, p(&pb, "/channels/{s}", .{target}), null) catch |err| return self.manageFail(i18n.tr("apagar canal"), err);
            break :blk i18n.tr("canal apagado");
        },
        .create_role => blk: {
            _ = api.call(a, .POST, p(&pb, "/servers/{s}/roles", .{sid}), body) catch |err| return self.manageFail(i18n.tr("criar cargo"), err);
            break :blk i18n.tr("cargo criado");
        },
        .edit_role => blk: {
            _ = api.call(a, .PATCH, p(&pb, "/servers/{s}/roles/{s}", .{ sid, target }), body) catch |err| return self.manageFail(i18n.tr("cargo"), err);
            break :blk i18n.tr("cargo atualizado");
        },
        .delete_role => blk: {
            _ = api.call(a, .DELETE, p(&pb, "/servers/{s}/roles/{s}", .{ sid, target }), null) catch |err| return self.manageFail(i18n.tr("apagar cargo"), err);
            break :blk i18n.tr("cargo apagado");
        },
        .role_perms => blk: {
            _ = api.call(a, .PUT, p(&pb, "/servers/{s}/permissions/{s}", .{ sid, target }), body) catch |err| return self.manageFail(i18n.tr("permissões"), err);
            break :blk i18n.tr("permissões salvas");
        },
        .edit_member => blk: {
            _ = api.call(a, .PATCH, p(&pb, "/servers/{s}/members/{s}", .{ sid, target }), body) catch |err| return self.manageFail("membro", err);
            break :blk i18n.tr("cargos do membro salvos");
        },
        .fetch_emojis => {
            const list = api.json([]const model.Emoji, a, .GET, blk: {
                var ub: [1024]u8 = undefined;
                const s = std.fmt.bufPrint(&ub, "{s}/servers/{s}/emojis", .{ api.base, sid }) catch return null;
                break :blk s;
            }, null) catch |err| return self.manageFail(i18n.tr("emojis"), err);
            return .{ .emojis_data = .{ .server = try a.dupe(u8, sid), .list = list } };
        },
        .create_emoji => blk: {
            if (self.autumn.len == 0) return error.UploadUnavailable;
            const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(500_000)) catch |err| {
                self.notice("emoji", if (err == error.StreamTooLong) i18n.tr("imagem maior que 500 KB") else @errorName(err), true);
                return null;
            };
            const id = api.uploadTag(a, self.autumn, "emojis", std.fs.path.basename(path), data) catch |err| return self.manageFail(i18n.tr("envio do emoji"), err);
            const b = try std.json.Stringify.valueAlloc(a, .{ .name = target, .parent = .{ .type = "Server", .id = sid } }, .{});
            _ = api.call(a, .PUT, p(&pb, "/custom/emoji/{s}", .{id}), b) catch |err| return self.manageFail("emoji", err);
            break :blk i18n.tr("emoji criado");
        },
        .rename_emoji => blk: {
            _ = api.call(a, .PATCH, p(&pb, "/custom/emoji/{s}", .{target}), body) catch |err| return self.manageFail("emoji", err);
            break :blk i18n.tr("emoji renomeado");
        },
        .delete_emoji => blk: {
            _ = api.call(a, .DELETE, p(&pb, "/custom/emoji/{s}", .{target}), null) catch |err| return self.manageFail(i18n.tr("apagar emoji"), err);
            break :blk i18n.tr("emoji apagado");
        },
    };
    self.notice(ok, "", false);
    // emojis: a lista da aba é refeita
    if (op == .create_emoji or op == .rename_emoji or op == .delete_emoji) return manageImpl(self, a, .fetch_emojis, sid, "", "", "");
    return null;
}

fn manageError(err: anyerror) []const u8 {
    const t = api_mod.Client.lastError();
    const eq = std.mem.eql;
    if (eq(u8, t, "TooManyChannels")) return i18n.tr("limite de canais do servidor");
    if (eq(u8, t, "TooManyRoles")) return i18n.tr("limite de cargos do servidor");
    if (eq(u8, t, "TooManyEmoji")) return i18n.tr("limite de emojis do servidor (100)");
    if (eq(u8, t, "FailedValidation")) return i18n.tr("valor inválido (tamanho ou formato)");
    if (eq(u8, t, "CannotGiveMissingPermissions")) return i18n.tr("você não pode dar permissões que não tem");
    if (eq(u8, t, "CannotRemoveOwnChannelView")) return i18n.tr("isso tiraria o seu próprio acesso");
    if (eq(u8, t, "InvalidCredentials")) return i18n.tr("senha ou código errado");
    if (eq(u8, t, "NotOwner")) return i18n.tr("só o dono pode fazer isso");
    if (eq(u8, t, "HTTP 404") or eq(u8, t, "HTTP 405")) return i18n.tr("esta instância não oferece esse recurso");
    return modError(err);
}

/// Erro do servidor em amizade/bloqueio/grupo, em português.
fn relError(err: anyerror) []const u8 {
    const t = api_mod.Client.lastError();
    const eq = std.mem.eql;
    if (eq(u8, t, "AlreadyFriends")) return i18n.tr("vocês já são amigos");
    if (eq(u8, t, "AlreadySentRequest")) return i18n.tr("pedido já enviado");
    if (eq(u8, t, "Blocked")) return i18n.tr("você bloqueou essa pessoa");
    if (eq(u8, t, "BlockedByOther")) return i18n.tr("essa pessoa bloqueou você");
    if (eq(u8, t, "TooManyPendingFriendRequests")) return i18n.tr("pedidos pendentes demais");
    if (eq(u8, t, "NotFriends")) return i18n.tr("só dá para pôr amigos no grupo");
    if (eq(u8, t, "NotFound") or eq(u8, t, "UnknownUser")) return i18n.tr("usuário não encontrado (use nome#1234)");
    if (eq(u8, t, "InvalidProperty")) return i18n.tr("use nome#1234 (com o número)");
    if (eq(u8, t, "IsBot")) return i18n.tr("bots não têm amigos");
    return modError(err);
}

/// Erro do servidor numa ação de moderação, em português.
fn modError(err: anyerror) []const u8 {
    const t = api_mod.Client.lastError();
    const eq = std.mem.eql;
    if (eq(u8, t, "NotElevated")) return i18n.tr("o cargo dessa pessoa é igual ou acima do seu");
    if (eq(u8, t, "MissingPermission")) return i18n.tr("você não tem permissão para isso");
    if (eq(u8, t, "IsElevated")) return i18n.tr("essa pessoa pode dar castigo também (não pode receber)");
    if (eq(u8, t, "CannotRemoveYourself") or eq(u8, t, "CannotTimeoutYourself")) return i18n.tr("não dá para fazer isso consigo mesmo");
    if (eq(u8, t, "InvalidOperation")) return i18n.tr("o servidor recusou (o dono não pode ser expulso/banido)");
    if (eq(u8, t, "NotFound")) return i18n.tr("não encontrado (a pessoa já saiu?)");
    if (err == error.RateLimited) return i18n.tr("muitas ações seguidas — espere um pouco");
    return if (t.len > 0) t else @errorName(err);
}

pub const Worker = struct {
    gpa: std.mem.Allocator,
    io: Io,
    sink: Sink,
    api: api_mod.Client,
    jobs: Queue(*Job),
    thread: ?std.Thread = null,
    autumn: []u8 = &.{},
    token_store: []u8 = &.{},
    friendly_name: []const u8 = "toca (Linux)",
    /// stt.gg (Discover): cliente próprio, SEM token — é outro host
    discover_url: []const u8 = "https://stt.gg",
    stt: ?api_mod.Client = null,
    build_id: [64]u8 = undefined,
    build_len: usize = 0,

    pub fn init(self: *Worker, gpa: std.mem.Allocator, io: Io, base: []const u8, sink: Sink) void {
        self.* = .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .api = api_mod.Client.init(gpa, io, base),
            .jobs = .init(gpa, io),
        };
    }

    pub fn start(self: *Worker) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    pub fn shutdown(self: *Worker) void {
        self.jobs.close();
        if (self.thread) |t| t.join();
        while (self.jobs.tryPop()) |j| self.freeJob(j);
        self.jobs.deinit();
        self.api.deinit();
        if (self.stt) |*c| c.deinit();
        self.wipeToken();
        self.gpa.free(self.autumn);
    }

    fn wipeToken(self: *Worker) void {
        if (self.token_store.len > 0) {
            std.crypto.secureZero(u8, self.token_store);
            self.gpa.free(self.token_store);
        }
        self.token_store = &.{};
        self.api.token = null;
    }

    pub fn newJob(self: *Worker) !*Job {
        const j = try self.gpa.create(Job);
        j.* = .{ .arena = .init(self.gpa), .kind = .{ .root_config = {} } };
        return j;
    }

    pub fn submit(self: *Worker, j: *Job) void {
        self.jobs.push(j) catch self.freeJob(j);
    }

    fn manage(self: *Worker, a: std.mem.Allocator, op: ManageOp, sid: []const u8, target: []const u8, body: []const u8, path: []const u8) !?ev.Kind {
        return manageImpl(self, a, op, sid, target, body, path);
    }

    /// URL de execução do webhook, direto para a thread principal copiar.
    fn postWebhookUrl(self: *Worker, id: []const u8, token: []const u8) void {
        const e = ev.Event.create(self.gpa) catch return;
        const url = std.fmt.allocPrint(e.alloc(), "{s}/webhooks/{s}/{s}", .{ self.api.base, id, token }) catch return e.destroy(self.gpa);
        e.kind = .{ .webhook_url = url };
        self.sink.post(e);
    }

    /// Chamada que insiste quando o servidor pede calma (muitas em sequência,
    /// como aplicar uma configuração a vários canais).
    fn retry(self: *Worker, comptime T: type, a: std.mem.Allocator, method: std.http.Method, full_url: []const u8, body: ?[]const u8) !T {
        var tries: u8 = 0;
        while (true) : (tries += 1) {
            return self.api.json(T, a, method, full_url, body) catch |err| {
                if (err != error.RateLimited or tries >= 4) return err;
                const ts: std.c.timespec = .{ .sec = 4, .nsec = 0 };
                _ = std.c.nanosleep(&ts, null);
                continue;
            };
        }
    }

    fn botFail(self: *Worker, what: []const u8, err: anyerror) ?ev.Kind {
        self.notice(what, botError(err), true);
        // a tela sai do "salvando…" mesmo sem lista nova
        return .{ .bots_failed = {} };
    }

    fn manageFail(self: *Worker, what: []const u8, err: anyerror) ?ev.Kind {
        self.notice(what, manageError(err), true);
        return null;
    }

    fn freeJob(self: *Worker, j: *Job) void {
        // segredos (senha/código) são apagados da memória antes de liberar
        switch (j.kind) {
            .login => |l| std.crypto.secureZero(u8, l.password),
            .login_mfa => |l| std.crypto.secureZero(u8, l.code),
            .set_token => |t| if (t) |s| std.crypto.secureZero(u8, s),
            .session_end => |x| std.crypto.secureZero(u8, x.password),
            .bots => |x| std.crypto.secureZero(u8, x.secret),
            .server_secret => |x| std.crypto.secureZero(u8, x.secret),
            else => {},
        }
        j.arena.deinit();
        self.gpa.destroy(j);
    }

    fn run(self: *Worker) void {
        while (self.jobs.pop()) |j| {
            self.exec(j) catch |err| {
                self.notice(@errorName(err), api_mod.Client.lastError(), true);
            };
            self.freeJob(j);
        }
    }

    fn notice(self: *Worker, what: []const u8, detail: []const u8, err: bool) void {
        const e = ev.Event.create(self.gpa) catch return;
        const txt = if (detail.len > 0)
            std.fmt.allocPrint(e.alloc(), "{s}: {s}", .{ what, detail }) catch what
        else
            e.alloc().dupe(u8, what) catch what;
        e.kind = .{ .notice = .{ .text = txt, .err = err } };
        self.sink.post(e);
    }

    /// Obs.: o evento sobrevive ao job — tudo que vier do arena do job
    /// precisa ser copiado para o arena do evento (`a`).
    fn exec(self: *Worker, j: *Job) !void {
        const e = try ev.Event.create(self.gpa);
        var posted = false;
        defer if (!posted) e.destroy(self.gpa);
        const a = e.alloc();
        const api = &self.api;
        switch (j.kind) {
            .set_token => |t| {
                self.wipeToken();
                if (t) |tok| {
                    self.token_store = try self.gpa.dupe(u8, tok);
                    api.token = self.token_store;
                }
                return;
            },
            .set_autumn => |u| {
                self.gpa.free(self.autumn);
                self.autumn = try self.gpa.dupe(u8, u);
                return;
            },
            .root_config => e.kind = .{ .root_config = try api.rootConfig(a) },
            .login => |l| {
                const r = api.login(a, l.email, l.password, self.friendly_name) catch |err| {
                    e.kind = .{ .login_failed = try failText(a, err) };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = try loginResult(a, r);
            },
            .login_mfa => |l| {
                const r = api.loginMfa(a, l.ticket, l.code, l.recovery, self.friendly_name) catch |err| {
                    e.kind = .{ .login_failed = try failText(a, err) };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = try loginResult(a, r);
            },
            .logout => {
                api.logout(a) catch {};
                self.wipeToken();
                return;
            },
            .history => |h| e.kind = .{ .history = .{
                .channel = try a.dupe(u8, h.channel),
                .before = if (h.before) |b| try a.dupe(u8, b) else null,
                .data = try api.fetchMessages(a, h.channel, h.before, 50),
            } },
            .moderate => |m| {
                const r: anyerror!void = switch (m.op) {
                    .kick => api.kickMember(a, m.server, m.user),
                    .ban => api.banMember(a, m.server, m.user, m.reason, m.seconds),
                    .timeout => blk: {
                        var tb: [40]u8 = undefined;
                        const until = @import("perms.zig").formatIso(&tb, @import("util/sys.zig").nowMs() + @as(i64, m.seconds) * 1000) catch unreachable;
                        break :blk api.timeoutMember(a, m.server, m.user, until);
                    },
                    .untimeout => api.timeoutMember(a, m.server, m.user, null),
                };
                const what = switch (m.op) {
                    .kick => i18n.tr("expulsar"),
                    .ban => i18n.tr("banir"),
                    .timeout => i18n.tr("castigar"),
                    .untimeout => i18n.tr("tirar o castigo"),
                };
                r catch |err| {
                    self.notice(i18n.allocPrint(a, "não deu para {s} {s}", .{ what, m.name }) catch what, modError(err), true);
                    return;
                };
                const done = switch (m.op) {
                    .kick => i18n.tr("expulso(a) do servidor"),
                    .ban => i18n.tr("banido(a) do servidor"),
                    .timeout => i18n.tr("de castigo"),
                    .untimeout => i18n.tr("sem castigo"),
                };
                self.notice(std.fmt.allocPrint(a, "{s}: {s}", .{ m.name, done }) catch done, "", false);
                return;
            },
            .server_admin => |x| {
                switch (x.op) {
                    .unban => api.unban(a, x.server, x.arg) catch |err| {
                        self.notice(i18n.tr("não deu para desbanir"), modError(err), true);
                        return;
                    },
                    .revoke_invite => api.deleteInvite(a, x.arg) catch |err| {
                        self.notice(i18n.tr("não deu para revogar o convite"), modError(err), true);
                        return;
                    },
                    else => {},
                }
                if (x.op == .unban) self.notice(i18n.tr("desbanido(a): pode voltar com um convite"), "", false);
                if (x.op == .revoke_invite) self.notice(i18n.tr("convite revogado"), "", false);
                // depois de mudar, devolve a lista atualizada
                if (x.op == .fetch_bans or x.op == .unban) {
                    const list = api.fetchBans(a, x.server) catch |err| {
                        self.notice(i18n.tr("banimentos"), modError(err), true);
                        return;
                    };
                    e.kind = .{ .bans_data = .{ .server = try a.dupe(u8, x.server), .data = list } };
                } else {
                    const list = api.fetchInvites(a, x.server) catch |err| {
                        self.notice(i18n.tr("convites"), modError(err), true);
                        return;
                    };
                    e.kind = .{ .invites_data = .{ .server = try a.dupe(u8, x.server), .data = list } };
                }
            },
            .ack_server => |sid| {
                api.ackServer(a, sid) catch |err| self.notice(i18n.tr("marcar como lido"), modError(err), true);
                return;
            },
            .create_invite => |ch| {
                const code = api.createInvite(a, ch) catch |err| {
                    self.notice(i18n.tr("não deu para criar o convite"), modError(err), true);
                    return;
                };
                e.kind = .{ .invite_created = try a.dupe(u8, code) };
            },
            .leave_server => |l| {
                api.leaveServer(a, l.server, l.silent) catch |err| {
                    self.notice(i18n.tr("não deu para sair do servidor"), modError(err), true);
                    return;
                };
                // o Bonfire manda ServerMemberLeave (o store tira o servidor)
                self.notice(i18n.allocPrint(a, "você saiu de {s}", .{l.name}) catch i18n.tr("você saiu do servidor"), "", false);
                return;
            },
            .members => |m| e.kind = .{ .members = .{ .server = try a.dupe(u8, m.server), .data = try api.fetchMembers(a, m.server, m.online_only) } },
            .send => |s| {
                var attach: [max_attachments][]const u8 = undefined;
                var na: usize = 0;
                if (s.uploads.len > 0) {
                    if (self.autumn.len == 0) return error.UploadUnavailable;
                    // progresso somado de todos os arquivos
                    var grand: u64 = 0;
                    for (s.uploads) |u| grand += u.data.len;
                    var prog: UploadProgress = .{ .worker = self, .nonce = s.nonce, .grand = grand };
                    api.progress = .{ .ctx = &prog, .f = UploadProgress.cb };
                    defer api.progress = null;
                    for (s.uploads[0..@min(s.uploads.len, max_attachments)]) |u| {
                        attach[na] = api.upload(a, self.autumn, u.name, u.data) catch |err| {
                            e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                            posted = true;
                            self.sink.post(e);
                            return;
                        };
                        na += 1;
                        prog.base += u.data.len;
                    }
                } else if (s.file) |path| {
                    if (self.autumn.len == 0) return error.UploadUnavailable;
                    const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(20 * 1024 * 1024)) catch |err| {
                        e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                        posted = true;
                        self.sink.post(e);
                        return;
                    };
                    attach[0] = api.upload(a, self.autumn, std.fs.path.basename(path), data) catch |err| {
                        e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                        posted = true;
                        self.sink.post(e);
                        return;
                    };
                    na = 1;
                }
                const replies: []const api_mod.Client.Reply = if (s.reply) |r| &.{r} else &.{};
                const m = api.sendMessage(a, s.channel, s.content, s.nonce, replies, attach[0..na]) catch |err| {
                    e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = .{ .sent = .{ .nonce = try a.dupe(u8, s.nonce), .message = try model.flattenMessage(a, m) } };
            },
            .edit => |x| {
                try api.editMessage(a, x.channel, x.id, x.content);
                return;
            },
            .delete => |x| {
                try api.deleteMessage(a, x.channel, x.id);
                return;
            },
            .react => |x| {
                api.react(a, x.channel, x.id, x.emoji, x.add) catch |err| {
                    if (reactError(err)) |why| self.notice(why, "", true) else self.notice(i18n.tr("reação"), if (err == error.HttpError) api_mod.Client.lastError() else @errorName(err), true);
                };
                return;
            },
            .fetch_notif => {
                const s = api.fetchSetting(a, "notifications") catch |err| {
                    self.notice(i18n.tr("preferências de notificação"), @errorName(err), true);
                    return;
                };
                e.kind = .{ .notif_settings = s orelse "{}" };
            },
            .fetch_sidebar => {
                const r = api.fetchSettings(a, &.{ "ordering", "server-folders" }) catch |err| {
                    self.notice(i18n.tr("pastas de servidores"), @errorName(err), true);
                    return;
                };
                if (r[0] == null and r[1] == null) return;
                e.kind = .{ .settings_sync = .{ .ordering = r[0], .folders = r[1] } };
            },
            .save_sidebar => |x| {
                api.setSettings(a, &.{ "ordering", "server-folders" }, &.{ x.ordering, x.folders }, x.ts) catch |err| self.notice(i18n.tr("não deu para salvar as pastas"), @errorName(err), true);
                return;
            },
            .save_notif => |x| {
                api.setSetting(a, "notifications", x.json, x.ts) catch |err| self.notice(i18n.tr("não deu para salvar as notificações"), @errorName(err), true);
                return;
            },
            .edit_me => |body| {
                api.editMe(a, body) catch |err| {
                    self.notice(i18n.tr("não deu para salvar o perfil"), modError(err), true);
                    return;
                };
                e.kind = .{ .notice = .{ .text = i18n.tr("perfil salvo"), .err = false } };
            },
            .set_avatar => |path| {
                if (self.autumn.len == 0) return error.UploadUnavailable;
                // limite do servidor para avatars: 4 MB
                const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(4 * 1000 * 1000)) catch |err| {
                    self.notice(i18n.tr("avatar"), if (err == error.StreamTooLong) i18n.tr("imagem maior que 4 MB") else @errorName(err), true);
                    return;
                };
                const id = api.uploadTag(a, self.autumn, "avatars", std.fs.path.basename(path), data) catch |err| {
                    self.notice(i18n.tr("envio do avatar"), modError(err), true);
                    return;
                };
                const body = try std.json.Stringify.valueAlloc(a, .{ .avatar = id }, .{});
                api.editMe(a, body) catch |err| {
                    self.notice(i18n.tr("avatar"), modError(err), true);
                    return;
                };
                e.kind = .{ .notice = .{ .text = i18n.tr("avatar trocado"), .err = false } };
            },
            .sessions => e.kind = .{ .sessions_data = api.sessions(a) catch |err| {
                self.notice(i18n.tr("sessões"), modError(err), true);
                return;
            } },
            .session_rename => |x| {
                api.renameSession(a, x.id, x.name) catch |err| self.notice(i18n.tr("renomear sessão"), modError(err), true);
                e.kind = .{ .sessions_data = api.sessions(a) catch return };
            },
            .session_end => |x| {
                const ticket = api.mfaTicket(a, x.password) catch |err| {
                    self.notice(i18n.tr("senha"), if (std.mem.eql(u8, api_mod.Client.lastError(), "InvalidCredentials")) i18n.tr("senha errada") else modError(err), true);
                    return;
                };
                defer std.crypto.secureZero(u8, ticket);
                api.endSessions(a, x.id, ticket) catch |err| {
                    self.notice(i18n.tr("encerrar sessão"), modError(err), true);
                    return;
                };
                self.notice(if (x.id == null) i18n.tr("outras sessões encerradas") else i18n.tr("sessão encerrada"), "", false);
                e.kind = .{ .sessions_data = api.sessions(a) catch return };
            },
            .bots => |x| {
                if (try botsImpl(self, a, x.op, x.id, x.body, x.path, x.secret)) |k| e.kind = k else return;
            },
            .server_secret => |x| {
                const ticket = api.mfaTicketAuto(a, x.secret) catch |err| {
                    self.notice(i18n.tr("confirmação"), manageError(err), true);
                    return;
                };
                defer std.crypto.secureZero(u8, ticket);
                var pb: [128]u8 = undefined;
                const path = try std.fmt.bufPrint(&pb, "/servers/{s}", .{x.server});
                switch (x.op) {
                    .delete_server => {
                        api.callQuiet(a, .DELETE, path, null, ticket) catch |err| {
                            self.notice(i18n.tr("apagar servidor"), manageError(err), true);
                            return;
                        };
                        self.notice(i18n.tr("servidor apagado"), "", false);
                    },
                    .transfer_owner => {
                        const b = try std.json.Stringify.valueAlloc(a, .{ .owner = x.target }, .{});
                        api.callQuiet(a, .PATCH, path, b, ticket) catch |err| {
                            self.notice(i18n.tr("passar a posse"), manageError(err), true);
                            return;
                        };
                        self.notice(i18n.tr("posse do servidor transferida"), "", false);
                    },
                }
                return;
            },
            .manage => |x| {
                if (try self.manage(a, x.op, x.server, x.target, x.body, x.path)) |k| e.kind = k else return;
            },
            .relate => |x| {
                api.relate(a, x.op, x.target) catch |err| {
                    self.notice(switch (x.op) {
                        .request => i18n.tr("pedido de amizade"),
                        .accept => i18n.tr("aceitar"),
                        .remove => i18n.tr("amizade"),
                        .block => i18n.tr("bloquear"),
                        .unblock => i18n.tr("desbloquear"),
                    }, relError(err), true);
                    return;
                };
                const who = if (x.name.len > 0) x.name else x.target;
                const txt = switch (x.op) {
                    .request => try i18n.allocPrint(a, "pedido de amizade enviado para {s}", .{who}),
                    .accept => try i18n.allocPrint(a, "agora você e {s} são amigos", .{who}),
                    .remove => try i18n.allocPrint(a, "amizade/pedido com {s} desfeito", .{who}),
                    .block => try i18n.allocPrint(a, "{s} bloqueado(a)", .{who}),
                    .unblock => try i18n.allocPrint(a, "{s} desbloqueado(a)", .{who}),
                };
                e.kind = .{ .notice = .{ .text = txt, .err = false } };
            },
            .create_group => |x| e.kind = .{ .dm_opened = api.createGroup(a, x.name, x.users) catch |err| {
                self.notice(i18n.tr("criar grupo"), relError(err), true);
                return;
            } },
            .pin => |x| {
                api.pin(a, x.channel, x.id, x.on) catch |err| self.notice(if (x.on) i18n.tr("não deu para fixar") else i18n.tr("não deu para desafixar"), modError(err), true);
                return;
            },
            .search => |x| e.kind = .{ .search_results = .{
                .channel = try a.dupe(u8, x.channel),
                .query = try a.dupe(u8, x.query),
                .pinned = x.pinned,
                .data = api.search(a, x.channel, if (x.pinned) null else x.query, x.pinned) catch |err| {
                    self.notice(i18n.tr("busca"), modError(err), true);
                    return;
                },
            } },
            .server_search => |x| {
                const ch = try a.dupe(u8, x.channel);
                const res = (if (x.query) |q| api.searchPage(a, x.channel, q, x.before) else api.fetchMessages(a, x.channel, x.before, 100)) catch {
                    // sem permissão de ler o histórico, por exemplo: pula o canal
                    e.kind = .{ .server_search_page = .{ .token = x.token, .channel = ch, .data = .{}, .scanned = 0, .next = null, .failed = true } };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                var keep: std.ArrayList(model.WireMessage) = .empty;
                for (res.messages) |m| if (std.mem.eql(u8, m.author, x.author)) try keep.append(a, m);
                const n = res.messages.len;
                e.kind = .{ .server_search_page = .{
                    .token = x.token,
                    .channel = ch,
                    .data = .{ .messages = keep.items, .users = res.users, .members = res.members },
                    .scanned = @intCast(n),
                    .next = if (n >= 100) res.messages[n - 1]._id else null,
                } };
            },
            .sync_unreads => e.kind = .{ .unreads = api.syncUnreads(a) catch |err| {
                self.notice(i18n.tr("não lidas"), @errorName(err), true);
                return;
            } },
            .ack => |x| {
                api.ack(a, x.channel, x.id) catch {};
                return;
            },
            .status => |x| {
                try api.setStatus(a, x.presence, x.text);
                return;
            },
            .open_dm => |u| e.kind = .{ .dm_opened = try api.openDm(a, u) },
            .discover => |k| {
                const data = fetchDiscover(self, a, k) catch |err| {
                    e.kind = .{ .discover_failed = .{ .kind = k, .reason = try a.dupe(u8, switch (err) {
                        error.NoBuildId => i18n.tr("o stt.gg mudou de formato"),
                        error.TooLarge => i18n.tr("resposta grande demais"),
                        else => @errorName(err),
                    }) } };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = data;
            },
            .invite_preview => |code| {
                const p = api.fetchInvite(a, code) catch |err| {
                    self.notice(i18n.tr("convite"), if (err == error.HttpError) i18n.tr("convite inválido ou expirado") else @errorName(err), true);
                    return;
                };
                e.kind = .{ .invite_preview = p };
            },
            .invite_join => |code| {
                const r = api.joinInvite(a, code) catch |err| {
                    self.notice(i18n.tr("não entrou"), if (api_mod.Client.lastError().len > 0) api_mod.Client.lastError() else @errorName(err), true);
                    return;
                };
                const name = if (r.server) |s| s.name else if (r.channel) |ch| ch.name orelse i18n.tr("grupo") else "?";
                e.kind = .{ .invite_joined = .{ .server_id = if (r.server) |s| s._id else null, .name = name } };
            },
            .bot_preview => |id| {
                const b = api.fetchBotInvite(a, id) catch |err| {
                    self.notice("bot", @errorName(err), true);
                    return;
                };
                e.kind = .{ .bot_preview = b };
            },
            .bot_add => |x| {
                api.inviteBot(a, x.bot, x.server) catch |err| {
                    self.notice(i18n.tr("não adicionou o bot"), if (api_mod.Client.lastError().len > 0) api_mod.Client.lastError() else @errorName(err), true);
                    return;
                };
                self.notice(i18n.tr("bot adicionado ao servidor"), "", false);
                return;
            },
            .member => |x| {
                const m: ?model.Member = api.fetchMember(a, x.server, x.user) catch null;
                // usuário que nunca apareceu (ex.: só está na call): sem ele o nome vira "(desconhecido)"
                const u: ?model.User = if (x.want_user) api.fetchUser(a, x.user) catch null else null;
                const deep = @import("util/deep.zig");
                e.kind = .{ .member_fetched = .{
                    .server = try a.dupe(u8, x.server),
                    .user = try a.dupe(u8, x.user),
                    .member = if (m) |mm| try deep.clone(a, model.Member, mm) else null,
                    .user_data = if (u) |uu| try deep.clone(a, model.User, uu) else null,
                } };
            },
            .profile => |uid| {
                const p = api.fetchProfile(a, uid) catch |err| {
                    self.notice(i18n.tr("perfil"), @errorName(err), true);
                    return;
                };
                const bio = if (p.content) |c2| try a.dupe(u8, c2[0..@min(c2.len, 4000)]) else null;
                e.kind = .{ .profile = .{ .user = try a.dupe(u8, uid), .bio = bio } };
            },
            .join_call => |x| {
                const node = @import("voice/nodes.zig").pickFastest(self.io, x.nodes);
                const tok = api.joinCall(a, x.channel, node) catch |err| {
                    // evento próprio: a UI precisa limpar o canal "conectando…"
                    const reason = if (api_mod.voiceErrorText(api_mod.Client.lastError())) |t| try a.dupe(u8, t) else try failText(a, err);
                    e.kind = .{ .voice_failed = .{ .channel = try a.dupe(u8, x.channel), .reason = reason } };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = .{ .voice_token = .{ .channel = try a.dupe(u8, x.channel), .token = tok } };
            },
        }
        posted = true;
        self.sink.post(e);
    }
};

// ------------------------------------------------------------------ Discover

fn sttClient(self: *Worker) *api_mod.Client {
    if (self.stt == null) self.stt = api_mod.Client.init(self.gpa, self.io, self.discover_url); // sem token
    return &self.stt.?;
}

/// Lê o buildId do Next.js na página do Discover.
fn refreshBuildId(self: *Worker) !void {
    const c = sttClient(self);
    var ub: [512]u8 = undefined;
    const url = try std.fmt.bufPrint(&ub, "{s}/discover/servers", .{std.mem.trimEnd(u8, self.discover_url, "/")});
    const res = try c.request(.GET, url, null, "");
    defer self.gpa.free(res.body);
    if (@backingInt(res.status) != 200) return error.HttpError;
    const id = discover.extractBuildId(res.body) orelse return error.NoBuildId;
    @memcpy(self.build_id[0..id.len], id);
    self.build_len = id.len;
}

pub fn fetchDiscover(self: *Worker, a: std.mem.Allocator, k: discover.Kind) !ev.Kind {
    if (self.build_len == 0) try refreshBuildId(self);
    var tries: u8 = 0;
    while (true) : (tries += 1) {
        var ub: [512]u8 = undefined;
        const url = try std.fmt.bufPrint(&ub, "{s}/_next/data/{s}/discover/{s}.json", .{ std.mem.trimEnd(u8, self.discover_url, "/"), self.build_id[0..self.build_len], @tagName(k) });
        const res = try sttClient(self).request(.GET, url, null, "");
        defer self.gpa.free(res.body);
        const code = @backingInt(res.status);
        // deploy novo: o buildId mudou
        if (code == 404 and tries == 0) {
            try refreshBuildId(self);
            continue;
        }
        if (code != 200) return error.HttpError;
        const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .allocate = .alloc_always };
        switch (k) {
            .servers => {
                const p = std.json.parseFromSliceLeaky(discover.ServersPage, a, res.body, opts) catch return error.BadJson;
                const l = p.pageProps.servers;
                return .{ .discover_data = .{ .kind = k, .servers = l[0..@min(l.len, discover.max_items)], .tags = p.pageProps.popularTags } };
            },
            .bots => {
                const p = std.json.parseFromSliceLeaky(discover.BotsPage, a, res.body, opts) catch return error.BadJson;
                const l = p.pageProps.bots;
                return .{ .discover_data = .{ .kind = k, .bots = l[0..@min(l.len, discover.max_items)], .tags = p.pageProps.popularTags } };
            },
            .themes => {
                const p = std.json.parseFromSliceLeaky(discover.ThemesPage, a, res.body, opts) catch return error.BadJson;
                const l = p.pageProps.themes;
                return .{ .discover_data = .{ .kind = k, .themes = l[0..@min(l.len, discover.max_items)], .tags = p.pageProps.popularTags } };
            },
        }
    }
}

/// Progresso do upload → evento (no máximo a cada 5%).
/// Anexo já lido pelo App (bytes e nome higienizado).
pub const Upload = struct { name: []const u8, data: []const u8 };
/// anexos por mensagem (limite do servidor)
pub const max_attachments = 5;

const UploadProgress = struct {
    worker: *Worker,
    nonce: []const u8,
    last_pct: u32 = 0,
    /// vários arquivos: bytes dos já enviados e soma de todos (0 = só este)
    base: u64 = 0,
    grand: u64 = 0,
    fn cb(ctx: *anyopaque, sent_one: usize, total_one: usize) void {
        const self: *UploadProgress = @ptrCast(@alignCast(ctx));
        if (total_one == 0) return;
        // o total do multipart é um pouco maior que os bytes do arquivo
        const sent: u64 = self.base + sent_one;
        const total: u64 = @max(self.base + total_one, self.grand);
        const pct: u32 = @intCast(@min(100, sent * 100 / total));
        if (pct < self.last_pct + 5 and sent < total) return;
        self.last_pct = pct;
        const e = ev.Event.create(self.worker.gpa) catch return;
        e.kind = .{ .upload_progress = .{ .nonce = e.alloc().dupe(u8, self.nonce) catch return e.destroy(self.worker.gpa), .sent = sent, .total = total } };
        self.worker.sink.post(e);
    }
};

/// Recusas de reação. Curtas: dividem a barra de
/// status com os atalhos. null = outro erro.
fn reactError(err: anyerror) ?[]const u8 {
    const t = api_mod.Client.lastError();
    const eq = std.mem.eql;
    if (err == error.RateLimited) return i18n.tr("muitas reações; espere um pouco");
    if (err != error.HttpError) return null; // rede: não há resposta do servidor
    if (eq(u8, t, "MissingPermission")) return i18n.tr("sem permissão para essa reação aqui");
    if (eq(u8, t, "InvalidOperation")) return i18n.tr("o servidor não aceita essa reação");
    if (eq(u8, t, "NotFound")) return i18n.tr("a mensagem ou o emoji não existe mais");
    return null;
}

fn failText(a: std.mem.Allocator, err: anyerror) ![]const u8 {
    const detail = api_mod.Client.lastError();
    return switch (err) {
        error.Unauthorized => a.dupe(u8, i18n.tr("e-mail ou senha incorretos")),
        error.RateLimited => a.dupe(u8, i18n.tr("muitas tentativas — espere um pouco")),
        else => if (detail.len > 0)
            std.fmt.allocPrint(a, "{s} ({s})", .{ detail, @errorName(err) })
        else
            a.dupe(u8, @errorName(err)),
    };
}

fn loginResult(a: std.mem.Allocator, r: model.LoginResponse) !ev.Kind {
    if (std.mem.eql(u8, r.result, "Success")) {
        return .{ .login_ok = .{
            ._id = r._id orelse "",
            .user_id = r.user_id orelse return .{ .login_failed = try a.dupe(u8, i18n.tr("resposta inválida")) },
            .token = r.token orelse return .{ .login_failed = try a.dupe(u8, i18n.tr("resposta inválida")) },
            .name = r.name orelse "",
        } };
    }
    if (std.mem.eql(u8, r.result, "MFA")) {
        return .{ .login_mfa = .{ .ticket = r.ticket orelse "", .methods = r.allowed_methods orelse &.{} } };
    }
    if (std.mem.eql(u8, r.result, "Disabled")) return .{ .login_failed = try a.dupe(u8, i18n.tr("conta desativada")) };
    return .{ .login_failed = try a.dupe(u8, r.result) };
}
