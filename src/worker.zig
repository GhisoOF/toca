//! Thread de trabalho HTTP: executa chamadas REST em ordem e devolve
//! resultados como eventos para a thread principal.
const std = @import("std");
const Io = std.Io;
const api_mod = @import("net/api.zig");
const model = @import("net/model.zig");
const ev = @import("events.zig");
const Queue = @import("util/queue.zig").Queue;
const Sink = @import("net/bonfire.zig").Sink;

pub const Job = struct {
    arena: std.heap.ArenaAllocator,
    kind: Kind,

    pub const Kind = union(enum) {
        root_config: void,
        login: struct { email: []const u8, password: []u8 },
        login_mfa: struct { ticket: []const u8, code: []u8, recovery: bool },
        logout: void,
        history: struct { channel: []const u8, before: ?[]const u8 },
        members: []const u8,
        /// `file`: caminho a ler; `data`+`filename`: bytes já em memória (colados/confirmados)
        send: struct { channel: []const u8, content: []const u8, nonce: []const u8, reply: ?api_mod.Client.Reply, file: ?[]const u8, data: ?[]const u8 = null, filename: ?[]const u8 = null },
        /// lê uma imagem da área de transferência (wl-paste no Wayland, xclip no X11)
        clipboard_image: struct { wayland: bool },
        member: struct { server: []const u8, user: []const u8 },
        profile: []const u8,
        edit: struct { channel: []const u8, id: []const u8, content: []const u8 },
        delete: struct { channel: []const u8, id: []const u8 },
        react: struct { channel: []const u8, id: []const u8, emoji: []const u8, add: bool },
        ack: struct { channel: []const u8, id: []const u8 },
        status: struct { presence: []const u8, text: ?[]const u8 },
        open_dm: []const u8,
        join_call: struct { channel: []const u8, nodes: []const model.VoiceNode },
        set_token: ?[]u8,
        set_autumn: []const u8,
    };

    pub fn alloc(j: *Job) std.mem.Allocator {
        return j.arena.allocator();
    }
};

pub const Worker = struct {
    gpa: std.mem.Allocator,
    io: Io,
    sink: Sink,
    api: api_mod.Client,
    jobs: Queue(*Job),
    thread: ?std.Thread = null,
    autumn: []u8 = &.{},
    token_store: []u8 = &.{},
    friendly_name: []const u8 = "toca (Linux)",

    pub fn init(self: *Worker, gpa: std.mem.Allocator, io: Io, base: []const u8, sink: Sink) void {
        self.* = .{
            .gpa = gpa,
            .io = io,
            .sink = sink,
            .api = api_mod.Client.init(gpa, io, base),
            .jobs = .init(gpa, io),
        };
    }

    pub fn start(self: *Worker) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    pub fn shutdown(self: *Worker) void {
        self.jobs.close();
        if (self.thread) |t| t.join();
        while (self.jobs.tryPop()) |j| self.freeJob(j);
        self.jobs.deinit();
        self.api.deinit();
        self.wipeToken();
        self.gpa.free(self.autumn);
    }

    fn wipeToken(self: *Worker) void {
        if (self.token_store.len > 0) {
            std.crypto.secureZero(u8, self.token_store);
            self.gpa.free(self.token_store);
        }
        self.token_store = &.{};
        self.api.token = null;
    }

    pub fn newJob(self: *Worker) !*Job {
        const j = try self.gpa.create(Job);
        j.* = .{ .arena = .init(self.gpa), .kind = .{ .root_config = {} } };
        return j;
    }

    pub fn submit(self: *Worker, j: *Job) void {
        self.jobs.push(j) catch self.freeJob(j);
    }

    fn freeJob(self: *Worker, j: *Job) void {
        // segredos (senha/código) são apagados da memória antes de liberar
        switch (j.kind) {
            .login => |l| std.crypto.secureZero(u8, l.password),
            .login_mfa => |l| std.crypto.secureZero(u8, l.code),
            .set_token => |t| if (t) |s| std.crypto.secureZero(u8, s),
            else => {},
        }
        j.arena.deinit();
        self.gpa.destroy(j);
    }

    fn run(self: *Worker) void {
        while (self.jobs.pop()) |j| {
            self.exec(j) catch |err| {
                self.notice(@errorName(err), api_mod.Client.lastError(), true);
            };
            self.freeJob(j);
        }
    }

    fn notice(self: *Worker, what: []const u8, detail: []const u8, err: bool) void {
        const e = ev.Event.create(self.gpa) catch return;
        const txt = if (detail.len > 0)
            std.fmt.allocPrint(e.alloc(), "{s}: {s}", .{ what, detail }) catch what
        else
            e.alloc().dupe(u8, what) catch what;
        e.kind = .{ .notice = .{ .text = txt, .err = err } };
        self.sink.post(e);
    }

    /// Obs.: o evento sobrevive ao job — tudo que vier do arena do job
    /// precisa ser copiado para o arena do evento (`a`).
    fn exec(self: *Worker, j: *Job) !void {
        const e = try ev.Event.create(self.gpa);
        var posted = false;
        defer if (!posted) e.destroy(self.gpa);
        const a = e.alloc();
        const api = &self.api;
        switch (j.kind) {
            .set_token => |t| {
                self.wipeToken();
                if (t) |tok| {
                    self.token_store = try self.gpa.dupe(u8, tok);
                    api.token = self.token_store;
                }
                return;
            },
            .set_autumn => |u| {
                self.gpa.free(self.autumn);
                self.autumn = try self.gpa.dupe(u8, u);
                return;
            },
            .root_config => e.kind = .{ .root_config = try api.rootConfig(a) },
            .login => |l| {
                const r = api.login(a, l.email, l.password, self.friendly_name) catch |err| {
                    e.kind = .{ .login_failed = try failText(a, err) };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = try loginResult(a, r);
            },
            .login_mfa => |l| {
                const r = api.loginMfa(a, l.ticket, l.code, l.recovery, self.friendly_name) catch |err| {
                    e.kind = .{ .login_failed = try failText(a, err) };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = try loginResult(a, r);
            },
            .logout => {
                api.logout(a) catch {};
                self.wipeToken();
                return;
            },
            .history => |h| e.kind = .{ .history = .{
                .channel = try a.dupe(u8, h.channel),
                .before = if (h.before) |b| try a.dupe(u8, b) else null,
                .data = try api.fetchMessages(a, h.channel, h.before, 50),
            } },
            .members => |s| e.kind = .{ .members = .{ .server = try a.dupe(u8, s), .data = try api.fetchMembers(a, s) } },
            .send => |s| {
                var attach: [1][]const u8 = undefined;
                var na: usize = 0;
                if (s.data) |bytes| {
                    if (self.autumn.len == 0) return error.UploadUnavailable;
                    var prog: UploadProgress = .{ .worker = self, .nonce = s.nonce };
                    api.progress = .{ .ctx = &prog, .f = UploadProgress.cb };
                    defer api.progress = null;
                    attach[0] = api.upload(a, self.autumn, s.filename orelse "arquivo", bytes) catch |err| {
                        e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                        posted = true;
                        self.sink.post(e);
                        return;
                    };
                    na = 1;
                } else if (s.file) |path| {
                    if (self.autumn.len == 0) return error.UploadUnavailable;
                    const data = Io.Dir.cwd().readFileAlloc(self.io, path, a, .limited(20 * 1024 * 1024)) catch |err| {
                        e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                        posted = true;
                        self.sink.post(e);
                        return;
                    };
                    attach[0] = try api.upload(a, self.autumn, std.fs.path.basename(path), data);
                    na = 1;
                }
                const replies: []const api_mod.Client.Reply = if (s.reply) |r| &.{r} else &.{};
                const m = api.sendMessage(a, s.channel, s.content, s.nonce, replies, attach[0..na]) catch |err| {
                    e.kind = .{ .send_failed = .{ .channel = try a.dupe(u8, s.channel), .nonce = try a.dupe(u8, s.nonce), .reason = try failText(a, err) } };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = .{ .sent = .{ .nonce = try a.dupe(u8, s.nonce), .message = try model.flattenMessage(a, m) } };
            },
            .edit => |x| {
                try api.editMessage(a, x.channel, x.id, x.content);
                return;
            },
            .delete => |x| {
                try api.deleteMessage(a, x.channel, x.id);
                return;
            },
            .react => |x| {
                try api.react(a, x.channel, x.id, x.emoji, x.add);
                return;
            },
            .ack => |x| {
                api.ack(a, x.channel, x.id) catch {};
                return;
            },
            .status => |x| {
                try api.setStatus(a, x.presence, x.text);
                return;
            },
            .open_dm => |u| e.kind = .{ .dm_opened = try api.openDm(a, u) },
            .member => |x| {
                const m: ?model.Member = api.fetchMember(a, x.server, x.user) catch null;
                e.kind = .{ .member_fetched = .{ .server = try a.dupe(u8, x.server), .user = try a.dupe(u8, x.user), .member = if (m) |mm| try @import("util/deep.zig").clone(a, model.Member, mm) else null } };
            },
            .profile => |uid| {
                const p = api.fetchProfile(a, uid) catch |err| {
                    self.notice("perfil", @errorName(err), true);
                    return;
                };
                const bio = if (p.content) |c2| try a.dupe(u8, c2[0..@min(c2.len, 4000)]) else null;
                e.kind = .{ .profile = .{ .user = try a.dupe(u8, uid), .bio = bio } };
            },
            .clipboard_image => |x| {
                const data = clipboardImage(self.gpa, x.wayland) catch |err| {
                    self.notice(switch (err) {
                        error.NoImage => "a área de transferência não tem imagem",
                        error.SpawnFailed => if (x.wayland) "precisa do wl-paste (gui-apps/wl-clipboard)" else "precisa do xclip (x11-misc/xclip)",
                        error.TooLarge => "imagem da área de transferência grande demais (máx. 20 MB)",
                        else => "não consegui ler a área de transferência",
                    }, "", true);
                    return;
                };
                defer self.gpa.free(data);
                e.kind = .{ .clipboard_image = .{ .data = try a.dupe(u8, data), .name = try a.dupe(u8, "colado.png") } };
            },
            .join_call => |x| {
                const node = @import("voice/nodes.zig").pickFastest(self.io, x.nodes);
                const tok = api.joinCall(a, x.channel, node) catch |err| {
                    // evento próprio: a UI precisa limpar o canal "conectando…"
                    const reason = if (api_mod.voiceErrorText(api_mod.Client.lastError())) |t| try a.dupe(u8, t) else try failText(a, err);
                    e.kind = .{ .voice_failed = .{ .channel = try a.dupe(u8, x.channel), .reason = reason } };
                    posted = true;
                    self.sink.post(e);
                    return;
                };
                e.kind = .{ .voice_token = .{ .channel = try a.dupe(u8, x.channel), .token = tok } };
            },
        }
        posted = true;
        self.sink.post(e);
    }
};

/// Progresso do upload → evento (no máximo a cada 5%).
const UploadProgress = struct {
    worker: *Worker,
    nonce: []const u8,
    last_pct: u32 = 0,
    fn cb(ctx: *anyopaque, sent: usize, total: usize) void {
        const self: *UploadProgress = @ptrCast(@alignCast(ctx));
        if (total == 0) return;
        const pct: u32 = @intCast(sent * 100 / total);
        if (pct < self.last_pct + 5 and sent < total) return;
        self.last_pct = pct;
        const e = ev.Event.create(self.worker.gpa) catch return;
        e.kind = .{ .upload_progress = .{ .nonce = e.alloc().dupe(u8, self.nonce) catch return e.destroy(self.worker.gpa), .sent = sent, .total = total } };
        self.worker.sink.post(e);
    }
};

pub const max_clipboard = 20 * 1024 * 1024;

/// PNG da área de transferência via argv direto (sem shell), com limite.
fn clipboardImage(gpa: std.mem.Allocator, wayland: bool) ![]u8 {
    const sys = @import("util/sys.zig");
    const types = if (wayland)
        sys.captureOutput(gpa, &.{ "wl-paste", "--list-types" }, 64 * 1024, 3000)
    else
        sys.captureOutput(gpa, &.{ "xclip", "-selection", "clipboard", "-t", "TARGETS", "-o" }, 64 * 1024, 3000);
    const t = types catch |e| return if (e == error.CommandFailed) error.NoImage else e;
    defer gpa.free(t);
    if (std.mem.find(u8, t, "image/png") == null) return error.NoImage;
    const data = if (wayland)
        try sys.captureOutput(gpa, &.{ "wl-paste", "--no-newline", "--type", "image/png" }, max_clipboard, 5000)
    else
        try sys.captureOutput(gpa, &.{ "xclip", "-selection", "clipboard", "-t", "image/png", "-o" }, max_clipboard, 5000);
    if (data.len < 8 or !std.mem.eql(u8, data[0..8], "\x89PNG\r\n\x1a\n")) {
        gpa.free(data);
        return error.NoImage;
    }
    return data;
}

fn failText(a: std.mem.Allocator, err: anyerror) ![]const u8 {
    const detail = api_mod.Client.lastError();
    return switch (err) {
        error.Unauthorized => a.dupe(u8, "e-mail ou senha incorretos"),
        error.RateLimited => a.dupe(u8, "muitas tentativas — espere um pouco"),
        else => if (detail.len > 0)
            std.fmt.allocPrint(a, "{s} ({s})", .{ detail, @errorName(err) })
        else
            a.dupe(u8, @errorName(err)),
    };
}

fn loginResult(a: std.mem.Allocator, r: model.LoginResponse) !ev.Kind {
    if (std.mem.eql(u8, r.result, "Success")) {
        return .{ .login_ok = .{
            ._id = r._id orelse "",
            .user_id = r.user_id orelse return .{ .login_failed = try a.dupe(u8, "resposta inválida") },
            .token = r.token orelse return .{ .login_failed = try a.dupe(u8, "resposta inválida") },
            .name = r.name orelse "",
        } };
    }
    if (std.mem.eql(u8, r.result, "MFA")) {
        return .{ .login_mfa = .{ .ticket = r.ticket orelse "", .methods = r.allowed_methods orelse &.{} } };
    }
    if (std.mem.eql(u8, r.result, "Disabled")) return .{ .login_failed = try a.dupe(u8, "conta desativada") };
    return .{ .login_failed = try a.dupe(u8, r.result) };
}
