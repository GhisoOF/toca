//! Cliente WebSocket (RFC 6455) mínimo em cima do std.http.Client.
//!
//! O TLS (com verificação de certificado e hostname pelas CAs do sistema) é
//! o do próprio std do Zig. Toda leitura/escrita deve acontecer numa única
//! thread; para acordar essa thread use `Waker` + `poll`.
const std = @import("std");
const Io = std.Io;
const http = std.http;

pub const Opcode = enum(u4) {
    continuation = 0,
    text = 1,
    binary = 2,
    close = 8,
    ping = 9,
    pong = 10,
    _,
};

pub const Error = error{
    HandshakeFailed,
    BadAccept,
    ProtocolError,
    MessageTooLarge,
    ConnectionClosed,
    InsecureUrl,
    BadUrl,
} || std.mem.Allocator.Error;

pub const Options = struct {
    /// Tamanho máximo de uma mensagem completa (proteção contra DoS).
    max_message: usize = 16 * 1024 * 1024,
    /// Permite ws:// e http:// (somente para localhost).
    allow_plain_localhost: bool = true,
    extra_headers: []const http.Header = &.{},
};

const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

pub fn isLocalHost(host: []const u8) bool {
    return std.mem.eql(u8, host, "localhost") or std.mem.eql(u8, host, "127.0.0.1") or
        std.mem.eql(u8, host, "::1") or std.mem.eql(u8, host, "[::1]");
}

/// Converte wss:// -> https:// e ws:// -> http:// e aplica a política de segurança.
pub fn httpUrlFor(buf: []u8, url: []const u8, allow_plain_localhost: bool) Error![]const u8 {
    const uri = std.Uri.parse(url) catch return error.BadUrl;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const hn = std.Io.net.HostName.fromUri(uri, &host_buf) catch return error.BadUrl;
    const host = hn.bytes;
    const scheme = uri.scheme;
    var rest = url[scheme.len..];
    var new_scheme: []const u8 = undefined;
    if (std.mem.eql(u8, scheme, "wss") or std.mem.eql(u8, scheme, "https")) {
        new_scheme = "https";
    } else if (std.mem.eql(u8, scheme, "ws") or std.mem.eql(u8, scheme, "http")) {
        if (!(allow_plain_localhost and isLocalHost(host))) return error.InsecureUrl;
        new_scheme = "http";
    } else return error.BadUrl;
    if (new_scheme.len + rest.len > buf.len) return error.BadUrl;
    @memcpy(buf[0..new_scheme.len], new_scheme);
    @memcpy(buf[new_scheme.len..][0..rest.len], rest);
    rest = buf[0 .. new_scheme.len + rest.len];
    return rest;
}

pub const Ws = struct {
    gpa: std.mem.Allocator,
    io: Io,
    client: *http.Client,
    conn: *http.Client.Connection,
    opts: Options,
    closed: bool = false,
    /// Fragmentos acumulados da mensagem atual.
    assembling: std.ArrayList(u8) = .empty,
    assembling_op: Opcode = .text,

    pub fn connect(gpa: std.mem.Allocator, io: Io, client: *http.Client, url: []const u8, opts: Options) !Ws {
        var ubuf: [2048]u8 = undefined;
        const hurl = try httpUrlFor(&ubuf, url, opts.allow_plain_localhost);
        const uri = std.Uri.parse(hurl) catch return error.BadUrl;

        var key_raw: [16]u8 = undefined;
        io.random(&key_raw);
        var key_b64: [24]u8 = undefined;
        _ = std.base64.standard.Encoder.encode(&key_b64, &key_raw);

        var headers: [12]http.Header = undefined;
        headers[0] = .{ .name = "Upgrade", .value = "websocket" };
        headers[1] = .{ .name = "Sec-WebSocket-Version", .value = "13" };
        headers[2] = .{ .name = "Sec-WebSocket-Key", .value = &key_b64 };
        var nh: usize = 3;
        for (opts.extra_headers) |h| {
            if (nh == headers.len) break;
            headers[nh] = h;
            nh += 1;
        }

        var req = try client.request(.GET, uri, .{
            .keep_alive = false,
            .redirect_behavior = .not_allowed,
            .headers = .{ .connection = .{ .override = "Upgrade" }, .accept_encoding = .omit },
            .extra_headers = headers[0..nh],
        });
        var ok = false;
        defer if (!ok) req.deinit();
        try req.sendBodiless();
        var redirect_buf: [0]u8 = .{};
        const res = try req.receiveHead(&redirect_buf);
        if (res.head.status != .switching_protocols) return error.HandshakeFailed;

        // Confere Sec-WebSocket-Accept
        var expect_sha: [20]u8 = undefined;
        var h = std.crypto.hash.Sha1.init(.{});
        h.update(&key_b64);
        h.update(guid);
        h.final(&expect_sha);
        var expect_b64: [28]u8 = undefined;
        _ = std.base64.standard.Encoder.encode(&expect_b64, &expect_sha);
        var accept_ok = false;
        var upgrade_ok = false;
        var it = res.head.iterateHeaders();
        while (it.next()) |hd| {
            if (std.ascii.eqlIgnoreCase(hd.name, "sec-websocket-accept"))
                accept_ok = std.mem.eql(u8, std.mem.trim(u8, hd.value, " "), &expect_b64);
            if (std.ascii.eqlIgnoreCase(hd.name, "upgrade"))
                upgrade_ok = std.ascii.eqlIgnoreCase(std.mem.trim(u8, hd.value, " "), "websocket");
        }
        if (!accept_ok or !upgrade_ok) return error.BadAccept;

        const conn = req.connection.?;
        conn.closing = true; // nunca devolver ao pool para reuso HTTP
        ok = true;
        // O Request não é mais usado; a conexão é liberada em close().
        return .{ .gpa = gpa, .io = io, .client = client, .conn = conn, .opts = opts };
    }

    pub fn fd(self: *const Ws) std.posix.fd_t {
        return self.conn.stream_reader.stream.socket.handle;
    }

    /// Há bytes já recebidos (decifrados ou não) esperando leitura?
    pub fn hasBuffered(self: *Ws) bool {
        return self.conn.reader().bufferedLen() > 0 or self.conn.stream_reader.interface.bufferedLen() > 0;
    }

    pub fn deinit(self: *Ws) void {
        if (!self.closed) {
            self.sendFrame(.close, &.{}) catch {};
            self.closed = true;
        }
        self.assembling.deinit(self.gpa);
        self.conn.closing = true;
        self.client.connection_pool.release(self.conn, self.io);
    }

    pub fn sendText(self: *Ws, data: []const u8) !void {
        try self.sendFrame(.text, data);
    }
    pub fn sendBinary(self: *Ws, data: []const u8) !void {
        try self.sendFrame(.binary, data);
    }

    fn sendFrame(self: *Ws, op: Opcode, data: []const u8) !void {
        const w = self.conn.writer();
        var hdr: [14]u8 = undefined;
        var n: usize = 2;
        hdr[0] = 0x80 | @as(u8, @backingInt(op));
        if (data.len < 126) {
            hdr[1] = 0x80 | @as(u8, @intCast(data.len));
        } else if (data.len <= 0xffff) {
            hdr[1] = 0x80 | 126;
            std.mem.writeInt(u16, hdr[2..4], @intCast(data.len), .big);
            n = 4;
        } else {
            hdr[1] = 0x80 | 127;
            std.mem.writeInt(u64, hdr[2..10], data.len, .big);
            n = 10;
        }
        var mask: [4]u8 = undefined;
        self.io.random(&mask);
        @memcpy(hdr[n..][0..4], &mask);
        n += 4;
        try w.writeAll(hdr[0..n]);
        var chunk: [4096]u8 = undefined;
        var off: usize = 0;
        while (off < data.len) {
            const len = @min(chunk.len, data.len - off);
            for (0..len) |i| chunk[i] = data[off + i] ^ mask[(off + i) & 3];
            try w.writeAll(chunk[0..len]);
            off += len;
        }
        try self.conn.flush();
    }

    pub const Message = struct {
        op: Opcode,
        /// Válido até a próxima chamada de `read`.
        data: []const u8,
    };

    /// Lê a próxima mensagem completa (texto ou binária) ou um frame de
    /// controle (ping/pong, `data` vazio; o ping já foi respondido). Bloqueia
    /// só até o próximo frame — quem chama ignora o que não for dado.
    pub fn read(self: *Ws) !Message {
        const r = self.conn.reader();
        self.assembling.clearRetainingCapacity();
        var have_start = false;
        while (true) {
            const b0 = try r.takeByte();
            const b1 = try r.takeByte();
            const fin = (b0 & 0x80) != 0;
            if ((b0 & 0x70) != 0) return error.ProtocolError; // sem extensões
            const op: Opcode = @fromBackingInt(@intCast(@as(u4, @intCast(b0 & 0x0f))));
            if ((b1 & 0x80) != 0) return error.ProtocolError; // servidor não mascara
            var len: u64 = b1 & 0x7f;
            if (len == 126) {
                len = try r.takeInt(u16, .big);
            } else if (len == 127) {
                len = try r.takeInt(u64, .big);
            }
            switch (op) {
                .ping, .pong, .close => {
                    if (len > 125 or !fin) return error.ProtocolError;
                    var ctl: [125]u8 = undefined;
                    try r.readSliceAll(ctl[0..@intCast(len)]);
                    switch (op) {
                        .ping => try self.sendFrame(.pong, ctl[0..@intCast(len)]),
                        .close => {
                            if (!self.closed) self.sendFrame(.close, ctl[0..@min(len, 2)]) catch {};
                            self.closed = true;
                            return error.ConnectionClosed;
                        },
                        else => {},
                    }
                    // Fora de uma mensagem fragmentada, devolve a vez: quem
                    // chamou volta ao poll. Antes, um ping do servidor fazia o
                    // read ficar bloqueado até a próxima mensagem de dados — a
                    // voz parava de mandar pings/fila e não via o Alt+T.
                    if (!have_start) return .{ .op = op, .data = &.{} };
                    continue;
                },
                .text, .binary => {
                    if (have_start) return error.ProtocolError;
                    have_start = true;
                    self.assembling_op = op;
                },
                .continuation => if (!have_start) return error.ProtocolError,
                _ => return error.ProtocolError,
            }
            if (self.assembling.items.len + len > self.opts.max_message) return error.MessageTooLarge;
            const start = self.assembling.items.len;
            try self.assembling.resize(self.gpa, start + @as(usize, @intCast(len)));
            try r.readSliceAll(self.assembling.items[start..]);
            if (fin) {
                if (self.assembling_op == .text and !std.unicode.utf8ValidateSlice(self.assembling.items))
                    return error.ProtocolError;
                return .{ .op = self.assembling_op, .data = self.assembling.items };
            }
        }
    }
};

/// Pipe usado para acordar a thread de rede presa em poll().
pub const Waker = struct {
    fds: [2]std.c.fd_t,

    pub fn init() !Waker {
        var fds: [2]std.c.fd_t = undefined;
        if (std.c.pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true }) != 0) return error.PipeFailed;
        return .{ .fds = fds };
    }
    pub fn deinit(w: *Waker) void {
        _ = std.c.close(w.fds[0]);
        _ = std.c.close(w.fds[1]);
    }
    pub fn wake(w: *Waker) void {
        const b = [1]u8{1};
        _ = std.c.write(w.fds[1], &b, 1);
    }
    pub fn drain(w: *Waker) void {
        var buf: [64]u8 = undefined;
        while (std.c.read(w.fds[0], &buf, buf.len) > 0) {}
    }
    pub fn readFd(w: *const Waker) std.c.fd_t {
        return w.fds[0];
    }
};

/// Espera até o socket ter dados, o waker ser acionado ou o timeout passar.
/// Retorna true se o socket estiver legível.
pub fn waitReadable(sock: std.posix.fd_t, waker: ?*Waker, timeout_ms: i32) bool {
    var pfd = [2]std.posix.pollfd{
        .{ .fd = sock, .events = std.posix.POLL.IN, .revents = 0 },
        .{ .fd = if (waker) |w| w.readFd() else -1, .events = std.posix.POLL.IN, .revents = 0 },
    };
    _ = std.posix.poll(&pfd, timeout_ms) catch return false;
    if (waker) |w| if (pfd[1].revents != 0) w.drain();
    return (pfd[0].revents & (std.posix.POLL.IN | std.posix.POLL.HUP | std.posix.POLL.ERR)) != 0;
}

test "política de url" {
    var b: [256]u8 = undefined;
    try std.testing.expectEqualStrings("https://stoat.chat/events", try httpUrlFor(&b, "wss://stoat.chat/events", true));
    try std.testing.expectEqualStrings("http://localhost:9000/x", try httpUrlFor(&b, "ws://localhost:9000/x", true));
    try std.testing.expectError(error.InsecureUrl, httpUrlFor(&b, "ws://evil.example/x", true));
    try std.testing.expectError(error.InsecureUrl, httpUrlFor(&b, "ws://localhost/x", false));
    try std.testing.expectError(error.BadUrl, httpUrlFor(&b, "ftp://x/y", true));
}
