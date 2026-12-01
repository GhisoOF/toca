//! Empacotamento RTP/RTCP do áudio do microfone, feito à mão.
//!
//! O packetizer Opus da libdatachannel não escreve a extensão
//! `urn:ietf:params:rtp-hdrext:ssrc-audio-level` (RFC 6464). Sem ela o
//! LiveKit não calcula o nível do nosso áudio: ninguém te vê "falando" e o
//! `--voice-check` não consegue provar que o servidor recebe o áudio. Por
//! isso a trilha é criada a partir de uma descrição SDP nossa (com o extmap)
//! e os pacotes RTP/SR são montados aqui e enviados crus — a libdatachannel
//! só cifra (SRTP) e transmite.
const std = @import("std");

pub const payload_type: u8 = 111;
pub const clock_rate: u32 = 48000;
/// id do extmap que oferecemos (o answer do servidor tem que ecoar o mesmo)
pub const audio_level_ext_id: u4 = 1;
pub const audio_level_uri = "urn:ietf:params:rtp-hdrext:ssrc-audio-level";

/// RMS linear (0..1) → nível em -dBov (0 = máximo, 127 = silêncio), RFC 6464.
pub fn audioLevel(rms: f32) u7 {
    if (!(rms > 0)) return 127;
    const db = -20.0 * std.math.log10(rms);
    return @intFromFloat(std.math.clamp(@round(db), 0, 127));
}

pub const Packet = struct {
    seq: u16,
    ts: u32,
    ssrc: u32,
    marker: bool = false,
    level: u7 = 127,
    voice: bool = false,
    /// id negociado da extensão de nível (1..14); 0 = servidor recusou, sem extensão
    ext_id: u8 = audio_level_ext_id,
};

pub const max_header_len = 12 + 8; // cabeçalho fixo + extensão one-byte (4 + 1 + 1 + 2 de padding)

/// Escreve cabeçalho RTP (+ extensão de nível, se negociada) + payload em `buf`.
pub fn writeRtp(buf: []u8, p: Packet, payload: []const u8) ![]u8 {
    const has_ext = p.ext_id >= 1 and p.ext_id <= 14;
    const hlen: usize = if (has_ext) max_header_len else 12;
    const total = hlen + payload.len;
    if (buf.len < total) return error.NoSpaceLeft;
    buf[0] = 0x80 | (if (has_ext) @as(u8, 0x10) else 0); // V=2, X=tem extensão
    buf[1] = (if (p.marker) @as(u8, 0x80) else 0) | payload_type;
    std.mem.writeInt(u16, buf[2..4], p.seq, .big);
    std.mem.writeInt(u32, buf[4..8], p.ts, .big);
    std.mem.writeInt(u32, buf[8..12], p.ssrc, .big);
    if (has_ext) {
        // RFC 8285, forma one-byte: 0xBEDE + tamanho em palavras de 32 bits
        std.mem.writeInt(u16, buf[12..14], 0xBEDE, .big);
        std.mem.writeInt(u16, buf[14..16], 1, .big);
        buf[16] = p.ext_id << 4; // L=0 → 1 byte de dado
        buf[17] = (if (p.voice) @as(u8, 0x80) else 0) | p.level;
        buf[18] = 0;
        buf[19] = 0;
    }
    @memcpy(buf[hlen..total], payload);
    return buf[0..total];
}

pub const sr_len = 28;

/// RTCP Sender Report (sem blocos de recepção). `ntp` = segundos desde 1900 em 32.32.
pub fn writeSr(buf: *[sr_len]u8, ssrc: u32, ntp: u64, rtp_ts: u32, packets: u32, octets: u32) []u8 {
    buf[0] = 0x80; // V=2, RC=0
    buf[1] = 200; // SR
    std.mem.writeInt(u16, buf[2..4], sr_len / 4 - 1, .big);
    std.mem.writeInt(u32, buf[4..8], ssrc, .big);
    std.mem.writeInt(u64, buf[8..16], ntp, .big);
    std.mem.writeInt(u32, buf[16..20], rtp_ts, .big);
    std.mem.writeInt(u32, buf[20..24], packets, .big);
    std.mem.writeInt(u32, buf[24..28], octets, .big);
    return buf;
}

/// Converte tempo Unix (ns) para NTP 32.32.
pub fn ntpFromUnixNs(ns: i128) u64 {
    const unix_to_ntp: u64 = 2_208_988_800;
    const secs: u64 = @intCast(@divFloor(ns, std.time.ns_per_s));
    const frac_ns: u64 = @intCast(@mod(ns, std.time.ns_per_s));
    const frac: u64 = (frac_ns << 32) / std.time.ns_per_s;
    return ((secs + unix_to_ntp) << 32) | frac;
}

/// Descrição SDP da trilha do microfone para `rtcAddTrack` (m-line sem "m=").
/// `cid` vira o id da trilha no msid — é por ele que o LiveKit casa a trilha
/// com o `add_track`.
pub fn micSdp(buf: []u8, ssrc: u32, cid: []const u8, mid: []const u8) ![:0]u8 {
    return std.fmt.bufPrintSentinel(buf,
        \\audio 9 UDP/TLS/RTP/SAVPF {[pt]d}
        \\a=mid:{[mid]s}
        \\a=sendonly
        \\a=rtcp-mux
        \\a=rtpmap:{[pt]d} opus/48000/2
        \\a=fmtp:{[pt]d} minptime=10;useinbandfec=1
        \\a=extmap:{[ext]d} {[uri]s}
        \\a=msid:toca-stream {[cid]s}
        \\a=ssrc:{[ssrc]d} cname:toca
        \\a=ssrc:{[ssrc]d} msid:toca-stream {[cid]s}
        \\
    , .{ .pt = payload_type, .ext = audio_level_ext_id, .uri = audio_level_uri, .cid = cid, .ssrc = ssrc, .mid = mid }, 0);
}

/// Procura no SDP (answer do servidor) o id negociado para a extensão de nível.
pub fn findExtId(sdp: []const u8, uri: []const u8) ?u8 {
    var it = std.mem.tokenizeAny(u8, sdp, "\r\n");
    while (it.next()) |line| {
        if (!std.mem.startsWith(u8, line, "a=extmap:")) continue;
        const rest = line["a=extmap:".len..];
        const sp = std.mem.findScalar(u8, rest, ' ') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, rest[sp + 1 ..], " "), uri)) continue;
        const id_part = rest[0 .. std.mem.findScalar(u8, rest[0..sp], '/') orelse sp];
        return std.fmt.parseInt(u8, id_part, 10) catch null;
    }
    return null;
}

test "nível de áudio RFC 6464" {
    try std.testing.expectEqual(@as(u7, 127), audioLevel(0));
    try std.testing.expectEqual(@as(u7, 0), audioLevel(1));
    try std.testing.expectEqual(@as(u7, 20), audioLevel(0.1));
    try std.testing.expectEqual(@as(u7, 127), audioLevel(1e-9));
}

test "pacote RTP com extensão de nível" {
    var buf: [64]u8 = undefined;
    const pkt = try writeRtp(&buf, .{ .seq = 0x1234, .ts = 0xAABBCCDD, .ssrc = 0x01020304, .marker = true, .level = 30, .voice = true }, "opus");
    try std.testing.expectEqual(@as(usize, 24), pkt.len);
    try std.testing.expectEqualSlices(u8, &.{ 0x90, 0x80 | 111, 0x12, 0x34, 0xAA, 0xBB, 0xCC, 0xDD, 1, 2, 3, 4 }, pkt[0..12]);
    try std.testing.expectEqualSlices(u8, &.{ 0xBE, 0xDE, 0, 1, 0x10, 0x80 | 30, 0, 0 }, pkt[12..20]);
    try std.testing.expectEqualStrings("opus", pkt[20..]);
    const plain = try writeRtp(&buf, .{ .seq = 1, .ts = 2, .ssrc = 3, .ext_id = 0 }, "op");
    try std.testing.expectEqual(@as(usize, 14), plain.len);
    try std.testing.expectEqual(@as(u8, 0x80), plain[0]);
    try std.testing.expectError(error.NoSpaceLeft, writeRtp(buf[0..21], .{ .seq = 0, .ts = 0, .ssrc = 0 }, "opus"));
}

test "sender report" {
    var buf: [sr_len]u8 = undefined;
    const sr = writeSr(&buf, 7, 0x0102030405060708, 960, 10, 400);
    try std.testing.expectEqualSlices(u8, &.{ 0x80, 200, 0, 6, 0, 0, 0, 7, 1, 2, 3, 4, 5, 6, 7, 8 }, sr[0..16]);
    try std.testing.expectEqual(@as(u32, 400), std.mem.readInt(u32, sr[24..28], .big));
}

test "NTP a partir do relógio Unix" {
    const n = ntpFromUnixNs(1 * std.time.ns_per_s + std.time.ns_per_s / 2);
    try std.testing.expectEqual(@as(u64, 2_208_988_801), n >> 32);
    try std.testing.expectEqual(@as(u64, 1 << 31), n & 0xFFFF_FFFF);
}

test "SDP do microfone e id do extmap" {
    var buf: [1024]u8 = undefined;
    const s = try micSdp(&buf, 42, "toca-mic-abc", "0");
    try std.testing.expect(std.mem.startsWith(u8, s, "audio 9 UDP/TLS/RTP/SAVPF 111\n"));
    try std.testing.expect(std.mem.find(u8, s, "a=ssrc:42 msid:toca-stream toca-mic-abc") != null);
    try std.testing.expectEqual(@as(?u8, 1), findExtId(s, audio_level_uri));
    const answer = "v=0\r\na=extmap:4/sendrecv urn:ietf:params:rtp-hdrext:ssrc-audio-level\r\na=extmap:2 http://x\r\n";
    try std.testing.expectEqual(@as(?u8, 4), findExtId(answer, audio_level_uri));
    try std.testing.expectEqual(@as(?u8, null), findExtId("a=extmap:2 http://x\r\n", audio_level_uri));
}

/// Reescreve o SDP (offer do subscriber) deixando só o Opus (`payload_type`)
/// nas seções de áudio. O LiveKit oferece também RED (opus com redundância),
/// PCMU e PCMA; se o answer aceitar RED o servidor manda RED, que o
/// depacketizer Opus não entende. Com só Opus no offer, o answer também fica
/// só com Opus.
pub fn onlyOpus(a: std.mem.Allocator, sdp: []const u8) ![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var in_audio = false;
    var it = std.mem.splitScalar(u8, sdp, '\n');
    var pt_buf: [4]u8 = undefined;
    const keep = try std.fmt.bufPrint(&pt_buf, "{d}", .{payload_type});
    while (it.next()) |raw| {
        if (raw.len == 0 and it.peek() == null) break; // fim do texto
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, "m=")) {
            in_audio = std.mem.startsWith(u8, line, "m=audio ");
            if (in_audio) {
                // "m=audio 9 PROTO pt pt…" → mantém só o nosso pt (se existir)
                var f = std.mem.tokenizeScalar(u8, line, ' ');
                var n: usize = 0;
                var has = false;
                var head: std.ArrayList(u8) = .empty;
                defer head.deinit(a);
                while (f.next()) |tok| : (n += 1) {
                    if (n < 3) {
                        if (n > 0) try head.append(a, ' ');
                        try head.appendSlice(a, tok);
                    } else if (std.mem.eql(u8, tok, keep)) has = true;
                }
                if (has) {
                    try out.print(a, "{s} {s}\r\n", .{ head.items, keep });
                    continue;
                }
                in_audio = false; // sem Opus: deixa a seção como veio
            }
        } else if (in_audio) {
            const prefixes = [_][]const u8{ "a=rtpmap:", "a=fmtp:", "a=rtcp-fb:" };
            var drop = false;
            for (prefixes) |p| if (std.mem.startsWith(u8, line, p)) {
                const rest = line[p.len..];
                const end = std.mem.findAny(u8, rest, " ") orelse rest.len;
                drop = !std.mem.eql(u8, rest[0..end], keep);
            };
            if (drop) continue;
        }
        try out.appendSlice(a, line);
        try out.appendSlice(a, "\r\n");
    }
    return out.toOwnedSliceSentinel(a, 0);
}

test "offer só com Opus" {
    const offer = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:0\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 111 63 0 8\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n" ++
        "a=fmtp:111 minptime=10;useinbandfec=1\r\na=rtpmap:63 red/48000/2\r\na=fmtp:63 111/111\r\n" ++
        "a=rtpmap:0 PCMU/8000\r\na=rtcp-fb:0 nack\r\na=rtpmap:8 PCMA/8000\r\na=ssrc:5 cname:x\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=rtpmap:0 PCMU/8000\r\n";
    const out = try onlyOpus(std.testing.allocator, offer);
    defer std.testing.allocator.free(out);
    const want = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:0\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:1\r\na=rtpmap:111 opus/48000/2\r\n" ++
        "a=fmtp:111 minptime=10;useinbandfec=1\r\na=ssrc:5 cname:x\r\n" ++
        "m=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=rtpmap:0 PCMU/8000\r\n";
    try std.testing.expectEqualStrings(want, out);
}
