//! Emite as mensagens de sinalização em hex (uma por linha) para o
//! tests/proto_check.py conferir com as classes geradas dos .proto do LiveKit.
//! Com um argumento (hex de um ICEServer), imprime as strings de ICE.
const std = @import("std");
const toca = @import("toca");
const msg = toca.voice.msg;

fn hex(label: []const u8, b: []const u8) void {
    std.debug.print("{s} ", .{label});
    for (b) |x| std.debug.print("{x:0>2}", .{x});
    std.debug.print("\n", .{});
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len > 1) {
        const raw = try a.alloc(u8, args[1].len / 2);
        _ = try std.fmt.hexToBytes(raw, args[1]);
        var out: std.ArrayList([:0]const u8) = .empty;
        try toca.voice.parseIce(a, raw, &out);
        for (out.items) |s| std.debug.print("ICE {s}\n", .{s});
        return;
    }
    hex("offer", try msg.sdp(a, 1, "offer", "v=0\r\n", 0));
    hex("answer", try msg.sdp(a, 2, "answer", "v=0\r\n", 7));
    hex("trickle", try msg.trickle(a, "candidate:1 1 UDP 1 127.0.0.1 5000 typ host", "0", 1));
    hex("addtrack", try msg.addTrack(a, "toca-mic-abc", true));
    hex("mute", try msg.mute(a, "TR_x", false));
    const sids = [_][]const u8{ "TR_a", "TR_b" };
    hex("sub", try msg.subscribe(a, &sids));
    hex("leave", try msg.leave(a));
    const p = try msg.ping(a, 1700000000000);
    hex("ping", p[0]);
    hex("pingreq", p[1]);
}
