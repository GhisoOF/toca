//! Serviço de mídia: `n_workers` threads que, para cada pedido (tag + id de
//! arquivo do Autumn), buscam no cache em disco ou baixam o *preview*,
//! decodificam no processo isolado e postam `media_ready`/`media_failed`.
//! Cada thread tem o próprio cliente HTTP e o próprio helper de decodificação
//! (num canal movimentado eram dezenas de downloads em fila, um por vez).
//!
//! Segurança:
//! - o cliente HTTP daqui **não tem token** (o Autumn serve previews
//!   públicos; a sessão nunca vai para o host de mídia);
//! - sem redirect: o Autumn redireciona imagens animadas (GIF) para o
//!   original — isso vira "animado" (placeholder), nunca baixamos o original;
//! - limite de tamanho na resposta; tag e id validados.
const std = @import("std");
const i18n = @import("../i18n.zig");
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
    /// o mesmo preview de `attachments` (até 1280 px no Autumn), decodificado
    /// no tamanho grande para o visualizador (imageview.zig)
    attachments_full,

    /// Tag na URL do Autumn e no cache em disco (os bytes são os mesmos).
    pub fn wire(t: Tag) Tag {
        return if (t == .attachments_full) .attachments else t;
    }

    /// Tamanho máximo do RGBA que guardamos (a UI reduz na hora de desenhar).
    pub fn maxSize(t: Tag) struct { w: u16, h: u16 } {
        return switch (t) {
            .avatars, .icons, .emojis => .{ .w = 64, .h = 64 },
            .attachments => .{ .w = 960, .h = 720 },
            .banners => .{ .w = 480, .h = 480 },
            .backgrounds => .{ .w = 1280, .h = 720 },
            .attachments_full => .{ .w = 1280, .h = 1280 },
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
    return std.fmt.bufPrint(buf, "{s}/{s}/{s}", .{ std.mem.trimEnd(u8, autumn, "/"), @tagName(r.tag.wire()), r.id }) catch null;
}

/// threads de download+decodificação (cada uma com um helper isolado)
pub const n_workers = 4;

/// `local`: bytes de um arquivo nosso (prévia de upload), dono = o job.
const Job = struct { tag: Tag, id: [96]u8, id_len: usize, local: ?[]u8 = null };

pub const Service = struct {
    gpa: std.mem.Allocator,
    io: Io,
    sink: Sink,
    autumn: []u8,
    disk: cache_mod.DiskCache,
    /// o cache em disco é compartilhado entre as threads
    disk_lock: std.atomic.Mutex = .unlocked,
    jobs: Queue(Job),
    workers: [n_workers]Worker = undefined,
    n_started: usize = 0,

    const Worker = struct {
        svc: *Service,
        http: api_mod.Client,
        decoder: Decoder = .{},
        thread: ?std.Thread = null,
    };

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
            .disk = cache_mod.DiskCache.init(io, cache_dir, cache_mb),
            .jobs = .init(gpa, io),
        };
        self.jobs.max = 512;
        self.disk.evict(gpa); // limpeza na partida (antes das threads)
        for (&self.workers) |*w| {
            w.* = .{ .svc = self, .http = api_mod.Client.init(gpa, io, au) }; // sem token
            if (ca_file) |ca| w.http.addCaFile(ca) catch |e| log.warn("ca_file na mídia: {s}", .{@errorName(e)});
            self.n_started += 1;
            w.thread = std.Thread.spawn(.{}, run, .{w}) catch |e| {
                // desfaz só o que subiu; self/autumn ficam com os errdefer acima
                self.jobs.close();
                for (self.workers[0..self.n_started]) |*x| {
                    if (x.thread) |t| t.join();
                    x.decoder.deinit();
                    x.http.deinit();
                }
                self.jobs.deinit();
                return e;
            };
        }
        return self;
    }

    pub fn destroy(self: *Service) void {
        self.jobs.close();
        for (self.workers[0..self.n_started]) |*w| {
            if (w.thread) |t| t.join();
            w.decoder.deinit();
            w.http.deinit();
        }
        // fila fechada: libera bytes locais que sobraram
        while (self.jobs.tryPop()) |j| if (j.local) |d| self.gpa.free(d);
        self.jobs.deinit();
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

    fn run(w: *Worker) void {
        const self = w.svc;
        while (self.jobs.pop()) |j| {
            if (j.local) |data| {
                defer self.gpa.free(data);
                var kb: [128]u8 = undefined;
                const k = std.fmt.bufPrint(&kb, "local-{s}", .{j.id[0..j.id_len]}) catch continue;
                self.decodeAndPost(w, k, data, .{ .w = 480, .h = 320 });
            } else self.handle(w, .{ .tag = j.tag, .id = j.id[0..j.id_len] });
        }
    }

    fn handle(self: *Service, w: *Worker, r: Request) void {
        var kb: [128]u8 = undefined;
        const k = key(&kb, r) orelse return;
        // cache em disco pela tag da URL: o visualizador reaproveita os bytes
        var db: [128]u8 = undefined;
        const dk = key(&db, .{ .tag = r.tag.wire(), .id = r.id }) orelse return;
        const data = self.disk.get(self.gpa, dk, max_download) orelse self.download(w, r, dk) catch |err| {
            return self.failed(k, switch (err) {
                error.Animated => i18n.tr("animado"),
                error.TooLarge => i18n.tr("grande demais"),
                else => i18n.tr("não baixou"),
            });
        };
        defer self.gpa.free(data);
        const ms = r.tag.maxSize();
        self.decodeAndPost(w, k, data, .{ .w = ms.w, .h = ms.h });
    }

    fn decodeAndPost(self: *Service, w: *Worker, k: []const u8, data: []const u8, ms: struct { w: u16, h: u16 }) void {
        const img = w.decoder.decode(self.gpa, data, ms.w, ms.h) catch |err| {
            log.debug("{s}: não decodificou ({s})", .{ k, @errorName(err) });
            return self.failed(k, i18n.tr("imagem inválida"));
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

    fn download(self: *Service, w: *Worker, r: Request, k: []const u8) ![]u8 {
        var ub: [1024]u8 = undefined;
        const url = previewUrl(&ub, self.autumn, r) orelse return error.BadUrl;
        const res = w.http.request(.GET, url, null, "") catch |e| return switch (e) {
            error.TooManyHttpRedirects => error.Animated,
            else => e,
        };
        errdefer self.gpa.free(res.body);
        const code = @backingInt(res.status);
        // 30x: o Autumn manda imagens animadas (fora avatar/ícone) para o original
        if (code >= 300 and code < 400) return error.Animated;
        if (code != 200) return error.HttpError;
        if (res.body.len > max_download) return error.TooLarge;
        while (!self.disk_lock.tryLock()) std.atomic.spinLoopHint();
        defer self.disk_lock.unlock();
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
    // versão grande: mesma URL, chave própria na memória
    try std.testing.expectEqualStrings("https://x/attachments/01AB", previewUrl(&b, "https://x", .{ .tag = .attachments_full, .id = "01AB" }).?);
    try std.testing.expectEqualStrings("attachments_full-01AB", key(&kb, .{ .tag = .attachments_full, .id = "01AB" }).?);
}
