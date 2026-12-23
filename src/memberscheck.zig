//! `toca --members-check [SERVIDOR]`: baixa a lista de membros do servidor
//! (padrão: o do último canal aberto) e confere se o toca consegue ler cada
//! membro e usuário. Só leitura; não imprime conteúdo, só ids, campos e tipos
//! do que falhou.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const paths = @import("util/paths.zig");
const config = @import("config.zig");
const api_mod = @import("net/api.zig");
const model = @import("net/model.zig");
const sys = @import("util/sys.zig");

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: ", .{});
    i18n.debugPrint(fmt, args);
    std.debug.print("\n", .{});
    std.process.exit(1);
}

const opts: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .allocate = .alloc_always };

/// Tenta ler `v` como `T`; se falhar, mostra o id e cada campo com o tipo JSON.
fn checkEach(comptime T: type, a: std.mem.Allocator, what: []const u8, items: []const std.json.Value) usize {
    var bad: usize = 0;
    for (items) |v| {
        _ = std.json.parseFromValueLeaky(T, a, v, opts) catch |e| {
            bad += 1;
            if (bad > 5) continue;
            i18n.debugPrint("  ✗ {s} não lido ({s}):", .{ what, @errorName(e) });
            if (v == .object) {
                var it = v.object.iterator();
                while (it.next()) |f| std.debug.print(" {s}:{s}", .{ f.key_ptr.*, @tagName(f.value_ptr.*) });
            }
            std.debug.print("\n", .{});
        };
    }
    return bad;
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

    var b: [512]u8 = undefined;
    const server = if (args.len > 0) args[0] else blk: {
        const ch_id = loaded.cfg.last_channel orelse die("sem último canal: passe o id do servidor", .{});
        const ch = api.json(model.Channel, a, .GET, try std.fmt.bufPrint(&b, "{s}/channels/{s}", .{ loaded.cfg.instance, ch_id }), null) catch |e|
            die("canal {s}: {s}", .{ ch_id, @errorName(e) });
        break :blk ch.server orelse die("o último canal não é de servidor: passe o id", .{});
    };
    i18n.debugPrint("· servidor: {s}\n", .{server});

    var url = try std.fmt.bufPrint(&b, "{s}/servers/{s}/members?exclude_offline=false", .{ loaded.cfg.instance, server });
    const t0 = sys.monoMs();
    const res = api.request(.GET, url, null, "application/json") catch |e| retry: {
        i18n.debugPrint("· com offline: {s} em {d} ms; tentando só os online\n", .{ @errorName(e), sys.monoMs() - t0 });
        if (e != error.TooLarge) die("lista de membros: {s}", .{@errorName(e)});
        url = try std.fmt.bufPrint(&b, "{s}/servers/{s}/members?exclude_offline=true", .{ loaded.cfg.instance, server });
        break :retry api.request(.GET, url, null, "application/json") catch |e2| die("lista de membros: {s} em {d} ms", .{ @errorName(e2), sys.monoMs() - t0 });
    };
    i18n.debugPrint("· resposta em {d} ms\n", .{sys.monoMs() - t0});
    defer gpa.free(res.body);
    i18n.debugPrint("· HTTP {d}, {d} bytes (limite {d})\n", .{ @backingInt(res.status), res.body.len, api_mod.max_response });
    if (res.status != .ok) die("resposta não é 200", .{});

    const root = std.json.parseFromSliceLeaky(std.json.Value, a, res.body, .{}) catch |e| die("JSON inválido: {s}", .{@errorName(e)});
    const ms = root.object.get("members") orelse die("sem \"members\"", .{});
    const us = root.object.get("users") orelse die("sem \"users\"", .{});
    i18n.debugPrint("· {d} membros, {d} usuários\n", .{ ms.array.items.len, us.array.items.len });

    const bad_m = checkEach(model.Member, a, i18n.tr("membro"), ms.array.items);
    const bad_u = checkEach(model.User, a, i18n.tr("usuário"), us.array.items);
    if (std.json.parseFromSliceLeaky(model.AllMembers, a, res.body, opts)) |all| {
        i18n.debugPrint("✓ lista inteira lida: {d} membros, {d} usuários\n", .{ all.members.len, all.users.len });
    } else |e| i18n.debugPrint("✗ lista inteira não lida ({s}); {d} membros e {d} usuários com problema\n", .{ @errorName(e), bad_m, bad_u });
}
