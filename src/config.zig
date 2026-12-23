//! Configuração persistente (~/.config/toca/config.json), tema ativo
//! (~/.config/toca/theme.json) e sessão (~/.local/share/toca/session.json, 0600).
const std = @import("std");
const Io = std.Io;
const paths = @import("util/paths.zig");
const model = @import("net/model.zig");
const theme = @import("theme/theme.zig");
const presets = @import("theme/presets.zig");

pub const default_instance = "https://stoat.chat/api";

pub const Config = struct {
    /// idioma da interface: "pt", "en", "es" ou "auto" (o do sistema)
    language: ?[]const u8 = null,
    instance: []const u8 = default_instance,
    /// CA extra em PEM para instâncias self-hosted (caminho absoluto)
    ca_file: ?[]const u8 = null,
    join_muted: bool = true,
    flash_on_mention: bool = true,
    /// notificações do sistema (D-Bus); níveis por servidor/canal no menu
    notifications: bool = true,
    /// som na notificação (o servidor de notificações toca "message-new-instant")
    notify_sound: bool = true,
    send_typing: bool = true,
    /// tecla morta ' + c escreve "ç" em vez de "ć" (layout us-intl)
    cedilha: bool = true,
    last_server: ?[]const u8 = null,
    last_channel: ?[]const u8 = null,
    email: ?[]const u8 = null,
    /// "software" (padrão, ~15 MB de RAM, sem OpenGL) ou "gpu" (SDL acelerado)
    renderer: []const u8 = "software",
    /// driver de vídeo: "auto" (Wayland numa sessão Wayland, senão X11),
    /// "wayland" ou "x11". A variável SDL_VIDEODRIVER, se definida, vence.
    video: []const u8 = "auto",
    /// ganho do microfone e volume geral em % (0–200)
    mic_gain: u16 = 100,
    out_volume: u16 = 100,
    /// dispositivos por nome, como o SDL lista (null = padrão do sistema)
    mic_device: ?[]const u8 = null,
    out_device: ?[]const u8 = null,
    /// "open" (sempre aberto; M muta) ou "ptt" (aperte para falar)
    mic_mode: []const u8 = "open",
    /// tecla do push-to-talk, pelo nome do SDL ("Right Ctrl", "F12"…)
    ptt_key: []const u8 = "Right Ctrl",
    /// ao transmitir a tela, mostrar a prévia (o que os outros veem)
    screen_preview: bool = true,
    /// últimos emojis usados (seletor), do mais novo para o mais velho:
    /// o emoji unicode ou o id do emoji do servidor
    recent_emojis: ?[]const []const u8 = null,
    /// volume local por usuário (id → %), só os diferentes de 100
    user_volumes: ?std.json.ArrayHashMap(u16) = null,
    /// imagens: "on" (mostra), "click" (placeholder até Enter/clique), "off"
    media: []const u8 = "on",
    /// teto do cache de previews em ~/.cache/toca/media (MB, LRU)
    media_cache_mb: u32 = 200,
    /// site do Discover (só https, ou http em localhost para testes)
    discover_url: []const u8 = "https://stt.gg",
};

pub const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    cfg: Config,
};

pub fn load(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths) Loaded {
    var arena = std.heap.ArenaAllocator.init(gpa);
    const path = std.fs.path.join(arena.allocator(), &.{ p.config, "config.json" }) catch return .{ .arena = arena, .cfg = .{} };
    const data = paths.readLimited(io, arena.allocator(), path, 64 * 1024) catch return .{ .arena = arena, .cfg = .{ .language = "auto" } };
    var cfg = std.json.parseFromSliceLeaky(Config, arena.allocator(), data, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch Config{ .language = "auto" };
    // config de antes de o toca ter idiomas: continua como estava, em português
    if (cfg.language == null) cfg.language = "pt";
    return .{ .arena = arena, .cfg = cfg };
}

pub fn save(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths, cfg: Config) !void {
    const json = try std.json.Stringify.valueAlloc(gpa, cfg, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
    defer gpa.free(json);
    try paths.writePrivate(io, p.config, "config.json", json);
}

pub fn loadTheme(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths) theme.Theme {
    const def = presets.defaultTheme();
    const path = std.fs.path.join(gpa, &.{ p.config, "theme.json" }) catch return def;
    defer gpa.free(path);
    const data = paths.readLimited(io, gpa, path, theme.max_file_size) catch return def;
    defer gpa.free(data);
    const r = theme.Theme.importJson(gpa, data, &def) catch return def;
    return r.theme;
}

pub fn saveTheme(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths, t: *const theme.Theme) !void {
    const json = try t.exportToca(gpa);
    defer gpa.free(json);
    try paths.writePrivate(io, p.config, "theme.json", json);
}

pub const StoredSession = struct {
    arena: std.heap.ArenaAllocator,
    session: model.Session,

    pub fn deinit(self: *StoredSession) void {
        // apaga o token da memória antes de liberar
        std.crypto.secureZero(u8, @constCast(self.session.token));
        self.arena.deinit();
    }
};

/// `dir`: diretório da conta (o principal é `Paths.data`; ver accounts.zig).
pub fn loadSession(gpa: std.mem.Allocator, io: Io, dir: []const u8) ?StoredSession {
    var arena = std.heap.ArenaAllocator.init(gpa);
    const a = arena.allocator();
    const path = std.fs.path.join(a, &.{ dir, "session.json" }) catch {
        arena.deinit();
        return null;
    };
    // recusa sessão legível por outros usuários
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch {
        arena.deinit();
        return null;
    };
    if ((st.permissions.toMode() & 0o077) != 0) {
        std.log.warn("session.json com permissões abertas ({o}); ignorando", .{st.permissions.toMode() & 0o777});
        arena.deinit();
        return null;
    }
    const data = paths.readLimited(io, a, path, 16 * 1024) catch {
        arena.deinit();
        return null;
    };
    const s = std.json.parseFromSliceLeaky(model.Session, a, data, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch {
        std.crypto.secureZero(u8, data);
        arena.deinit();
        return null;
    };
    std.crypto.secureZero(u8, data);
    if (s.token.len == 0 or s.token.len > 256) {
        arena.deinit();
        return null;
    }
    return .{ .arena = arena, .session = s };
}

pub fn saveSession(gpa: std.mem.Allocator, io: Io, dir: []const u8, s: model.Session) !void {
    const json = try std.json.Stringify.valueAlloc(gpa, s, .{});
    defer {
        std.crypto.secureZero(u8, json);
        gpa.free(json);
    }
    try paths.writePrivate(io, dir, "session.json", json);
}

pub fn deleteSession(io: Io, dir: []const u8) void {
    paths.deleteIn(io, dir, "session.json") catch {};
}
