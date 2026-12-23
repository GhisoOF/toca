//! `toca --media-check TAG ID`: baixa (ou lê do cache) um preview do Autumn
//! da instância configurada e decodifica no processo isolado. Diagnóstico do
//! serviço de mídia inteiro, sem abrir a janela. Não usa o token.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const paths = @import("util/paths.zig");
const config = @import("config.zig");
const api_mod = @import("net/api.zig");
const ev = @import("events.zig");
const Queue = @import("util/queue.zig").Queue;
const Sink = @import("net/bonfire.zig").Sink;
const service = @import("media/service.zig");
const sys = @import("util/sys.zig");

fn post(ctx: *anyopaque, e: *ev.Event) void {
    const q: *Queue(*ev.Event) = @ptrCast(@alignCast(ctx));
    q.push(e) catch e.destroy(q.gpa);
}

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: ", .{});
    i18n.debugPrint(fmt, args);
    std.debug.print("\n", .{});
    std.process.exit(1);
}

pub fn run(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths, args: []const []const u8) !void {
    if (args.len < 2) die("uso: --media-check TAG ID (TAG: avatars, icons, attachments, emojis…)", .{});
    const tag = std.meta.stringToEnum(service.Tag, args[0]) orelse die("tag desconhecida: {s}", .{args[0]});
    var loaded = config.load(gpa, io, p);
    defer loaded.arena.deinit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var api = api_mod.Client.init(gpa, io, loaded.cfg.instance);
    defer api.deinit();
    const rc = api.rootConfig(arena.allocator()) catch |e| die("configuração da instância: {s}", .{@errorName(e)});
    if (!rc.features.autumn.enabled) die("esta instância não tem Autumn (arquivos)", .{});
    std.debug.print("· autumn: {s}\n· cache: {s}\n", .{ rc.features.autumn.url, p.media });

    var q = Queue(*ev.Event).init(gpa, io);
    defer {
        while (q.tryPop()) |e| e.destroy(gpa);
        q.deinit();
    }
    const svc = try service.Service.create(gpa, io, .{ .ctx = &q, .postFn = post }, rc.features.autumn.url, p.media, loaded.cfg.media_cache_mb, loaded.cfg.ca_file);
    defer svc.destroy();
    if (!svc.request(.{ .tag = tag, .id = args[1] })) die("id inválido: {s}", .{args[1]});
    const t0 = sys.monoMs();
    while (sys.monoMs() - t0 < 20_000) {
        const e = q.tryPop() orelse {
            var ts: std.c.timespec = .{ .sec = 0, .nsec = 50_000_000 };
            _ = std.c.nanosleep(&ts, null);
            continue;
        };
        defer e.destroy(gpa);
        switch (e.kind) {
            .media_ready => |m| {
                i18n.debugPrint("✓ {s}: {d}×{d} RGBA, decodificado no processo isolado\n", .{ m.key, m.w, m.h });
                return;
            },
            .media_failed => |m| die("✗ {s}: {s}", .{ m.key, m.reason }),
            else => {},
        }
    }
    die("sem resposta em 20 s", .{});
}
