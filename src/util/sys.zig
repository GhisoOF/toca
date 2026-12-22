//! Pequenas integrações com o sistema: abrir URL, hora local, relógio.
const std = @import("std");
const c = @import("c");

/// Só http(s), sem espaços nem caracteres de controle.
pub fn isSafeUrl(url: []const u8) bool {
    if (url.len == 0 or url.len > 2048) return false;
    if (!std.mem.startsWith(u8, url, "https://") and !std.mem.startsWith(u8, url, "http://")) return false;
    for (url) |ch| if (ch <= 0x20 or ch == 0x7f) return false;
    return true;
}

/// Abre uma URL com xdg-open, sem shell (argv direto via posix_spawnp).
pub fn openUrl(url: []const u8) !void {
    if (!isSafeUrl(url)) return error.UnsafeUrl;
    var buf: [2049]u8 = undefined;
    @memcpy(buf[0..url.len], url);
    buf[url.len] = 0;
    const argv = [_:null]?[*:0]const u8{ "xdg-open", @ptrCast(&buf), null };
    var pid: c.pid_t = 0;
    const env: [*c]const [*c]u8 = @ptrCast(std.c.environ);
    if (c.posix_spawnp(&pid, "xdg-open", null, null, @ptrCast(@constCast(&argv)), @constCast(env)) != 0) return error.SpawnFailed;
    // não deixa zumbis: espera em segundo plano
    _ = std.Thread.spawn(.{}, reap, .{pid}) catch {};
}

/// Abre outra instância do próprio toca (`/proc/self/exe`) com `args`, sem
/// shell. Usado para abrir uma conta noutra janela.
pub fn spawnSelf(args: []const []const u8) !void {
    var exe_buf: [4096]u8 = undefined;
    const n = c.readlink("/proc/self/exe", &exe_buf, exe_buf.len - 1);
    if (n <= 0) return error.NoExe;
    exe_buf[@intCast(n)] = 0;
    var store: [8][64]u8 = undefined;
    var argv: [10:null]?[*:0]const u8 = @splat(null);
    argv[0] = @ptrCast(&exe_buf);
    if (args.len > store.len) return error.TooManyArgs;
    for (args, 0..) |a, i| {
        if (a.len >= store[i].len) return error.ArgTooLong;
        @memcpy(store[i][0..a.len], a);
        store[i][a.len] = 0;
        argv[i + 1] = @ptrCast(&store[i]);
    }
    var pid: c.pid_t = 0;
    const env: [*c]const [*c]u8 = @ptrCast(std.c.environ);
    if (c.posix_spawn(&pid, @ptrCast(&exe_buf), null, null, @ptrCast(&argv), @constCast(env)) != 0) return error.SpawnFailed;
    _ = std.Thread.spawn(.{}, reap, .{pid}) catch {};
}

/// Solta o toca do terminal que o abriu: o pai sai na hora (o shell volta
/// ao prompt) e o filho segue em sessão própria, sem terminal de controle —
/// fechar o terminal não derruba a janela. stdout/stderr vão para `log_path`
/// (0600, recomeçado a cada abertura). Só faz algo se houver um terminal;
/// aberto pelo menu de aplicativos não há o que soltar.
/// Tem que rodar antes de criar qualquer thread (fork só leva a atual).
pub fn detachFromTerminal(log_path: [*:0]const u8) void {
    if (std.c.isatty(0) == 0 and std.c.isatty(2) == 0) return;
    const pid = std.c.fork();
    if (pid < 0) return; // sem fork: segue preso ao terminal, como antes
    if (pid > 0) std.c._exit(0);
    _ = std.c.setsid();
    const nul = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
    if (nul >= 0) {
        _ = std.c.dup2(nul, 0);
        _ = std.c.dup2(nul, 1);
        _ = std.c.dup2(nul, 2);
    }
    const log = std.c.open(log_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .NOFOLLOW = true, .CLOEXEC = true }, @as(std.c.mode_t, 0o600));
    if (log >= 0) {
        _ = std.c.dup2(log, 1);
        _ = std.c.dup2(log, 2);
        _ = std.c.close(log);
    }
    if (nul > 2) _ = std.c.close(nul);
}

fn reap(pid: c.pid_t) void {
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
}

pub const LocalTime = struct { hour: u8, min: u8, sec: u8, day: u8, mon: u8, year: u16, yday: u16, wday: u8 = 0 };

pub fn localTime(ms: u64) LocalTime {
    var t: c.time_t = @intCast(ms / 1000);
    var tm: c.struct_tm = undefined;
    _ = c.localtime_r(&t, &tm);
    return .{
        .hour = @intCast(tm.tm_hour),
        .min = @intCast(tm.tm_min),
        .sec = @intCast(tm.tm_sec),
        .day = @intCast(tm.tm_mday),
        .mon = @intCast(tm.tm_mon + 1),
        .year = @intCast(tm.tm_year + 1900),
        .yday = @intCast(tm.tm_yday),
        .wday = @intCast(tm.tm_wday),
    };
}

pub fn nowMs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.REALTIME, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

pub fn monoMs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

pub fn monoUs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000 + @divTrunc(@as(i64, ts.nsec), 1000);
}

pub fn fmtSize(buf: []u8, bytes: u64) []const u8 {
    if (bytes < 1024) return std.fmt.bufPrint(buf, "{d} B", .{bytes}) catch "";
    const kb = @as(f64, @floatFromInt(bytes)) / 1024.0;
    if (kb < 1024) return std.fmt.bufPrint(buf, "{d:.1} KB", .{kb}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} MB", .{kb / 1024.0}) catch "";
}

/// Roda um programa (argv direto, via PATH, sem shell), stdin e stderr em
/// /dev/null, e devolve o stdout. Mata o processo se passar de `limit` bytes
/// ou de `timeout_ms`. Erro se ele sair com código ≠ 0.
pub fn captureOutput(gpa: std.mem.Allocator, argv: []const [*:0]const u8, limit: usize, timeout_ms: i64) ![]u8 {
    const linux = std.os.linux;
    if (argv.len == 0 or argv.len > 15) return error.BadArgs;
    var p: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&p, .{ .CLOEXEC = true })) != .SUCCESS) return error.SpawnFailed;
    defer _ = linux.close(p[0]);
    var fa: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&fa) != 0) {
        _ = linux.close(p[1]);
        return error.SpawnFailed;
    }
    defer _ = c.posix_spawn_file_actions_destroy(&fa);
    _ = c.posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", c.O_RDONLY, 0);
    _ = c.posix_spawn_file_actions_adddup2(&fa, p[1], 1);
    _ = c.posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", c.O_WRONLY, 0);
    var av: [16:null]?[*:0]const u8 = @splat(null);
    for (argv, 0..) |x, i| av[i] = x;
    var pid: c.pid_t = 0;
    const env: [*c]const [*c]u8 = @ptrCast(std.c.environ);
    const rc = c.posix_spawnp(&pid, argv[0], &fa, null, @ptrCast(&av), @constCast(env));
    _ = linux.close(p[1]);
    if (rc != 0) return error.SpawnFailed;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const deadline = monoMs() + timeout_ms;
    var ok = true;
    while (true) {
        const left = deadline - monoMs();
        if (left <= 0) {
            ok = false;
            break;
        }
        var pfd = [_]linux.pollfd{.{ .fd = p[0], .events = linux.POLL.IN, .revents = 0 }};
        const pr = linux.poll(&pfd, 1, @intCast(@min(left, 500)));
        if (linux.errno(pr) == .INTR) continue;
        if (pr == 0) continue;
        var buf: [64 * 1024]u8 = undefined;
        const n = linux.read(p[0], &buf, buf.len);
        if (linux.errno(n) == .INTR) continue;
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        if (out.items.len + n > limit) {
            ok = false;
            break;
        }
        try out.appendSlice(gpa, buf[0..n]);
    }
    if (!ok) _ = linux.kill(pid, .KILL);
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
    if (!ok) return error.TooLarge;
    const st: u32 = @bitCast(status);
    if (!linux.W.IFEXITED(st) or linux.W.EXITSTATUS(st) != 0) return error.CommandFailed;
    return out.toOwnedSlice(gpa);
}

/// Completa o último componente de um caminho: dado o prefixo digitado e os
/// nomes do diretório, devolve o maior prefixo comum dos que casam (e quantos
/// casaram). Arquivos ocultos só aparecem se o prefixo começar com '.'.
pub fn completeName(names: []const []const u8, prefix: []const u8) struct { common: []const u8, matches: usize, only: ?usize } {
    var common: ?[]const u8 = null;
    var n: usize = 0;
    var only: ?usize = null;
    for (names, 0..) |nm, i| {
        if (!std.mem.startsWith(u8, nm, prefix)) continue;
        if (nm.len > 0 and nm[0] == '.' and (prefix.len == 0 or prefix[0] != '.')) continue;
        n += 1;
        only = i;
        if (common) |cm| {
            var k: usize = 0;
            while (k < cm.len and k < nm.len and cm[k] == nm[k]) k += 1;
            common = cm[0..k];
        } else common = nm;
    }
    return .{ .common = common orelse prefix, .matches = n, .only = if (n == 1) only else null };
}

test "completar nome" {
    const names = [_][]const u8{ "imagem.png", "imagens", "README.md", ".oculto" };
    const a = completeName(&names, "ima");
    try std.testing.expectEqualStrings("image", a.common);
    try std.testing.expectEqual(@as(usize, 2), a.matches);
    const b = completeName(&names, "R");
    try std.testing.expectEqualStrings("README.md", b.common);
    try std.testing.expectEqual(@as(?usize, 2), b.only);
    try std.testing.expectEqual(@as(usize, 3), completeName(&names, "").matches); // sem ocultos
    try std.testing.expectEqual(@as(usize, 1), completeName(&names, ".").matches);
    try std.testing.expectEqual(@as(usize, 0), completeName(&names, "x").matches);
}

test "capturar saída de um programa" {
    const out = try captureOutput(std.testing.allocator, &.{ "printf", "%s", "olá" }, 1024, 5000);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("olá", out);
    try std.testing.expectError(error.TooLarge, captureOutput(std.testing.allocator, &.{ "head", "-c", "5000", "/dev/zero" }, 100, 5000));
    try std.testing.expectError(error.CommandFailed, captureOutput(std.testing.allocator, &.{"false"}, 100, 5000));
    try std.testing.expectError(error.TooLarge, captureOutput(std.testing.allocator, &.{ "sleep", "5" }, 100, 200));
}

test "url segura" {
    try std.testing.expect(isSafeUrl("https://stoat.chat/x?y=1"));
    try std.testing.expect(!isSafeUrl("javascript:alert(1)"));
    try std.testing.expect(!isSafeUrl("https://a.b/\nrm -rf"));
    try std.testing.expect(!isSafeUrl("file:///etc/passwd"));
}
