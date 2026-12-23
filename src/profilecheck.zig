//! `toca --profile-check [USUÁRIO]`: baixa o perfil (padrão: o seu) e mostra
//! a bio crua e como o markdown.zig a entende, linha a linha. Só leitura.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const paths = @import("util/paths.zig");
const config = @import("config.zig");
const api_mod = @import("net/api.zig");
const markdown = @import("ui/markdown.zig");
const width = @import("ui/width.zig");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: ", .{});
    i18n.debugPrint(fmt, args);
    std.debug.print("\n", .{});
    std.process.exit(1);
}

pub fn run(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths, args: []const []const u8) !void {
    var stored = config.loadSession(gpa, io, p.data) orelse die("nenhuma sessão salva — abra o toca e faça login primeiro", .{});
    defer stored.deinit();
    var loaded = config.load(gpa, io, p);
    defer loaded.arena.deinit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var api = api_mod.Client.init(gpa, io, loaded.cfg.instance);
    defer api.deinit();
    if (loaded.cfg.ca_file) |ca| api.addCaFile(ca) catch {};
    api.token = stored.session.token;

    const user = if (args.len > 0) args[0] else stored.session.user_id;
    const prof = api.fetchProfile(a, user) catch |e| die("perfil de {s}: {s}", .{ user, @errorName(e) });
    const bio = prof.content orelse die("{s} não tem bio", .{user});
    // texto remoto: sem controle/bidi no terminal (linha a linha)
    i18n.debugPrint("── bio crua ({d} bytes) ──\n", .{bio.len});
    var it = std.mem.splitScalar(u8, bio, '\n');
    while (it.next()) |l| std.debug.print("{s}\n", .{try width.sanitizeMax(a, l, 4000)});
    i18n.debugPrint("── como o markdown.zig entende ──\n", .{});
    const lines = try markdown.parse(a, bio);
    for (lines, 0..) |ln, i| {
        std.debug.print("{d:>3} {s}{s}{s}|", .{ i, if (ln.heading) "H " else "", if (ln.quote) "> " else "", if (ln.code_block) "C " else "" });
        for (ln.spans) |sp| {
            if (sp.kind != .text) std.debug.print("[{s}]", .{@tagName(sp.kind)});
            std.debug.print("{s}{s}{s}{s}", .{ if (sp.bold) "*" else "", if (sp.italic) "/" else "", try width.sanitizeMax(a, sp.text, 4000), if (sp.bold) "*" else "" });
        }
        std.debug.print("\n", .{});
    }
}
