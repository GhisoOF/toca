//! Mensagens de um membro no servidor inteiro (`/de @membro [texto]`, menu
//! do membro → "Mensagens no servidor").
//!
//! O Stoat não tem filtro por autor nem busca no servidor (a rota
//! `/channels/{id}/search` só aceita texto ou fixadas), então o toca percorre
//! os canais com chat do servidor, uma página de 100 por vez, e fica só com
//! as mensagens do autor: com texto, usa a busca do canal (ordem "Latest");
//! sem texto, o histórico. Um pedido por vez na fila do worker — enviar
//! mensagem continua funcionando no meio da busca. Limites: `max_pages` por
//! canal e `max_results` no total (a tela diz até onde olhou).
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const ev = @import("../events.zig");
const model = @import("../net/model.zig");
const views = @import("views.zig");
const sys = @import("../util/sys.zig");

/// páginas de 100 por canal: só autor (histórico) / com texto (busca)
pub const max_pages_history = 10;
pub const max_pages_query = 3;
pub const max_results = 500;

const Result = struct { msg: model.Message, channel: []const u8 };

pub const State = struct {
    /// muda a cada busca: páginas de uma busca velha são ignoradas
    token: u32 = 0,
    running: bool = false,
    server_buf: [32]u8 = undefined,
    server_len: usize = 0,
    author_buf: [32]u8 = undefined,
    author_len: usize = 0,
    query_buf: [64]u8 = undefined,
    query_len: usize = 0,
    /// canais a percorrer (ids, gpa) e onde está
    channels: std.ArrayList([]u8) = .empty,
    ci: usize = 0,
    pages: u32 = 0,
    scanned: u64 = 0,
    skipped: u32 = 0,
    /// alguma página parou no limite (ainda havia mais histórico)
    truncated: bool = false,
    /// eventos donos das mensagens dos resultados
    events: std.ArrayList(*ev.Event) = .empty,
    results: std.ArrayList(Result) = .empty,

    pub fn server(s: *const State) []const u8 {
        return s.server_buf[0..s.server_len];
    }
    pub fn author(s: *const State) []const u8 {
        return s.author_buf[0..s.author_len];
    }
    pub fn query(s: *const State) []const u8 {
        return s.query_buf[0..s.query_len];
    }
};

pub fn free(app: *App) void {
    const st = &app.ssearch;
    for (st.channels.items) |ch| app.gpa.free(ch);
    st.channels.clearAndFree(app.gpa);
    for (st.events.items) |e| e.destroy(app.gpa);
    st.events.clearAndFree(app.gpa);
    st.results.clearAndFree(app.gpa);
    st.running = false;
    st.ci = 0;
    st.pages = 0;
    st.scanned = 0;
    st.skipped = 0;
    st.truncated = false;
}

/// `/de @membro [texto]`: o primeiro pedaço é o membro (`<@id>`, `@nome`,
/// nome de exibição ou usuário, sem diferenciar maiúsculas); o resto é texto.
pub fn command(app: *App, arg: []const u8) void {
    const sv = app.currentServer() orelse return app.setNotice("abra um servidor primeiro", .{}, true);
    const t = std.mem.trim(u8, arg, " ");
    if (t.len == 0) return app.openPrompt(.server_search, i18n.tr("Mensagens de quem? (@membro [texto])"), "@");
    var who = t;
    var rest: []const u8 = "";
    if (std.mem.startsWith(u8, t, "<@")) {
        const end = std.mem.findScalar(u8, t, '>') orelse t.len - 1;
        who = t[0 .. end + 1];
        rest = t[end + 1 ..];
    } else if (std.mem.findScalar(u8, t, ' ')) |sp| {
        who = t[0..sp];
        rest = t[sp + 1 ..];
    }
    const uid = resolveMember(app, sv._id, who) orelse
        return app.setNotice("não achei o membro \"{s}\" neste servidor (use @ e Tab para completar)", .{who}, true);
    var sb: [32]u8 = undefined;
    const sid = sb[0..@min(sv._id.len, 32)];
    @memcpy(sid, sv._id[0..sid.len]);
    start(app, sid, uid, std.mem.trim(u8, rest, " "));
}

/// Id do membro a partir do que foi digitado (`<@id>`, `@nome`, `nome`).
pub fn resolveMember(app: *App, server_id: []const u8, raw: []const u8) ?[]const u8 {
    var s = std.mem.trim(u8, raw, " ");
    if (std.mem.startsWith(u8, s, "<@") and std.mem.endsWith(u8, s, ">")) {
        const id = s[2 .. s.len - 1];
        return if (app.store.users.get(id) != null or app.store.member(server_id, id) != null) id else null;
    }
    if (std.mem.startsWith(u8, s, "@")) s = s[1..];
    // "nome#1234"
    if (std.mem.findScalar(u8, s, '#')) |h| s = s[0..h];
    if (s.len == 0) return null;
    var prefix: ?[]const u8 = null;
    var prefix_n: usize = 0;
    var it = app.store.users.map.iterator();
    while (it.next()) |e| {
        const u = e.value_ptr;
        if (app.store.member(server_id, u._id) == null) continue;
        const shown = app.store.displayName(u._id, server_id);
        if (std.ascii.eqlIgnoreCase(shown, s) or std.ascii.eqlIgnoreCase(u.username, s)) return u._id;
        if (std.ascii.startsWithIgnoreCase(shown, s) or std.ascii.startsWithIgnoreCase(u.username, s)) {
            prefix = u._id;
            prefix_n += 1;
        }
    }
    return if (prefix_n == 1) prefix else null;
}

/// Começa a busca das mensagens de `user` em `server_id` (texto opcional).
pub fn start(app: *App, server_id: []const u8, user: []const u8, text: []const u8) void {
    if (text.len > 64) return app.setNotice("o texto da busca pode ter até 64 caracteres", .{}, true);
    const sv = app.store.server(server_id) orelse return;
    free(app);
    const st = &app.ssearch;
    st.token +%= 1;
    st.server_len = @min(server_id.len, st.server_buf.len);
    @memcpy(st.server_buf[0..st.server_len], server_id[0..st.server_len]);
    st.author_len = @min(user.len, st.author_buf.len);
    @memcpy(st.author_buf[0..st.author_len], user[0..st.author_len]);
    st.query_len = text.len;
    @memcpy(st.query_buf[0..text.len], text);
    // canais com chat, na ordem da barra lateral
    var tmp = std.heap.ArenaAllocator.init(app.gpa);
    defer tmp.deinit();
    const rows = app.store.serverChannelRows(tmp.allocator(), sv) catch &.{};
    for (rows) |r| switch (r) {
        .channel => |ch| if (ch.hasChat()) {
            const id = app.gpa.dupe(u8, ch._id) catch continue;
            st.channels.append(app.gpa, id) catch app.gpa.free(id);
        },
        else => {},
    };
    st.running = st.channels.items.len > 0;
    app.openOverlay(.server_search);
    requestPage(app, null);
}

fn requestPage(app: *App, before: ?[]const u8) void {
    const st = &app.ssearch;
    if (!st.running) return;
    if (st.ci >= st.channels.items.len) {
        st.running = false;
        return;
    }
    const j = app.worker.newJob() catch {
        st.running = false;
        return;
    };
    const a = j.alloc();
    j.kind = .{ .server_search = .{
        .token = st.token,
        .channel = a.dupe(u8, st.channels.items[st.ci]) catch return,
        .author = a.dupe(u8, st.author()) catch return,
        .query = if (st.query_len > 0) a.dupe(u8, st.query()) catch return else null,
        .before = if (before) |b| a.dupe(u8, b) catch null else null,
    } };
    app.worker.submit(j);
}

/// Página chegou: guarda as mensagens (fica com o evento) e pede a próxima.
pub fn apply(app: *App, e: *ev.Event) bool {
    const r = e.kind.server_search_page;
    const st = &app.ssearch;
    if (r.token != st.token or !st.running) return false;
    if (st.ci >= st.channels.items.len or !std.mem.eql(u8, st.channels.items[st.ci], r.channel)) return false;
    app.store.apply(&e.kind, sys.nowMs()) catch {};
    st.scanned += r.scanned;
    if (r.failed) st.skipped += 1;
    var kept = false;
    if (r.data.messages.len > 0 and st.results.items.len < max_results) {
        const a = e.alloc();
        for (r.data.messages) |wm| {
            if (st.results.items.len >= max_results) break;
            const m = model.flattenMessage(a, wm) catch continue;
            insertSorted(app, .{ .msg = m, .channel = r.channel }) catch break;
            kept = true;
        }
    }
    if (kept) st.events.append(app.gpa, e) catch {
        // sem onde guardar o evento: tira os resultados que apontam para ele
        dropFrom(st, r.channel, e);
        kept = false;
    };
    // próxima página do canal, ou o próximo canal
    st.pages += 1;
    const cap: u32 = if (st.query_len > 0) max_pages_query else max_pages_history;
    var next: ?[]const u8 = r.next;
    if (next != null and st.pages >= cap) {
        st.truncated = true;
        next = null;
    }
    if (st.results.items.len >= max_results) {
        st.truncated = true;
        st.running = false;
    } else if (next) |n| {
        // o cursor vive no evento: copia antes de (talvez) destruí-lo
        var nb: [32]u8 = undefined;
        const nl = @min(n.len, nb.len);
        @memcpy(nb[0..nl], n[0..nl]);
        requestPage(app, nb[0..nl]);
    } else {
        st.ci += 1;
        st.pages = 0;
        requestPage(app, null);
    }
    app.dirty = true;
    return kept;
}

fn insertSorted(app: *App, r: Result) !void {
    const l = &app.ssearch.results;
    // mais nova primeiro (ids ULID ordenam pelo tempo)
    var i: usize = 0;
    while (i < l.items.len and !model.ulidLess(l.items[i].msg._id, r.msg._id)) i += 1;
    try l.insert(app.gpa, i, r);
}

fn dropFrom(st: *State, channel: []const u8, e: *ev.Event) void {
    _ = e;
    var i: usize = 0;
    while (i < st.results.items.len) {
        if (st.results.items[i].channel.ptr == channel.ptr) _ = st.results.orderedRemove(i) else i += 1;
    }
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const st = &app.ssearch;
    const n = st.results.items.len;
    switch (key) {
        c.SDLK_UP => if (n > 0) {
            app.overlay_sel = (app.overlay_sel + n - 1) % n;
        },
        c.SDLK_DOWN, c.SDLK_TAB => if (n > 0) {
            app.overlay_sel = (app.overlay_sel + 1) % n;
        },
        c.SDLK_PAGEUP => app.overlay_sel -|= 5,
        c.SDLK_PAGEDOWN => if (n > 0) {
            app.overlay_sel = @min(n - 1, app.overlay_sel + 5);
        },
        c.SDLK_HOME => app.overlay_sel = 0,
        c.SDLK_END => app.overlay_sel = n -| 1,
        c.SDLK_RETURN, c.SDLK_KP_ENTER => if (app.overlay_sel < n) {
            const r = st.results.items[app.overlay_sel];
            var cb: [32]u8 = undefined;
            var ib: [32]u8 = undefined;
            if (r.channel.len > cb.len or r.msg._id.len > ib.len) return;
            @memcpy(cb[0..r.channel.len], r.channel);
            @memcpy(ib[0..r.msg._id.len], r.msg._id);
            app.closeOverlay(); // para a busca e libera os resultados
            app.dirty = true;
            app.openChannel(cb[0..r.channel.len]);
            app.jumpTo(ib[0..r.msg._id.len]);
        },
        else => {},
    }
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.ssearch;
    g.cursor = null;
    const b = g.bounds();
    const h: i32 = @max(8, b.h - 6);
    const sid = st.server();
    const who = app.store.displayName(st.author(), sid);
    const srv = if (app.store.server(sid)) |sv| sv.name else "?";
    const title = if (st.query_len > 0)
        i18n.allocPrint(a, "mensagens de {s} com \"{s}\" em {s}", .{ who, st.query(), srv }) catch i18n.tr("busca")
    else
        i18n.allocPrint(a, "mensagens de {s} em {s}", .{ who, srv }) catch i18n.tr("busca");
    const inner = views.overlayBox(app, 100, h, title);

    // progresso
    const total = st.channels.items.len;
    const status = if (st.running) blk: {
        const cname = if (st.ci < total) (if (app.store.channels.get(st.channels.items[st.ci])) |cc| app.store.channelName(cc) else "?") else "";
        break :blk i18n.allocPrint(a, "procurando em #{s} ({d}/{d} canais, {d} mensagens olhadas)…", .{ cname, st.ci + 1, total, st.scanned }) catch "";
    } else i18n.allocPrint(a, "{d} canais, {d} mensagens olhadas{s}{s}", .{
        total,
        st.scanned,
        if (st.truncated) (if (st.query_len > 0) i18n.tr(" · até 300 mais recentes por canal") else i18n.tr(" · até as 1000 mais recentes de cada canal")) else "",
        if (st.skipped > 0) i18n.tr(" · canais sem acesso pulados") else "",
    }) catch "";
    _ = g.text(inner.x + 1, inner.y, status, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = st.running }, .max = inner.w - 2 });

    const list = st.results.items;
    const top = inner.y + 2;
    const avail = inner.y + inner.h - 1 - top;
    if (list.len == 0) {
        _ = g.text(inner.x + 1, top, if (st.running) i18n.tr("nada ainda…") else i18n.tr("nenhuma mensagem encontrada"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
    } else {
        const per: usize = 3;
        const rows: usize = @intCast(@max(1, @divTrunc(avail, @as(i32, per))));
        const sel = @min(app.overlay_sel, list.len - 1);
        const first = if (sel >= rows) sel + 1 - rows else 0;
        const p = views.memberPaint(app, st.author(), sid) orelse views.Paint{ .solid = t.get(.foreground) };
        var y = top;
        var i = first;
        while (i < list.len and i < first + rows) : (i += 1) {
            const r = &list[i];
            const m = &r.msg;
            const is_sel = i == sel;
            if (is_sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 2 }, t.tuiColor(.selection_bg));
            if (is_sel) _ = g.text(inner.x, y, t.glyph(.selected), .{ .fg = t.get(.accent), .max = 1 });
            var x = inner.x + 2;
            const cname = if (app.store.channels.get(r.channel)) |cc| app.store.channelName(cc) else "?";
            x += g.text(x, y, std.fmt.allocPrint(a, "#{s}", .{cname}) catch "#", .{ .fg = t.tuiColor(.link), .style = .{ .bold = true }, .max = 28 });
            x += 2;
            const name = if (m.masquerade) |mq| mq.name orelse who else who;
            x += views.drawPainted(g, x, y, name, p, .{ .fg = t.get(.foreground), .style = .{ .bold = true }, .max = 28 });
            const lt = sys.localTime(model.ulidTimestamp(m._id) orelse 0);
            _ = g.text(x + 2, y, std.fmt.allocPrint(a, "{d:0>2}/{d:0>2}/{d} {d:0>2}:{d:0>2}", .{ lt.day, lt.mon, lt.year, lt.hour, lt.min }) catch "", .{ .fg = t.tuiColor(.timestamp) });
            const body = if (m.content) |ct| views.plainInline(app, a, ct, sid) else if (m.attachments) |at| (i18n.allocPrint(a, "[{d} anexo(s)]", .{at.len}) catch "") else "";
            _ = g.text(inner.x + 2, y + 1, body, .{ .fg = if (is_sel) t.get(.foreground) else t.get(.secondary_foreground), .max = inner.w - 3 });
            app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 2 }, .{ .list_item = i });
            y += @intCast(per);
        }
    }
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, &.{ .{ .k = std.fmt.allocPrint(a, "{d}", .{list.len}) catch "", .label = i18n.tr("resultado(s)") }, views.act_nav, views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("vai até a mensagem")), views.act_esc_close });
}
