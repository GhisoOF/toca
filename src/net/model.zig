//! Tipos de dados do Stoat (formato do fio = JSON da API v0).
//! Parseados com `ignore_unknown_fields` — campos novos da API não quebram nada.
const std = @import("std");

/// `metadata` do Autumn ({"type":"Image","width":…,"height":…}).
pub const FileMeta = struct {
    type: []const u8 = "File",
    width: ?u32 = null,
    height: ?u32 = null,
    animated: ?bool = null,
};

pub const File = struct {
    _id: []const u8,
    tag: []const u8 = "attachments",
    filename: []const u8 = "",
    content_type: []const u8 = "",
    size: u64 = 0,
    metadata: ?FileMeta = null,

    /// Imagem com dimensões conhecidas (dá para reservar o espaço antes de baixar).
    pub fn imageSize(f: *const File) ?struct { w: u32, h: u32 } {
        const m = f.metadata orelse return null;
        if (!std.mem.eql(u8, m.type, "Image")) return null;
        const w = m.width orelse return null;
        const h = m.height orelse return null;
        if (w == 0 or h == 0 or w > 100_000 or h > 100_000) return null;
        return .{ .w = w, .h = h };
    }
};

pub const UserStatus = struct {
    text: ?[]const u8 = null,
    presence: ?[]const u8 = null, // Online | Idle | Focus | Busy | Invisible
};

pub const Bot = struct { owner: []const u8 = "" };

/// Bot do qual eu sou dono (`GET /bots/@me`). O `token` é segredo: fica só
/// no arena do evento e é zerado em `Event.destroy`.
pub const OwnedBot = struct {
    _id: []const u8,
    owner: []const u8 = "",
    token: []u8 = &.{},
    public: bool = false,
    analytics: bool = false,
    discoverable: bool = false,
    interactions_url: ?[]const u8 = null,
    flags: ?u32 = null,
};
pub const OwnedBots = struct { bots: []OwnedBot = &.{}, users: []const User = &.{} };

pub const User = struct {
    _id: []const u8,
    username: []const u8 = "",
    discriminator: []const u8 = "",
    display_name: ?[]const u8 = null,
    avatar: ?File = null,
    status: ?UserStatus = null,
    relationship: ?[]const u8 = null, // None | User | Friend | Outgoing | Incoming | Blocked | BlockedOther
    online: ?bool = null,
    bot: ?Bot = null,
    flags: ?u32 = null,

    pub fn name(u: *const User) []const u8 {
        if (u.display_name) |d| if (d.len > 0) return d;
        return u.username;
    }
    pub fn isBlocked(u: *const User) bool {
        const r = u.relationship orelse return false;
        return std.mem.eql(u8, r, "Blocked");
    }
};

pub const VoiceInfo = struct { max_users: ?u32 = null };

pub const Channel = struct {
    _id: []const u8,
    channel_type: []const u8, // SavedMessages | DirectMessage | Group | TextChannel | VoiceChannel
    name: ?[]const u8 = null,
    server: ?[]const u8 = null,
    description: ?[]const u8 = null,
    recipients: ?[]const []const u8 = null,
    user: ?[]const u8 = null,
    owner: ?[]const u8 = null,
    last_message_id: ?[]const u8 = null,
    active: ?bool = null,
    nsfw: ?bool = null,
    voice: ?VoiceInfo = null,

    pub const Kind = enum { saved, dm, group, text, voice, unknown };
    pub fn kind(c: *const Channel) Kind {
        const t = c.channel_type;
        if (std.mem.eql(u8, t, "SavedMessages")) return .saved;
        if (std.mem.eql(u8, t, "DirectMessage")) return .dm;
        if (std.mem.eql(u8, t, "Group")) return .group;
        if (std.mem.eql(u8, t, "VoiceChannel")) return .voice;
        if (std.mem.eql(u8, t, "TextChannel")) return if (c.voice != null) .voice else .text;
        return .unknown;
    }

    /// Canal de voz antigo do Revolt ("VoiceChannel"): não tem mensagens.
    /// No Stoat novo o canal de voz é um TextChannel com `voice` (tem chat).
    pub fn hasChat(c: *const Channel) bool {
        return !std.mem.eql(u8, c.channel_type, "VoiceChannel");
    }
};

pub const Category = struct {
    id: []const u8,
    title: []const u8 = "",
    channels: []const []const u8 = &.{},
};

/// Permissões de um cargo/canal: liga `a`, desliga `d` (u64; bits em perms.zig).
pub const Override = struct { a: u64 = 0, d: u64 = 0 };

pub const Role = struct {
    name: []const u8 = "",
    colour: ?[]const u8 = null,
    hoist: ?bool = null,
    rank: ?i64 = null,
    permissions: ?Override = null,
};

/// Versão "achatada" do mapa de cargos para guardar no store.
pub const RoleEntry = struct {
    id: []const u8,
    name: []const u8,
    colour: ?[]const u8 = null,
    hoist: bool = false,
    rank: i64 = 0,
    permissions: Override = .{},
};

/// Sobreposições de um canal (`GET /channels/{id}`), para a tela de permissões.
pub const ChannelPerms = struct {
    default_permissions: ?Override = null,
    role_permissions: ?std.json.ArrayHashMap(Override) = null,
};
/// Webhook de um canal. O `token` é segredo (quem tem a URL publica no canal).
pub const ChannelWebhook = struct { id: []const u8 = "", name: []const u8 = "", creator_id: []const u8 = "", token: ?[]u8 = null };
pub const WebhookInfo = struct { id: []const u8, name: []const u8, creator: []const u8 };

/// Registro de auditoria (`GET /servers/{id}/audit_logs`). A ação vem com
/// campos diferentes por tipo; aqui ficam os que a tela mostra.
pub const AuditAction = struct {
    type: []const u8 = "",
    author: ?[]const u8 = null,
    channel: ?[]const u8 = null,
    user: ?[]const u8 = null,
    role: ?[]const u8 = null,
    name: ?[]const u8 = null,
    invite: ?[]const u8 = null,
    emoji: ?[]const u8 = null,
    count: ?u64 = null,
};
pub const AuditEntry = struct { _id: []const u8 = "", user: []const u8 = "", reason: ?[]const u8 = null, action: AuditAction = .{} };
pub const AuditLogs = struct { audit_logs: []const AuditEntry = &.{}, users: []const User = &.{} };

pub const RolePerm = struct { id: []const u8, a: u64 = 0, d: u64 = 0 };

pub const Server = struct {
    _id: []const u8,
    owner: []const u8 = "",
    name: []const u8 = "",
    description: ?[]const u8 = null,
    channels: []const []const u8 = &.{},
    categories: ?[]const Category = null,
    icon: ?File = null,
    roles: ?std.json.ArrayHashMap(Role) = null,
    /// contagem aproximada (o backend manda no Ready e no fetch do servidor)
    approximate_member_count: u64 = 0,
    default_permissions: u64 = 0,
};

pub const MemberId = struct { server: []const u8, user: []const u8 };

/// GET /servers/{id}/bans
pub const BannedUser = struct { _id: []const u8, username: []const u8 = "", discriminator: []const u8 = "", avatar: ?File = null };
pub const ServerBan = struct { _id: MemberId, reason: ?[]const u8 = null };
pub const BanList = struct { users: []const BannedUser = &.{}, bans: []const ServerBan = &.{} };

/// GET /servers/{id}/invites (Invite::Server)
pub const ServerInvite = struct { _id: []const u8, server: []const u8 = "", creator: []const u8 = "", channel: []const u8 = "", uses: ?u64 = null, max_uses: ?u64 = null, expires: ?[]const u8 = null };

pub const Member = struct {
    _id: MemberId,
    nickname: ?[]const u8 = null,
    avatar: ?File = null,
    roles: ?[]const []const u8 = null,
    timeout: ?[]const u8 = null,
};

pub const Masquerade = struct {
    name: ?[]const u8 = null,
    avatar: ?[]const u8 = null,
    colour: ?[]const u8 = null,
};

pub const SystemMessage = struct {
    type: []const u8,
    content: ?[]const u8 = null,
    id: ?[]const u8 = null,
    by: ?[]const u8 = null,
    name: ?[]const u8 = null,
    from: ?[]const u8 = null,
    to: ?[]const u8 = null,
};

pub const Embed = struct {
    type: []const u8 = "",
    url: ?[]const u8 = null,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    site_name: ?[]const u8 = null,
};

pub const Webhook = struct { name: []const u8 = "" };

/// Mensagem como vem da API.
pub const WireMessage = struct {
    _id: []const u8,
    channel: []const u8,
    author: []const u8,
    nonce: ?[]const u8 = null,
    content: ?[]const u8 = null,
    system: ?SystemMessage = null,
    attachments: ?[]const File = null,
    edited: ?[]const u8 = null,
    embeds: ?[]const Embed = null,
    mentions: ?[]const []const u8 = null,
    replies: ?[]const []const u8 = null,
    reactions: ?std.json.ArrayHashMap([]const []const u8) = null,
    interactions: ?Interactions = null,
    masquerade: ?Masquerade = null,
    webhook: ?Webhook = null,
    pinned: ?bool = null,
    user: ?User = null,
    member: ?Member = null,
};

pub const Reaction = struct {
    emoji: []const u8,
    users: []const []const u8,
};

/// Reações que o autor (em geral um bot) deixou prontas na mensagem: aparecem
/// mesmo com zero. `restrict_reactions`: só elas valem.
pub const Interactions = struct {
    reactions: ?[]const []const u8 = null,
    restrict_reactions: bool = false,
};

/// Mensagem guardada no store (sem mapas — fácil de copiar/liberar).
pub const Message = struct {
    _id: []const u8,
    channel: []const u8,
    author: []const u8,
    content: ?[]const u8 = null,
    system: ?SystemMessage = null,
    attachments: ?[]const File = null,
    edited: ?[]const u8 = null,
    embeds: ?[]const Embed = null,
    mentions: ?[]const []const u8 = null,
    replies: ?[]const []const u8 = null,
    reactions: []const Reaction = &.{},
    interactions: ?Interactions = null,
    masquerade: ?Masquerade = null,
    webhook: ?Webhook = null,
    pinned: bool = false,
    /// Mensagem enviada por nós ainda não confirmada pelo servidor.
    pending: bool = false,
    failed: bool = false,
};

/// Converte para o formato do store; os slices continuam apontando para o
/// arena de origem (use deep.clone depois).
pub fn flattenMessage(arena: std.mem.Allocator, w: WireMessage) !Message {
    var reactions: []Reaction = &.{};
    if (w.reactions) |r| {
        reactions = try arena.alloc(Reaction, r.map.count());
        var it = r.map.iterator();
        var i: usize = 0;
        // as chaves do mapa podem apontar para o Value de origem: copia
        while (it.next()) |e| : (i += 1) reactions[i] = .{ .emoji = try arena.dupe(u8, e.key_ptr.*), .users = e.value_ptr.* };
    }
    return .{
        ._id = w._id,
        .channel = w.channel,
        .author = w.author,
        .content = w.content,
        .system = w.system,
        .attachments = w.attachments,
        .edited = w.edited,
        .embeds = w.embeds,
        .mentions = w.mentions,
        .replies = w.replies,
        .reactions = reactions,
        .interactions = w.interactions,
        .masquerade = w.masquerade,
        .webhook = w.webhook,
        .pinned = w.pinned orelse false,
    };
}

pub fn flattenRoles(arena: std.mem.Allocator, roles: ?std.json.ArrayHashMap(Role)) ![]const RoleEntry {
    const r = roles orelse return &.{};
    const out = try arena.alloc(RoleEntry, r.map.count());
    var it = r.map.iterator();
    var i: usize = 0;
    while (it.next()) |e| : (i += 1) {
        out[i] = .{
            .id = try arena.dupe(u8, e.key_ptr.*),
            .name = e.value_ptr.name,
            .colour = e.value_ptr.colour,
            .hoist = e.value_ptr.hoist orelse false,
            .rank = e.value_ptr.rank orelse 0,
            .permissions = e.value_ptr.permissions orelse .{},
        };
    }
    std.mem.sort(RoleEntry, out, {}, struct {
        fn lt(_: void, a: RoleEntry, b: RoleEntry) bool {
            return a.rank < b.rank;
        }
    }.lt);
    return out;
}

/// Servidor guardado no store.
pub const StoredServer = struct {
    _id: []const u8,
    owner: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    channels: []const []const u8,
    categories: []const Category = &.{},
    roles: []const RoleEntry = &.{},
    icon: ?File = null,
    approximate_member_count: u64 = 0,
    default_permissions: u64 = 0,
};

/// Acima disto não vale baixar a lista com offline (igual ao for-web:
/// LARGE_SERVER_MEMBER_THRESHOLD em interface/channels/text/largeServer.ts).
pub const large_server_members = 1000;

pub fn flattenServer(arena: std.mem.Allocator, s: Server) !StoredServer {
    return .{
        ._id = s._id,
        .owner = s.owner,
        .name = s.name,
        .description = s.description,
        .channels = s.channels,
        .categories = s.categories orelse &.{},
        .roles = try flattenRoles(arena, s.roles),
        .icon = s.icon,
        .approximate_member_count = s.approximate_member_count,
        .default_permissions = s.default_permissions,
    };
}

pub const UnreadId = struct { channel: []const u8, user: []const u8 = "" };
pub const ChannelUnread = struct {
    _id: UnreadId,
    last_id: ?[]const u8 = null,
    mentions: ?[]const []const u8 = null,
};

pub const VoiceParticipant = struct {
    id: []const u8,
    is_receiving: bool = true,
    is_publishing: bool = false,
    screensharing: bool = false,
    camera: bool = false,
};
/// Trilha de vídeo publicada por alguém na call (do LiveKit, não do Stoat).
pub const VideoTrack = struct {
    sid: []const u8,
    source: enum { camera, screen } = .screen,
    width: u32 = 0,
    height: u32 = 0,
    muted: bool = false,
    /// codec que dá para assistir (só VP8 por enquanto)
    vp8: bool = true,
};
pub const ChannelVoiceState = struct {
    id: []const u8,
    participants: []const VoiceParticipant = &.{},
};

pub const Emoji = struct {
    _id: []const u8,
    name: []const u8 = "",
    parent: ?EmojiParent = null,
};

/// Dono do emoji: {"type":"Server","id":…} ou {"type":"Detached"} (apagado,
/// mas ainda aparece nas mensagens antigas).
pub const EmojiParent = struct { type: []const u8 = "", id: []const u8 = "" };

pub const Ready = struct {
    users: []const User = &.{},
    servers: []const Server = &.{},
    channels: []const Channel = &.{},
    members: []const Member = &.{},
    emojis: []const Emoji = &.{},
    channel_unreads: []const ChannelUnread = &.{},
    voice_states: []const ChannelVoiceState = &.{},
    /// preenchido pelo cliente (não vem no JSON): servidores já achatados
    flat_servers: []const StoredServer = &.{},
};

// ----------------------------------------------------------- configuração

pub const Feature = struct { enabled: bool = false, url: []const u8 = "" };
pub const VoiceNode = struct { name: []const u8, public_url: []const u8 = "" };
pub const VoiceFeature = struct { enabled: bool = false, nodes: []const VoiceNode = &.{} };
pub const Features = struct {
    autumn: Feature = .{},
    january: Feature = .{},
    livekit: VoiceFeature = .{},
    limits: Limits = .{},
};
/// `features.limits` (só o que o toca mostra): bots por conta.
pub const LimitSet = struct { bots: u32 = 0 };
pub const Limits = struct { default: LimitSet = .{} };
pub const RootConfig = struct {
    revolt: []const u8 = "",
    /// endereço do cliente web da instância (links de convite de bot)
    app: []const u8 = "",
    ws: []const u8,
    features: Features = .{},
};

// ----------------------------------------------------------- autenticação

pub const LoginResponse = struct {
    result: []const u8,
    _id: ?[]const u8 = null,
    user_id: ?[]const u8 = null,
    token: ?[]const u8 = null,
    name: ?[]const u8 = null,
    ticket: ?[]const u8 = null,
    allowed_methods: ?[]const []const u8 = null,
};

pub const Session = struct {
    _id: []const u8 = "",
    user_id: []const u8,
    token: []const u8,
    name: []const u8 = "",
};

pub const MessagesWithUsers = struct {
    messages: []const WireMessage = &.{},
    users: []const User = &.{},
    members: []const Member = &.{},
};

/// GET /users/{id}/profile
pub const UserProfile = struct {
    content: ?[]const u8 = null,
    background: ?File = null,
};

pub const AllMembers = struct {
    members: []const Member = &.{},
    users: []const User = &.{},
};

pub const VoiceToken = struct { token: []const u8, url: []const u8 };

pub const ApiError = struct { type: []const u8 = "", @"error": ?[]const u8 = null };

// ----------------------------------------------------------- ULID

const crockford = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// Milissegundos Unix codificados nos 10 primeiros caracteres do ULID.
pub fn ulidTimestamp(id: []const u8) ?u64 {
    if (id.len < 10) return null;
    var v: u64 = 0;
    for (id[0..10]) |ch| {
        const up = std.ascii.toUpper(ch);
        const d = std.mem.findScalar(u8, crockford, up) orelse return null;
        v = v * 32 + d;
    }
    return v;
}

/// ULID novo (categorias são criadas no cliente): 48 bits de tempo + 80 aleatórios.
pub fn ulidNew(ms: u64, rand: [10]u8) [26]u8 {
    const alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    var out: [26]u8 = undefined;
    var t = ms;
    var i: usize = 10;
    while (i > 0) {
        i -= 1;
        out[i] = alphabet[@intCast(t & 31)];
        t >>= 5;
    }
    var acc: u128 = 0;
    for (rand) |b| acc = (acc << 8) | b;
    i = 26;
    while (i > 10) {
        i -= 1;
        out[i] = alphabet[@intCast(acc & 31)];
        acc >>= 5;
    }
    return out;
}

/// Compara dois ULIDs (ordem lexicográfica = ordem temporal).
pub fn ulidLess(a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

test "ulid" {
    // 01ARZ3NDEK... -> 1469922850259 ms (conferido à parte)
    try std.testing.expectEqual(@as(u64, 1469922850259), ulidTimestamp("01ARZ3NDEKTSV4RRFFQ69G5FAV").?);
    const novo = ulidNew(1469922850259, @splat(0xff));
    try std.testing.expectEqualStrings("01ARZ3NDEKZZZZZZZZZZZZZZZZ", &novo);
    try std.testing.expectEqual(@as(u64, 1469922850259), ulidTimestamp(&novo).?);
}

test "parse mensagem com reações e campos novos" {
    const gpa = std.testing.allocator;
    const js =
        \\{"_id":"01H","channel":"c","author":"u","content":"oi","reactions":{"👍":["a","b"]},"interactions":{"reactions":["👍","👎"],"restrict_reactions":true},
        \\ "campo_novo_da_api":123}
    ;
    const p = try std.json.parseFromSlice(WireMessage, gpa, js, .{ .ignore_unknown_fields = true });
    defer p.deinit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const m = try flattenMessage(arena.allocator(), p.value);
    try std.testing.expectEqual(@as(usize, 2), m.reactions[0].users.len);
    try std.testing.expect(m.interactions.?.restrict_reactions);
    try std.testing.expectEqualStrings("👎", m.interactions.?.reactions.?[1]);
}
