//! Diretórios XDG e escrita segura de arquivos.
//! Tudo que o toca grava fica em diretórios 0700 e arquivos 0600,
//! gravados de forma atômica (arquivo temporário + rename).
const std = @import("std");
const Io = std.Io;

pub const Paths = struct {
    config: []const u8, // ~/.config/toca
    data: []const u8, // ~/.local/share/toca
    themes: []const u8, // ~/.config/toca/themes
    media: []const u8, // ~/.cache/toca/media
    home: []const u8,

    pub fn init(arena: std.mem.Allocator, env: *const std.process.Environ.Map) !Paths {
        const home = env.get("HOME") orelse return error.NoHome;
        const cfg_base = if (env.get("XDG_CONFIG_HOME")) |x| (if (x.len > 0 and x[0] == '/') x else null) else null;
        const cache_base = if (env.get("XDG_CACHE_HOME")) |x| (if (x.len > 0 and x[0] == '/') x else null) else null;
        const data_base = if (env.get("XDG_DATA_HOME")) |x| (if (x.len > 0 and x[0] == '/') x else null) else null;
        const config = if (cfg_base) |b|
            try std.fs.path.join(arena, &.{ b, "toca" })
        else
            try std.fs.path.join(arena, &.{ home, ".config", "toca" });
        const data = if (data_base) |b|
            try std.fs.path.join(arena, &.{ b, "toca" })
        else
            try std.fs.path.join(arena, &.{ home, ".local", "share", "toca" });
        return .{
            .config = config,
            .data = data,
            .themes = try std.fs.path.join(arena, &.{ config, "themes" }),
            .media = if (cache_base) |b|
                try std.fs.path.join(arena, &.{ b, "toca", "media" })
            else
                try std.fs.path.join(arena, &.{ home, ".cache", "toca", "media" }),
            .home = home,
        };
    }
};

pub const private_dir: Io.File.Permissions = .fromMode(0o700);
pub const private_file: Io.File.Permissions = .fromMode(0o600);

pub fn ensureDir(io: Io, abs: []const u8) !void {
    _ = try Io.Dir.cwd().createDirPathStatus(io, abs, private_dir);
    // Se o diretório já existia com permissões frouxas, aperta.
    Io.Dir.cwd().setFilePermissions(io, abs, private_dir, .{}) catch {};
}

/// Grava `bytes` em `dir_abs/name` atomicamente, com permissão 0600.
pub fn writePrivate(io: Io, dir_abs: []const u8, name: []const u8, bytes: []const u8) !void {
    try ensureDir(io, dir_abs);
    var dir = try Io.Dir.cwd().openDir(io, dir_abs, .{});
    defer dir.close(io);
    var af = try dir.createFileAtomic(io, name, .{ .permissions = private_file, .replace = true });
    defer af.deinit(io);
    try af.file.writeStreamingAll(io, bytes);
    try af.replace(io);
}

/// Grava num caminho escolhido pelo usuário (exportação). Não força 0600.
pub fn writeUserFile(io: Io, abs_path: []const u8, bytes: []const u8) !void {
    const dir_name = std.fs.path.dirname(abs_path) orelse return error.BadPath;
    const base = std.fs.path.basename(abs_path);
    var dir = try Io.Dir.cwd().openDir(io, dir_name, .{});
    defer dir.close(io);
    var af = try dir.createFileAtomic(io, base, .{ .permissions = .fromMode(0o644), .replace = true });
    defer af.deinit(io);
    try af.file.writeStreamingAll(io, bytes);
    try af.replace(io);
}

pub fn readLimited(io: Io, gpa: std.mem.Allocator, abs_path: []const u8, limit: usize) ![]u8 {
    return Io.Dir.cwd().readFileAlloc(io, abs_path, gpa, .limited(limit));
}

pub fn deleteIn(io: Io, dir_abs: []const u8, name: []const u8) !void {
    var dir = try Io.Dir.cwd().openDir(io, dir_abs, .{});
    defer dir.close(io);
    try dir.deleteFile(io, name);
}

/// Expande "~/" e garante caminho absoluto. Resultado alocado em `gpa`.
pub fn expandUser(gpa: std.mem.Allocator, home: []const u8, p: []const u8) ![]u8 {
    const t = std.mem.trim(u8, p, " \t\r\n");
    if (t.len == 0) return error.BadPath;
    if (std.mem.startsWith(u8, t, "~/")) return std.fs.path.join(gpa, &.{ home, t[2..] });
    if (t[0] != '/') return std.fs.path.join(gpa, &.{ home, t });
    return gpa.dupe(u8, t);
}

/// "file:///a%20b.png" (ou "file://localhost/…") → "/a b.png", decodificado em
/// `gpa`. Outro esquema → null; texto sem "file:" volta como veio. Serve para
/// o que vem de arrastar/colar, que às vezes chega como URI em vez de caminho.
pub fn fromFileUri(gpa: std.mem.Allocator, s: []const u8) !?[]u8 {
    const t = std.mem.trim(u8, s, " \t\r\n");
    var rest = t;
    if (std.mem.startsWith(u8, t, "file://")) {
        rest = t["file://".len..];
        if (std.mem.startsWith(u8, rest, "localhost/")) rest = rest["localhost".len..];
        if (rest.len == 0 or rest[0] != '/') return null; // outro host
    } else if (std.mem.startsWith(u8, t, "file:/")) {
        rest = t["file:".len..];
    } else if (std.mem.find(u8, t, "://") != null) {
        return null;
    } else return try gpa.dupe(u8, t);
    const out = try gpa.alloc(u8, rest.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (rest[i] == '%' and i + 2 < rest.len) {
            if (std.fmt.parseInt(u8, rest[i + 1 .. i + 3], 16)) |b| {
                out[n] = b;
                n += 1;
                i += 2;
                continue;
            } else |_| {}
        }
        out[n] = rest[i];
        n += 1;
    }
    if (std.mem.findScalar(u8, out[0..n], 0) != null) {
        gpa.free(out);
        return null;
    }
    return try gpa.realloc(out, n);
}

test "fromFileUri" {
    const a = std.testing.allocator;
    const cases = .{
        .{ "file:///home/eu/a%20b.png", "/home/eu/a b.png" },
        .{ "file://localhost/tmp/x.png\r\n", "/tmp/x.png" },
        .{ "file:/tmp/y", "/tmp/y" },
        .{ "/tmp/z %41", "/tmp/z %41" },
        .{ "~/foto.png", "~/foto.png" },
    };
    inline for (cases) |cs| {
        const r = (try fromFileUri(a, cs[0])).?;
        defer a.free(r);
        try std.testing.expectEqualStrings(cs[1], r);
    }
    try std.testing.expect((try fromFileUri(a, "https://x.org/a.png")) == null);
    try std.testing.expect((try fromFileUri(a, "file://outro/a.png")) == null);
    try std.testing.expect((try fromFileUri(a, "file:///a%00b")) == null);
}

/// Nome de arquivo seguro a partir de um nome livre: [a-z0-9-_], sem "..".
pub fn slugify(buf: []u8, name: []const u8) []const u8 {
    var n: usize = 0;
    var last_dash = true;
    for (name) |ch| {
        if (n + 1 >= buf.len) break;
        const c = std.ascii.toLower(ch);
        if (std.ascii.isAlphanumeric(c)) {
            buf[n] = c;
            n += 1;
            last_dash = false;
        } else if (!last_dash) {
            buf[n] = '-';
            n += 1;
            last_dash = true;
        }
    }
    while (n > 0 and buf[n - 1] == '-') n -= 1;
    if (n == 0) {
        const d = "tema";
        @memcpy(buf[0..d.len], d);
        n = d.len;
    }
    return buf[0..n];
}

test "slugify" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("arasaka-red", slugify(&b, "Arasaka  Red!!"));
    try std.testing.expectEqualStrings("etc-passwd", slugify(&b, "../../etc/passwd"));
    try std.testing.expectEqualStrings("tema", slugify(&b, "..."));
}
