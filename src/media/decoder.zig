//! Lado do app que conversa com o `toca --decode-helper`.
//!
//! Mantém um helper vivo, manda os bytes, valida a resposta (dimensões
//! dentro do pedido, tamanho exato) e mata/recria o helper em qualquer
//! anomalia (morte, timeout, protocolo). Se ele morrer 3 vezes em 1 minuto,
//! para de tentar por um tempo — uma imagem maliciosa não vira loop.
//! Bloqueante: use só numa thread de mídia, nunca na thread da UI.
const std = @import("std");
const linux = std.os.linux;
const c = @import("c");
const helper = @import("helper.zig");
const sys = @import("../util/sys.zig");

const log = std.log.scoped(.midia);

pub const Image = struct {
    w: u16,
    h: u16,
    rgba: []u8,
};

pub const Error = error{
    HelperUnavailable,
    HelperDied,
    Timeout,
    UnknownFormat,
    TooLarge,
    DecodeFailed,
    OutOfMemory,
};

pub const Decoder = struct {
    pid: i32 = -1,
    to: i32 = -1,
    from: i32 = -1,
    /// executável do helper (o próprio toca)
    exe: [:0]const u8 = "/proc/self/exe",
    /// tempo máximo de um pedido inteiro
    timeout_ms: i64 = 10_000,
    deaths: [3]i64 = .{ -1_000_000, -1_000_000, -1_000_000 },
    death_i: usize = 0,
    /// testes: cria o helper com fork em vez de exec
    spawn_fn: ?*const fn (*Decoder) anyerror!void = null,
    /// argumento que escolhe o helper (imagens ou vídeo)
    helper_arg: [*:0]const u8 = "--decode-helper",

    pub fn deinit(self: *Decoder) void {
        self.stop();
    }

    /// Fecha o stdin do helper (ele sai sozinho) e recolhe o processo.
    pub fn stop(self: *Decoder) void {
        if (self.pid < 0) return;
        if (self.to >= 0) _ = linux.close(self.to);
        if (self.from >= 0) _ = linux.close(self.from);
        _ = linux.kill(self.pid, .KILL);
        var st: i32 = 0;
        _ = linux.waitpid(self.pid, &st, 0);
        self.pid = -1;
        self.to = -1;
        self.from = -1;
    }

    pub fn died(self: *Decoder) void {
        self.stop();
        self.deaths[self.death_i] = sys.monoMs();
        self.death_i = (self.death_i + 1) % self.deaths.len;
        // nos testes a morte é provocada de propósito: aviso no stderr só confundiria o `zig build test`
        if (!@import("builtin").is_test) log.warn("o helper {s} morreu; será recriado", .{std.mem.span(self.helper_arg)});
    }

    fn rateLimited(self: *const Decoder) bool {
        const now = sys.monoMs();
        for (self.deaths) |d| if (now - d > 60_000) return false;
        return true;
    }

    pub fn ensure(self: *Decoder) !void {
        if (self.pid >= 0) return;
        if (self.rateLimited()) return error.HelperUnavailable;
        ignoreSigpipe();
        if (self.spawn_fn) |f| return f(self);
        try self.spawnExec();
    }

    /// posix_spawn com argv direto e ambiente vazio; stderr → /dev/null.
    fn spawnExec(self: *Decoder) !void {
        var p_in: [2]i32 = undefined; // pai escreve em [1], helper lê [0]
        var p_out: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&p_in, .{ .CLOEXEC = true })) != .SUCCESS) return error.HelperUnavailable;
        errdefer closePair(p_in);
        if (linux.errno(linux.pipe2(&p_out, .{ .CLOEXEC = true })) != .SUCCESS) return error.HelperUnavailable;
        errdefer closePair(p_out);
        var fa: c.posix_spawn_file_actions_t = undefined;
        if (c.posix_spawn_file_actions_init(&fa) != 0) return error.HelperUnavailable;
        defer _ = c.posix_spawn_file_actions_destroy(&fa);
        _ = c.posix_spawn_file_actions_adddup2(&fa, p_in[0], 0);
        _ = c.posix_spawn_file_actions_adddup2(&fa, p_out[1], 1);
        _ = c.posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", c.O_WRONLY, 0);
        const argv = [_:null]?[*:0]const u8{ "toca", self.helper_arg, null };
        const envp = [_:null]?[*:0]const u8{null};
        var pid: c.pid_t = 0;
        if (c.posix_spawn(&pid, self.exe.ptr, &fa, null, @ptrCast(@constCast(&argv)), @ptrCast(@constCast(&envp))) != 0)
            return error.HelperUnavailable;
        _ = linux.close(p_in[0]);
        _ = linux.close(p_out[1]);
        self.pid = pid;
        self.to = p_in[1];
        self.from = p_out[0];
    }

    /// Decodifica `data` (até max_w×max_h). RGBA alocado em `gpa`.
    pub fn decode(self: *Decoder, gpa: std.mem.Allocator, data: []const u8, max_w: u16, max_h: u16) Error!Image {
        if (data.len > helper.max_input) return error.TooLarge;
        self.ensure() catch return error.HelperUnavailable;
        const deadline = sys.monoMs() + self.timeout_ms;
        var hb: [12]u8 = undefined;
        helper.encodeRequest(&hb, .{ .max_w = max_w, .max_h = max_h, .len = @intCast(data.len) });
        self.send(&hb, deadline) catch |e| return self.fail(e);
        self.send(data, deadline) catch |e| return self.fail(e);
        var rb: [8]u8 = undefined;
        self.recv(&rb, deadline) catch |e| return self.fail(e);
        const rep = helper.decodeReply(&rb) catch return self.fail(error.HelperDied);
        switch (rep.status) {
            .ok => {},
            .unknown_format => return error.UnknownFormat,
            .too_large => return error.TooLarge,
            .decode_failed => return error.DecodeFailed,
            .no_memory => return error.OutOfMemory,
        }
        // nunca confiar no helper: dimensões dentro do pedido
        if (rep.w == 0 or rep.h == 0 or rep.w > max_w or rep.h > max_h) return self.fail(error.HelperDied);
        const px = gpa.alloc(u8, @as(usize, rep.w) * rep.h * 4) catch {
            self.died(); // resposta ficaria pela metade no pipe
            return error.OutOfMemory;
        };
        self.recv(px, deadline) catch |e| {
            gpa.free(px);
            return self.fail(e);
        };
        return .{ .w = rep.w, .h = rep.h, .rgba = px };
    }

    pub fn fail(self: *Decoder, e: anyerror) Error {
        self.died();
        return if (e == error.Timeout) error.Timeout else error.HelperDied;
    }

    fn waitFd(fd: i32, events: i16, deadline: i64) !void {
        while (true) {
            const left = deadline - sys.monoMs();
            if (left <= 0) return error.Timeout;
            var pfd = [_]linux.pollfd{.{ .fd = fd, .events = events, .revents = 0 }};
            const rc = linux.poll(&pfd, 1, @intCast(@min(left, 1000)));
            switch (linux.errno(rc)) {
                .SUCCESS => if (rc > 0) {
                    if (pfd[0].revents & events != 0) return;
                    return error.HelperDied; // HUP/ERR sem dados
                },
                .INTR => {},
                else => return error.HelperDied,
            }
        }
    }

    pub fn send(self: *Decoder, buf: []const u8, deadline: i64) !void {
        var off: usize = 0;
        while (off < buf.len) {
            try waitFd(self.to, linux.POLL.OUT, deadline);
            const rc = linux.write(self.to, buf[off..].ptr, @min(buf.len - off, 64 * 1024));
            switch (linux.errno(rc)) {
                .SUCCESS => off += rc,
                .INTR, .AGAIN => {},
                else => return error.HelperDied,
            }
        }
    }

    pub fn recv(self: *Decoder, buf: []u8, deadline: i64) !void {
        var off: usize = 0;
        while (off < buf.len) {
            try waitFd(self.from, linux.POLL.IN, deadline);
            const rc = linux.read(self.from, buf[off..].ptr, buf.len - off);
            switch (linux.errno(rc)) {
                .SUCCESS => {
                    if (rc == 0) return error.HelperDied;
                    off += rc;
                },
                .INTR, .AGAIN => {},
                else => return error.HelperDied,
            }
        }
    }
};

fn closePair(p: [2]i32) void {
    _ = linux.close(p[0]);
    _ = linux.close(p[1]);
}

var sigpipe_done = std.atomic.Value(bool).init(false);

/// Escrever num pipe cujo leitor morreu gera SIGPIPE, que mataria o toca.
fn ignoreSigpipe() void {
    if (sigpipe_done.swap(true, .acq_rel)) return;
    const act: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(.PIPE, &act, null);
}

// ------------------------------------------------------------------ testes

const sandbox = @import("sandbox.zig");

/// Helper de teste: fork + sandbox + serve, no próprio binário de testes.
fn forkHelper(self: *Decoder) anyerror!void {
    var p_in: [2]i32 = undefined;
    var p_out: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&p_in, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&p_out, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    const pid = linux.fork();
    if (pid == 0) {
        _ = linux.dup2(p_in[0], 0);
        _ = linux.dup2(p_out[1], 1);
        sandbox.enter(.{}) catch linux.exit_group(70);
        helper.serve(0, 1);
        linux.exit_group(0);
    }
    _ = linux.close(p_in[0]);
    _ = linux.close(p_out[1]);
    self.pid = @intCast(pid);
    self.to = p_in[1];
    self.from = p_out[0];
}

/// "Helper" que morre na hora (simula um crash/seccomp).
fn forkSuicidal(self: *Decoder) anyerror!void {
    var p_in: [2]i32 = undefined;
    var p_out: [2]i32 = undefined;
    _ = linux.pipe2(&p_in, .{ .CLOEXEC = true });
    _ = linux.pipe2(&p_out, .{ .CLOEXEC = true });
    const pid = linux.fork();
    if (pid == 0) linux.exit_group(9);
    _ = linux.close(p_in[0]);
    _ = linux.close(p_out[1]);
    self.pid = @intCast(pid);
    self.to = p_in[1];
    self.from = p_out[0];
}

test "helper isolado decodifica de ponta a ponta" {
    if (!sandbox.supported) return error.SkipZigTest;
    var d: Decoder = .{ .spawn_fn = forkHelper };
    defer d.deinit();
    const img = try d.decode(std.testing.allocator, @embedFile("testdata/64x48.webp"), 32, 32);
    defer std.testing.allocator.free(img.rgba);
    try std.testing.expectEqual(@as(u16, 32), img.w);
    try std.testing.expectEqual(@as(u16, 24), img.h);
    // o mesmo helper atende vários pedidos, inclusive com erro no meio
    try std.testing.expectError(error.UnknownFormat, d.decode(std.testing.allocator, "isto não é imagem", 8, 8));
    const png = try d.decode(std.testing.allocator, @embedFile("testdata/4x3.png"), 64, 64);
    defer std.testing.allocator.free(png.rgba);
    try std.testing.expectEqual(@as(u16, 4), png.w);
}

test "helper que morre: erro, recriação e limite de mortes" {
    if (!sandbox.supported) return error.SkipZigTest;
    var d: Decoder = .{ .spawn_fn = forkSuicidal };
    defer d.deinit();
    for (0..3) |_| try std.testing.expectError(error.HelperDied, d.decode(std.testing.allocator, @embedFile("testdata/4x3.webp"), 8, 8));
    // 3 mortes em 1 minuto: nem tenta mais
    try std.testing.expectError(error.HelperUnavailable, d.decode(std.testing.allocator, @embedFile("testdata/4x3.webp"), 8, 8));
}
