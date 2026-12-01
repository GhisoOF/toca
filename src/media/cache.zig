//! Cache em disco dos previews baixados do Autumn (`~/.cache/toca/media/`).
//!
//! Guarda os bytes como vieram (WebP), não o RGBA: é bem menor, e a
//! decodificação continua sempre no processo isolado. Chave = "tag-id",
//! validada (só [A-Za-z0-9_-]). Diretório 0700, arquivos 0600 com escrita
//! atômica. LRU por mtime: cada leitura "toca" o arquivo; ao passar do
//! limite, apaga os mais antigos.
const std = @import("std");
const Io = std.Io;
const paths = @import("../util/paths.zig");

const log = std.log.scoped(.midia);

pub const default_max_mb: u32 = 200;

/// Só letras, dígitos, '_' e '-', até 96 caracteres (sem '/', '.', etc.).
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > 96) return false;
    for (key) |ch| switch (ch) {
        'a'...'z', 'A'...'Z', '0'...'9', '_', '-' => {},
        else => return false,
    };
    return true;
}

/// "tag-id" para a chave do cache, ou null se tag/id tiverem algo estranho.
pub fn keyFor(buf: []u8, tag: []const u8, id: []const u8) ?[]const u8 {
    const k = std.fmt.bufPrint(buf, "{s}-{s}", .{ tag, id }) catch return null;
    return if (validKey(k)) k else null;
}

pub const Entry = struct { name: []const u8, size: u64, mtime_ns: i96 };

/// Quais entradas apagar (as mais antigas primeiro) para o total caber em `max`.
/// Reordena `entries` por mtime e devolve quantas do começo devem sair.
pub fn planEviction(entries: []Entry, max: u64) usize {
    var total: u64 = 0;
    for (entries) |e| total += e.size;
    if (total <= max) return 0;
    std.mem.sort(Entry, entries, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            return a.mtime_ns < b.mtime_ns;
        }
    }.lt);
    var n: usize = 0;
    while (total > max and n < entries.len) : (n += 1) total -= entries[n].size;
    return n;
}

pub const DiskCache = struct {
    io: Io,
    dir: []const u8,
    max_bytes: u64,
    /// bytes gravados desde a última limpeza (limpa a cada ~10 MB novos)
    since_evict: u64 = 0,

    pub fn init(io: Io, dir: []const u8, max_mb: u32) DiskCache {
        return .{ .io = io, .dir = dir, .max_bytes = @as(u64, max_mb) * 1024 * 1024 };
    }

    pub fn get(self: *DiskCache, gpa: std.mem.Allocator, key: []const u8, limit: usize) ?[]u8 {
        if (!validKey(key)) return null;
        var d = Io.Dir.cwd().openDir(self.io, self.dir, .{}) catch return null;
        defer d.close(self.io);
        const data = d.readFileAlloc(self.io, key, gpa, .limited(limit)) catch return null;
        d.setTimestampsNow(self.io, key, .{}) catch {};
        return data;
    }

    pub fn put(self: *DiskCache, key: []const u8, bytes: []const u8) void {
        if (!validKey(key) or self.max_bytes == 0) return;
        paths.writePrivate(self.io, self.dir, key, bytes) catch |e| {
            log.debug("cache: não gravou {s}: {s}", .{ key, @errorName(e) });
            return;
        };
        self.since_evict += bytes.len;
        if (self.since_evict >= 10 * 1024 * 1024) self.evict(std.heap.page_allocator);
    }

    /// Apaga os mais antigos até caber no limite.
    pub fn evict(self: *DiskCache, gpa: std.mem.Allocator) void {
        self.since_evict = 0;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var d = Io.Dir.cwd().openDir(self.io, self.dir, .{ .iterate = true }) catch return;
        defer d.close(self.io);
        var list: std.ArrayList(Entry) = .empty;
        var it = d.iterate();
        while (it.next(self.io) catch null) |e| {
            if (e.kind != .file or !validKey(e.name)) continue;
            const st = d.statFile(self.io, e.name, .{}) catch continue;
            list.append(a, .{ .name = a.dupe(u8, e.name) catch continue, .size = st.size, .mtime_ns = st.mtime.toNanoseconds() }) catch break;
        }
        const n = planEviction(list.items, self.max_bytes);
        for (list.items[0..n]) |e| d.deleteFile(self.io, e.name) catch {};
        if (n > 0) log.debug("cache: {d} arquivo(s) apagado(s)", .{n});
    }
};

// ------------------------------------------------------------------ testes

test "chaves válidas" {
    try std.testing.expect(validKey("attachments-01HZZZ_x-9"));
    try std.testing.expect(!validKey("../etc/passwd"));
    try std.testing.expect(!validKey("a/b"));
    try std.testing.expect(!validKey(".hidden"));
    try std.testing.expect(!validKey(""));
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("avatars-ABC", keyFor(&b, "avatars", "ABC").?);
    try std.testing.expect(keyFor(&b, "avatars", "../x") == null);
}

test "plano de remoção LRU" {
    var es = [_]Entry{
        .{ .name = "novo", .size = 50, .mtime_ns = 300 },
        .{ .name = "velho", .size = 50, .mtime_ns = 100 },
        .{ .name = "meio", .size = 50, .mtime_ns = 200 },
    };
    try std.testing.expectEqual(@as(usize, 0), planEviction(&es, 150));
    const n = planEviction(&es, 100);
    try std.testing.expectEqual(@as(usize, 1), n);
    try std.testing.expectEqualStrings("velho", es[0].name);
    try std.testing.expectEqual(@as(usize, 3), planEviction(&es, 0));
}

test "cache em disco: grava, lê, recusa chave ruim e limpa" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pb: [Io.Dir.max_path_bytes]u8 = undefined;
    const base = pb[0..try tmp.dir.realPath(io, &pb)];
    const dir = try std.fs.path.join(std.testing.allocator, &.{ base, "media" });
    defer std.testing.allocator.free(dir);
    var dc = DiskCache.init(io, dir, 1);
    dc.put("avatars-A", "aaaa");
    dc.put("../fora", "x");
    const got = dc.get(std.testing.allocator, "avatars-A", 1024).?;
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("aaaa", got);
    try std.testing.expect(dc.get(std.testing.allocator, "../fora", 1024) == null);
    // permissões privadas
    const st = try Io.Dir.cwd().statFile(io, dir, .{});
    try std.testing.expectEqual(@as(u32, 0o700), @as(u32, @intCast(st.permissions.toMode() & 0o777)));
    // limite: 1 MB; grava 3 arquivos de 600 KB → sobra 1
    const big = try std.testing.allocator.alloc(u8, 600 * 1024);
    defer std.testing.allocator.free(big);
    @memset(big, 7);
    dc.put("attachments-1", big);
    dc.put("attachments-2", big);
    dc.put("attachments-3", big);
    dc.evict(std.testing.allocator);
    var n: usize = 0;
    var d = try Io.Dir.cwd().openDir(io, dir, .{ .iterate = true });
    defer d.close(io);
    var it = d.iterate();
    while (try it.next(io)) |_| n += 1;
    try std.testing.expectEqual(@as(usize, 1), n);
}
