//! Cache em memória do estado do Stoat. Só a thread principal mexe aqui.
//! Todos os dados são copiados (deep.clone) para o allocator do store, então
//! nenhum ponteiro aponta para arenas de eventos já liberados.
const std = @import("std");
const i18n = @import("i18n.zig");
const model = @import("net/model.zig");
const ev = @import("events.zig");
const deep = @import("util/deep.zig");
const notif_prefs = @import("notif_prefs.zig");
const folders = @import("folders.zig");

pub const max_messages_per_channel = 1500;

pub fn OwnedMap(comptime V: type) type {
    return struct {
        map: std.StringHashMapUnmanaged(V) = .empty,
        const Self = @This();

        pub fn get(self: *Self, k: []const u8) ?*V {
            return self.map.getPtr(k);
        }
        pub fn put(self: *Self, gpa: std.mem.Allocator, k: []const u8, v: V) !void {
            const nv = try deep.clone(gpa, V, v);
            const gop = try self.map.getOrPut(gpa, k);
            if (gop.found_existing) {
                deep.free(gpa, V, gop.value_ptr.*);
            } else {
                gop.key_ptr.* = gpa.dupe(u8, k) catch |e| {
                    _ = self.map.remove(k);
                    deep.free(gpa, V, nv);
                    return e;
                };
            }
            gop.value_ptr.* = nv;
        }
        pub fn remove(self: *Self, gpa: std.mem.Allocator, k: []const u8) void {
            if (self.map.fetchRemove(k)) |kv| {
                deep.free(gpa, V, kv.value);
                gpa.free(kv.key);
            }
        }
        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            var it = self.map.iterator();
            while (it.next()) |e| {
                deep.free(gpa, V, e.value_ptr.*);
                gpa.free(e.key_ptr.*);
            }
            self.map.deinit(gpa);
        }
        pub fn count(self: *const Self) usize {
            return self.map.count();
        }
    };
}

pub const ChannelMessages = struct {
    list: std.ArrayList(model.Message) = .empty,
    loaded: bool = false,
    loading: bool = false,
    has_more: bool = true,

    pub fn find(self: *ChannelMessages, id: []const u8) ?usize {
        // busca binária (lista ordenada por ULID)
        var lo: usize = 0;
        var hi: usize = self.list.items.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            switch (std.mem.order(u8, self.list.items[mid]._id, id)) {
                .eq => return mid,
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        // mensagens pendentes usam nonce como id; procura linear no fim
        var i = self.list.items.len;
        while (i > 0 and self.list.items.len - i < 32) {
            i -= 1;
            if (std.mem.eql(u8, self.list.items[i]._id, id)) return i;
        }
        return null;
    }
};

pub const Typing = struct { user: []const u8, until_ms: i64 };

/// `server`: dono do emoji (vazio = de nenhum servidor que ainda o tenha).
pub const StoredEmoji = struct { name: []const u8, server: []const u8 = "" };

pub const Store = struct {
    gpa: std.mem.Allocator,
    self_id: []const u8 = "",
    users: OwnedMap(model.User) = .{},
    channels: OwnedMap(model.Channel) = .{},
    servers: std.ArrayList(model.StoredServer) = .empty,
    /// membros por servidor: "server\x00user" -> Member
    members: OwnedMap(model.Member) = .{},
    messages: std.StringHashMapUnmanaged(*ChannelMessages) = .empty,
    /// último id lido por canal
    unreads: OwnedMap([]const u8) = .{},
    /// menções não lidas por canal
    mention_count: std.StringHashMapUnmanaged(u32) = .empty,
    /// `GET /sync/unreads` já chegou depois do último Ready. Antes disso um
    /// canal sem entrada conta como lido (senão tudo piscaria como não lido).
    unreads_synced: bool = false,
    /// níveis/silêncios de notificação (sincronizados com a conta)
    notif: notif_prefs.Prefs = .{},
    /// pastas e ordem dos servidores (folders.zig, chaves sincronizadas)
    sidebar: folders.Sidebar = .{},
    /// emojis dos servidores, por id
    emojis: OwnedMap(StoredEmoji) = .{},
    typing: std.StringHashMapUnmanaged(std.ArrayList(Typing)) = .empty,
    voice: OwnedMap([]const model.VoiceParticipant) = .{},
    /// incrementa a cada mudança — a UI usa para saber se precisa redesenhar
    version: u64 = 0,

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Store) void {
        const g = self.gpa;
        self.clear();
        self.users.deinit(g);
        self.channels.deinit(g);
        self.members.deinit(g);
        self.unreads.deinit(g);
        self.emojis.deinit(g);
        self.voice.deinit(g);
        self.servers.deinit(g);
        self.messages.deinit(g);
        self.mention_count.deinit(g);
        self.notif.deinit(g);
        self.sidebar.deinit(g);
        self.typing.deinit(g);
    }

    /// Limpa tudo (logout ou novo Ready).
    pub fn clear(self: *Store) void {
        const g = self.gpa;
        for (self.servers.items) |s| deep.free(g, model.StoredServer, s);
        self.servers.clearRetainingCapacity();
        self.users.deinit(g);
        self.users = .{};
        self.channels.deinit(g);
        self.channels = .{};
        self.members.deinit(g);
        self.members = .{};
        self.unreads.deinit(g);
        self.unreads = .{};
        self.unreads_synced = false;
        self.notif.deinit(g);
        self.sidebar.deinit(g);
        self.emojis.deinit(g);
        self.emojis = .{};
        self.voice.deinit(g);
        self.voice = .{};
        var mit = self.messages.iterator();
        while (mit.next()) |e| {
            for (e.value_ptr.*.list.items) |m| deep.free(g, model.Message, m);
            e.value_ptr.*.list.deinit(g);
            g.destroy(e.value_ptr.*);
            g.free(e.key_ptr.*);
        }
        self.messages.clearRetainingCapacity();
        var cit = self.mention_count.iterator();
        while (cit.next()) |e| g.free(e.key_ptr.*);
        self.mention_count.clearRetainingCapacity();
        var tit = self.typing.iterator();
        while (tit.next()) |e| {
            for (e.value_ptr.items) |t| g.free(t.user);
            e.value_ptr.deinit(g);
            g.free(e.key_ptr.*);
        }
        self.typing.clearRetainingCapacity();
        if (self.self_id.len > 0) g.free(self.self_id);
        self.self_id = "";
        self.version +%= 1;
    }

    pub fn setSelf(self: *Store, id: []const u8) !void {
        if (self.self_id.len > 0) self.gpa.free(self.self_id);
        self.self_id = try self.gpa.dupe(u8, id);
    }

    pub fn me(self: *Store) ?*model.User {
        return self.users.get(self.self_id);
    }

    pub fn server(self: *Store, id: []const u8) ?*model.StoredServer {
        for (self.servers.items) |*s| if (std.mem.eql(u8, s._id, id)) return s;
        return null;
    }

    pub fn serverIndex(self: *Store, id: []const u8) ?usize {
        for (self.servers.items, 0..) |s, i| if (std.mem.eql(u8, s._id, id)) return i;
        return null;
    }

    fn memberKey(buf: []u8, server_id: []const u8, user: []const u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s}\x00{s}", .{ server_id, user }) catch "";
    }

    pub fn member(self: *Store, server_id: []const u8, user: []const u8) ?*model.Member {
        var b: [80]u8 = undefined;
        return self.members.get(memberKey(&b, server_id, user));
    }

    pub fn putMember(self: *Store, m: model.Member) !void {
        var b: [80]u8 = undefined;
        try self.members.put(self.gpa, memberKey(&b, m._id.server, m._id.user), m);
    }

    pub fn channelMessages(self: *Store, channel: []const u8) !*ChannelMessages {
        if (self.messages.get(channel)) |c| return c;
        const c = try self.gpa.create(ChannelMessages);
        c.* = .{};
        try self.messages.put(self.gpa, try self.gpa.dupe(u8, channel), c);
        return c;
    }

    /// Nome de exibição: apelido no servidor > display_name > username.
    pub fn displayName(self: *Store, user_id: []const u8, server_id: ?[]const u8) []const u8 {
        if (server_id) |sid| if (self.member(sid, user_id)) |m| if (m.nickname) |n| if (n.len > 0) return n;
        if (self.users.get(user_id)) |u| return u.name();
        return i18n.tr("(desconhecido)");
    }

    /// Cor do cargo mais alto com cor (rank menor = mais alto).
    pub fn roleColour(self: *Store, user_id: []const u8, server_id: ?[]const u8) ?[]const u8 {
        const sid = server_id orelse return null;
        const m = self.member(sid, user_id) orelse return null;
        const srv = self.server(sid) orelse return null;
        const roles = m.roles orelse return null;
        var best: ?model.RoleEntry = null;
        for (srv.roles) |r| {
            if (r.colour == null) continue;
            for (roles) |rid| if (std.mem.eql(u8, rid, r.id)) {
                if (best == null or r.rank < best.?.rank) best = r;
            };
        }
        return if (best) |b| b.colour else null;
    }

    /// Cargo com `hoist` mais alto do membro (define o grupo na lista de membros).
    pub fn hoistRole(self: *Store, user_id: []const u8, server_id: []const u8) ?model.RoleEntry {
        const m = self.member(server_id, user_id) orelse return null;
        const srv = self.server(server_id) orelse return null;
        const roles = m.roles orelse return null;
        var best: ?model.RoleEntry = null;
        for (srv.roles) |r| {
            if (!r.hoist) continue;
            for (roles) |rid| if (std.mem.eql(u8, rid, r.id)) {
                if (best == null or r.rank < best.?.rank) best = r;
            };
        }
        return best;
    }

    /// Cargos do membro, do mais alto para o mais baixo (perfil).
    pub fn memberRoles(self: *Store, a: std.mem.Allocator, user_id: []const u8, server_id: []const u8) []model.RoleEntry {
        const m = self.member(server_id, user_id) orelse return &.{};
        const srv = self.server(server_id) orelse return &.{};
        const roles = m.roles orelse return &.{};
        var out: std.ArrayList(model.RoleEntry) = .empty;
        for (srv.roles) |r| for (roles) |rid| if (std.mem.eql(u8, rid, r.id)) {
            out.append(a, r) catch {};
        };
        std.mem.sort(model.RoleEntry, out.items, {}, struct {
            fn lt(_: void, x: model.RoleEntry, y: model.RoleEntry) bool {
                return x.rank < y.rank;
            }
        }.lt);
        return out.items;
    }

    /// Notas salvas nunca; menção
    /// pendente sempre; senão compara o último lido com a última mensagem —
    /// canal que nunca foi aberto (sem entrada) conta como lido desde "0".
    pub fn isUnread(self: *Store, ch: *const model.Channel) bool {
        const last = ch.last_message_id orelse return false;
        if (ch.kind() == .saved) return false;
        if (self.mentions(ch._id) > 0) return true;
        if (self.unreads.get(ch._id)) |read| return model.ulidLess(read.*, last);
        return self.unreads_synced;
    }

    pub fn mentions(self: *Store, channel_id: []const u8) u32 {
        return self.mention_count.get(channel_id) orelse 0;
    }

    pub fn markRead(self: *Store, channel_id: []const u8, msg_id: []const u8) !void {
        try self.unreads.put(self.gpa, channel_id, msg_id);
        if (self.mention_count.fetchRemove(channel_id)) |kv| self.gpa.free(kv.key);
        self.version +%= 1;
    }

    /// Menções mais novas que o último lido. O servidor registra a menção numa
    /// tarefa atrasada; se ela roda depois do ack, a menção fica na lista para
    /// sempre (já lida) — por isso não dá para confiar no total.
    fn freshMentions(u: model.ChannelUnread) u32 {
        const ms = u.mentions orelse return 0;
        var n: u32 = 0;
        for (ms) |m| {
            if (u.last_id == null or model.ulidLess(u.last_id.?, m)) n +|= 1;
        }
        return n;
    }

    fn bumpMention(self: *Store, channel_id: []const u8, n: u32) !void {
        const gop = try self.mention_count.getOrPut(self.gpa, channel_id);
        if (!gop.found_existing) {
            gop.key_ptr.* = try self.gpa.dupe(u8, channel_id);
            gop.value_ptr.* = 0;
        }
        gop.value_ptr.* += n;
    }

    // --------------------------------------------------------- mensagens

    /// Insere/atualiza mantendo a ordem por id.
    pub fn insertMessage(self: *Store, m: model.Message) !void {
        const cm = try self.channelMessages(m.channel);
        if (cm.find(m._id)) |i| {
            deep.free(self.gpa, model.Message, cm.list.items[i]);
            cm.list.items[i] = try deep.clone(self.gpa, model.Message, m);
            return;
        }
        const owned = try deep.clone(self.gpa, model.Message, m);
        // posição de inserção (normalmente o fim)
        var pos = cm.list.items.len;
        while (pos > 0 and !cm.list.items[pos - 1].pending and model.ulidLess(m._id, cm.list.items[pos - 1]._id)) pos -= 1;
        // mensagens pendentes ficam sempre no fim
        while (pos > 0 and cm.list.items[pos - 1].pending and !m.pending) pos -= 1;
        try cm.list.insert(self.gpa, pos, owned);
        if (cm.list.items.len > max_messages_per_channel) {
            const old = cm.list.orderedRemove(0);
            deep.free(self.gpa, model.Message, old);
            cm.has_more = true;
        }
    }

    pub fn removeMessage(self: *Store, channel: []const u8, id: []const u8) void {
        const cm = self.messages.get(channel) orelse return;
        if (cm.find(id)) |i| {
            const old = cm.list.orderedRemove(i);
            deep.free(self.gpa, model.Message, old);
        }
    }

    pub fn message(self: *Store, channel: []const u8, id: []const u8) ?*model.Message {
        const cm = self.messages.get(channel) orelse return null;
        const i = cm.find(id) orelse return null;
        return &cm.list.items[i];
    }

    // --------------------------------------------------------- digitação

    pub fn setTyping(self: *Store, channel: []const u8, user: []const u8, start: bool, now_ms: i64) !void {
        const gop = try self.typing.getOrPut(self.gpa, channel);
        if (!gop.found_existing) {
            gop.key_ptr.* = try self.gpa.dupe(u8, channel);
            gop.value_ptr.* = .empty;
        }
        const l = gop.value_ptr;
        for (l.items, 0..) |t, i| if (std.mem.eql(u8, t.user, user)) {
            if (start) {
                l.items[i].until_ms = now_ms + 6000;
            } else {
                self.gpa.free(t.user);
                _ = l.orderedRemove(i);
            }
            return;
        };
        if (start and l.items.len < 32) try l.append(self.gpa, .{ .user = try self.gpa.dupe(u8, user), .until_ms = now_ms + 6000 });
    }

    pub fn typingIn(self: *Store, channel: []const u8, now_ms: i64) []const Typing {
        const l = self.typing.getPtr(channel) orelse return &.{};
        var i: usize = 0;
        while (i < l.items.len) {
            if (l.items[i].until_ms < now_ms) {
                self.gpa.free(l.items[i].user);
                _ = l.orderedRemove(i);
            } else i += 1;
        }
        return l.items;
    }

    // --------------------------------------------------------- eventos

    pub fn apply(self: *Store, kind: *const ev.Kind, now_ms: i64) !void {
        const g = self.gpa;
        self.version +%= 1;
        switch (kind.*) {
            .ready => |r| {
                const keep_self = try g.dupe(u8, self.self_id);
                defer g.free(keep_self);
                // as preferências de notificação sobrevivem à reconexão (são
                // buscadas de novo logo depois; sem isso um canal silenciado
                // poderia notificar nesse meio tempo)
                const keep_notif = self.notif;
                const keep_sidebar = self.sidebar;
                self.notif = .{};
                self.sidebar = .{};
                self.clear();
                self.notif = keep_notif;
                self.sidebar = keep_sidebar;
                try self.setSelf(keep_self);
                for (r.users) |u| try self.users.put(g, u._id, u);
                for (r.channels) |c| try self.channels.put(g, c._id, c);
                var tmp = std.heap.ArenaAllocator.init(g);
                defer tmp.deinit();
                for (r.servers) |s| try self.servers.append(g, try deep.clone(g, model.StoredServer, try model.flattenServer(tmp.allocator(), s)));
                for (r.flat_servers) |s| try self.servers.append(g, try deep.clone(g, model.StoredServer, s));
                for (r.members) |m| try self.putMember(m);
                for (r.emojis) |e| try self.putEmoji(e);
                for (r.channel_unreads) |u| {
                    if (u.last_id) |l| try self.unreads.put(g, u._id.channel, l);
                    const n = freshMentions(u);
                    if (n > 0) try self.bumpMention(u._id.channel, n);
                }
                for (r.voice_states) |vs| try self.voice.put(g, vs.id, vs.participants);
            },
            .notif_settings => |json| {
                var p = try notif_prefs.Prefs.parse(g, json, now_ms);
                errdefer p.deinit(g);
                self.notif.deinit(g);
                self.notif = p;
            },
            .settings_sync => |s| {
                if (s.notifications) |json| {
                    var p = try notif_prefs.Prefs.parse(g, json, now_ms);
                    errdefer p.deinit(g);
                    self.notif.deinit(g);
                    self.notif = p;
                }
                if (s.folders) |json| try self.sidebar.setFolders(g, json);
                if (s.ordering) |json| try self.sidebar.setOrdering(g, json);
            },
            .unreads => |list| {
                // a lista do servidor é a verdade: substitui o que havia
                self.unreads.deinit(g);
                self.unreads = .{};
                var cit = self.mention_count.iterator();
                while (cit.next()) |e| g.free(e.key_ptr.*);
                self.mention_count.clearRetainingCapacity();
                for (list) |u| {
                    if (u.last_id) |l| try self.unreads.put(g, u._id.channel, l);
                    const n = freshMentions(u);
                    if (n > 0) try self.bumpMention(u._id.channel, n);
                }
                self.unreads_synced = true;
            },
            .message => |m| {
                if (m.author.len > 0) if (self.channels.get(m.channel)) |c| try deep.replace(g, ?[]const u8, &c.last_message_id, m._id);
                if (std.mem.eql(u8, m.author, self.self_id)) {
                    try self.unreads.put(g, m.channel, m._id);
                } else if (m.mentions) |ms| {
                    for (ms) |u| if (std.mem.eql(u8, u, self.self_id)) try self.bumpMention(m.channel, 1);
                }
                // só guarda se o canal já foi carregado (senão o histórico vem depois)
                if (self.messages.get(m.channel)) |cm| if (cm.loaded) try self.insertMessage(m);
                try self.setTyping(m.channel, m.author, false, now_ms);
            },
            .message_update => |u| if (self.message(u.channel, u.id)) |m| {
                if (u.content) |ct| try deep.replace(g, ?[]const u8, &m.content, ct);
                if (u.edited) |ed| try deep.replace(g, ?[]const u8, &m.edited, ed);
                if (u.embeds) |em| try deep.replace(g, ?[]const model.Embed, &m.embeds, em);
                if (u.pinned) |p| m.pinned = p;
            },
            .message_append => |u| if (self.message(u.channel, u.id)) |m| {
                if (u.embeds) |em| try deep.replace(g, ?[]const model.Embed, &m.embeds, em);
            },
            .message_delete => |d| self.removeMessage(d.channel, d.id),
            .bulk_delete => |d| for (d.ids) |id| self.removeMessage(d.channel, id),
            .react => |r| if (self.message(r.channel, r.id)) |m| try self.applyReact(m, r.emoji, r.user, r.add),
            .reaction_clear => |r| if (self.message(r.channel, r.id)) |m| {
                var list: std.ArrayList(model.Reaction) = .empty;
                defer list.deinit(g);
                for (m.reactions) |x| if (!std.mem.eql(u8, x.emoji, r.emoji)) try list.append(g, x);
                try deep.replace(g, []const model.Reaction, &m.reactions, list.items);
            },
            .channel_create => |c| try self.channels.put(g, c._id, c),
            .channel_update => |u| if (self.channels.get(u.id)) |c| {
                if (u.data.name) |n| try deep.replace(g, ?[]const u8, &c.name, n);
                if (u.data.description) |d| try deep.replace(g, ?[]const u8, &c.description, d);
                if (u.data.last_message_id) |d| try deep.replace(g, ?[]const u8, &c.last_message_id, d);
                if (u.data.recipients) |r| try deep.replace(g, ?[]const []const u8, &c.recipients, r);
                if (u.data.active) |b| c.active = b;
                for (u.clear) |f| if (std.mem.eql(u8, f, "Description")) try deep.replace(g, ?[]const u8, &c.description, null);
            },
            .channel_delete => |id| self.channels.remove(g, id),
            .group_member => |gm| if (self.channels.get(gm.id)) |c| {
                var list: std.ArrayList([]const u8) = .empty;
                defer list.deinit(g);
                for (c.recipients orelse &.{}) |r| if (!std.mem.eql(u8, r, gm.user)) try list.append(g, r);
                if (gm.join) try list.append(g, gm.user);
                try deep.replace(g, ?[]const []const u8, &c.recipients, list.items);
            },
            .typing => |t| try self.setTyping(t.channel, t.user, t.start, now_ms),
            .channel_ack => |a| try self.markRead(a.channel, a.message_id),
            .server_create => |s| {
                if (self.serverIndex(s.server._id) == null) try self.servers.append(g, try deep.clone(g, model.StoredServer, s.server));
                for (s.channels) |c| try self.channels.put(g, c._id, c);
                for (s.emojis) |e| try self.putEmoji(e);
            },
            .server_update => |u| if (self.server(u.id)) |s| {
                if (u.data.name) |n| try deep.replace(g, []const u8, &s.name, n);
                if (u.data.description) |d| try deep.replace(g, ?[]const u8, &s.description, d);
                if (u.data.channels) |c| try deep.replace(g, []const []const u8, &s.channels, c);
                if (u.data.categories) |c| try deep.replace(g, []const model.Category, &s.categories, c);
                if (u.data.owner) |o| try deep.replace(g, []const u8, &s.owner, o);
                if (u.data.icon) |ic| try deep.replace(g, ?model.File, &s.icon, ic);
                if (u.data.default_permissions) |p| s.default_permissions = p;
                for (u.clear) |f| {
                    if (std.mem.eql(u8, f, "Icon")) try deep.replace(g, ?model.File, &s.icon, null);
                    if (std.mem.eql(u8, f, "Description")) try deep.replace(g, ?[]const u8, &s.description, null);
                    if (std.mem.eql(u8, f, "Categories")) try deep.replace(g, []const model.Category, &s.categories, &.{});
                }
            },
            .server_delete => |id| if (self.serverIndex(id)) |i| {
                const s = self.servers.orderedRemove(i);
                deep.free(g, model.StoredServer, s);
            },
            .member_update => |u| if (self.member(u.id.server, u.id.user)) |m| {
                if (u.data.nickname) |n| try deep.replace(g, ?[]const u8, &m.nickname, n);
                if (u.data.roles) |r| try deep.replace(g, ?[]const []const u8, &m.roles, r);
                if (u.data.timeout) |t| try deep.replace(g, ?[]const u8, &m.timeout, t);
                for (u.clear) |f| {
                    if (std.mem.eql(u8, f, "Nickname")) try deep.replace(g, ?[]const u8, &m.nickname, null);
                    if (std.mem.eql(u8, f, "Roles")) try deep.replace(g, ?[]const []const u8, &m.roles, null);
                    if (std.mem.eql(u8, f, "Timeout")) try deep.replace(g, ?[]const u8, &m.timeout, null);
                }
            },
            .member_join => |id| try self.putMember(.{ ._id = id }),
            .member_leave => |id| {
                var b: [80]u8 = undefined;
                self.members.remove(g, memberKey(&b, id.server, id.user));
                if (std.mem.eql(u8, id.user, self.self_id)) if (self.serverIndex(id.server)) |i| {
                    deep.free(g, model.StoredServer, self.servers.orderedRemove(i));
                };
            },
            .role_update => |r| if (self.server(r.server)) |s| {
                var list: std.ArrayList(model.RoleEntry) = .empty;
                defer list.deinit(g);
                var found = false;
                for (s.roles) |x| {
                    if (std.mem.eql(u8, x.id, r.role_id)) {
                        found = true;
                        try list.append(g, .{
                            .id = x.id,
                            .name = r.data.name orelse x.name,
                            .colour = if (r.clear_colour) null else r.data.colour orelse x.colour,
                            .hoist = r.data.hoist orelse x.hoist,
                            .rank = r.data.rank orelse x.rank,
                            .permissions = r.data.permissions orelse x.permissions,
                        });
                    } else try list.append(g, x);
                }
                if (!found) try list.append(g, .{ .id = r.role_id, .name = r.data.name orelse "", .colour = r.data.colour, .hoist = r.data.hoist orelse false, .rank = r.data.rank orelse 0, .permissions = r.data.permissions orelse .{} });
                try deep.replace(g, []const model.RoleEntry, &s.roles, list.items);
            },
            .role_ranks => |r| if (self.server(r.server)) |s| {
                const list = try g.dupe(model.RoleEntry, s.roles);
                defer g.free(list);
                for (list) |*x| for (r.ranks, 0..) |id, i| if (std.mem.eql(u8, id, x.id)) {
                    x.rank = @intCast(i);
                };
                try deep.replace(g, []const model.RoleEntry, &s.roles, list);
            },
            .role_delete => |r| if (self.server(r.server)) |s| {
                var list: std.ArrayList(model.RoleEntry) = .empty;
                defer list.deinit(g);
                for (s.roles) |x| if (!std.mem.eql(u8, x.id, r.role_id)) try list.append(g, x);
                try deep.replace(g, []const model.RoleEntry, &s.roles, list.items);
            },
            .user_update => |u| if (self.users.get(u.id)) |usr| {
                const d = u.data;
                if (d.username) |x| try deep.replace(g, []const u8, &usr.username, x);
                if (d.discriminator) |x| try deep.replace(g, []const u8, &usr.discriminator, x);
                if (d.display_name) |x| try deep.replace(g, ?[]const u8, &usr.display_name, x);
                if (d.status) |x| try deep.replace(g, ?model.UserStatus, &usr.status, x);
                if (d.relationship) |x| try deep.replace(g, ?[]const u8, &usr.relationship, x);
                if (d.online) |x| usr.online = x;
                for (u.clear) |f| {
                    if (std.mem.eql(u8, f, "DisplayName")) try deep.replace(g, ?[]const u8, &usr.display_name, null);
                    if (std.mem.eql(u8, f, "StatusText")) if (usr.status) |*st| try deep.replace(g, ?[]const u8, &st.text, null);
                }
            },
            .user_relationship => |r| {
                var u = r.user;
                u.relationship = r.status;
                try self.users.put(g, u._id, u);
            },
            .emoji_create => |e| try self.putEmoji(e),
            .emoji_delete => |id| self.emojis.remove(g, id),
            .voice_join => |j| {
                var list: std.ArrayList(model.VoiceParticipant) = .empty;
                defer list.deinit(g);
                if (self.voice.get(j.channel)) |cur| for (cur.*) |p| if (!std.mem.eql(u8, p.id, j.participant.id)) try list.append(g, p);
                try list.append(g, j.participant);
                try self.voice.put(g, j.channel, list.items);
            },
            .voice_leave => |l| if (self.voice.get(l.channel)) |cur| {
                var list: std.ArrayList(model.VoiceParticipant) = .empty;
                defer list.deinit(g);
                for (cur.*) |p| if (!std.mem.eql(u8, p.id, l.user)) try list.append(g, p);
                try self.voice.put(g, l.channel, list.items);
            },
            .voice_state => |s| {
                var it = self.voice.map.iterator();
                while (it.next()) |e| for (e.value_ptr.*) |*p| if (std.mem.eql(u8, p.id, s.user)) {
                    const pm: *model.VoiceParticipant = @constCast(p);
                    if (s.is_publishing) |b| pm.is_publishing = b;
                    if (s.is_receiving) |b| pm.is_receiving = b;
                };
            },
            .history => |h| {
                const cm = try self.channelMessages(h.channel);
                for (h.data.users) |u| try self.users.put(g, u._id, u);
                for (h.data.members) |m| try self.putMember(m);
                var tmp = std.heap.ArenaAllocator.init(g);
                defer tmp.deinit();
                for (h.data.messages) |wm| try self.insertMessage(try model.flattenMessage(tmp.allocator(), wm));
                cm.loaded = true;
                cm.loading = false;
                if (h.data.messages.len < 50) cm.has_more = false;
            },
            .search_results => |r| {
                for (r.data.users) |u| try self.users.put(g, u._id, u);
                for (r.data.members) |m| try self.putMember(m);
            },
            .server_search_page => |r| {
                for (r.data.users) |u| try self.users.put(g, u._id, u);
                for (r.data.members) |m| try self.putMember(m);
            },
            .members => |m| {
                for (m.data.users) |u| try self.users.put(g, u._id, u);
                for (m.data.members) |x| try self.putMember(x);
            },
            .sent => |s| {
                // troca a mensagem pendente (id = nonce) pela confirmada
                self.removeMessage(s.message.channel, s.nonce);
                if (self.messages.get(s.message.channel)) |cm| if (cm.loaded) try self.insertMessage(s.message);
            },
            .send_failed => |f| if (self.message(f.channel, f.nonce)) |m| {
                m.failed = true;
                m.pending = false;
            },
            .dm_opened => |c| try self.channels.put(g, c._id, c),
            else => {},
        }
    }

    fn putEmoji(self: *Store, e: model.Emoji) !void {
        const sid = if (e.parent) |p| p.id else "";
        try self.emojis.put(self.gpa, e._id, .{ .name = e.name, .server = sid });
    }

    fn applyReact(self: *Store, m: *model.Message, emoji: []const u8, user: []const u8, add: bool) !void {
        const g = self.gpa;
        var arena = std.heap.ArenaAllocator.init(g);
        defer arena.deinit();
        const a = arena.allocator();
        var list: std.ArrayList(model.Reaction) = .empty;
        var found = false;
        for (m.reactions) |r| {
            if (!std.mem.eql(u8, r.emoji, emoji)) {
                try list.append(a, r);
                continue;
            }
            found = true;
            var users: std.ArrayList([]const u8) = .empty;
            for (r.users) |u| if (!std.mem.eql(u8, u, user)) try users.append(a, u);
            if (add) try users.append(a, user);
            if (users.items.len > 0) try list.append(a, .{ .emoji = r.emoji, .users = users.items });
        }
        if (!found and add) try list.append(a, .{ .emoji = emoji, .users = &.{user} });
        try deep.replace(g, []const model.Reaction, &m.reactions, list.items);
    }

    /// Canais de um servidor na ordem das categorias (sem categoria primeiro).
    pub const ChannelRow = union(enum) {
        category: []const u8,
        channel: *model.Channel,
    };

    pub fn serverChannelRows(self: *Store, a: std.mem.Allocator, s: *const model.StoredServer) ![]ChannelRow {
        var rows: std.ArrayList(ChannelRow) = .empty;
        var used: std.StringHashMapUnmanaged(void) = .empty;
        for (s.categories) |cat| for (cat.channels) |cid| try used.put(a, cid, {});
        for (s.channels) |cid| {
            if (used.contains(cid)) continue;
            if (self.channels.get(cid)) |c| try rows.append(a, .{ .channel = c });
        }
        for (s.categories) |cat| {
            try rows.append(a, .{ .category = cat.title });
            for (cat.channels) |cid| if (self.channels.get(cid)) |c| try rows.append(a, .{ .channel = c });
        }
        return rows.items;
    }

    /// DMs e grupos ativos, mais recentes primeiro.
    pub fn directChannels(self: *Store, a: std.mem.Allocator) ![]*model.Channel {
        var list: std.ArrayList(*model.Channel) = .empty;
        var it = self.channels.map.iterator();
        while (it.next()) |e| {
            const c = e.value_ptr;
            switch (c.kind()) {
                .saved => try list.append(a, c),
                .group => try list.append(a, c),
                .dm => if (c.active orelse false) try list.append(a, c),
                else => {},
            }
        }
        std.mem.sort(*model.Channel, list.items, {}, struct {
            fn lt(_: void, x: *model.Channel, y: *model.Channel) bool {
                if (x.kind() == .saved) return true;
                if (y.kind() == .saved) return false;
                const lx = x.last_message_id orelse "";
                const ly = y.last_message_id orelse "";
                return std.mem.order(u8, lx, ly) == .gt;
            }
        }.lt);
        return list.items;
    }

    /// Nome de exibição de qualquer canal (DM mostra o outro usuário).
    pub fn channelName(self: *Store, c: *const model.Channel) []const u8 {
        switch (c.kind()) {
            .saved => return i18n.tr("Notas salvas"),
            .dm => {
                for (c.recipients orelse &.{}) |r| if (!std.mem.eql(u8, r, self.self_id)) return self.displayName(r, null);
                return "DM";
            },
            else => return c.name orelse "?",
        }
    }
};

test "store aplica eventos sem vazar memória" {
    const gpa = std.testing.allocator;
    var s = Store.init(gpa);
    defer s.deinit();
    try s.setSelf("U1");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const ready: ev.Kind = .{ .ready = .{
        .users = &.{ .{ ._id = "U1", .username = "bia" }, .{ ._id = "U2", .username = "judy" } },
        .channels = &.{.{ ._id = "C1", .channel_type = "TextChannel", .server = "S1", .name = "geral", .last_message_id = "01B" }},
        .servers = &.{.{ ._id = "S1", .name = "QAT", .channels = &.{"C1"} }},
        .channel_unreads = &.{.{ ._id = .{ .channel = "C1" }, .last_id = "01A" }},
    } };
    try s.apply(&ready, 0);
    try std.testing.expect(s.isUnread(s.channels.get("C1").?));
    const hist: ev.Kind = .{ .history = .{ .channel = "C1", .before = null, .data = .{
        .messages = &.{ .{ ._id = "01B", .channel = "C1", .author = "U2", .content = "b" }, .{ ._id = "01A", .channel = "C1", .author = "U2", .content = "a" } },
    } } };
    try s.apply(&hist, 0);
    const cm = s.messages.get("C1").?;
    try std.testing.expectEqualStrings("01A", cm.list.items[0]._id);
    try s.apply(&.{ .message = try model.flattenMessage(a, .{ ._id = "01C", .channel = "C1", .author = "U2", .content = "c", .mentions = &.{"U1"} }) }, 0);
    try std.testing.expectEqual(@as(u32, 1), s.mentions("C1"));
    try s.apply(&.{ .react = .{ .id = "01C", .channel = "C1", .user = "U1", .emoji = "👍", .add = true } }, 0);
    try std.testing.expectEqual(@as(usize, 1), s.message("C1", "01C").?.reactions.len);
    try s.apply(&.{ .react = .{ .id = "01C", .channel = "C1", .user = "U1", .emoji = "👍", .add = false } }, 0);
    try std.testing.expectEqual(@as(usize, 0), s.message("C1", "01C").?.reactions.len);
    try s.apply(&.{ .message_update = .{ .id = "01C", .channel = "C1", .content = "c2", .edited = "now", .embeds = null } }, 0);
    try std.testing.expectEqualStrings("c2", s.message("C1", "01C").?.content.?);
    try s.apply(&.{ .typing = .{ .channel = "C1", .user = "U2", .start = true } }, 0);
    try std.testing.expectEqual(@as(usize, 1), s.typingIn("C1", 10).len);
    try std.testing.expectEqual(@as(usize, 0), s.typingIn("C1", 100_000).len);
    try s.apply(&.{ .message_delete = .{ .id = "01A", .channel = "C1" } }, 0);
    try std.testing.expectEqual(@as(usize, 2), cm.list.items.len);
    try s.apply(&.{ .role_update = .{ .server = "S1", .role_id = "R1", .data = .{ .name = "adm", .colour = "#f00" } } }, 0);
    try s.putMember(.{ ._id = .{ .server = "S1", .user = "U2" }, .roles = &.{"R1"}, .nickname = "Ju" });
    try std.testing.expectEqualStrings("#f00", s.roleColour("U2", "S1").?);
    try std.testing.expectEqualStrings("Ju", s.displayName("U2", "S1"));
    try std.testing.expect(s.hoistRole("U2", "S1") == null); // R1 sem hoist
    try s.apply(&.{ .role_update = .{ .server = "S1", .role_id = "R2", .data = .{ .name = "mod", .colour = "#0f0", .hoist = true, .rank = 5 } } }, 0);
    try s.apply(&.{ .role_update = .{ .server = "S1", .role_id = "R3", .data = .{ .name = "dono", .hoist = true, .rank = 1 } } }, 0);
    try s.putMember(.{ ._id = .{ .server = "S1", .user = "U2" }, .roles = &.{ "R1", "R2", "R3" } });
    try std.testing.expectEqualStrings("dono", s.hoistRole("U2", "S1").?.name);
    try std.testing.expectEqualStrings("#f00", s.roleColour("U2", "S1").?); // R1 tem rank 0 (o mais alto)
    try std.testing.expectEqual(@as(usize, 3), s.memberRoles(a, "U2", "S1").len);
    try std.testing.expectEqualStrings("adm", s.memberRoles(a, "U2", "S1")[0].name); // rank 0 primeiro
    // ordem nova dos cargos: o rank passa a ser a posição na lista
    try s.apply(&.{ .role_ranks = .{ .server = "S1", .ranks = &.{ "R3", "R2", "R1" } } }, 0);
    try std.testing.expectEqualStrings("dono", s.memberRoles(a, "U2", "S1")[0].name);
    try std.testing.expectEqualStrings("adm", s.memberRoles(a, "U2", "S1")[2].name);
    try s.apply(&ready, 0); // novo Ready limpa tudo
    try std.testing.expect(s.messages.get("C1") == null);
}

test "não lidas e menções vindas de /sync/unreads" {
    const gpa = std.testing.allocator;
    var s = Store.init(gpa);
    defer s.deinit();
    try s.setSelf("U1");
    const ready: ev.Kind = .{ .ready = .{
        .channels = &.{
            .{ ._id = "C1", .channel_type = "TextChannel", .server = "S1", .name = "lido", .last_message_id = "01B" },
            .{ ._id = "C2", .channel_type = "TextChannel", .server = "S1", .name = "nunca aberto", .last_message_id = "01B" },
            .{ ._id = "C3", .channel_type = "TextChannel", .server = "S1", .name = "com menção", .last_message_id = "01B" },
            .{ ._id = "C4", .channel_type = "SavedMessages", .last_message_id = "01B" },
            .{ ._id = "C5", .channel_type = "TextChannel", .server = "S1", .name = "vazio" },
        },
    } };
    try s.apply(&ready, 0);
    // antes da sincronização, canal sem entrada não pisca como não lido
    try std.testing.expect(!s.isUnread(s.channels.get("C2").?));
    try s.apply(&.{
        .unreads = &.{
            .{ ._id = .{ .channel = "C1" }, .last_id = "01B" },
            .{ ._id = .{ .channel = "C3" }, .last_id = "01B", .mentions = &.{ "01X", "01Y", "01A" } },
            // menção que o servidor deixou para trás (já lida): não conta
            .{ ._id = .{ .channel = "C5" }, .last_id = "01Z", .mentions = &.{"01M"} },
        },
    }, 0);
    try std.testing.expectEqual(@as(u32, 0), s.mentions("C5"));
    try std.testing.expect(!s.isUnread(s.channels.get("C1").?));
    try std.testing.expect(s.isUnread(s.channels.get("C2").?)); // nunca aberto
    try std.testing.expect(s.isUnread(s.channels.get("C3").?)); // menção pendente
    try std.testing.expectEqual(@as(u32, 2), s.mentions("C3"));
    try std.testing.expect(!s.isUnread(s.channels.get("C4").?)); // notas salvas
    try std.testing.expect(!s.isUnread(s.channels.get("C5").?)); // sem mensagens
    try s.markRead("C3", "01B");
    try std.testing.expect(!s.isUnread(s.channels.get("C3").?));
    // novo Ready volta ao estado "não sincronizado"
    try s.apply(&ready, 0);
    try std.testing.expect(!s.isUnread(s.channels.get("C2").?));
    try std.testing.expectEqual(@as(u32, 0), s.mentions("C3"));
}
