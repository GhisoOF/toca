//! `toca --unreads-check`: de onde vem o contador de "Mensagens". Lista os
//! canais com menção pendente em /sync/unreads (tipo, se a DM está aberta,
//! menções totais e as que são mais novas que o último lido) e os pedidos de
//! amizade recebidos. Só leitura; não mostra conteúdo de mensagens nem o token.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const paths = @import("util/paths.zig");
const config = @import("config.zig");
const api_mod = @import("net/api.zig");
const model = @import("net/model.zig");
const width = @import("ui/width.zig");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: ", .{});
    i18n.debugPrint(fmt, args);
    std.debug.print("\n", .{});
    std.process.exit(1);
}

pub fn run(gpa: std.mem.Allocator, io: Io, p: *const paths.Paths, args: []const []const u8) !void {
    _ = args;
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

    const unreads = api.syncUnreads(a) catch |e| die("/sync/unreads: {s} {s}", .{ @errorName(e), api_mod.Client.lastError() });
    var ub: [1024]u8 = undefined;
    const dms = api.json([]const model.Channel, a, .GET, std.fmt.bufPrint(&ub, "{s}/users/dms", .{api.base}) catch unreachable, null) catch |e| die("/users/dms: {s}", .{@errorName(e)});
    const Me = struct { relations: ?[]const struct { _id: []const u8, status: []const u8 } = null };
    const me = api.json(Me, a, .GET, std.fmt.bufPrint(&ub, "{s}/users/@me", .{api.base}) catch unreachable, null) catch |e| die("/users/@me: {s}", .{@errorName(e)});

    var incoming: usize = 0;
    for (me.relations orelse &.{}) |r| {
        if (std.mem.eql(u8, r.status, "Incoming")) incoming += 1;
    }
    i18n.debugPrint("pedidos de amizade recebidos: {d}\n", .{incoming});
    i18n.debugPrint("canais com menção em /sync/unreads:\n", .{});
    var n: usize = 0;
    for (unreads) |u| {
        const ms = u.mentions orelse continue;
        if (ms.len == 0) continue;
        n += 1;
        var fresh: usize = 0;
        for (ms) |m| {
            if (u.last_id == null or model.ulidLess(u.last_id.?, m)) fresh += 1;
        }
        var kind: []const u8 = i18n.tr("servidor (ou desconhecido)");
        var shown: []const u8 = "";
        for (dms) |c| if (std.mem.eql(u8, c._id, u._id.channel)) {
            kind = c.channel_type;
            shown = if (c.kind() == .dm) (if (c.active orelse false) i18n.tr("aberta") else i18n.tr("FECHADA (some da lista)")) else "";
            if (c.name) |nm| shown = try std.fmt.allocPrint(a, "{s} \"{s}\"", .{ shown, try width.sanitizeMax(a, nm, 40) });
        };
        i18n.debugPrint("  {s}  {s} {s}  menções: {d} (mais novas que o último lido: {d})\n", .{ u._id.channel, kind, shown, ms.len, fresh });
    }
    if (n == 0) i18n.debugPrint("  nenhum\n", .{});
}
