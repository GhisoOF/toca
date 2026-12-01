//! Escolha do nó de voz (LiveKit) — como o for-web, mede a latência de cada
//! `features.livekit.nodes[].public_url` e usa o mais rápido. Aqui a medida
//! é o tempo da conexão TCP (DNS + SYN/ACK), bloqueante: roda no worker.
const std = @import("std");
const Io = std.Io;
const model = @import("../net/model.zig");

const log = std.log.scoped(.voz);

pub const HostPort = struct { host: []const u8, port: u16 };

/// "wss://hel1.voice.stoat.chat:7881/x" → host + porta (padrão pelo esquema).
pub fn hostPort(url: []const u8) ?HostPort {
    const uri = std.Uri.parse(url) catch return null;
    const host = switch (uri.host orelse return null) {
        .raw, .percent_encoded => |h| h,
    };
    if (host.len == 0) return null;
    const secure = std.mem.eql(u8, uri.scheme, "wss") or std.mem.eql(u8, uri.scheme, "https");
    const plain = std.mem.eql(u8, uri.scheme, "ws") or std.mem.eql(u8, uri.scheme, "http");
    if (!secure and !plain) return null;
    return .{ .host = host, .port = uri.port orelse if (secure) 443 else 80 };
}

/// Tempo (ms) de uma conexão TCP com o nó, ou null se falhar em 3 s.
fn measure(io: Io, url: []const u8) ?i64 {
    const hp = hostPort(url) orelse return null;
    const hn = Io.net.HostName.init(hp.host) catch return null;
    const t0 = Io.Clock.awake.now(io).toMilliseconds();
    const stream = hn.connect(io, hp.port, .{
        .mode = .stream,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(3), .clock = .awake } },
    }) catch return null;
    stream.close(io);
    return Io.Clock.awake.now(io).toMilliseconds() - t0;
}

/// Nome do nó mais rápido (com um nó só, nem mede). null = sem nós.
pub fn pickFastest(io: Io, nodes: []const model.VoiceNode) ?[]const u8 {
    if (nodes.len == 0) return null;
    if (nodes.len == 1) return nodes[0].name;
    var best: ?usize = null;
    var best_ms: i64 = std.math.maxInt(i64);
    for (nodes, 0..) |n, i| {
        const ms = measure(io, n.public_url) orelse {
            log.debug("nó {s}: sem resposta", .{n.name});
            continue;
        };
        log.debug("nó {s}: {d} ms", .{ n.name, ms });
        if (ms < best_ms) {
            best_ms = ms;
            best = i;
        }
    }
    return nodes[best orelse 0].name;
}

test "host e porta do nó" {
    const a = hostPort("wss://hel1.voice.stoat.chat").?;
    try std.testing.expectEqualStrings("hel1.voice.stoat.chat", a.host);
    try std.testing.expectEqual(@as(u16, 443), a.port);
    const b = hostPort("ws://127.0.0.1:7880").?;
    try std.testing.expectEqual(@as(u16, 7880), b.port);
    try std.testing.expect(hostPort("ftp://x") == null);
    try std.testing.expect(hostPort("") == null);
}

test "um nó só não mede" {
    const nodes = [_]model.VoiceNode{.{ .name = "hel1", .public_url = "wss://nao.existe.invalid" }};
    try std.testing.expectEqualStrings("hel1", pickFastest(std.testing.io, &nodes).?);
    try std.testing.expect(pickFastest(std.testing.io, &.{}) == null);
}
