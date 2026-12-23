//! `toca --voice-check`: diagnóstico de voz contra o Stoat de verdade
//! (stoat.chat ou qualquer instância), usando a sessão salva pelo login.
//!
//! Sem argumento lista os canais de voz. Com um canal, entra nele e
//! confere cada etapa: sinalização LiveKit, conexão de mídia (ICE/DTLS),
//! publicação do microfone, se o servidor está recebendo o seu áudio (ele
//! te marca como "falando") e se chega áudio dos outros participantes.
const std = @import("std");
const i18n = @import("i18n.zig");
const Io = std.Io;
const paths = @import("util/paths.zig");
const config = @import("config.zig");
const api_mod = @import("net/api.zig");
const model = @import("net/model.zig");
const ev = @import("events.zig");
const Queue = @import("util/queue.zig").Queue;
const Bonfire = @import("net/bonfire.zig").Bonfire;
const Sink = @import("net/bonfire.zig").Sink;
const voice = @import("voice/session.zig");
const sys = @import("util/sys.zig");

fn post(ctx: *anyopaque, e: *ev.Event) void {
    const q: *Queue(*ev.Event) = @ptrCast(@alignCast(ctx));
    q.push(e) catch e.destroy(q.gpa);
}

fn sleepMs(ms: u64) void {
    var ts: std.c.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * 1_000_000) };
    _ = std.c.nanosleep(&ts, null);
}

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("toca: ", .{});
    i18n.debugPrint(fmt, args);
    std.debug.print("\n", .{});
    std.process.exit(1);
}

const VoiceChan = struct { id: []const u8, name: []const u8, server: []const u8 };

pub fn run(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, p: *const paths.Paths, args: []const []const u8) !void {
    var target: ?[]const u8 = null;
    var use_mic = false;
    var want_watch = false;
    for (args) |a| {
        if (std.mem.eql(u8, a, "--mic")) {
            use_mic = true;
        } else if (std.mem.eql(u8, a, "--watch")) {
            want_watch = true;
        } else target = a;
    }

    var stored = config.loadSession(gpa, io, p.data) orelse die("nenhuma sessão salva — abra o toca e faça login primeiro", .{});
    defer stored.deinit();
    var loaded = config.load(gpa, io, p);
    defer loaded.arena.deinit();

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var api = api_mod.Client.init(gpa, io, loaded.cfg.instance);
    defer api.deinit();
    api.useEnvProxies(a, env);
    if (loaded.cfg.ca_file) |ca| api.addCaFile(ca) catch {};
    api.token = stored.session.token;

    i18n.debugPrint("· instância: {s}\n", .{loaded.cfg.instance});
    const rc = api.rootConfig(a) catch |e| die("não consegui ler a configuração da instância: {s}", .{@errorName(e)});
    if (!rc.features.livekit.enabled or rc.features.livekit.nodes.len == 0) die("esta instância não tem voz habilitada", .{});
    i18n.debugPrint("· nós de voz: ", .{});
    for (rc.features.livekit.nodes) |n| std.debug.print("{s} ", .{n.name});
    std.debug.print("\n", .{});

    // Ready do Bonfire para conhecer os canais de voz
    var q = Queue(*ev.Event).init(gpa, io);
    defer {
        while (q.tryPop()) |e| e.destroy(gpa);
        q.deinit();
    }
    const sink: Sink = .{ .ctx = &q, .postFn = post };
    var chans: std.ArrayList(VoiceChan) = .empty;
    {
        const b = try gpa.create(Bonfire);
        defer gpa.destroy(b);
        try b.init(gpa, io, sink);
        try b.start(rc.ws, stored.session.token);
        defer b.shutdown();
        const deadline = sys.monoMs() + 20_000;
        var got = false;
        while (!got and sys.monoMs() < deadline) {
            const e = q.tryPop() orelse {
                sleepMs(50);
                continue;
            };
            defer e.destroy(gpa);
            switch (e.kind) {
                .session_invalid => die("sessão expirada — faça login de novo no toca", .{}),
                .ready => |r| {
                    for (r.channels) |ch| {
                        if (ch.kind() != .voice) continue;
                        var srv: []const u8 = "?";
                        for (r.flat_servers) |s| if (ch.server != null and std.mem.eql(u8, s._id, ch.server.?)) {
                            srv = s.name;
                        };
                        try chans.append(a, .{ .id = try a.dupe(u8, ch._id), .name = try a.dupe(u8, ch.name orelse "?"), .server = try a.dupe(u8, srv) });
                    }
                    got = true;
                },
                else => {},
            }
        }
        if (!got) die("o Bonfire não respondeu em 20 s", .{});
    }

    if (target == null) {
        if (chans.items.len == 0) {
            i18n.debugPrint("nenhum canal de voz nos seus servidores\n", .{});
            return;
        }
        i18n.debugPrint("\ncanais de voz:\n", .{});
        for (chans.items) |ch| std.debug.print("  {s}  {s} / {s}\n", .{ ch.id, ch.server, ch.name });
        i18n.debugPrint("\nuso: toca --voice-check <id ou nome> [--mic]\n", .{});
        return;
    }
    var chosen: ?VoiceChan = null;
    for (chans.items) |ch| {
        if (std.mem.eql(u8, ch.id, target.?) or std.ascii.eqlIgnoreCase(ch.name, target.?)) chosen = ch;
    }
    const ch = chosen orelse die("canal de voz não encontrado: {s} (rode sem argumento para listar)", .{target.?});

    i18n.debugPrint("· entrando em \"{s} / {s}\"\n", .{ ch.server, ch.name });
    if (use_mic) {
        i18n.debugPrint("  (usando o seu microfone — fale algo durante o teste)\n", .{});
    } else {
        i18n.debugPrint("  (sem --mic: o toca envia um tom de 440 Hz por até 25 s — quem estiver no canal vai ouvir)\n", .{});
    }
    const node = @import("voice/nodes.zig").pickFastest(io, rc.features.livekit.nodes).?;
    i18n.debugPrint("· nó escolhido: {s}\n", .{node});
    const vt = api.joinCall(a, ch.id, node) catch |e|
        die("join_call falhou: {s} ({s})", .{ @errorName(e), api_mod.Client.lastError() });
    i18n.debugPrint("  ✓ token de voz recebido do Stoat ({s})\n", .{vt.url});

    // TOCA_RTC_LOG=1: log da própria libdatachannel (ICE, DTLS, SRTP) no stderr
    if (env.get("TOCA_RTC_LOG") != null) @import("c").rtcInitLogger(@import("c").RTC_LOG_DEBUG, null);
    const sess = try voice.Session.create(gpa, io, sink, vt.url, vt.token, .{
        // --watch só assiste: sem o tom de teste (que toca o tempo todo para os outros)
        .muted = want_watch and !use_mic,
        .audio = if (use_mic) .sdl else .synthetic,
    });
    // destruído à mão antes do exit: std.process.exit pula defers, e PeerConnections
    // vivas no atexit da libdatachannel chamam callbacks com a sessão já liberada.
    var sess_alive = true;
    defer if (sess_alive) sess.destroy();
    var mic_peak: f32 = 0;

    const self_id = stored.session.user_id;
    var ok_conn = false;
    var ok_pub = false;
    var ok_heard = false;
    var ok_rx = false;
    var others = false;
    var dying = false;
    // --watch: assiste a 1ª transmissão VP8 anunciada por ~15 s
    var watch_sid: [64]u8 = undefined;
    var watch_len: usize = 0;
    var watch_start: i64 = 0;
    var last_report: i64 = 0;
    const start = sys.monoMs();
    const limit: i64 = if (want_watch) 60_000 else 25_000;
    while (sys.monoMs() - start < limit) {
        while (q.tryPop()) |e| {
            defer e.destroy(gpa);
            switch (e.kind) {
                .voice_status => |st| {
                    switch (st.state) {
                        .connected => if (!ok_conn) {
                            ok_conn = true;
                            i18n.debugPrint("  ✓ mídia conectada (ICE + DTLS-SRTP) em {d} ms\n", .{sys.monoMs() - start});
                        },
                        .connecting => if (st.info.len > 0) std.debug.print("  · {s}\n", .{st.info}),
                        .failed => std.debug.print("  ✗ {s}\n", .{st.info}),
                    }
                },
                .voice_video => |vv| for (vv.tracks) |t| {
                    i18n.debugPrint("  · {s} tem vídeo: {s} {s} {d}×{d}{s}\n", .{ vv.identity, t.sid, if (t.source == .screen) i18n.tr("tela") else i18n.tr("câmera"), t.width, t.height, if (t.vp8) "" else i18n.tr(" (codec sem suporte, não dá para assistir)") });
                    if (want_watch and watch_len == 0 and t.vp8 and t.sid.len <= watch_sid.len) {
                        sess.watch(t.sid, t.width, t.height) catch |err| {
                            i18n.debugPrint("  ✗ não consegui assistir: {s}\n", .{@errorName(err)});
                            continue;
                        };
                        @memcpy(watch_sid[0..t.sid.len], t.sid);
                        watch_len = t.sid.len;
                        watch_start = sys.monoMs();
                        i18n.debugPrint("  · assistindo {s}…\n", .{t.sid});
                    }
                },
                .video_frame => if (watch_len > 0) if (sess.stream(watch_sid[0..watch_len])) |st| st.ack(),
                .voice_speaking => |sp| {
                    if (std.mem.eql(u8, sp.identity, self_id)) {
                        if (sp.speaking and !ok_heard) {
                            ok_heard = true;
                            i18n.debugPrint("  ✓ o servidor está recebendo o seu áudio (te marcou como falando)\n", .{});
                        }
                    } else if (sp.speaking and !others) {
                        others = true;
                        i18n.debugPrint("  · outra pessoa está falando no canal\n", .{});
                    }
                },
                else => {},
            }
        }
        if (!ok_pub and sess.published.load(.acquire)) {
            ok_pub = true;
            i18n.debugPrint("  ✓ microfone publicado no LiveKit\n", .{});
        }
        if (!ok_rx and sess.outLevel() > 0.01) {
            ok_rx = true;
            i18n.debugPrint("  ✓ chegando áudio dos outros participantes\n", .{});
        }
        if (watch_len > 0) if (sess.stream(watch_sid[0..watch_len])) |st| {
            const now = sys.monoMs();
            if (now - last_report >= 3000) {
                last_report = now;
                const v = st.stats();
                const pic = st.lockPicture();
                const pw = pic.w;
                const ph = pic.h;
                st.unlockPicture();
                i18n.debugPrint("  · vídeo: {d} recebidos, {d} decodificados, {d} prontos, {d} descartados, {d} erros, {d} PLI; {d}×{d}\n", .{ v.received, v.decoded, v.shown, v.dropped, v.errors, v.keyframes_asked, pw, ph });
            }
            if (now - watch_start > 15_000) break;
        };
        const audio_done = ok_conn and ok_pub and ok_heard and (ok_rx or sys.monoMs() - start > 15_000);
        // --watch espera alguém transmitir (até 60 s)
        if (audio_done and !want_watch) break;
        // a sessão morreu: dá mais uma volta para imprimir os eventos pendentes
        if (dying) break;
        if (sess.dead.load(.acquire)) dying = true;
        mic_peak = @max(mic_peak, sess.inLevel());
        sleepMs(50);
    }

    i18n.debugPrint("\nestatísticas: {d} quadros Opus enviados, {d} quadros recebidos em {d} trilha(s); pico do microfone {d:.3}\n", .{
        sess.tx_frames.load(.monotonic), sess.rx_frames.load(.monotonic), sess.rx_tracks.load(.monotonic), mic_peak,
    });
    const ext = sess.level_ext_id.load(.acquire);
    if (ext == 0) {
        i18n.debugPrint("  ! o servidor não aceitou a extensão de nível de áudio — ninguém vai te ver falando\n", .{});
    } else {
        i18n.debugPrint("  · nível de áudio no RTP (extmap {d}) aceito pelo servidor\n", .{ext});
    }
    if (sess.qualityText()) |qt| i18n.debugPrint("  · qualidade da sua conexão segundo o servidor: {s}\n", .{qt});
    if (!ok_heard and mic_peak < 0.03 and use_mic)
        i18n.debugPrint("  ! o microfone captou pouco som (pico {d:.3}) — fale mais perto, aumente o ganho (mic_gain) ou confira o dispositivo padrão\n", .{mic_peak});
    i18n.debugPrint("\nresultado:\n", .{});
    const mark = struct {
        fn m(b: bool) []const u8 {
            return if (b) "✓" else "✗";
        }
    }.m;
    if (want_watch and !use_mic) {
        i18n.debugPrint("  {s} conexão de mídia\n  {s} publicação do microfone (mudo no --watch)\n", .{ mark(ok_conn), mark(ok_pub) });
    } else i18n.debugPrint("  {s} conexão de mídia\n  {s} publicação do microfone\n  {s} servidor recebendo seu áudio\n", .{ mark(ok_conn), mark(ok_pub), mark(ok_heard) });
    if (ok_rx) {
        i18n.debugPrint("  ✓ recebendo áudio\n", .{});
    } else {
        i18n.debugPrint("  – recepção não verificada (ninguém falou no canal; peça para alguém falar, ou entre pelo celular)\n", .{});
    }
    if (want_watch) {
        if (watch_len == 0) {
            i18n.debugPrint("  – vídeo não verificado (ninguém transmitiu a tela em 60 s)\n", .{});
        } else if (sess.stream(watch_sid[0..watch_len])) |st| {
            const v = st.stats();
            i18n.debugPrint("  {s} vídeo: {d} quadros prontos para mostrar ({d} recebidos, {d} erros)\n", .{ mark(v.shown > 0), v.shown, v.received, v.errors });
        }
    }
    if (!(ok_conn and ok_pub and (ok_heard or (want_watch and !use_mic)))) {
        sess_alive = false;
        sess.destroy();
        std.process.exit(1);
    }
}
