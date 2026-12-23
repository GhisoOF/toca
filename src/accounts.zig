//! Várias contas no mesmo toca. Cada conta fica conectada o tempo todo, com
//! worker, worker "bulk", Bonfire e store próprios; só uma aparece na janela.
//! Trocar de conta troca o estado "por conta" do App (os campos de `Estado`)
//! com o guardado na conta. Os workers ficam no heap dentro da `Conta` e o App
//! só aponta para eles, então as threads não percebem a troca.
//!
//! Eventos chegam marcados com a conta (`Event.conta`). Os de uma conta que não
//! está na tela são aplicados com ela trocada para dentro do App por um
//! instante (`App.bg = true`), sem efeitos de tela (ack, título, call).
//!
//! Arquivos: a conta 0 é a de sempre (~/.local/share/toca/session.json e a
//! instância do config.json). As outras ficam em ~/.local/share/toca/contas/N/
//! (session.json + conta.json com a instância e o último canal), 0700/0600.
const std = @import("std");
const i18n = @import("i18n.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const config = @import("config.zig");
const ev = @import("events.zig");
const model = @import("net/model.zig");
const complete = @import("ui/complete.zig");
const paths = @import("util/paths.zig");
const sys = @import("util/sys.zig");
const Store = @import("store.zig").Store;
const Worker = @import("worker.zig").Worker;
const Bonfire = @import("net/bonfire.zig").Bonfire;
const Sink = @import("net/bonfire.zig").Sink;
const Input = @import("ui/input.zig").Input;

/// a principal + 3
pub const max = 4;

/// Tudo do App que pertence a uma conta. Os nomes e tipos são iguais aos dos
/// campos do App (o `exchange` troca campo a campo pelo nome).
pub const Estado = struct {
    worker: *Worker,
    bulk: *Worker,
    store: Store,
    bonfire: ?*Bonfire = null,
    root_ws: ?[]u8 = null,
    autumn_url: ?[]u8 = null,
    voice_nodes: std.ArrayList(model.VoiceNode) = .empty,
    session: ?config.StoredSession = null,
    conn_state: ev.ConnState = .offline,
    conn_info: [96]u8 = undefined,
    conn_info_len: usize = 0,
    screen: app_mod.Screen = .boot,
    login_fields: [4]Input,
    login_sel: u8 = 1,
    login_ticket: ?[]u8 = null,
    login_busy: bool = false,
    login_error: [200]u8 = undefined,
    login_error_len: usize = 0,
    sel_server: ?usize = null,
    sel_channel: ?[]u8 = null,
    focus: app_mod.Focus = .input,
    mode: app_mod.Mode = .insert,
    input: Input,
    reply_to: ?[]u8 = null,
    reply_mention: bool = true,
    editing: ?[]u8 = null,
    comp_maps: std.ArrayList(complete.Mapping) = .empty,
    msg_sel: ?usize = null,
    reveal_sel: bool = false,
    scroll: i32 = 0,
    max_scroll: i32 = 0,
    list_sel: usize = 0,
    member_scroll: i32 = 0,
    chan_scroll: i32 = 0,
    last_typing_sent: i64 = 0,
    typing_channel: ?[]u8 = null,
    last_ack: ?[]u8 = null,
    members_requested: std.StringHashMapUnmanaged(void) = .empty,
    members_wanted: std.StringHashMapUnmanaged(void) = .empty,
    members_inflight: u32 = 0,
    profile_user: ?[]u8 = null,
    profile_bio: ?[]u8 = null,
    profile_loading: bool = false,
    pending_server: ?[]u8 = null,

    /// Estado novo de uma conta (tela de boot, nada conectado).
    pub fn fresh(gpa: std.mem.Allocator, ct: *Conta) Estado {
        var e: Estado = .{
            .worker = &ct.worker,
            .bulk = &ct.bulk,
            .store = .init(gpa),
            .login_fields = .{ .init(gpa), .init(gpa), .init(gpa), .init(gpa) },
            .input = .init(gpa),
        };
        e.login_fields[2].mask = true;
        e.login_fields[0].set(ct.instance);
        e.input.max_bytes = 2000 * 4;
        return e;
    }

    /// Libera o que a conta tem (o Bonfire já deve ter parado).
    pub fn deinit(e: *Estado, gpa: std.mem.Allocator) void {
        if (e.bonfire) |b| {
            b.shutdown();
            gpa.destroy(b);
            e.bonfire = null;
        }
        e.store.deinit();
        for (&e.login_fields) |*f| f.deinit();
        e.input.deinit();
        for (e.comp_maps.items) |m| {
            gpa.free(m.display);
            gpa.free(m.raw);
        }
        e.comp_maps.deinit(gpa);
        if (e.session) |*s| s.deinit();
        e.session = null;
        inline for (.{ "root_ws", "autumn_url", "login_ticket", "sel_channel", "reply_to", "editing", "typing_channel", "last_ack", "profile_user", "profile_bio", "pending_server" }) |f| {
            if (@field(e, f)) |x| gpa.free(x);
            @field(e, f) = null;
        }
        for (e.voice_nodes.items) |n| {
            gpa.free(n.name);
            gpa.free(n.public_url);
        }
        e.voice_nodes.deinit(gpa);
        inline for (.{ "members_requested", "members_wanted" }) |f| {
            var it = @field(e, f).iterator();
            while (it.next()) |kv| gpa.free(kv.key_ptr.*);
            @field(e, f).deinit(gpa);
        }
    }
};

pub const Conta = struct {
    app: *App,
    /// 0 = a principal (session.json de sempre); 1… = contas/N
    slot: u8,
    /// diretório do session.json (gpa)
    dir: []u8,
    /// URL da instância (gpa); os clientes HTTP apontam para ela
    instance: []u8,
    /// último canal aberto (só slots > 0; a principal usa o config.json)
    last_channel: ?[]u8 = null,
    worker: Worker = undefined,
    bulk: Worker = undefined,
    /// estado guardado enquanto a conta não está na tela
    saved: Estado = undefined,

    pub fn sink(ct: *Conta) Sink {
        return .{ .ctx = ct, .postFn = post };
    }

    fn post(ctx: *anyopaque, e: *ev.Event) void {
        const ct: *Conta = @ptrCast(@alignCast(ctx));
        e.conta = ct.slot;
        ct.app.sink().post(e);
    }

    /// Estado desta conta, esteja ela na tela ou guardada.
    pub fn store(ct: *Conta) *Store {
        return if (ct.app.cur == ct) &ct.app.store else &ct.saved.store;
    }

    pub fn hasSession(ct: *Conta) bool {
        return if (ct.app.cur == ct) ct.app.session != null else ct.saved.session != null;
    }

    pub fn connState(ct: *Conta) ev.ConnState {
        return if (ct.app.cur == ct) ct.app.conn_state else ct.saved.conn_state;
    }
};

/// Troca o estado do App com o guardado em `ct` (campo a campo).
pub fn exchange(app: *App, ct: *Conta) void {
    inline for (@typeInfo(Estado).@"struct".field_names) |n| {
        std.mem.swap(@TypeOf(@field(ct.saved, n)), &@field(app, n), &@field(ct.saved, n));
    }
}

fn startWorkers(ct: *Conta) !void {
    const app = ct.app;
    for ([_]*Worker{ &ct.worker, &ct.bulk }) |w| {
        w.init(app.gpa, app.io, ct.instance, ct.sink());
        w.discover_url = app.cfg.discover_url;
        w.api.useEnvProxies(app.cfg_arena.allocator(), app.env);
        if (app.cfg.ca_file) |ca| w.api.addCaFile(ca) catch |err| {
            std.log.warn("não consegui carregar ca_file {s}: {s}", .{ ca, @errorName(err) });
        };
    }
    ct.worker.start() catch |err| {
        ct.worker.shutdown();
        ct.bulk.shutdown();
        return err;
    };
    ct.bulk.start() catch |err| {
        ct.worker.shutdown();
        ct.bulk.shutdown();
        return err;
    };
}

/// Diretório do session.json de um slot.
pub fn dirFor(gpa: std.mem.Allocator, p: *const paths.Paths, slot: u8) ![]u8 {
    if (slot == 0) return gpa.dupe(u8, p.data);
    var nb: [4]u8 = undefined;
    const n = std.fmt.bufPrint(&nb, "{d}", .{slot}) catch unreachable;
    return std.fs.path.join(gpa, &.{ p.data, "contas", n });
}

/// Cria a conta com os workers rodando e o estado guardado novo. Não entra na
/// lista nem pede nada ao servidor.
pub fn create(app: *App, slot: u8, instance: []const u8) !*Conta {
    const g = app.gpa;
    const ct = try g.create(Conta);
    errdefer g.destroy(ct);
    const dir = try dirFor(g, &app.paths, slot);
    errdefer g.free(dir);
    const inst = try g.dupe(u8, instance);
    errdefer g.free(inst);
    ct.* = .{ .app = app, .slot = slot, .dir = dir, .instance = inst };
    try startWorkers(ct);
    ct.saved = .fresh(g, ct);
    return ct;
}

/// Para tudo da conta e libera. Ela não pode estar na tela.
fn destroy(app: *App, ct: *Conta) void {
    std.debug.assert(app.cur != ct);
    const g = app.gpa;
    if (ct.saved.bonfire) |b| {
        b.shutdown();
        g.destroy(b);
        ct.saved.bonfire = null;
    }
    ct.worker.shutdown();
    ct.bulk.shutdown();
    ct.saved.deinit(g);
    g.free(ct.dir);
    g.free(ct.instance);
    if (ct.last_channel) |x| g.free(x);
    g.destroy(ct);
}

/// Fim do programa: a conta na tela devolve o estado e todas são liberadas.
pub fn destroyAll(app: *App) void {
    // a da tela guarda o estado; o App fica com o "vazio" (não é liberado)
    const cur = app.cur;
    exchange(app, cur);
    // para as conexões antes de liberar os stores (as threads postam eventos)
    for (app.contas) |maybe| if (maybe) |ct| {
        if (ct.saved.bonfire) |b| {
            b.shutdown();
            app.gpa.destroy(b);
            ct.saved.bonfire = null;
        }
        ct.worker.shutdown();
        ct.bulk.shutdown();
    };
    // o "vazio" que ficou no App também tem o que liberar (campo da instância)
    var left: Estado = undefined;
    inline for (@typeInfo(Estado).@"struct".field_names) |n| @field(left, n) = @field(app, n);
    left.deinit(app.gpa);
    for (&app.contas) |*slot| if (slot.*) |ct| {
        ct.saved.deinit(app.gpa);
        app.gpa.free(ct.dir);
        app.gpa.free(ct.instance);
        if (ct.last_channel) |x| app.gpa.free(x);
        app.gpa.destroy(ct);
        slot.* = null;
    };
}

// ---------------------------------------------------------------- conta.json

const Arquivo = struct {
    instance: []const u8 = "",
    last_channel: ?[]const u8 = null,
};

fn readArquivo(app: *App, a: std.mem.Allocator, dir: []const u8) ?Arquivo {
    const path = std.fs.path.join(a, &.{ dir, "conta.json" }) catch return null;
    const data = paths.readLimited(app.io, a, path, 16 * 1024) catch return null;
    const f = std.json.parseFromSliceLeaky(Arquivo, a, data, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return null;
    if (f.instance.len == 0 or f.instance.len > 512) return null;
    return f;
}

pub fn saveArquivo(app: *App, ct: *Conta) void {
    if (ct.slot == 0) return;
    const f: Arquivo = .{ .instance = ct.instance, .last_channel = ct.last_channel };
    const json = std.json.Stringify.valueAlloc(app.gpa, f, .{}) catch return;
    defer app.gpa.free(json);
    paths.writePrivate(app.io, ct.dir, "conta.json", json) catch |err| {
        std.log.warn("salvar conta.json: {s}", .{@errorName(err)});
    };
}

/// Início: carrega as contas extras que têm sessão salva e as conecta (em
/// segundo plano: cada uma pede a config da instância e abre o Bonfire).
pub fn loadExtras(app: *App) void {
    var slot: u8 = 1;
    while (slot < max) : (slot += 1) {
        var tmp = std.heap.ArenaAllocator.init(app.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const dir = dirFor(a, &app.paths, slot) catch continue;
        const f = readArquivo(app, a, dir) orelse continue;
        const sess = config.loadSession(app.gpa, app.io, dir) orelse continue;
        const ct = create(app, slot, f.instance) catch |err| {
            var s = sess;
            s.deinit();
            std.log.warn("conta {d} não iniciou: {s}", .{ slot, @errorName(err) });
            continue;
        };
        ct.saved.session = sess;
        if (f.last_channel) |lc| ct.last_channel = app.gpa.dupe(u8, lc) catch null;
        app.contas[slot] = ct;
        submitRoot(ct);
    }
}

fn submitRoot(ct: *Conta) void {
    const j = ct.worker.newJob() catch return;
    j.kind = .{ .root_config = {} };
    ct.worker.submit(j);
}

// ---------------------------------------------------------------- troca

pub fn count(app: *App) usize {
    var n: usize = 0;
    for (app.contas) |x| {
        if (x != null) n += 1;
    }
    return n;
}

/// Põe `ct` na tela. Sai da call (ela é da conta anterior) e fecha o que
/// estiver aberto por cima.
pub fn switchTo(app: *App, ct: *Conta) void {
    if (app.cur == ct) return;
    app.beforeAccountSwitch();
    const old = app.cur;
    exchange(app, old); // old.saved = estado dela; App = vazio
    exchange(app, ct); // App = estado de ct; ct.saved = vazio
    app.prev = old;
    app.cur = ct;
    app.afterAccountSwitch();
}

/// Próxima conta (Alt+Shift+A / Ctrl+Tab no seletor), em ordem de slot.
pub fn cycle(app: *App) void {
    var i: usize = app.cur.slot;
    for (0..max) |_| {
        i = (i + 1) % max;
        if (app.contas[i]) |ct| return switchTo(app, ct);
    }
}

/// Aplica um evento de uma conta que não está na tela.
pub fn applyBackground(app: *App, ct: *Conta, e: *ev.Event) void {
    const cur = app.cur;
    exchange(app, cur);
    exchange(app, ct);
    app.cur = ct;
    app.bg = true;
    app.applyEventInner(e);
    app.bg = false;
    exchange(app, ct);
    exchange(app, cur);
    app.cur = cur;
    app.dirty = true;
}

/// Nova conta: cria num slot livre (mesma instância da atual) e vai para o
/// login dela. Esc no login desiste (`cancelAdd`).
pub fn add(app: *App) void {
    var slot: u8 = 1;
    while (slot < max) : (slot += 1) if (app.contas[slot] == null) break;
    if (slot >= max) return app.setNotice("já tem {d} contas abertas (o máximo)", .{max}, true);
    const ct = create(app, slot, app.cur.instance) catch |err| {
        return app.setNotice("não deu para criar a conta: {s}", .{@errorName(err)}, true);
    };
    app.contas[slot] = ct;
    ct.saved.screen = .login;
    // e-mail vazio: é outra pessoa/conta
    switchTo(app, ct);
    submitRoot(ct);
}

/// Tira a conta da lista: sai do login dela no servidor (se tiver sessão),
/// apaga os arquivos e volta para outra conta. A principal não é removida
/// (só faz logout e fica no login).
pub fn remove(app: *App, ct: *Conta) void {
    if (ct.slot == 0) return;
    if (app.cur == ct) {
        const back = if (app.prev) |p| (if (p != ct and app.contas[p.slot] == p) p else null) else null;
        switchTo(app, back orelse app.contas[0].?);
    }
    if (app.prev == ct) app.prev = null;
    app.contas[ct.slot] = null;
    if (ct.saved.session != null) {
        // o shutdown do worker espera a fila esvaziar: o logout sai antes
        const j = ct.worker.newJob() catch null;
        if (j) |jj| {
            jj.kind = .{ .logout = {} };
            ct.worker.submit(jj);
        }
    }
    deleteFiles(app, ct.dir);
    destroy(app, ct);
    app.setNotice("conta removida deste toca", .{}, false);
}

fn deleteFiles(app: *App, dir: []const u8) void {
    config.deleteSession(app.io, dir);
    paths.deleteIn(app.io, dir, "conta.json") catch {};
    std.Io.Dir.cwd().deleteDir(app.io, dir) catch {};
}

/// Login: a instância digitada mudou. Recria os workers apontando para ela
/// (sem reiniciar o toca) e pede a config nova.
pub fn setInstance(app: *App, ct: *Conta, instance: []const u8) !void {
    const inst = try app.gpa.dupe(u8, instance);
    ct.worker.shutdown();
    ct.bulk.shutdown();
    app.gpa.free(ct.instance);
    ct.instance = inst;
    try startWorkers(ct);
    submitRoot(ct);
    if (ct.slot == 0) {
        const a = app.cfg_arena.allocator();
        app.cfg.instance = a.dupe(u8, instance) catch app.cfg.instance;
        config.save(app.gpa, app.io, &app.paths, app.cfg) catch {};
    }
}

/// Abre outra janela do toca começando nesta conta (o gerenciador de janelas
/// põe lado a lado). É outro processo: as duas janelas ficam independentes.
pub fn openWindow(app: *App, ct: *Conta) void {
    var nb: [4]u8 = undefined;
    const n = std.fmt.bufPrint(&nb, "{d}", .{ct.slot}) catch unreachable;
    sys.spawnSelf(&.{ "--conta", n }) catch |err| {
        return app.setNotice("não abriu a outra janela: {s}", .{@errorName(err)}, true);
    };
    app.setNotice("abrindo {s} numa janela nova…", .{displayName(ct)}, false);
}

/// "@nome" da conta (ou o que der para mostrar antes do Ready).
pub fn displayName(ct: *Conta) []const u8 {
    const st = ct.store();
    if (st.users.get(st.self_id)) |u| return u.username;
    if (!ct.hasSession()) return i18n.tr("(sem login)");
    return i18n.tr("conectando…");
}

pub const Badge = struct { unread: bool = false, mentions: u32 = 0 };

/// Não lidas e menções de uma conta (para o seletor e a barra de status).
pub fn badge(ct: *Conta) Badge {
    const st = ct.store();
    var b: Badge = .{};
    var mit = st.mention_count.valueIterator();
    while (mit.next()) |v| b.mentions +|= v.*;
    var it = st.channels.map.valueIterator();
    while (it.next()) |ch| if (st.isUnread(ch)) {
        b.unread = true;
        break;
    };
    return b;
}

// o `exchange` troca pelo nome: um campo do Estado que não exista no App (ou
// com outro tipo) não compila
comptime {
    const info = @typeInfo(Estado).@"struct";
    for (info.field_names, info.field_types) |n, T| {
        if (!@hasField(App, n)) @compileError("App não tem o campo " ++ n);
        if (@FieldType(App, n) != T) @compileError("tipo diferente no campo " ++ n);
    }
}
