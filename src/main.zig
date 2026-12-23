//! toca — cliente nativo do Stoat com visual de TUI.
const std = @import("std");
const i18n = @import("i18n.zig");
const App = @import("app.zig").App;
const paths = @import("util/paths.zig");

pub const std_options: std.Options = .{
    .log_level = if (@import("builtin").mode == .debug) .debug else .info,
};

const usage =
    \\toca — cliente nativo do Stoat com visual de TUI
    \\
    \\uso: toca [opções]
    \\  --help                    mostra esta ajuda
    \\  --version                 mostra a versão
    \\  --list-themes             lista os presets (embutidos e seus)
    \\  --theme NOME              ativa um preset sem abrir a janela
    \\  --import-theme ARQ        importa um tema (toca ou Revite) para seus presets
    \\  --export-theme NOME ARQ   exporta um preset (formato toca)
    \\  --export-revite NOME ARQ  exporta um preset no formato do Revite
    \\  --export-presets DIR      exporta todos os presets para DIR
    \\  --decode-file ARQ         decodifica uma imagem no processo isolado (diagnóstico)
    \\  --media-check TAG ID      baixa um preview do Autumn e decodifica (diagnóstico)
    \\  --discover-check          lê o Discover do stt.gg (servidores, bots, temas)
    \\  --members-check [SERV]    confere se a lista de membros do servidor é lida
    \\  --profile-check [USER]    mostra a bio (padrão: a sua) e como o markdown a entende
    \\  --unreads-check           de onde vêm as menções/pedidos do contador de Mensagens
    \\  --video-check             decodifica vídeo VP8 de teste no processo isolado
    \\  --screen-check            captura a tela (portal/X11) e codifica 720p30 por 5 s
    \\  --camera-check            captura a webcam (V4L2) e codifica 720p30 por 5 s
    \\  --foreground, -f          fica preso ao terminal, com o log no stderr (o padrão
    \\                            é soltar o terminal; log em ~/.local/share/toca/toca.log)
    \\  --install-desktop         grava a entrada do menu de aplicativos apontando para
    \\                            este binário (para menus sem ~/.local/bin no PATH)
    \\  --conta N                 abre a janela já na conta N (0 = principal; Alt+A lista)
    \\  --voice-check [CANAL] [--mic] [--watch]
    \\                            diagnóstico de voz no Stoat real (sem canal: lista)
    \\
    \\Arquivos:
    \\  ~/.config/toca/config.json   configuração (idioma, instância, CA extra, voz…)
    \\  ~/.config/toca/theme.json    tema ativo
    \\  ~/.config/toca/themes/       seus presets
    \\  ~/.local/share/toca/session.json   sessão (0600)
    \\  ~/.local/share/toca/contas/N/      outras contas (session.json + conta.json)
    \\
;

const usage_en =
    \\toca — native Stoat client with a TUI look
    \\
    \\usage: toca [options]
    \\  --help                    shows this help
    \\  --version                 shows the version
    \\  --list-themes             lists the presets (built-in and yours)
    \\  --theme NAME              activates a preset without opening the window
    \\  --import-theme FILE       imports a theme (toca or Revite) into your presets
    \\  --export-theme NAME FILE  exports a preset (toca format)
    \\  --export-revite NAME FILE exports a preset in the Revite format
    \\  --export-presets DIR      exports all presets to DIR
    \\  --decode-file FILE        decodes an image in the isolated process (diagnostics)
    \\  --media-check TAG ID      downloads an Autumn preview and decodes it (diagnostics)
    \\  --discover-check          reads Discover from stt.gg (servers, bots, themes)
    \\  --members-check [SERVER]  checks that the member list of the server can be read
    \\  --profile-check [USER]    shows the bio (default: yours) and how markdown reads it
    \\  --unreads-check           where the mentions/requests in the Messages counter come from
    \\  --video-check             decodes a VP8 test video in the isolated process
    \\  --screen-check            captures the screen (portal/X11) and encodes 720p30 for 5 s
    \\  --camera-check            captures the webcam (V4L2) and encodes 720p30 for 5 s
    \\  --foreground, -f          stays attached to the terminal, with the log on stderr
    \\                            (by default it detaches; log in ~/.local/share/toca/toca.log)
    \\  --install-desktop         writes the application menu entry pointing to this
    \\                            binary (for menus without ~/.local/bin in PATH)
    \\  --account N               opens the window on account N (0 = main; Alt+A lists)
    \\  --voice-check [CHANNEL] [--mic] [--watch]
    \\                            voice diagnostics on the real Stoat (no channel: lists)
    \\
    \\Files:
    \\  ~/.config/toca/config.json   configuration (language, instance, extra CA, voice…)
    \\  ~/.config/toca/theme.json    active theme
    \\  ~/.config/toca/themes/       your presets
    \\  ~/.local/share/toca/session.json   session (0600)
    \\  ~/.local/share/toca/contas/N/      other accounts (session.json + conta.json)
    \\
;

const usage_es =
    \\toca — cliente nativo de Stoat con aspecto de TUI
    \\
    \\uso: toca [opciones]
    \\  --help                    muestra esta ayuda
    \\  --version                 muestra la versión
    \\  --list-themes             lista los presets (incluidos y tuyos)
    \\  --theme NOMBRE            activa un preset sin abrir la ventana
    \\  --import-theme ARCH       importa un tema (toca o Revite) a tus presets
    \\  --export-theme NOM ARCH   exporta un preset (formato toca)
    \\  --export-revite NOM ARCH  exporta un preset en el formato de Revite
    \\  --export-presets DIR      exporta todos los presets a DIR
    \\  --decode-file ARCH        decodifica una imagen en el proceso aislado (diagnóstico)
    \\  --media-check TAG ID      descarga un preview de Autumn y lo decodifica (diagnóstico)
    \\  --discover-check          lee el Discover de stt.gg (servidores, bots, temas)
    \\  --members-check [SERV]    comprueba que se lee la lista de miembros del servidor
    \\  --profile-check [USER]    muestra la bio (por defecto, la tuya) y cómo la lee el markdown
    \\  --unreads-check           de dónde salen las menciones/solicitudes del contador de Mensajes
    \\  --video-check             decodifica un vídeo VP8 de prueba en el proceso aislado
    \\  --screen-check            captura la pantalla (portal/X11) y codifica 720p30 durante 5 s
    \\  --camera-check            captura la webcam (V4L2) y codifica 720p30 durante 5 s
    \\  --foreground, -f          sigue atado a la terminal, con el log en stderr
    \\                            (por defecto la suelta; log en ~/.local/share/toca/toca.log)
    \\  --install-desktop         guarda la entrada del menú de aplicaciones apuntando a
    \\                            este binario (para menús sin ~/.local/bin en el PATH)
    \\  --cuenta N                abre la ventana en la cuenta N (0 = principal; Alt+A lista)
    \\  --voice-check [CANAL] [--mic] [--watch]
    \\                            diagnóstico de voz en el Stoat real (sin canal: lista)
    \\
    \\Archivos:
    \\  ~/.config/toca/config.json   configuración (idioma, instancia, CA extra, voz…)
    \\  ~/.config/toca/theme.json    tema activo
    \\  ~/.config/toca/themes/       tus presets
    \\  ~/.local/share/toca/session.json   sesión (0600)
    \\  ~/.local/share/toca/contas/N/      otras cuentas (session.json + conta.json)
    \\
;

const build_options = @import("build_options");

pub fn main(init: std.process.Init) !void {
    // Por padrão usamos o allocator do std em modo seguro (detecta double free,
    // uso após liberar e vazamentos). Com -Dlean-alloc=true usa o malloc da libc
    // (menos RAM, menos verificação).
    const gpa = if (build_options.lean_alloc) std.heap.c_allocator else init.gpa;
    const io = init.io;
    const all_args = try init.minimal.args.toSlice(init.arena.allocator());
    // `--foreground`/`-f` pode vir em qualquer posição: sai da lista aqui
    var foreground = init.environ_map.get("TOCA_FOREGROUND") != null;
    var kept: std.ArrayList([:0]const u8) = .empty;
    for (all_args) |a| {
        if (std.mem.eql(u8, a, "--foreground") or std.mem.eql(u8, a, "-f")) foreground = true else try kept.append(init.arena.allocator(), a);
    }
    const args = kept.items;
    // processo isolado de decodificação: antes de qualquer outra coisa
    // (sem config, sem rede, sem SDL) — ver media/helper.zig
    if (args.len == 2 and std.mem.eql(u8, args[1], "--decode-helper")) @import("media/helper.zig").main();
    if (args.len == 2 and std.mem.eql(u8, args[1], "--video-helper")) @import("media/video.zig").main();
    // idioma: antes de qualquer texto
    const p = try paths.Paths.init(init.arena.allocator(), init.environ_map);
    {
        var l = config.load(gpa, io, &p);
        defer l.arena.deinit();
        i18n.set(i18n.fromConfig(l.cfg.language orelse "auto", init.environ_map));
    }
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            std.debug.print("{s}", .{switch (i18n.lang()) {
                .pt => usage,
                .en => usage_en,
                .es => usage_es,
            }});
            return;
        }
        if (std.mem.eql(u8, a, "--version")) {
            std.debug.print("toca 0.1.0\n", .{});
            return;
        }
    }
    try paths.ensureDir(io, p.config);
    try paths.ensureDir(io, p.data);
    try paths.ensureDir(io, p.themes);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--install-desktop")) return installDesktop(init.arena.allocator(), io, &p, init.environ_map);
    if (args.len > 2 and std.mem.eql(u8, args[1], "--decode-file")) return decodeFile(gpa, io, args[2]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--media-check")) return @import("mediacheck.zig").run(gpa, io, &p, args[2..]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--discover-check")) return discoverCheck(gpa, io, &p);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--screen-check")) return @import("voice/screen.zig").selfCheck(gpa, init.environ_map.get("WAYLAND_DISPLAY") != null, false);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--camera-check")) return @import("voice/screen.zig").selfCheck(gpa, false, true);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--video-check")) return @import("media/video.zig").selfCheck(gpa);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--members-check")) return @import("memberscheck.zig").run(gpa, io, &p, args[2..]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--profile-check")) return @import("profilecheck.zig").run(gpa, io, &p, args[2..]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--unreads-check")) return @import("unreadscheck.zig").run(gpa, io, &p, args[2..]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--voice-check")) {
        try @import("voicecheck.zig").run(gpa, io, init.environ_map, &p, args[2..]);
        return;
    }
    // `--conta N`: abre a janela já na conta N (o seletor de contas usa isto
    // para "abrir noutra janela")
    var start_slot: ?u8 = null;
    if (args.len == 3 and (std.mem.eql(u8, args[1], "--conta") or std.mem.eql(u8, args[1], "--account") or std.mem.eql(u8, args[1], "--cuenta"))) {
        start_slot = std.fmt.parseInt(u8, args[2], 10) catch die("--conta: número inválido: {s}", .{args[2]});
        if (start_slot.? >= @import("accounts.zig").max) die("--conta: vai de 0 a {d}", .{@import("accounts.zig").max - 1});
    } else if (args.len > 1 and std.mem.startsWith(u8, args[1], "--")) {
        if (try cli(gpa, io, &p, args[1..])) return;
        // opção desconhecida: erro, nunca abrir a janela (uma opção nova
        // num binário antigo abriria o app com a conta real sem querer)
        die("opção desconhecida: {s} (veja toca --help)", .{args[1]});
    }
    // aberto de um terminal: solta o terminal (ele não fica preso nem derruba
    // o toca ao fechar); o log vai para ~/.local/share/toca/toca.log
    if (!foreground) {
        const log = try std.fs.path.joinZ(init.arena.allocator(), &.{ p.data, "toca.log" });
        @import("util/sys.zig").detachFromTerminal(log);
    }
    @import("util/crash.zig").install();
    const app = try App.create(gpa, io, init.environ_map, p);
    defer app.destroy();
    if (start_slot) |slot| app.startOnAccount(slot);
    app.run();
}

/// `toca --install-desktop`: grava ~/.local/share/applications/toca.desktop
/// com o caminho completo deste binário no Exec. O menu do gerenciador de
/// janelas costuma rodar com um PATH sem ~/.local/bin, e aí "Exec=toca" não
/// abre nada.
fn installDesktop(a: std.mem.Allocator, io: std.Io, p: *const paths.Paths, env: *const std.process.Environ.Map) !void {
    var buf: [4096]u8 = undefined;
    const n = std.c.readlink("/proc/self/exe", &buf, buf.len);
    if (n <= 0) die("não achei o caminho do próprio binário", .{});
    const exe = buf[0..@intCast(n)];
    // o Exec vai entre aspas: nada que precise de escape dentro delas
    for (exe) |ch| if (ch < 0x20 or ch == '"' or ch == '\\' or ch == '$' or ch == '`' or ch == '%') die("caminho do binário com caractere que o .desktop não aceita: {s}", .{exe});
    const base = if (env.get("XDG_DATA_HOME")) |x| (if (x.len > 0 and x[0] == '/') x else null) else null;
    const dir = if (base) |b| try std.fs.path.join(a, &.{ b, "applications" }) else try std.fs.path.join(a, &.{ p.home, ".local", "share", "applications" });
    _ = try std.Io.Dir.cwd().createDirPathStatus(io, dir, .default_dir);
    const text = try std.fmt.allocPrint(a,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=toca
        \\GenericName=Stoat client
        \\GenericName[pt]=Cliente Stoat
        \\GenericName[es]=Cliente de Stoat
        \\Comment=Native Stoat client with a TUI look
        \\Comment[pt]=Cliente nativo do Stoat com visual de TUI
        \\Comment[es]=Cliente nativo de Stoat con aspecto de TUI
        \\Exec="{s}"
        \\TryExec={s}
        \\Icon=toca
        \\Terminal=false
        \\Categories=Network;InstantMessaging;Chat;
        \\Keywords=stoat;revolt;chat;tui;
        \\StartupWMClass=toca
        \\
    , .{ exe, exe });
    const out = try std.fs.path.join(a, &.{ dir, "toca.desktop" });
    try paths.writeUserFile(io, out, text);
    i18n.debugPrint("entrada do menu gravada: {s}\n  Exec: {s}\n", .{ out, exe });
}

/// `toca --decode-file ARQ`: confere o helper isolado com um arquivo local.
fn decodeFile(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !void {
    const data = paths.readLimited(io, gpa, path, @import("media/helper.zig").max_input) catch |e| die("não li {s}: {s}", .{ path, @errorName(e) });
    defer gpa.free(data);
    var d: @import("media/decoder.zig").Decoder = .{};
    defer d.deinit();
    const img = d.decode(gpa, data, 1280, 1280) catch |e| die("não decodificou: {s}", .{@errorName(e)});
    defer gpa.free(img.rgba);
    var alpha_min: u8 = 255;
    var i: usize = 3;
    while (i < img.rgba.len) : (i += 4) alpha_min = @min(alpha_min, img.rgba[i]);
    i18n.debugPrint("ok: {d}×{d} RGBA ({d} bytes, alfa mínimo {d}) — decodificado no processo isolado\n", .{ img.w, img.h, img.rgba.len, alpha_min });
}

/// `toca --discover-check`: busca as três abas do Discover (só leitura, sem token).
fn discoverCheck(gpa: std.mem.Allocator, io: std.Io, p: *const paths.Paths) !void {
    const Worker = @import("worker.zig").Worker;
    var loaded = config.load(gpa, io, p);
    defer loaded.arena.deinit();
    const S = struct {
        fn post(_: *anyopaque, e: *@import("events.zig").Event) void {
            e.destroy(std.heap.page_allocator);
        }
    };
    var dummy: u8 = 0;
    var w: Worker = undefined;
    w.init(gpa, io, loaded.cfg.instance, .{ .ctx = &dummy, .postFn = S.post });
    w.discover_url = loaded.cfg.discover_url;
    defer w.shutdown();
    std.debug.print("· discover: {s}\n", .{w.discover_url});
    for ([_]@import("net/discover.zig").Kind{ .servers, .bots, .themes }) |k| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const r = @import("worker.zig").fetchDiscover(&w, arena.allocator(), k) catch |e| die("{s}: {s}", .{ @tagName(k), @errorName(e) });
        const d = r.discover_data;
        i18n.debugPrint("✓ {s}: {d} itens, {d} tags populares", .{ @tagName(k), d.servers.len + d.bots.len + d.themes.len, d.tags.len });
        if (d.servers.len > 0) i18n.debugPrint(" (ex.: \"{s}\", {d} membros)", .{ d.servers[0].name, d.servers[0].members });
        if (d.bots.len > 0) i18n.debugPrint(" (ex.: \"{s}\")", .{d.bots[0].username});
        if (d.themes.len > 0) i18n.debugPrint(" (ex.: \"{s}\")", .{d.themes[0].name});
        std.debug.print("\n", .{});
    }
    i18n.debugPrint("· buildId do stt.gg: {s}\n", .{w.build_id[0..w.build_len]});
}

const Library = @import("theme/library.zig").Library;
const config = @import("config.zig");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: ", .{});
    i18n.debugPrint(fmt, args);
    std.debug.print("\n", .{});
    std.process.exit(1);
}

/// Comandos de linha (úteis em dotfiles/scripts de rice). Retorna true se tratou.
fn cli(gpa: std.mem.Allocator, io: std.Io, p: *const paths.Paths, args: []const []const u8) !bool {
    var lib = Library.init(gpa, io, p.themes);
    defer lib.deinit();
    try lib.reload();
    const cmd = args[0];
    const eq = std.mem.eql;
    if (eq(u8, cmd, "--list-themes")) {
        for (lib.entries.items) |e| std.debug.print("{s}{s}\n", .{ e.theme.name.slice(), if (e.builtin) i18n.tr("  (embutido)") else "" });
        return true;
    }
    if (eq(u8, cmd, "--theme")) {
        if (args.len < 2) die("uso: --theme NOME", .{});
        const i = lib.find(args[1]) orelse die("preset não encontrado: {s}", .{args[1]});
        try config.saveTheme(gpa, io, p, &lib.entries.items[i].theme);
        i18n.debugPrint("tema ativo: {s}\n", .{lib.entries.items[i].theme.name.slice()});
        return true;
    }
    if (eq(u8, cmd, "--import-theme")) {
        if (args.len < 2) die("uso: --import-theme ARQUIVO", .{});
        const abs = try paths.expandUser(gpa, p.home, args[1]);
        defer gpa.free(abs);
        const r = lib.importFile(abs) catch |e| die("não importou {s}: {s}", .{ abs, @errorName(e) });
        i18n.debugPrint("importado \"{s}\" ({s}; {d} chaves ignoradas{s})\n", .{
            r.theme.name.slice(), if (r.from_revite) "Revite" else "toca", r.skipped, if (r.had_css) i18n.tr("; CSS ignorado") else "",
        });
        return true;
    }
    if (eq(u8, cmd, "--export-theme") or eq(u8, cmd, "--export-revite")) {
        if (args.len < 3) die("uso: {s} NOME ARQUIVO", .{cmd});
        const i = lib.find(args[1]) orelse die("preset não encontrado: {s}", .{args[1]});
        const abs = try paths.expandUser(gpa, p.home, args[2]);
        defer gpa.free(abs);
        try lib.exportFile(&lib.entries.items[i].theme, abs, if (eq(u8, cmd, "--export-revite")) .revite else .toca);
        i18n.debugPrint("exportado: {s}\n", .{abs});
        return true;
    }
    if (eq(u8, cmd, "--export-presets")) {
        if (args.len < 2) die("uso: --export-presets DIR", .{});
        const dir = try paths.expandUser(gpa, p.home, args[1]);
        defer gpa.free(dir);
        _ = try std.Io.Dir.cwd().createDirPathStatus(io, dir, .default_dir);
        for (lib.entries.items) |e| {
            var sb: [64]u8 = undefined;
            const slug = paths.slugify(&sb, e.theme.name.slice());
            var nb: [128]u8 = undefined;
            const name = try std.fmt.bufPrint(&nb, "{s}.toca-theme.json", .{slug});
            const out = try std.fs.path.join(gpa, &.{ dir, name });
            defer gpa.free(out);
            try lib.exportFile(&e.theme, out, .toca);
            std.debug.print("{s}\n", .{out});
        }
        return true;
    }
    return false;
}
