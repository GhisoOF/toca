//! Busca de mensagens no canal (Ctrl+F, /buscar) e mensagens fixadas
//! (/fixadas, paleta), as duas na mesma rota
//! (`POST /channels/{id}/search`, com `pinned: true` para as fixadas).
//! Enter vai até a mensagem no chat (puxa histórico se precisar).
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const ev = @import("../events.zig");
const model = @import("../net/model.zig");
const views = @import("views.zig");
const sys = @import("../util/sys.zig");

pub const State = struct {
    /// evento com o resultado (o App fica dono; libera ao trocar/fechar)
    ev: ?*ev.Event = null,
    msgs: []const model.Message = &.{},
    loading: bool = false,
    pinned: bool = false,
    query_buf: [128]u8 = undefined,
    query_len: usize = 0,

    pub fn query(s: *const State) []const u8 {
        return s.query_buf[0..s.query_len];
    }
};

pub fn free(app: *App) void {
    const st = &app.search;
    if (st.ev) |e| e.destroy(app.gpa);
    st.ev = null;
    st.msgs = &.{};
}

/// Busca `q` (ou as fixadas, se `pinned`) no canal aberto.
pub fn start(app: *App, q: []const u8, pinned: bool) void {
    const ch = app.sel_channel orelse return app.setNotice("abra um canal primeiro", .{}, true);
    const query = std.mem.trim(u8, q, " ");
    if (!pinned and (query.len == 0 or query.len > 64)) return app.setNotice("a busca precisa de 1 a 64 caracteres", .{}, true);
    free(app);
    const st = &app.search;
    st.pinned = pinned;
    st.loading = true;
    st.query_len = @min(query.len, st.query_buf.len);
    @memcpy(st.query_buf[0..st.query_len], query[0..st.query_len]);
    const j = app.worker.newJob() catch return;
    const a = j.alloc();
    j.kind = .{ .search = .{ .channel = a.dupe(u8, ch) catch return, .query = a.dupe(u8, query) catch return, .pinned = pinned } };
    app.worker.submit(j);
    app.openOverlay(.search);
}

/// Chegou o resultado: fica com o evento (true = o App não destrói).
pub fn apply(app: *App, e: *ev.Event) bool {
    const r = e.kind.search_results;
    const st = &app.search;
    // resposta velha (de outro canal ou já fechada)
    if (app.overlay != .search) return false;
    if (app.sel_channel == null or !std.mem.eql(u8, app.sel_channel.?, r.channel)) return false;
    app.store.apply(&e.kind, sys.nowMs()) catch {};
    const a = e.alloc();
    const out = a.alloc(model.Message, r.data.messages.len) catch return false;
    for (r.data.messages, out) |wm, *m| m.* = model.flattenMessage(a, wm) catch return false;
    // fixadas e "recente" vêm da mais nova para a mais velha; mantém a ordem
    free(app);
    st.ev = e;
    st.msgs = out;
    st.loading = false;
    app.overlay_sel = 0;
    app.dirty = true;
    return true;
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const st = &app.search;
    const n = st.msgs.len;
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
        c.SDLK_RETURN, c.SDLK_KP_ENTER => if (app.overlay_sel < n) {
            var idb: [32]u8 = undefined;
            const id = st.msgs[app.overlay_sel]._id;
            if (id.len > idb.len) return;
            @memcpy(idb[0..id.len], id);
            app.closeOverlay();
            app.jumpTo(idb[0..id.len]);
        },
        else => {},
    }
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.search;
    g.cursor = null;
    const b = g.bounds();
    const h: i32 = @max(8, b.h - 8);
    const ch_name = if (app.currentChannel()) |cc| app.store.channelName(cc) else "?";
    const title = if (st.pinned)
        i18n.allocPrint(a, "fixadas · #{s}", .{ch_name}) catch i18n.tr("fixadas")
    else
        i18n.allocPrint(a, "busca · \"{s}\" em #{s}", .{ st.query(), ch_name }) catch i18n.tr("busca");
    const inner = views.overlayBox(app, 96, h, title);
    var y = inner.y;
    if (st.loading) {
        _ = g.text(inner.x + 1, y, i18n.tr("buscando…"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
        return;
    }
    if (st.msgs.len == 0) {
        _ = g.text(inner.x + 1, y, if (st.pinned) i18n.tr("nenhuma mensagem fixada neste canal") else i18n.tr("nada encontrado"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true } });
        return;
    }
    const per: usize = 3; // nome+data, texto, espaço
    const rows: usize = @intCast(@max(1, @divTrunc(inner.h - 1, @as(i32, per))));
    const sel = @min(app.overlay_sel, st.msgs.len - 1);
    const first = if (sel >= rows) sel + 1 - rows else 0;
    const sid = if (app.currentChannel()) |cc| cc.server else null;
    var i = first;
    while (i < st.msgs.len and i < first + rows) : (i += 1) {
        const m = &st.msgs[i];
        const is_sel = i == sel;
        if (is_sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 2 }, t.tuiColor(.selection_bg));
        if (is_sel) _ = g.text(inner.x, y, t.glyph(.selected), .{ .fg = t.get(.accent), .max = 1 });
        const who = if (m.masquerade) |mq| mq.name orelse app.store.displayName(m.author, sid) else app.store.displayName(m.author, sid);
        const p = views.memberPaint(app, m.author, sid) orelse views.Paint{ .solid = t.get(.foreground) };
        var x = inner.x + 2;
        x += views.drawPainted(g, x, y, who, p, .{ .fg = t.get(.foreground), .style = .{ .bold = true }, .max = 30 });
        const ms = model.ulidTimestamp(m._id) orelse 0;
        const lt = sys.localTime(ms);
        _ = g.text(x + 2, y, std.fmt.allocPrint(a, "{d:0>2}/{d:0>2}/{d} {d:0>2}:{d:0>2}", .{ lt.day, lt.mon, lt.year, lt.hour, lt.min }) catch "", .{ .fg = t.tuiColor(.timestamp) });
        if (m.pinned and !st.pinned) _ = g.textRight(inner.x + inner.w - 1, y, i18n.tr("[fixada]"), .{ .fg = t.get(.warning) });
        const body = if (m.content) |ct| views.plainInline(app, a, ct, sid) else if (m.attachments) |at| (i18n.allocPrint(a, "[{d} anexo(s)]", .{at.len}) catch "") else "";
        _ = g.text(inner.x + 2, y + 1, body, .{ .fg = if (is_sel) t.get(.foreground) else t.get(.secondary_foreground), .max = inner.w - 3 });
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 2 }, .{ .list_item = i });
        y += @intCast(per);
    }
    _ = views.drawActs(app, .{ .x = inner.x + 1, .y = inner.y + inner.h - 1, .w = inner.w - 2, .h = 1 }, &.{ .{ .k = std.fmt.allocPrint(a, "{d}", .{st.msgs.len}) catch "", .label = i18n.tr("resultado(s)") }, views.act_nav, views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("vai até a mensagem")), views.act_esc_close });
}
