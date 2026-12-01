//! Serviço de mídia: thread própria que, para cada pedido (tag + id de
//! arquivo do Autumn), busca no cache em disco ou baixa o *preview*,
//! decodifica no processo isolado e posta `media_ready`/`media_failed`.
//!
//! Segurança:
//! - o cliente HTTP daqui **não tem token** (o Autumn serve previews
//!   públicos; a sessão nunca vai para o host de mídia);
//! - sem redirect: o Autumn redireciona imagens animadas (GIF) para o
//!   original — isso vira "animado" (placeholder), nunca baixamos o original;
//! - limite de tamanho na resposta; tag e id validados.
const std = @import("std");
const Io = std.Io;
const api_mod = @import("../net/api.zig");
const ev = @import("../events.zig");
const Sink = @import("../net/bonfire.zig").Sink;
const Queue = @import("../util/queue.zig").Queue;
const cache_mod = @import("cache.zig");
const Decoder = @import("decoder.zig").Decoder;

const log = std.log.scoped(.midia);

/// maior preview aceito (os do Autumn ficam bem abaixo disso)
pub const max_download = 4 * 1024 * 1024;

pub const Tag = enum {
    attachments,
    avatars,
    icons,
    emojis,
    banners,
    backgrounds,

    /// Tamanho máximo do RGBA que guardamos (a UI reduz na hora de desenhar).
    pub fn maxSize(t: Tag) struct { w: u16, h: u16 } {
        return switch (t) {
            .avatars, .icons, .emojis => .{ .w = 64, .h = 64 },
            .attachments => .{ .w = 960, .h = 720 },
            .banners => .{ .w = 480, .h = 480 },
            .backgrounds => .{ .w = 1280, .h = 720 },
        };
    }
};

pub const Request = struct { tag: Tag, id: []const u8 };

/// Chave usada no cache em disco, no de memória e nos eventos.
pub fn key(buf: []u8, r: Request) ?[]const u8 {
    return cache_mod.keyFor(buf, @tagName(r.tag), r.id);
}

/// URL do preview: `{autumn}/{tag}/{id}` (sem nome de arquivo = preview).
pub fn previewUrl(buf: []u8, autumn: []const u8, r: Request) ?[]const u8 {
    if (!cache_mod.validKey(r.id)) return null;
    return std.fmt.bufPrint(buf, "{s}/{s}/{s}", .{ std.mem.trimEnd(u8, autumn, "/"), @tagName(r.tag), r.id }) catch null;
}

/// `local`: bytes de um arquivo nosso (prévia de upload), dono = o job.
const Job = struct { tag: Tag, id: [96]u8, id_len: usize, local: ?[]u8 = null };

pub const Service = struct {
    gpa: std.mem.Allocator,
    io: Io,
    sink: Sink,
    autumn: []u8,
    http: api_mod.Client,
    disk: cache_mod.DiskCache,
    decoder: Decoder = .{},
    jobs: Queue(Job),
    thread: ?std.Thread = null,

    /// `ca_file`: CA extra da instância self-hosted (o mesmo do config).
    pub fn create(gpa: std.mem.Allocator, io: Io, sink: Sink, autumn: []const u8, cache_dir: []const u8, cache_mb: u32, ca_file: ?[]const u8) !*Service {
        const self = try gpa.create(Service);
        errdefer gpa.destroy(self);
        const au = try gpa.dupe(u8, autumn);
        errdefer gpa.free(au);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .autumn = au,
            .http = api_mod.Client.init(gpa, io, au), // sem token
            .disk = cache_mod.DiskCache.init(io, cache_dir, cache_mb),
            .jobs = .init(gpa, io),
        };
        self.jobs.max = 512;
        if (ca_file) |ca| self.http.addCaFile(ca) catch |e| log.warn("ca_file na mídia: {s}", .{@errorName(e)});
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    pub fn destroy(self: *Service) void {
        self.jobs.close();
        if (self.thread) |t| t.join();
        self.decoder.deinit();
        self.jobs.deinit();
        self.http.deinit();
        self.gpa.free(self.autumn);
        self.gpa.destroy(self);
    }

    /// Enfileira (não bloqueia). Pedidos repetidos são filtrados pela UI.
    pub fn request(self: *Service, r: Request) bool {
        if (!cache_mod.validKey(r.id) or r.id.len > 96) return false;
        var j: Job = .{ .tag = r.tag, .id = undefined, .id_len = r.id.len };
        @memcpy(j.id[0..r.id.len], r.id);
        self.jobs.push(j) catch return false;
        return true;
    }

    /// Prévia de um arquivo local (upload): decodifica no helper isolado e
    /// posta media_ready com a chave "local-<id>". Fica com `data`.
    pub fn requestLocal(self: *Service, id: []const u8, data: []u8) bool {
        if (!cache_mod.validKey(id) or id.len > 96) {
            self.gpa.free(data);
            return false;
        }
        var j: Job = .{ .tag = .attachments, .id = undefined, .id_len = id.len, .local = data };
        @memcpy(j.id[0..id.len], id);
        self.jobs.push(j) catch {
            self.gpa.free(data);
            return false;
        };
        return true;
    }

    fn run(self: *Service) void {
        self.disk.evict(self.gpa); // limpeza na partida
        while (self.jobs.pop()) |j| {
            if (j.local) |data| {
                defer self.gpa.free(data);
                var kb: [128]u8 = undefined;
                const k = std.fmt.bufPrint(&kb, "local-{s}", .{j.id[0..j.id_len]}) catch continue;
                self.decodeAndPost(k, data, .{ .w = 480, .h = 320 });
            } else self.handle(.{ .tag = j.tag, .id = j.id[0..j.id_len] });
        }
        // fila fechada: libera bytes locais que sobraram
        while (self.jobs.tryPop()) |j| if (j.local) |d| self.gpa.free(d);
    }

    fn handle(self: *Service, r: Request) void {
        var kb: [128]u8 = undefined;
        const k = key(&kb, r) orelse return;
        const data = self.disk.get(self.gpa, k, max_download) orelse self.download(r, k) catch |err| {
            return self.failed(k, switch (err) {
                error.Animated => "animado",
                error.TooLarge => "grande demais",
                else => "não baixou",
            });
        };
        defer self.gpa.free(data);
        const ms = r.tag.maxSize();
        self.decodeAndPost(k, data, .{ .w = ms.w, .h = ms.h });
    }

    fn decodeAndPost(self: *Service, k: []const u8, data: []const u8, ms: struct { w: u16, h: u16 }) void {
        const img = self.decoder.decode(self.gpa, data, ms.w, ms.h) catch |err| {
            log.debug("{s}: não decodificou ({s})", .{ k, @errorName(err) });
            return self.failed(k, "imagem inválida");
        };
        defer self.gpa.free(img.rgba);
        const e = ev.Event.create(self.gpa) catch return;
        const a = e.alloc();
        e.kind = .{ .media_ready = .{
            .key = a.dupe(u8, k) catch return e.destroy(self.gpa),
            .w = img.w,
            .h = img.h,
            .rgba = a.dupe(u8, img.rgba) catch return e.destroy(self.gpa),
        } };
        self.sink.post(e);
    }

    fn download(self: *Service, r: Request, k: []const u8) ![]u8 {
        var ub: [1024]u8 = undefined;
        const url = previewUrl(&ub, self.autumn, r) orelse return error.BadUrl;
        const res = self.http.request(.GET, url, null, "") catch |e| return switch (e) {
            error.TooManyHttpRedirects => error.Animated,
            else => e,
        };
        errdefer self.gpa.free(res.body);
        const code = @backingInt(res.status);
        // 30x: o Autumn manda imagens animadas (fora avatar/ícone) para o original
        if (code >= 300 and code < 400) return error.Animated;
        if (code != 200) return error.HttpError;
        if (res.body.len > max_download) return error.TooLarge;
        self.disk.put(k, res.body);
        return res.body;
    }

    fn failed(self: *Service, k: []const u8, why: []const u8) void {
        const e = ev.Event.create(self.gpa) catch return;
        const a = e.alloc();
        e.kind = .{ .media_failed = .{
            .key = a.dupe(u8, k) catch return e.destroy(self.gpa),
            .reason = a.dupe(u8, why) catch "",
        } };
        self.sink.post(e);
    }
};

test "url do preview e chave" {
    var b: [256]u8 = undefined;
    try std.testing.expectEqualStrings("https://cdn.stoatusercontent.com/avatars/01ABC", previewUrl(&b, "https://cdn.stoatusercontent.com/", .{ .tag = .avatars, .id = "01ABC" }).?);
    try std.testing.expect(previewUrl(&b, "https://x", .{ .tag = .avatars, .id = "../../etc" }) == null);
    try std.testing.expect(previewUrl(&b, "https://x", .{ .tag = .avatars, .id = "a?b=1" }) == null);
    var kb: [128]u8 = undefined;
    try std.testing.expectEqualStrings("emojis-01XYZ", key(&kb, .{ .tag = .emojis, .id = "01XYZ" }).?);
    try std.testing.expectEqual(@as(u16, 64), Tag.avatars.maxSize().w);
}
