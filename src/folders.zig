//! Pastas e ordem dos servidores, no mesmo formato do for-web (para valer
//! nos dois clientes). São duas chaves das configurações sincronizadas
//! (`/sync/settings`), cada uma com um JSON em texto:
//!
//!   "server-folders": {"folders":[{"id":"folder-01…","name":"Jogos",
//!                      "colour":"#f00","collapsed":false,"servers":["01…"]}]}
//!   "ordering":       {"servers":["01…"], "serverSidebar":["folder-01…","01…"]}
//!
//! `ordering.servers` é a lista antiga (clientes sem pastas): só é lida
//! enquanto `serverSidebar` não existe, e é regravada como veio. Em
//! `serverSidebar` cada pasta vem seguida dos seus servidores (assim, se a
//! pasta for apagada, eles ficam no mesmo lugar). Regras de `resolve` iguais
//! ao `orderedEntries` do for-web (Ordering.ts / ServerFolders.ts).
const std = @import("std");

/// Limite do JSON remoto (texto que outro cliente gravou).
pub const max_json = 256 * 1024;
pub const max_name = 64;
const folder_prefix = "folder-";

pub const Folder = struct {
    id: []u8,
    name: []u8,
    colour: ?[]u8 = null,
    collapsed: bool = false,
    servers: std.ArrayList([]u8) = .empty,

    fn deinit(f: *Folder, gpa: std.mem.Allocator) void {
        gpa.free(f.id);
        gpa.free(f.name);
        if (f.colour) |c| gpa.free(c);
        freeList(gpa, &f.servers);
    }

    pub fn has(f: *const Folder, server: []const u8) bool {
        for (f.servers.items) |s| if (std.mem.eql(u8, s, server)) return true;
        return false;
    }
};

/// Entrada da coluna de servidores, já resolvida. Índices em `known`
/// (a lista de servidores do store) e em `Sidebar.folders`.
pub const Entry = union(enum) {
    server: usize,
    folder: struct { idx: usize, servers: []const usize },
};

fn freeList(gpa: std.mem.Allocator, l: *std.ArrayList([]u8)) void {
    for (l.items) |s| gpa.free(s);
    l.deinit(gpa);
    l.* = .empty;
}

fn contains(l: []const []const u8, s: []const u8) bool {
    for (l) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

pub const Sidebar = struct {
    folders: std.ArrayList(Folder) = .empty,
    /// `ordering.servers` (legado; regravado como veio)
    legacy: std.ArrayList([]u8) = .empty,
    /// `ordering.serverSidebar`; null = nunca gravado (vale `legacy`)
    sidebar: ?std.ArrayList([]u8) = null,

    pub fn deinit(self: *Sidebar, gpa: std.mem.Allocator) void {
        self.clearFolders(gpa);
        self.folders.deinit(gpa);
        self.clearOrdering(gpa);
        self.* = .{};
    }

    fn clearFolders(self: *Sidebar, gpa: std.mem.Allocator) void {
        for (self.folders.items) |*f| f.deinit(gpa);
        self.folders.clearRetainingCapacity();
    }

    fn clearOrdering(self: *Sidebar, gpa: std.mem.Allocator) void {
        freeList(gpa, &self.legacy);
        if (self.sidebar) |*s| freeList(gpa, s);
        self.sidebar = null;
    }

    pub fn folderIndex(self: *const Sidebar, id: []const u8) ?usize {
        for (self.folders.items, 0..) |f, i| if (std.mem.eql(u8, f.id, id)) return i;
        return null;
    }

    /// Pasta em que o servidor está (cada servidor fica em no máximo uma).
    pub fn folderOf(self: *const Sidebar, server: []const u8) ?usize {
        for (self.folders.items, 0..) |*f, i| if (f.has(server)) return i;
        return null;
    }

    // ------------------------------------------------------------ JSON

    /// Troca as pastas pelo JSON de `server-folders` (como o `clean` do
    /// for-web: ignora o que não entende; servidor repetido fica na primeira).
    pub fn setFolders(self: *Sidebar, gpa: std.mem.Allocator, json: []const u8) !void {
        self.clearFolders(gpa);
        if (json.len > max_json) return;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{}) catch return;
        if (v != .object) return;
        const list = v.object.get("folders") orelse return;
        if (list != .array) return;
        var seen_srv: std.ArrayList([]const u8) = .empty;
        for (list.array.items) |e| {
            if (e != .object) continue;
            const id = e.object.get("id") orelse continue;
            if (id != .string or id.string.len == 0 or id.string.len > 64 or self.folderIndex(id.string) != null) continue;
            if (self.folders.items.len >= 200) break;
            var f: Folder = .{ .id = try gpa.dupe(u8, id.string), .name = undefined };
            f.name = gpa.dupe(u8, if (e.object.get("name")) |n| (if (n == .string) n.string[0..@min(n.string.len, 200)] else "") else "") catch |err| {
                gpa.free(f.id);
                return err;
            };
            errdefer f.deinit(gpa);
            if (e.object.get("colour")) |c| if (c == .string and c.string.len <= 512) {
                f.colour = try gpa.dupe(u8, c.string);
            };
            if (e.object.get("collapsed")) |c| if (c == .bool) {
                f.collapsed = c.bool;
            };
            if (e.object.get("servers")) |ss| if (ss == .array) for (ss.array.items) |s| {
                if (s != .string or s.string.len == 0 or s.string.len > 64) continue;
                if (contains(seen_srv.items, s.string)) continue;
                try seen_srv.append(arena.allocator(), s.string);
                try f.servers.append(gpa, try gpa.dupe(u8, s.string));
            };
            try self.folders.append(gpa, f);
        }
    }

    /// Troca a ordem pelo JSON de `ordering`.
    pub fn setOrdering(self: *Sidebar, gpa: std.mem.Allocator, json: []const u8) !void {
        self.clearOrdering(gpa);
        if (json.len > max_json) return;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{}) catch return;
        if (v != .object) return;
        if (v.object.get("servers")) |l| try readIds(gpa, &self.legacy, l);
        if (v.object.get("serverSidebar")) |l| if (l == .array) {
            self.sidebar = .empty;
            try readIds(gpa, &self.sidebar.?, l);
        };
    }

    /// Lista de ids sem repetição; entradas que são pastas antigas
    /// ({servers:[…]}) viram os ids dos servidores, como o `cleanIds` do for-web.
    fn readIds(gpa: std.mem.Allocator, out: *std.ArrayList([]u8), v: std.json.Value) !void {
        if (v != .array) return;
        for (v.array.items) |e| {
            if (out.items.len >= 2000) return;
            switch (e) {
                .string => |s| try addId(gpa, out, s),
                .object => |o| if (o.get("servers")) |ss| if (ss == .array) for (ss.array.items) |s| if (s == .string) {
                    try addId(gpa, out, s.string);
                },
                else => {},
            }
        }
    }

    fn addId(gpa: std.mem.Allocator, out: *std.ArrayList([]u8), s: []const u8) !void {
        if (s.len == 0 or s.len > 64 or contains(@ptrCast(out.items), s)) return;
        try out.append(gpa, try gpa.dupe(u8, s));
    }

    pub fn foldersJson(self: *const Sidebar, a: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &out.writer };
        try w.beginObject();
        try w.objectField("folders");
        try w.beginArray();
        for (self.folders.items) |f| {
            try w.beginObject();
            try w.objectField("id");
            try w.write(f.id);
            try w.objectField("name");
            try w.write(f.name);
            if (f.colour) |c| {
                try w.objectField("colour");
                try w.write(c);
            }
            if (f.collapsed) {
                try w.objectField("collapsed");
                try w.write(true);
            }
            try w.objectField("servers");
            try w.write(f.servers.items);
            try w.endObject();
        }
        try w.endArray();
        try w.endObject();
        return out.toOwnedSlice();
    }

    pub fn orderingJson(self: *const Sidebar, a: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(a);
        var w: std.json.Stringify = .{ .writer = &out.writer };
        try w.beginObject();
        try w.objectField("servers");
        try w.write(self.legacy.items);
        if (self.sidebar) |s| {
            try w.objectField("serverSidebar");
            try w.write(s.items);
        }
        try w.endObject();
        return out.toOwnedSlice();
    }

    // ------------------------------------------------------------ ordem

    /// Entradas na ordem da coluna. `known`: ids dos servidores que existem
    /// (ordem do Ready). Pasta aparece onde está o id dela ou, sem ele, onde
    /// está o primeiro servidor dela; pasta sem servidor conhecido some;
    /// servidor fora da ordem vai para o fim. Tudo em `a`.
    pub fn resolve(self: *const Sidebar, a: std.mem.Allocator, known: []const []const u8) ![]Entry {
        const left = try a.alloc(bool, known.len); // ainda não desenhado
        @memset(left, true);
        const drawn = try a.alloc(bool, self.folders.items.len);
        @memset(drawn, false);
        var out: std.ArrayList(Entry) = .empty;
        const order: []const []u8 = if (self.sidebar) |s| s.items else self.legacy.items;
        for (order) |id| try self.take(a, known, left, drawn, &out, id);
        for (known, 0..) |id, i| if (left[i]) try self.take(a, known, left, drawn, &out, id);
        return out.items;
    }

    fn take(self: *const Sidebar, a: std.mem.Allocator, known: []const []const u8, left: []bool, drawn: []bool, out: *std.ArrayList(Entry), id: []const u8) !void {
        const fi = self.folderIndex(id) orelse self.folderOf(id);
        if (fi) |i| {
            if (drawn[i]) return;
            drawn[i] = true;
            var srv: std.ArrayList(usize) = .empty;
            for (self.folders.items[i].servers.items) |sid| if (indexOf(known, sid)) |k| if (left[k]) {
                left[k] = false;
                try srv.append(a, k);
            };
            if (srv.items.len > 0) try out.append(a, .{ .folder = .{ .idx = i, .servers = srv.items } });
            return;
        }
        if (indexOf(known, id)) |k| if (left[k]) {
            left[k] = false;
            try out.append(a, .{ .server = k });
        };
    }

    fn indexOf(l: []const []const u8, s: []const u8) ?usize {
        for (l, 0..) |x, i| if (std.mem.eql(u8, x, s)) return i;
        return null;
    }

    /// Servidores na ordem da coluna, com o conteúdo das pastas no lugar
    /// (navegação por teclado, Alt+1…9). Índices em `known`.
    pub fn flat(self: *const Sidebar, a: std.mem.Allocator, known: []const []const u8) ![]usize {
        var out: std.ArrayList(usize) = .empty;
        for (try self.resolve(a, known)) |e| switch (e) {
            .server => |k| try out.append(a, k),
            .folder => |f| try out.appendSlice(a, f.servers),
        };
        return out.items;
    }

    /// Grava `serverSidebar` a partir das entradas (pasta seguida dos seus
    /// servidores, como o setServerOrder do for-web).
    fn writeSidebar(self: *Sidebar, gpa: std.mem.Allocator, entries: []const Entry, known: []const []const u8) !void {
        var l: std.ArrayList([]u8) = .empty;
        errdefer freeList(gpa, &l);
        for (entries) |e| switch (e) {
            .server => |k| try l.append(gpa, try gpa.dupe(u8, known[k])),
            .folder => |f| {
                try l.append(gpa, try gpa.dupe(u8, self.folders.items[f.idx].id));
                for (f.servers) |k| try l.append(gpa, try gpa.dupe(u8, known[k]));
            },
        };
        if (self.sidebar) |*s| freeList(gpa, s);
        self.sidebar = l;
    }

    /// Fixa a ordem atual (antes de mexer em pastas, para nada pular de lugar).
    fn snapshot(self: *Sidebar, gpa: std.mem.Allocator, known: []const []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        try self.writeSidebar(gpa, try self.resolve(arena.allocator(), known), known);
    }

    // ------------------------------------------------------------ edição

    /// Cria uma pasta com `server` dentro, no lugar onde ele estava.
    /// `id_tail`: 26 caracteres únicos (um ULID). Devolve o índice.
    pub fn createFolder(self: *Sidebar, gpa: std.mem.Allocator, known: []const []const u8, name: []const u8, server: []const u8, id_tail: []const u8) !usize {
        try self.snapshot(gpa, known);
        self.removeFromFolders(gpa, server);
        const id = try std.mem.concat(gpa, u8, &.{ folder_prefix, id_tail });
        errdefer gpa.free(id);
        var f: Folder = .{ .id = id, .name = try gpa.dupe(u8, name[0..@min(name.len, max_name)]) };
        errdefer gpa.free(f.name);
        try f.servers.append(gpa, try gpa.dupe(u8, server));
        try self.folders.append(gpa, f);
        // a pasta entra onde o servidor estava
        const s = &self.sidebar.?;
        for (s.items, 0..) |x, i| if (std.mem.eql(u8, x, server)) {
            try s.insert(gpa, i, try gpa.dupe(u8, id));
            break;
        };
        return self.folders.items.len - 1;
    }

    fn removeFromFolders(self: *Sidebar, gpa: std.mem.Allocator, server: []const u8) void {
        for (self.folders.items) |*f| {
            var i: usize = 0;
            while (i < f.servers.items.len) {
                if (std.mem.eql(u8, f.servers.items[i], server)) {
                    gpa.free(f.servers.orderedRemove(i));
                } else i += 1;
            }
        }
    }

    /// Põe o servidor no fim da pasta (tirando de outra, se estava).
    pub fn addToFolder(self: *Sidebar, gpa: std.mem.Allocator, known: []const []const u8, idx: usize, server: []const u8) !void {
        if (idx >= self.folders.items.len) return;
        try self.snapshot(gpa, known);
        self.removeFromFolders(gpa, server);
        try self.folders.items[idx].servers.append(gpa, try gpa.dupe(u8, server));
        try self.snapshot(gpa, known);
    }

    /// Tira da pasta: o servidor fica logo depois dela.
    pub fn removeFromFolder(self: *Sidebar, gpa: std.mem.Allocator, known: []const []const u8, server: []const u8) !void {
        const fi = self.folderOf(server) orelse return;
        try self.snapshot(gpa, known);
        self.removeFromFolders(gpa, server);
        // em serverSidebar ele vinha junto da pasta: move para depois do último dela
        const s = &self.sidebar.?;
        const at = for (s.items, 0..) |x, i| {
            if (std.mem.eql(u8, x, server)) break i;
        } else return;
        gpa.free(s.orderedRemove(at));
        var end = at;
        const f = &self.folders.items[fi];
        while (end < s.items.len and f.has(s.items[end])) end += 1;
        try s.insert(gpa, end, try gpa.dupe(u8, server));
    }

    /// Apaga a pasta; os servidores ficam no mesmo lugar.
    pub fn deleteFolder(self: *Sidebar, gpa: std.mem.Allocator, known: []const []const u8, idx: usize) !void {
        if (idx >= self.folders.items.len) return;
        try self.snapshot(gpa, known);
        var f = self.folders.orderedRemove(idx);
        const s = &self.sidebar.?;
        var i: usize = 0;
        while (i < s.items.len) {
            if (std.mem.eql(u8, s.items[i], f.id)) gpa.free(s.orderedRemove(i)) else i += 1;
        }
        f.deinit(gpa);
    }

    pub fn rename(self: *Sidebar, gpa: std.mem.Allocator, idx: usize, name: []const u8) !void {
        if (idx >= self.folders.items.len) return;
        const f = &self.folders.items[idx];
        const n = try gpa.dupe(u8, name[0..@min(name.len, max_name)]);
        gpa.free(f.name);
        f.name = n;
    }

    /// Move uma entrada do topo (servidor solto ou pasta) `delta` posições.
    /// Servidor dentro de pasta anda dentro dela. false = já está na ponta.
    pub fn move(self: *Sidebar, gpa: std.mem.Allocator, known: []const []const u8, id: []const u8, delta: i32) !bool {
        if (self.folderIndex(id) == null) if (self.folderOf(id)) |fi| {
            const l = &self.folders.items[fi].servers;
            const i = for (l.items, 0..) |x, k| {
                if (std.mem.eql(u8, x, id)) break k;
            } else return false;
            const j = @as(i64, @intCast(i)) + delta;
            if (j < 0 or j >= l.items.len) return false;
            std.mem.swap([]u8, &l.items[i], &l.items[@intCast(j)]);
            try self.snapshot(gpa, known);
            return true;
        };
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const entries = try self.resolve(arena.allocator(), known);
        const i = for (entries, 0..) |e, k| {
            const eid = switch (e) {
                .server => |s| known[s],
                .folder => |f| self.folders.items[f.idx].id,
            };
            if (std.mem.eql(u8, eid, id)) break k;
        } else return false;
        const j = @as(i64, @intCast(i)) + delta;
        if (j < 0 or j >= entries.len) return false;
        std.mem.swap(Entry, &entries[i], &entries[@intCast(j)]);
        try self.writeSidebar(gpa, entries, known);
        return true;
    }
};

/// ULID (26 caracteres, Crockford base32) para o id de uma pasta nova.
pub fn ulid(buf: *[26]u8, now_ms: u64, rnd: [10]u8) []const u8 {
    const alpha = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    var t = now_ms;
    var i: usize = 10;
    while (i > 0) {
        i -= 1;
        buf[i] = alpha[@intCast(t & 31)];
        t >>= 5;
    }
    var bits: u80 = std.mem.readInt(u80, &rnd, .big);
    i = 26;
    while (i > 10) {
        i -= 1;
        buf[i] = alpha[@intCast(bits & 31)];
        bits >>= 5;
    }
    return buf;
}

// ---------------------------------------------------------------- testes

const T = std.testing;

fn names(sb: *const Sidebar, a: std.mem.Allocator, known: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (try sb.resolve(a, known)) |e| switch (e) {
        .server => |k| try out.appendSlice(a, known[k]),
        .folder => |f| {
            try out.append(a, '[');
            for (f.servers) |k| try out.appendSlice(a, known[k]);
            try out.append(a, ']');
        },
    };
    return out.items;
}

test "pastas e ordem no formato do for-web" {
    var arena = std.heap.ArenaAllocator.init(T.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sb: Sidebar = .{};
    defer sb.deinit(T.allocator);
    const known = [_][]const u8{ "A", "B", "C", "D" };
    // sem nada gravado: ordem do Ready
    try T.expectEqualStrings("ABCD", try names(&sb, a, &known));
    // legado: só a ordem; servidor desconhecido ignorado, faltante no fim
    try sb.setOrdering(T.allocator, "{\"servers\":[\"C\",\"X\",\"A\",\"C\"]}");
    try T.expectEqualStrings("CABD", try names(&sb, a, &known));
    // pasta com B e D; D repetido em outra pasta fica só na primeira
    try sb.setFolders(T.allocator, "{\"folders\":[{\"id\":\"folder-1\",\"name\":\"Jogos\",\"servers\":[\"B\",\"D\",\"Z\"]},{\"id\":\"folder-2\",\"name\":\"x\",\"servers\":[\"D\"]},{\"nome\":1}]}");
    try T.expectEqual(@as(usize, 2), sb.folders.items.len);
    try T.expectEqualStrings("CA[BD]", try names(&sb, a, &known));
    // serverSidebar vence o legado e põe a pasta onde está o id dela
    try sb.setOrdering(T.allocator, "{\"servers\":[\"C\",\"A\"],\"serverSidebar\":[\"folder-1\",\"B\",\"D\",\"A\"]}");
    try T.expectEqualStrings("[BD]AC", try names(&sb, a, &known));
    // ida e volta do JSON
    const fj = try sb.foldersJson(a);
    const oj = try sb.orderingJson(a);
    var sb2: Sidebar = .{};
    defer sb2.deinit(T.allocator);
    try sb2.setFolders(T.allocator, fj);
    try sb2.setOrdering(T.allocator, oj);
    try T.expectEqualStrings("[BD]AC", try names(&sb2, a, &known));
    try T.expectEqualStrings("{\"servers\":[\"C\",\"A\"],\"serverSidebar\":[\"folder-1\",\"B\",\"D\",\"A\"]}", oj);
    // JSON quebrado não derruba nada
    try sb2.setFolders(T.allocator, "{{{");
    try T.expectEqual(@as(usize, 0), sb2.folders.items.len);
}

test "criar, mover, tirar e apagar pasta" {
    var arena = std.heap.ArenaAllocator.init(T.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = T.allocator;
    var sb: Sidebar = .{};
    defer sb.deinit(g);
    const known = [_][]const u8{ "A", "B", "C", "D" };
    const fi = try sb.createFolder(g, &known, "Trabalho", "B", "01AAAAAAAAAAAAAAAAAAAAAAAA");
    try T.expectEqualStrings("folder-01AAAAAAAAAAAAAAAAAAAAAAAA", sb.folders.items[fi].id);
    try T.expectEqualStrings("A[B]CD", try names(&sb, a, &known));
    try sb.addToFolder(g, &known, fi, "D");
    try T.expectEqualStrings("A[BD]C", try names(&sb, a, &known));
    // dentro da pasta: anda dentro dela
    try T.expect(try sb.move(g, &known, "D", -1));
    try T.expectEqualStrings("A[DB]C", try names(&sb, a, &known));
    try T.expect(!try sb.move(g, &known, "D", -1));
    // pasta inteira sobe
    try T.expect(try sb.move(g, &known, sb.folders.items[fi].id, -1));
    try T.expectEqualStrings("[DB]AC", try names(&sb, a, &known));
    try sb.removeFromFolder(g, &known, "D");
    try T.expectEqualStrings("[B]DAC", try names(&sb, a, &known));
    try T.expectEqual(@as(?usize, null), sb.folderOf("D"));
    try sb.deleteFolder(g, &known, fi);
    try T.expectEqualStrings("BDAC", try names(&sb, a, &known));
    const flat = try sb.flat(a, &known);
    try T.expectEqual(@as(usize, 1), flat[0]);
}

test "ulid da pasta" {
    var b: [26]u8 = undefined;
    const id = ulid(&b, 1469922850259, @splat(0));
    try T.expectEqualStrings("01ARZ3NDEK0000000000000000", id);
}
