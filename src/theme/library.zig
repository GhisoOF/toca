//! Biblioteca de presets: embutidos + os do usuário em ~/.config/toca/themes.
//! Arquivos importados nunca são copiados crus — sempre passam pelo
//! importador estrito e são regravados no formato toca já sanitizado.
const std = @import("std");
const Io = std.Io;
const theme = @import("theme.zig");
const presets = @import("presets.zig");
const paths = @import("../util/paths.zig");
const Theme = theme.Theme;

pub const Entry = struct {
    theme: Theme,
    builtin: bool,
    /// nome do arquivo (só para presets do usuário)
    file: theme.Str(80) = .{},
};

pub const max_user_presets = 256;

pub const Library = struct {
    gpa: std.mem.Allocator,
    io: Io,
    dir: []const u8,
    entries: std.ArrayList(Entry) = .empty,

    pub fn init(gpa: std.mem.Allocator, io: Io, dir: []const u8) Library {
        return .{ .gpa = gpa, .io = io, .dir = dir };
    }

    pub fn deinit(self: *Library) void {
        self.entries.deinit(self.gpa);
    }

    pub fn reload(self: *Library) !void {
        self.entries.clearRetainingCapacity();
        const b = presets.builtin();
        for (b) |p| try self.entries.append(self.gpa, .{ .theme = p.theme, .builtin = true });

        var dir = Io.Dir.cwd().openDir(self.io, self.dir, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        var count: usize = 0;
        while (try it.next(self.io)) |e| {
            if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".json")) continue;
            if (count >= max_user_presets) break;
            const data = dir.readFileAlloc(self.io, e.name, self.gpa, .limited(theme.max_file_size)) catch continue;
            defer self.gpa.free(data);
            const base = presets.defaultTheme();
            const r = Theme.importJson(self.gpa, data, &base) catch continue;
            var entry: Entry = .{ .theme = r.theme, .builtin = false };
            entry.file.set(e.name);
            try self.entries.append(self.gpa, entry);
            count += 1;
        }
        // presets do usuário em ordem alfabética depois dos embutidos
        const user = self.entries.items[b.len..];
        std.mem.sort(Entry, user, {}, struct {
            fn lt(_: void, a: Entry, c: Entry) bool {
                return std.ascii.lessThanIgnoreCase(a.theme.name.slice(), c.theme.name.slice());
            }
        }.lt);
    }

    /// Salva (ou sobrescreve) um preset do usuário. Devolve o nome do arquivo.
    pub fn save(self: *Library, t: *const Theme) ![]const u8 {
        var slug_buf: [64]u8 = undefined;
        const slug = paths.slugify(&slug_buf, t.name.slice());
        var name_buf: [80]u8 = undefined;
        const fname = try std.fmt.bufPrint(&name_buf, "{s}.json", .{slug});
        const json = try t.exportToca(self.gpa);
        defer self.gpa.free(json);
        try paths.writePrivate(self.io, self.dir, fname, json);
        try self.reload();
        return fname;
    }

    pub fn delete(self: *Library, index: usize) !void {
        if (index >= self.entries.items.len) return error.NotFound;
        const e = &self.entries.items[index];
        if (e.builtin) return error.BuiltinPreset;
        try paths.deleteIn(self.io, self.dir, e.file.slice());
        try self.reload();
    }

    pub const ImportReport = theme.Theme.ImportResult;

    /// Importa um tema a partir de texto JSON (arquivo ou área de transferência).
    pub fn importText(self: *Library, data: []const u8, fallback_name: []const u8) !ImportReport {
        const base = presets.defaultTheme();
        var r = try Theme.importJson(self.gpa, data, &base);
        if (r.from_revite or r.theme.name.len == 0 or std.mem.eql(u8, r.theme.name.slice(), "Sem nome")) {
            r.theme.name.set(fallback_name);
        }
        _ = try self.save(&r.theme);
        return r;
    }

    pub fn importFile(self: *Library, abs_path: []const u8) !ImportReport {
        const data = try paths.readLimited(self.io, self.gpa, abs_path, theme.max_file_size);
        defer self.gpa.free(data);
        var stem = std.fs.path.stem(abs_path);
        if (std.mem.endsWith(u8, stem, ".toca-theme")) stem = stem[0 .. stem.len - ".toca-theme".len];
        return self.importText(data, stem);
    }

    pub const Format = enum { toca, revite };

    pub fn exportFile(self: *Library, t: *const Theme, abs_path: []const u8, fmt: Format) !void {
        const json = switch (fmt) {
            .toca => try t.exportToca(self.gpa),
            .revite => try t.exportRevite(self.gpa),
        };
        defer self.gpa.free(json);
        try paths.writeUserFile(self.io, abs_path, json);
    }

    pub fn find(self: *Library, name: []const u8) ?usize {
        for (self.entries.items, 0..) |e, i| {
            if (std.ascii.eqlIgnoreCase(e.theme.name.slice(), name)) return i;
        }
        return null;
    }
};

test "biblioteca: salvar, importar Revite, exportar, apagar" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var pbuf: [512]u8 = undefined;
    const n = try tmp.dir.realPath(io, &pbuf);
    const root = pbuf[0..n];
    const dir = try std.fs.path.join(gpa, &.{ root, "themes" });
    defer gpa.free(dir);

    var lib = Library.init(gpa, io, dir);
    defer lib.deinit();
    try lib.reload();
    const nb = lib.entries.items.len;

    var t = lib.entries.items[7].theme; // Arasaka
    t.name.set("Meu Arasaka");
    _ = try lib.save(&t);
    try std.testing.expectEqual(nb + 1, lib.entries.items.len);
    try std.testing.expect(lib.find("meu arasaka") != null);

    // formato plano: só as cores, sem nome
    const plain =
        \\{"light":true,"accent":"#B8501F","background":"#ECE4DA","primary-background":"#FBF8F3","foreground":"#2B2420"}
    ;
    const r = try lib.importText(plain, "claro-importado");
    try std.testing.expect(r.from_revite);
    const idx = lib.find("claro-importado").?;
    try std.testing.expect(lib.entries.items[idx].theme.light);

    const out = try std.fs.path.join(gpa, &.{ root, "export.json" });
    defer gpa.free(out);
    try lib.exportFile(&lib.entries.items[idx].theme, out, .revite);
    const back = try lib.importFile(out);
    try std.testing.expect(back.from_revite);

    // arquivo do preset tem permissão 0600
    var d = try Io.Dir.cwd().openDir(io, dir, .{});
    defer d.close(io);
    const st = try d.statFile(io, "meu-arasaka.json", .{});
    try std.testing.expectEqual(@as(u32, 0o600), @as(u32, @intCast(st.permissions.toMode() & 0o777)));

    try lib.delete(lib.find("Meu Arasaka").?);
    try std.testing.expect(lib.find("Meu Arasaka") == null);
    try std.testing.expectError(error.BuiltinPreset, lib.delete(0));
}
