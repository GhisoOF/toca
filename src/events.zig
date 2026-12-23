//! Eventos que chegam à thread principal (vindos do Bonfire, da thread de
//! trabalho HTTP ou da voz). Cada evento é dono de um arena com os dados.
const std = @import("std");
const model = @import("net/model.zig");
const discover = @import("net/discover.zig");

pub const PartialChannel = struct {
    name: ?[]const u8 = null,
    description: ?[]const u8 = null,
    last_message_id: ?[]const u8 = null,
    active: ?bool = null,
    nsfw: ?bool = null,
    recipients: ?[]const []const u8 = null,
};
pub const PartialServer = struct {
    name: ?[]const u8 = null,
    description: ?[]const u8 = null,
    channels: ?[]const []const u8 = null,
    categories: ?[]const model.Category = null,
    owner: ?[]const u8 = null,
    icon: ?model.File = null,
    default_permissions: ?u64 = null,
};
pub const PartialUser = struct {
    username: ?[]const u8 = null,
    discriminator: ?[]const u8 = null,
    display_name: ?[]const u8 = null,
    avatar: ?model.File = null,
    status: ?model.UserStatus = null,
    online: ?bool = null,
    relationship: ?[]const u8 = null,
};
pub const PartialMember = struct {
    nickname: ?[]const u8 = null,
    roles: ?[]const []const u8 = null,
    timeout: ?[]const u8 = null,
};
pub const PartialRole = struct {
    name: ?[]const u8 = null,
    colour: ?[]const u8 = null,
    hoist: ?bool = null,
    rank: ?i64 = null,
    permissions: ?model.Override = null,
};

pub const ConnState = enum { offline, connecting, authenticating, ready, reconnecting };

pub const Kind = union(enum) {
    // ---- Bonfire
    conn: struct { state: ConnState, info: []const u8 = "" },
    session_invalid: void,
    ready: model.Ready,
    message: model.Message,
    /// `pinned`: true fixou, false desafixou (clear: ["Pinned"]), null nada mudou
    message_update: struct { id: []const u8, channel: []const u8, content: ?[]const u8, edited: ?[]const u8, embeds: ?[]const model.Embed, pinned: ?bool = null },
    message_append: struct { id: []const u8, channel: []const u8, embeds: ?[]const model.Embed },
    message_delete: struct { id: []const u8, channel: []const u8 },
    bulk_delete: struct { channel: []const u8, ids: []const []const u8 },
    react: struct { id: []const u8, channel: []const u8, user: []const u8, emoji: []const u8, add: bool },
    reaction_clear: struct { id: []const u8, channel: []const u8, emoji: []const u8 },
    channel_create: model.Channel,
    channel_update: struct { id: []const u8, data: PartialChannel, clear: []const []const u8 },
    channel_delete: []const u8,
    group_member: struct { id: []const u8, user: []const u8, join: bool },
    typing: struct { channel: []const u8, user: []const u8, start: bool },
    channel_ack: struct { channel: []const u8, message_id: []const u8 },
    server_create: struct { server: model.StoredServer, channels: []const model.Channel, emojis: []const model.Emoji = &.{} },
    server_update: struct { id: []const u8, data: PartialServer, clear: []const []const u8 },
    server_delete: []const u8,
    member_update: struct { id: model.MemberId, data: PartialMember, clear: []const []const u8 },
    member_join: model.MemberId,
    /// `reason`: "Leave", "Kick" ou "Ban" (vazio em servidores antigos)
    /// configurações do servidor (ui/serversettings.zig)
    bans_data: struct { server: []const u8, data: model.BanList },
    invites_data: struct { server: []const u8, data: []const model.ServerInvite },
    /// convite criado pelo menu do servidor (a área de transferência é na thread principal)
    invite_created: []const u8,
    member_leave: struct { server: []const u8, user: []const u8, reason: []const u8 = "" },
    /// `clear_colour`: clear ["Colour"] (cor removida)
    role_update: struct { server: []const u8, role_id: []const u8, data: PartialRole, clear_colour: bool = false },
    role_delete: struct { server: []const u8, role_id: []const u8 },
    /// ordem nova dos cargos (o rank é a posição na lista)
    role_ranks: struct { server: []const u8, ranks: []const []const u8 },
    user_update: struct { id: []const u8, data: PartialUser, clear: []const []const u8 },
    user_relationship: struct { user: model.User, status: []const u8 },
    emoji_create: model.Emoji,
    emoji_delete: []const u8,
    voice_join: struct { channel: []const u8, participant: model.VoiceParticipant },
    voice_leave: struct { channel: []const u8, user: []const u8 },
    voice_state: struct { channel: ?[]const u8, user: []const u8, is_publishing: ?bool, is_receiving: ?bool },

    // ---- resultados HTTP
    root_config: model.RootConfig,
    login_ok: model.Session,
    login_mfa: struct { ticket: []const u8, methods: []const []const u8 },
    login_failed: []const u8,
    history: struct { channel: []const u8, before: ?[]const u8, data: model.MessagesWithUsers },
    members: struct { server: []const u8, data: model.AllMembers },
    sent: struct { nonce: []const u8, message: model.Message },
    send_failed: struct { channel: []const u8, nonce: []const u8, reason: []const u8 },
    dm_opened: model.Channel,
    voice_token: struct { channel: []const u8, token: model.VoiceToken },
    upload_progress: struct { nonce: []const u8, sent: u64, total: u64 },
    /// membro buscado sob demanda (null = não é membro / erro: não pedir de novo)
    member_fetched: struct { server: []const u8, user: []const u8, member: ?model.Member, user_data: ?model.User = null },
    profile: struct { user: []const u8, bio: ?[]const u8 },
    /// `GET /sync/unreads` (o Ready não traz isso por padrão)
    unreads: []const model.ChannelUnread,
    /// chave `notifications` das configurações sincronizadas (JSON em texto,
    /// formato do for-web): `/sync/settings/fetch` ou `UserSettingsUpdate`
    notif_settings: []const u8,
    /// configurações sincronizadas que chegaram (`UserSettingsUpdate` ou a
    /// busca depois do Ready): JSON em texto de cada chave que veio
    settings_sync: struct { notifications: ?[]const u8 = null, ordering: ?[]const u8 = null, folders: ?[]const u8 = null },
    /// clique numa notificação do sistema (notify.zig): abrir o canal
    notify_open: []const u8,
    /// GET /servers/{id}/emojis (aba Emojis das configurações)
    emojis_data: struct { server: []const u8, list: []const model.Emoji },
    /// canal recém-criado que deve entrar numa categoria (aba Canais)
    channel_placed: struct { server: []const u8, channel: []const u8, category: []const u8 },
    /// webhooks de um canal (sem os tokens) e URL pronta para a área de
    /// transferência (segredo: zerada em `destroy`)
    webhooks_data: struct { channel: []const u8, list: []const model.WebhookInfo },
    webhook_url: []u8,
    /// uma página do registro de auditoria (`before` = página seguinte de outra)
    audit_data: struct { server: []const u8, data: model.AuditLogs, more: bool, append: bool },
    /// sobreposições de um canal (aba Canais → permissões)
    channel_perms: struct { channel: []const u8, default: model.Override, roles: []const model.RolePerm },
    /// GET /auth/session/all
    sessions_data: []const @import("net/api.zig").Client.SessionInfo,
    /// resultado de /channels/{id}/search (busca ou fixadas)
    search_results: struct { channel: []const u8, query: []const u8, pinned: bool, data: model.MessagesWithUsers },
    /// uma página da busca por autor no servidor (server_search.zig): só as
    /// mensagens dele; `next` = cursor da próxima página (null = acabou o canal)
    server_search_page: struct { token: u32, channel: []const u8, data: model.MessagesWithUsers, scanned: u32, next: ?[]const u8, failed: bool = false },
    // ---- Discover / convites (net/discover.zig)
    discover_data: struct {
        kind: discover.Kind,
        servers: []const discover.Server = &.{},
        bots: []const discover.Bot = &.{},
        themes: []const discover.Theme = &.{},
        tags: []const []const u8 = &.{},
    },
    discover_failed: struct { kind: discover.Kind, reason: []const u8 },
    invite_preview: discover.InvitePreview,
    invite_joined: struct { server_id: ?[]const u8, name: []const u8 },
    bot_preview: discover.PublicBot,
    /// meus bots (ui/bots_view.zig). Os tokens são zerados em `destroy`.
    bots_data: model.OwnedBots,
    bots_failed: void,
    bot_profile: struct { id: []const u8, bio: ?[]const u8 },
    /// imagem lida da área de transferência (Ctrl+V; clipboard.zig)
    clipboard_image: struct { data: []const u8, name: []const u8 },
    /// Ctrl+V com um arquivo copiado (text/uri-list): caminho local
    clipboard_file: []const u8,
    /// Ctrl+V sem imagem nem arquivo: cola o texto (o SDL lê)
    clipboard_text: void,
    notice: struct { text: []const u8, err: bool },

    // ---- voz
    voice_status: struct { state: VoiceState, info: []const u8 },
    /// o join_call falhou (antes de existir sessão)
    voice_failed: struct { channel: []const u8, reason: []const u8 },
    voice_speaking: struct { identity: []const u8, speaking: bool },
    /// trilhas de vídeo de alguém na call (lista completa; vazia = nenhuma)
    voice_video: struct { identity: []const u8, tracks: []const model.VideoTrack },
    /// quadro novo numa transmissão assistida (sem dados: o app lê do Stream)
    video_frame: void,
    /// captura da tela aberta (ou o motivo de não ter aberto) — capture.open numa thread
    screen_source: struct { src: ?@import("capture/capture.zig").Source, err: []const u8 },

    // ---- mídia (media/service.zig)
    /// preview decodificado no processo isolado; key = "tag-id"
    media_ready: struct { key: []const u8, w: u16, h: u16, rgba: []const u8 },
    media_failed: struct { key: []const u8, reason: []const u8 },
};

pub const VoiceState = enum { connecting, connected, failed };

pub const Event = struct {
    arena: std.heap.ArenaAllocator,
    kind: Kind,
    /// de qual conta veio (slot em accounts.zig); null = da janela (mídia, voz)
    conta: ?u8 = null,

    /// Cria um evento com arena próprio (alocado no heap).
    pub fn create(gpa: std.mem.Allocator) !*Event {
        const e = try gpa.create(Event);
        e.* = .{ .arena = .init(gpa), .kind = .{ .session_invalid = {} } };
        return e;
    }
    pub fn destroy(e: *Event, gpa: std.mem.Allocator) void {
        // segredo: tokens de bot não ficam na memória liberada
        if (e.kind == .bots_data) for (e.kind.bots_data.bots) |b| std.crypto.secureZero(u8, b.token);
        if (e.kind == .webhook_url) std.crypto.secureZero(u8, e.kind.webhook_url);
        e.arena.deinit();
        gpa.destroy(e);
    }
    pub fn alloc(e: *Event) std.mem.Allocator {
        return e.arena.allocator();
    }
};
