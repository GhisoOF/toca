//! Discover do Stoat (stt.gg).
//!
//! O site é um Next.js
//! ("pages router"), que serve os mesmos dados em JSON em
//! `/_next/data/{buildId}/discover/{servers|bots|themes}.json`. O `buildId`
//! muda a cada deploy e vem na própria página (`"buildId":"…"`). Se mudar
//! (404), buscamos a página de novo.
//!
//! Para entrar: os servidores do Discover aceitam o **id do servidor como
//! código de convite** (o site linka `stoat.chat/invite/{id}`), então usamos
//! o fluxo normal: GET /invites/{code} (prévia) → POST /invites/{code}.
//!
//! O cliente HTTP do stt.gg nunca leva o token de sessão (outro host).
const std = @import("std");
const i18n = @import("../i18n.zig");
const model = @import("model.zig");

pub const Kind = enum {
    servers,
    bots,
    themes,

    pub fn label(k: Kind) []const u8 {
        return switch (k) {
            .servers => i18n.tr("Servidores"),
            .bots => i18n.tr("Bots"),
            .themes => i18n.tr("Temas"),
        };
    }
};

pub const Server = struct {
    _id: []const u8,
    name: []const u8 = "",
    description: ?[]const u8 = null,
    icon: ?model.File = null,
    banner: ?model.File = null,
    tags: []const []const u8 = &.{},
    members: u64 = 0,
    activity: ?[]const u8 = null,
};

pub const BotProfile = struct { content: ?[]const u8 = null };

pub const Bot = struct {
    _id: []const u8,
    username: []const u8 = "",
    avatar: ?model.File = null,
    profile: ?BotProfile = null,
    tags: []const []const u8 = &.{},
    servers: u64 = 0,
    usage: ?[]const u8 = null,
};

pub const Theme = struct {
    slug: []const u8 = "",
    name: []const u8 = "",
    creator: ?[]const u8 = null,
    description: ?[]const u8 = null,
    version: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
    variables: ?std.json.ArrayHashMap([]const u8) = null,
};

pub const ServersPage = struct { pageProps: struct { servers: []const Server = &.{}, popularTags: []const []const u8 = &.{} } = .{} };
pub const BotsPage = struct { pageProps: struct { bots: []const Bot = &.{}, popularTags: []const []const u8 = &.{} } = .{} };
pub const ThemesPage = struct { pageProps: struct { themes: []const Theme = &.{}, popularTags: []const []const u8 = &.{} } = .{} };

/// Limite de itens por aba (o JSON real tem ~1400 servidores).
pub const max_items = 5000;

/// `"buildId":"…"` da página do Next.js (só [A-Za-z0-9_-], até 64).
pub fn extractBuildId(html: []const u8) ?[]const u8 {
    const key = "\"buildId\":\"";
    const i = std.mem.find(u8, html, key) orelse return null;
    const rest = html[i + key.len ..];
    const end = std.mem.findScalar(u8, rest, '"') orelse return null;
    const id = rest[0..end];
    if (id.len == 0 or id.len > 64) return null;
    for (id) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-')) return null;
    return id;
}

/// Código de convite a partir do que a pessoa colou: "stt.gg/CODIGO",
/// "https://stoat.chat/invite/CODIGO", "rvlt.gg/X", ou só "CODIGO".
pub fn parseInviteCode(input: []const u8) ?[]const u8 {
    var s = std.mem.trim(u8, input, " \t\r\n/");
    for ([_][]const u8{ "https://", "http://" }) |p| {
        if (std.mem.startsWith(u8, s, p)) s = s[p.len..];
    }
    const hosts = [_][]const u8{ "stt.gg/", "rvlt.gg/", "stoat.chat/invite/", "app.revolt.chat/invite/", "revolt.chat/invite/", "stoat.chat/" };
    for (hosts) |h| if (std.mem.startsWith(u8, s, h)) {
        s = s[h.len..];
        break;
    };
    // tira query/fragmento e barras finais
    if (std.mem.findAny(u8, s, "?#")) |q| s = s[0..q];
    s = std.mem.trimEnd(u8, s, "/");
    if (s.len == 0 or s.len > 64) return null;
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch)) return null;
    return s;
}

/// Pontuação de busca (maior = melhor; null = não casa). Procura em nome,
/// tags e descrição, sem diferenciar maiúsculas.
pub fn score(query: []const u8, name: []const u8, desc: ?[]const u8, tags: []const []const u8) ?u32 {
    const q = std.mem.trim(u8, query, " ");
    if (q.len == 0) return 1;
    if (containsIgnoreCase(name, q)) |pos| return if (pos == 0) 100 else 80;
    for (tags) |t| if (std.ascii.eqlIgnoreCase(t, q)) return 60;
    for (tags) |t| if (containsIgnoreCase(t, q) != null) return 40;
    if (desc) |d| if (containsIgnoreCase(d, q) != null) return 20;
    return null;
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len > hay.len) return null;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return i;
    }
    return null;
}

pub fn hasTag(tags: []const []const u8, tag: []const u8) bool {
    for (tags) |t| if (std.ascii.eqlIgnoreCase(t, tag)) return true;
    return false;
}

/// GET /invites/{code} (convite de servidor; grupo também vem com `type`).
pub const InvitePreview = struct {
    type: []const u8 = "Server",
    code: []const u8 = "",
    server_id: ?[]const u8 = null,
    server_name: ?[]const u8 = null,
    server_icon: ?model.File = null,
    channel_id: ?[]const u8 = null,
    channel_name: ?[]const u8 = null,
    channel_description: ?[]const u8 = null,
    user_name: ?[]const u8 = null,
    member_count: ?i64 = null,
};

/// POST /invites/{code}
pub const InviteJoin = struct {
    type: []const u8 = "Server",
    server: ?model.Server = null,
    channels: []const model.Channel = &.{},
    channel: ?model.Channel = null,
};

/// GET /bots/{id}/invite
pub const PublicBot = struct {
    _id: []const u8,
    username: []const u8 = "",
    avatar: ?[]const u8 = null,
    description: ?[]const u8 = null,
};

const testing = std.testing;

test "buildId do Next.js" {
    try testing.expectEqualStrings("czZzK8YT4HHU54BlNH3Vz", extractBuildId("...,\"buildId\":\"czZzK8YT4HHU54BlNH3Vz\",\"isFallback\"...").?);
    try testing.expect(extractBuildId("nada aqui") == null);
    try testing.expect(extractBuildId("\"buildId\":\"../../etc\"") == null);
    try testing.expect(extractBuildId("\"buildId\":\"\"") == null);
}

test "código de convite" {
    try testing.expectEqualStrings("Testers", parseInviteCode("https://stt.gg/Testers").?);
    try testing.expectEqualStrings("abc123", parseInviteCode("stt.gg/abc123/").?);
    try testing.expectEqualStrings("01M7DNGTXWM9R35H23VGMZAPFE", parseInviteCode("https://stoat.chat/invite/01M7DNGTXWM9R35H23VGMZAPFE?x=1").?);
    try testing.expectEqualStrings("XyZ", parseInviteCode("  XyZ  ").?);
    try testing.expectEqualStrings("old", parseInviteCode("rvlt.gg/old").?);
    try testing.expect(parseInviteCode("https://evil.example/x/y") == null);
    try testing.expect(parseInviteCode("../../etc") == null);
    try testing.expect(parseInviteCode("") == null);
}

test "busca" {
    const tags = [_][]const u8{ "linux", "brasil" };
    try testing.expectEqual(@as(?u32, 100), score("toca", "Toca dos gaymers", null, &tags));
    try testing.expectEqual(@as(?u32, 80), score("gay", "Toca dos gaymers", null, &tags));
    try testing.expectEqual(@as(?u32, 60), score("LINUX", "x", null, &tags));
    try testing.expectEqual(@as(?u32, 20), score("zig", "x", "um servidor de Zig", &tags));
    try testing.expect(score("nada", "x", "y", &tags) == null);
    try testing.expectEqual(@as(?u32, 1), score("", "x", null, &.{}));
    try testing.expect(hasTag(&tags, "Brasil"));
}

test "JSON do stt.gg" {
    const json =
        \\{"pageProps":{"servers":[{"_id":"01A","name":"Zig","description":"d","icon":{"_id":"i1","tag":"icons","filename":"a.png","metadata":{"type":"Image","width":64,"height":64,"thumbhash":[1,2]}},"tags":["linux"],"members":42,"activity":"high","featured_new":true,"flags":0}],"popularTags":["linux"]},"__N_SSG":true}
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const p = try std.json.parseFromSliceLeaky(ServersPage, arena.allocator(), json, .{ .ignore_unknown_fields = true });
    try testing.expectEqual(@as(usize, 1), p.pageProps.servers.len);
    try testing.expectEqual(@as(u64, 42), p.pageProps.servers[0].members);
    try testing.expectEqualStrings("i1", p.pageProps.servers[0].icon.?._id);
    const tj =
        \\{"pageProps":{"themes":[{"slug":"amethyst","name":"Amethyst","creator":"Meow","tags":["dark"],"variables":{"accent":"#ff9100","background":"#230431"}}]}}
    ;
    const t = try std.json.parseFromSliceLeaky(ThemesPage, arena.allocator(), tj, .{ .ignore_unknown_fields = true });
    try testing.expectEqualStrings("#ff9100", t.pageProps.themes[0].variables.?.map.get("accent").?);
}
