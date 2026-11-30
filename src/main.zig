//! toca — cliente nativo do Stoat com visual de TUI.
const std = @import("std");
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
    \\  --voice-check [CANAL] [--mic]
    \\                            diagnóstico de voz no Stoat real (sem canal: lista)
    \\
    \\Arquivos:
    \\  ~/.config/toca/config.json   configuração (instância, CA extra, voz…)
    \\  ~/.config/toca/theme.json    tema ativo
    \\  ~/.config/toca/themes/       seus presets
    \\  ~/.local/share/toca/session.json   sessão (0600)
    \\
;

const build_options = @import("build_options");

pub fn main(init: std.process.Init) !void {
    // Por padrão usamos o allocator do std em modo seguro (detecta double free,
    // uso após liberar e vazamentos). Com -Dlean-alloc=true usa o malloc da libc
    // (menos RAM, menos verificação).
    const gpa = if (build_options.lean_alloc) std.heap.c_allocator else init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            std.debug.print("{s}", .{usage});
            return;
        }
        if (std.mem.eql(u8, a, "--version")) {
            std.debug.print("toca 0.1.0\n", .{});
            return;
        }
    }
    const p = try paths.Paths.init(init.arena.allocator(), init.environ_map);
    try paths.ensureDir(io, p.config);
    try paths.ensureDir(io, p.data);
    try paths.ensureDir(io, p.themes);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--voice-check")) {
        try @import("voicecheck.zig").run(gpa, io, init.environ_map, &p, args[2..]);
        return;
    }
    if (args.len > 1 and std.mem.startsWith(u8, args[1], "--")) {
        if (try cli(gpa, io, &p, args[1..])) return;
    }
    const app = try App.create(gpa, io, init.environ_map, p);
    defer app.destroy();
    app.run();
}

const Library = @import("theme/library.zig").Library;
const config = @import("config.zig");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: " ++ fmt ++ "\n", args);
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
        for (lib.entries.items) |e| std.debug.print("{s}{s}\n", .{ e.theme.name.slice(), if (e.builtin) "  (embutido)" else "" });
        return true;
    }
    if (eq(u8, cmd, "--theme")) {
        if (args.len < 2) die("uso: --theme NOME", .{});
        const i = lib.find(args[1]) orelse die("preset não encontrado: {s}", .{args[1]});
        try config.saveTheme(gpa, io, p, &lib.entries.items[i].theme);
        std.debug.print("tema ativo: {s}\n", .{lib.entries.items[i].theme.name.slice()});
        return true;
    }
    if (eq(u8, cmd, "--import-theme")) {
        if (args.len < 2) die("uso: --import-theme ARQUIVO", .{});
        const abs = try paths.expandUser(gpa, p.home, args[1]);
        defer gpa.free(abs);
        const r = lib.importFile(abs) catch |e| die("não importou {s}: {s}", .{ abs, @errorName(e) });
        std.debug.print("importado \"{s}\" ({s}; {d} chaves ignoradas{s})\n", .{
            r.theme.name.slice(), if (r.from_revite) "Revite" else "toca", r.skipped, if (r.had_css) "; CSS ignorado" else "",
        });
        return true;
    }
    if (eq(u8, cmd, "--export-theme") or eq(u8, cmd, "--export-revite")) {
        if (args.len < 3) die("uso: {s} NOME ARQUIVO", .{cmd});
        const i = lib.find(args[1]) orelse die("preset não encontrado: {s}", .{args[1]});
        const abs = try paths.expandUser(gpa, p.home, args[2]);
        defer gpa.free(abs);
        try lib.exportFile(&lib.entries.items[i].theme, abs, if (eq(u8, cmd, "--export-revite")) .revite else .toca);
        std.debug.print("exportado: {s}\n", .{abs});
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
