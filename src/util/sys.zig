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

fn reap(pid: c.pid_t) void {
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
}

pub const LocalTime = struct { hour: u8, min: u8, sec: u8, day: u8, mon: u8, year: u16, yday: u16 };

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

pub fn fmtSize(buf: []u8, bytes: u64) []const u8 {
    if (bytes < 1024) return std.fmt.bufPrint(buf, "{d} B", .{bytes}) catch "";
    const kb = @as(f64, @floatFromInt(bytes)) / 1024.0;
    if (kb < 1024) return std.fmt.bufPrint(buf, "{d:.1} KB", .{kb}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} MB", .{kb / 1024.0}) catch "";
}

test "url segura" {
    try std.testing.expect(isSafeUrl("https://stoat.chat/x?y=1"));
    try std.testing.expect(!isSafeUrl("javascript:alert(1)"));
    try std.testing.expect(!isSafeUrl("https://a.b/\nrm -rf"));
    try std.testing.expect(!isSafeUrl("file:///etc/passwd"));
}
