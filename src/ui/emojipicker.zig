//! Seletor de emoji: uma grade com busca, usada para reagir a uma mensagem
//! (`+`, menu da mensagem ou o "+" ao lado das reações) e para pôr um emoji no
//! campo (Alt+E, /emoji ou o botão do campo). Seções, na ordem: as reações que
//! a mensagem já tem, recentes, emojis dos servidores (o aberto primeiro) e as
//! categorias unicode.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const appm = @import("../app.zig");
const App = appm.App;
const model = @import("../net/model.zig");
const views = @import("views.zig");
const emoji = @import("emoji.zig");
const width = @import("width.zig");
const matchScore = @import("complete.zig").matchScore;
const Rect = @import("grid.zig").Rect;
const Color = @import("../theme/color.zig").Color;

/// Emojis guardados em "recentes" (duas linhas da grade).
pub const max_recent = 36;
/// Colunas de cada emoji: 2 do desenho e 1 de folga de cada lado.
const cell_w = 4;

pub const Target = enum { react, insert };

pub const State = struct {
    /// cópias feitas ao abrir: reação nova ou emoji usado enquanto a janela
    /// está aberta não podem mudar a grade debaixo do cursor
    arena: ?std.heap.ArenaAllocator = null,
    target: Target = .insert,
    channel: []const u8 = "",
    msg: []const u8 = "",
    on_msg: []const []const u8 = &.{},
    recents: []const []const u8 = &.{},
    /// a mensagem só aceita as reações de `on_msg`
    only: bool = false,
    sel: usize = 0,
    /// primeira linha visível (títulos contam)
    top: i32 = 0,
    /// o teclado mexeu: mostra o escolhido (a roda do mouse rola livre)
    reveal: bool = true,
    /// do último frame
    box: Rect = .{},
    cols: usize = 1,
    vis: i32 = 1,

    pub fn deinit(st: *State) void {
        if (st.arena) |*a| a.deinit();
        st.* = .{};
    }
};

const Entry = struct {
    /// o que vai no fio: o emoji unicode ou o id do emoji do servidor
    e: []const u8,
    names: []const u8 = "",
    custom: bool = false,
};

const Icon = union(enum) { emoji: []const u8, server: *const model.StoredServer };

const Section = struct { title: []const u8, icon: Icon, first: usize, len: usize };

const List = struct { sections: []const Section, entries: []const Entry };

// ------------------------------------------------------------------ abrir

fn reset(app: *App, target: Target) std.mem.Allocator {
    const st = &app.epick;
    st.deinit();
    st.arena = .init(app.gpa);
    st.target = target;
    return st.arena.?.allocator();
}

fn copyList(a: std.mem.Allocator, src: []const []const u8) []const []const u8 {
    const out = a.alloc([]const u8, src.len) catch return &.{};
    for (src, out) |s, *d| d.* = a.dupe(u8, s) catch return &.{};
    return out;
}

/// Escolher um emoji para a mensagem que está sendo escrita.
pub fn openInsert(app: *App) void {
    const ch = app.currentChannel() orelse return app.setNotice("abra um canal primeiro", .{}, true);
    if (!ch.hasChat()) return app.setNotice("este canal não tem chat de texto", .{}, true);
    app.closeOverlay();
    const a = reset(app, .insert);
    app.epick.recents = copyList(a, app.cfg.recent_emojis orelse &.{});
    app.openOverlay(.emoji_picker);
}

/// Escolher a reação para a mensagem `id` do canal aberto.
pub fn openReact(app: *App, id: []const u8) void {
    const ch = app.sel_channel orelse return;
    const m = app.store.message(ch, id) orelse return;
    if (m.pending or m.failed) return app.setNotice("essa mensagem ainda não chegou ao servidor", .{}, true);
    const a = reset(app, .react);
    const st = &app.epick;
    // copia antes de fechar o que estiver aberto: `id` pode ser de lá
    st.channel = a.dupe(u8, ch) catch return;
    st.msg = a.dupe(u8, id) catch return;
    const list = emoji.shown(app.fa(), m) catch &.{};
    const on = a.alloc([]const u8, list.len) catch return;
    for (list, on) |r, *d| d.* = a.dupe(u8, r.emoji) catch return;
    st.on_msg = on;
    st.only = if (m.interactions) |i| i.restrict_reactions else false;
    st.recents = copyList(a, app.cfg.recent_emojis orelse &.{});
    app.closeOverlay();
    app.openOverlay(.emoji_picker);
}

// ------------------------------------------------------------------ lista

/// Id de emoji do servidor (ULID), e não um emoji unicode.
pub fn isCustomId(e: []const u8) bool {
    if (e.len != 26) return false;
    for (e) |ch| if (!std.ascii.isAlphanumeric(ch)) return false;
    return true;
}

const Builder = struct {
    a: std.mem.Allocator,
    entries: std.ArrayList(Entry) = .empty,
    sections: std.ArrayList(Section) = .empty,

    fn begin(b: *Builder, title: []const u8, icon: Icon) void {
        b.end();
        b.sections.append(b.a, .{ .title = title, .icon = icon, .first = b.entries.items.len, .len = 0 }) catch {};
    }

    fn add(b: *Builder, e: Entry) void {
        b.entries.append(b.a, e) catch {};
    }

    /// Fecha a seção aberta; vazia, some.
    fn end(b: *Builder) void {
        const s = b.sections.items;
        if (s.len == 0) return;
        const last = &s[s.len - 1];
        last.len = b.entries.items.len - last.first;
        if (last.len == 0) b.sections.items.len -= 1;
    }
};

/// Emoji guardado (reação ou recente) → item da grade.
fn known(app: *App, a: std.mem.Allocator, e: []const u8) ?Entry {
    if (app.store.emojis.get(e)) |x| return .{ .e = e, .names = a.dupe(u8, x.name) catch "", .custom = true };
    if (emoji.byEmoji(e)) |x| return .{ .e = e, .names = x.shownNames() };
    return null;
}

const Found = struct { e: Entry, score: u8 };

fn byScore(_: void, x: Found, y: Found) bool {
    return x.score < y.score;
}

/// Busca com os separadores trocados por `to`: "chorando de rir" acha
/// chorando-de-rir (unicode) e "zig lagarto" acha zig_lagarto (servidor).
fn joined(a: std.mem.Allocator, q: []const u8, to: u8) []const u8 {
    const out = a.dupe(u8, q) catch return q;
    for (out) |*ch| if (ch.* == ' ' or ch.* == '-' or ch.* == '_') {
        ch.* = to;
    };
    return out;
}

/// Emojis de um servidor, por nome (o mapa do store não tem ordem).
fn serverEmojis(app: *App, a: std.mem.Allocator, sid: []const u8) []const Entry {
    var out: std.ArrayList(Entry) = .empty;
    var it = app.store.emojis.map.iterator();
    while (it.next()) |x| {
        if (!std.mem.eql(u8, x.value_ptr.server, sid)) continue;
        // cópia no arena do frame: o clique usa a grade do último frame, e um
        // evento pode ter apagado o emoji do store até lá
        out.append(a, .{ .e = a.dupe(u8, x.key_ptr.*) catch break, .names = a.dupe(u8, x.value_ptr.name) catch break, .custom = true }) catch break;
    }
    std.mem.sort(Entry, out.items, {}, struct {
        fn lt(_: void, x: Entry, y: Entry) bool {
            return switch (std.mem.order(u8, x.names, y.names)) {
                .lt => true,
                .gt => false,
                .eq => std.mem.lessThan(u8, x.e, y.e),
            };
        }
    }.lt);
    return out.items;
}

/// Servidores na ordem do seletor: o aberto primeiro.
fn servers(app: *App, a: std.mem.Allocator) []const *const model.StoredServer {
    var out: std.ArrayList(*const model.StoredServer) = .empty;
    const cur = app.currentServer();
    if (cur) |s| out.append(a, s) catch {};
    for (app.store.servers.items) |*s| {
        if (cur) |x| if (std.mem.eql(u8, x._id, s._id)) continue;
        out.append(a, s) catch break;
    }
    return out.items;
}

fn build(app: *App) List {
    const a = app.fa();
    const st = &app.epick;
    const q = std.mem.trim(u8, app.overlay_input.slice(), " :");
    var b: Builder = .{ .a = a };
    if (q.len > 0) {
        search(app, &b, q);
    } else {
        if (st.on_msg.len > 0) {
            b.begin(if (st.only) i18n.tr("esta mensagem só aceita estas") else i18n.tr("nesta mensagem"), .{ .emoji = "💬" });
            // emoji de um servidor em que não estou: sem nome, mas dá para somar
            for (st.on_msg) |e| b.add(known(app, a, e) orelse .{ .e = e, .custom = isCustomId(e) });
        }
        if (!st.only) {
            b.begin(i18n.tr("recentes"), .{ .emoji = "🕒" });
            for (st.recents) |e| if (known(app, a, e)) |x| b.add(x);
            for (servers(app, a)) |s| {
                b.begin(s.name, .{ .server = s });
                b.entries.appendSlice(a, serverEmojis(app, a, s._id)) catch {};
            }
            var section: []const u8 = "";
            var it = emoji.iter();
            while (it.next()) |x| {
                // o ícone da seção é o primeiro emoji dela
                if (!std.mem.eql(u8, x.section, section)) {
                    section = x.section;
                    b.begin(i18n.dyn(section), .{ .emoji = x.emoji });
                }
                // 🧑‍🚀 sairia só como 🧑, igual a dezenas de outros: fica para a
                // busca, onde o nome diz qual é
                if (!emoji.isSequence(x.emoji)) b.add(.{ .e = x.emoji, .names = x.shownNames() });
            }
        }
    }
    b.end();
    return .{ .sections = b.sections.items, .entries = b.entries.items };
}

/// Nome igual à busca vem antes de nome que só começa com ela: "gato" mostra
/// primeiro 🐱, e não 😺 (gato-feliz).
fn rank(m: emoji.Item.Match, q: []const u8) u8 {
    return if (m.name.len == q.len) 0 else m.score + 1;
}

fn search(app: *App, b: *Builder, typed: []const u8) void {
    const a = b.a;
    const st = &app.epick;
    var fb: [128]u8 = undefined;
    const q = emoji.fold(&fb, typed);
    if (q.len == 0) return;
    const q_uni = joined(a, q, '-');
    const q_srv = joined(a, q, '_');
    var found: std.ArrayList(Found) = .empty;
    if (st.only) {
        for (st.on_msg) |e| {
            const x = known(app, a, e) orelse continue;
            const score = if (x.custom)
                matchScore(x.names, q_srv) orelse continue
            else
                rank((emoji.byEmoji(e) orelse continue).match(q_uni) orelse continue, q);
            found.append(a, .{ .e = x, .score = score }) catch break;
        }
        return flush(b, &found, i18n.tr("resultados"), "🔍");
    }
    for (servers(app, a)) |s| for (serverEmojis(app, a, s._id)) |x| {
        const sc = matchScore(x.names, q_srv) orelse matchScore(x.names, q_uni) orelse continue;
        found.append(a, .{ .e = x, .score = sc }) catch break;
    };
    flush(b, &found, i18n.tr("dos servidores"), "🏠");
    // emoji colado ou digitado pelo método de entrada vale como busca
    const pasted = !std.ascii.isAscii(q[0]);
    var it = emoji.iter();
    while (it.next()) |x| {
        const sc: u8 = if (pasted) (if (emoji.same(x.emoji, q)) 0 else continue) else rank(x.match(q_uni) orelse continue, q);
        found.append(a, .{ .e = .{ .e = x.emoji, .names = x.shownNames() }, .score = sc }) catch break;
    }
    // fora da tabela (tom de pele, por exemplo): manda como veio
    if (pasted and found.items.len == 0 and q.len <= 64) found.append(a, .{ .e = .{ .e = a.dupe(u8, q) catch q }, .score = 0 }) catch {};
    flush(b, &found, i18n.tr("resultados"), "🔍");
}

fn flush(b: *Builder, found: *std.ArrayList(Found), title: []const u8, icon: []const u8) void {
    std.mem.sort(Found, found.items, {}, byScore);
    b.begin(title, .{ .emoji = icon });
    for (found.items) |f| b.add(f.e);
    found.clearRetainingCapacity();
}

// ------------------------------------------------------------------ grade

fn rowsOf(len: usize, cols: usize) usize {
    return (len + cols - 1) / cols;
}

fn sectionOf(secs: []const Section, idx: usize) usize {
    for (secs, 0..) |s, i| if (idx < s.first + s.len) return i;
    return secs.len -| 1;
}

/// Linha do item na grade inteira (cada seção tem uma linha de título).
fn rowAt(secs: []const Section, cols: usize, idx: usize) i32 {
    var row: usize = 0;
    for (secs) |s| {
        if (idx < s.first + s.len) return @intCast(row + 1 + (idx - s.first) / cols);
        row += 1 + rowsOf(s.len, cols);
    }
    return 0;
}

fn totalRows(secs: []const Section, cols: usize) i32 {
    var row: usize = 0;
    for (secs) |s| row += 1 + rowsOf(s.len, cols);
    return @intCast(row);
}

/// ↑/↓ mantendo a coluna; numa linha mais curta, vai para o último dela.
fn vertical(secs: []const Section, cols: usize, idx: usize, down: bool) usize {
    if (secs.len == 0) return 0;
    const si = sectionOf(secs, idx);
    const s = secs[si];
    const off = idx - s.first;
    const col = off % cols;
    const row = off / cols;
    if (down) {
        if (row + 1 < rowsOf(s.len, cols)) return s.first + @min(off + cols, s.len - 1);
        if (si + 1 >= secs.len) return idx;
        const n = secs[si + 1];
        return n.first + @min(col, n.len - 1);
    }
    if (row > 0) return idx - cols;
    if (si == 0) return idx;
    const p = secs[si - 1];
    return p.first + @min((rowsOf(p.len, cols) - 1) * cols + col, p.len - 1);
}

// ------------------------------------------------------------------ desenho

/// Um emoji em 2 colunas (o do servidor como imagem; carregando ou sem
/// imagens, as iniciais do nome).
fn drawEmoji(app: *App, x: i32, y: i32, e: Entry, bg: Color) void {
    const g = &app.grid;
    const t = &app.theme;
    if (!e.custom) {
        // centraliza os que ocupam uma coluna só (ex.: 1️⃣)
        const pad: i32 = if (width.strWidth(e.e) == 1) 1 else 0;
        _ = g.text(x + pad, y, e.e, .{ .fg = t.get(.foreground), .bg = bg, .max = 2 - pad, .ellipsis = false });
        return;
    }
    switch (app.media.lookup(.emojis, e.e)) {
        .ready => |r| g.image(.{ .key = r.key, .rect = .{ .x = x, .y = y, .w = 2, .h = 1 } }),
        else => _ = g.text(x, y, if (e.names.len > 0) e.names else "?", .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = 2, .ellipsis = false }),
    }
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.epick;
    const bg = t.get(.secondary_background);
    var title: []const u8 = "emoji";
    if (st.target == .react) {
        const m = app.store.message(st.channel, st.msg) orelse {
            app.closeOverlay();
            return app.setNotice("a mensagem foi apagada", .{}, true);
        };
        title = i18n.allocPrint(a, "reagir a {s}", .{views.authorName(app, m, if (app.currentServer()) |s| s._id else null)}) catch title;
    }
    const inner = views.overlayBox(app, @min(80, g.w - 2), @min(26, g.h - 2), title);
    st.box = .{ .x = inner.x - 2, .y = inner.y - 1, .w = inner.w + 4, .h = inner.h + 2 };
    if (inner.h < 7 or inner.w < 12) return;

    // busca
    _ = g.text(inner.x, inner.y, t.glyph(.prompt), .{ .fg = t.get(.accent), .style = .{ .bold = true } });
    app.overlay_input.render(g, .{ .x = inner.x + 2, .y = inner.y, .w = inner.w - 2, .h = 1 }, .{
        .fg = t.get(.foreground),
        .placeholder = i18n.tr("procurar pelo nome (coração, joia, heart…) ou colar um emoji"),
        .placeholder_fg = t.get(.tertiary_foreground),
    });

    const list = build(app);
    const n = list.entries.len;
    if (st.sel >= n) st.sel = n -| 1;
    const cur: ?Entry = if (n > 0) list.entries[st.sel] else null;
    const mine = if (cur) |x| if (reactionOf(app, x.e)) |r| emoji.hasUser(r.users, app.store.self_id) else false else false;

    // rodapé: o escolhido (nome, de onde é, quem reagiu) e os botões
    var acts: std.ArrayList(views.Act) = .empty;
    if (cur != null) acts.append(a, views.actKey(c.SDLK_RETURN, "Enter", if (st.target == .insert) i18n.tr("põe no campo") else if (mine) i18n.tr("tira a sua reação") else i18n.tr("reage"))) catch {};
    if (cur != null and st.target == .insert) acts.append(a, .{ .k = "Shift+Enter", .label = i18n.tr("põe e continua") }) catch {};
    acts.append(a, .{ .k = "↑↓←→", .label = i18n.tr("escolhe") }) catch {};
    if (list.sections.len > 1) acts.append(a, views.actKey(c.SDLK_TAB, "Tab", i18n.tr("próxima seção"))) catch {};
    acts.append(a, views.act_esc_close) catch {};
    const ar = views.drawActs(app, .{ .x = inner.x, .y = inner.y + 4, .w = inner.w, .h = inner.h - 4 }, acts.items);
    const info_y = inner.y + inner.h - ar - 1;
    if (cur) |x| drawInfo(app, .{ .x = inner.x, .y = info_y, .w = inner.w, .h = 1 }, x) else {
        _ = g.text(inner.x, inner.y + 3, i18n.tr("nenhum emoji com esse nome"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = inner.w });
        return;
    }

    // seções: um ícone clicável para cada
    const now = sectionOf(list.sections, st.sel);
    drawSections(app, .{ .x = inner.x, .y = inner.y + 1, .w = inner.w, .h = 1 }, list.sections, now);

    // grade
    const area: Rect = .{ .x = inner.x, .y = inner.y + 2, .w = inner.w - 1, .h = info_y - inner.y - 2 };
    if (area.h <= 0) return;
    const cols: usize = @intCast(@max(1, @divTrunc(area.w, cell_w)));
    st.cols = cols;
    st.vis = area.h;
    const total = totalRows(list.sections, cols);
    if (st.reveal) {
        st.reveal = false;
        const row = rowAt(list.sections, cols, st.sel);
        // na primeira linha da seção, mostra o título junto
        const first = st.sel - list.sections[now].first < cols;
        const want = if (first) row - 1 else row;
        if (row >= st.top + area.h) st.top = row - area.h + 1;
        if (want < st.top) st.top = want;
    }
    st.top = std.math.clamp(st.top, 0, @max(0, total - area.h));
    var row: i32 = 0;
    for (list.sections) |s| {
        if (row >= st.top and row < st.top + area.h) _ = g.text(area.x, area.y + row - st.top, s.title, .{ .fg = t.get(.tertiary_foreground), .style = .{ .bold = true }, .max = area.w });
        row += 1;
        for (list.entries[s.first..][0..s.len], 0..) |x, k| {
            const y = row + @as(i32, @intCast(k / cols)) - st.top;
            // só o que está à vista (a imagem do servidor é baixada ao desenhar)
            if (y < 0) continue;
            if (y >= area.h) break;
            const r: Rect = .{ .x = area.x + @as(i32, @intCast(k % cols)) * cell_w, .y = area.y + y, .w = cell_w, .h = 1 };
            const idx = s.first + k;
            const used = if (reactionOf(app, x.e)) |rr| emoji.hasUser(rr.users, app.store.self_id) else false;
            const cbg = if (idx == st.sel) t.get(.accent) else if (used) t.get(.block).over(bg) else bg;
            g.fill(r, cbg);
            drawEmoji(app, r.x + 1, r.y, x, cbg);
            app.addHit(r, .{ .emoji = .{ .idx = idx, .e = x.e } });
        }
        row += @intCast(rowsOf(s.len, cols));
    }
    if (total > area.h) {
        const sx = inner.x + inner.w - 1;
        const th = @max(1, @divTrunc(area.h * area.h, total));
        const ty = @divTrunc(st.top * (area.h - th), @max(1, total - area.h));
        var i: i32 = 0;
        while (i < area.h) : (i += 1) {
            const on = i >= ty and i < ty + th;
            _ = g.text(sx, area.y + i, t.glyph(if (on) .scroll_thumb else .scroll_track), .{ .fg = if (on) t.get(.scrollbar_thumb) else t.tuiColor(.border), .bg = bg, .max = 1, .ellipsis = false });
        }
    }
}

fn drawSections(app: *App, r: Rect, secs: []const Section, now: usize) void {
    const g = &app.grid;
    const t = &app.theme;
    const fit: usize = @intCast(@max(1, @divTrunc(r.w, cell_w)));
    // muitos servidores: a janela dos ícones acompanha a seção atual
    const start = if (now >= fit) now - fit + 1 else 0;
    for (secs[start..@min(secs.len, start + fit)], start..) |s, i| {
        const x = r.x + @as(i32, @intCast(i - start)) * cell_w;
        const cbg = if (i == now) t.tuiColor(.selection_bg) else t.get(.secondary_background);
        g.fill(.{ .x = x, .y = r.y, .w = cell_w, .h = 1 }, cbg);
        switch (s.icon) {
            .emoji => |e| _ = g.text(x + 1, r.y, e, .{ .fg = t.get(.foreground), .bg = cbg, .max = 2, .ellipsis = false }),
            .server => |sv| views.drawThumb(app, x + 1, r.y, .icons, sv.icon, sv._id, sv.name),
        }
        app.addHit(.{ .x = x, .y = r.y, .w = cell_w, .h = 1 }, .{ .emoji_section = i });
    }
}

fn drawInfo(app: *App, r: Rect, x: Entry) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const bg = t.get(.secondary_background);
    var cx = r.x + 1;
    if (x.custom) {
        drawEmoji(app, cx, r.y, x, bg);
        cx += 3;
    } else cx += g.text(cx, r.y, x.e, .{ .fg = t.get(.foreground), .bg = bg, .max = 10, .ellipsis = false }) + 1;
    const right = r.x + r.w;
    var names = std.mem.splitScalar(u8, x.names, ' ');
    while (names.next()) |nm| if (nm.len > 0 and right - cx > 4) {
        cx += g.text(cx, r.y, std.fmt.allocPrint(a, ":{s}:", .{nm}) catch "", .{ .fg = t.get(.foreground), .bg = bg, .style = .{ .bold = true }, .max = right - cx }) + 1;
    };
    var extra: []const u8 = "";
    if (reactionOf(app, x.e)) |rr| if (rr.users.len > 0) {
        extra = std.fmt.allocPrint(a, "· {s}", .{whoReacted(app, a, rr.users)}) catch "";
    };
    if (extra.len == 0 and x.custom) if (app.store.emojis.get(x.e)) |se| if (app.store.server(se.server)) |sv| {
        extra = i18n.allocPrint(a, "· de {s}", .{sv.name}) catch "";
    };
    if (right - cx > 4) _ = g.text(cx, r.y, extra, .{ .fg = t.get(.tertiary_foreground), .bg = bg, .max = right - cx });
}

/// Reação `e` na mensagem do seletor, com os usuários de agora.
fn reactionOf(app: *App, e: []const u8) ?*const model.Reaction {
    const st = &app.epick;
    if (st.target != .react) return null;
    const m = app.store.message(st.channel, st.msg) orelse return null;
    for (m.reactions) |*r| if (emoji.same(r.emoji, e)) return r;
    return null;
}

/// "você, Ana e mais 3"
fn whoReacted(app: *App, a: std.mem.Allocator, users: []const []const u8) []const u8 {
    const sid = if (app.currentServer()) |s| s._id else null;
    var out: std.ArrayList(u8) = .empty;
    const show = if (users.len <= 3) users.len else 2;
    // eu primeiro, os outros na ordem em que reagiram
    var n: usize = 0;
    if (emoji.hasUser(users, app.store.self_id)) {
        out.appendSlice(a, i18n.tr("você")) catch {};
        n = 1;
    }
    for (users) |u| {
        if (n >= show) break;
        if (std.mem.eql(u8, u, app.store.self_id)) continue;
        if (n > 0) out.appendSlice(a, if (n + 1 == users.len) " e " else ", ") catch {};
        out.appendSlice(a, app.store.displayName(u, sid)) catch {};
        n += 1;
    }
    if (users.len > n) out.appendSlice(a, i18n.allocPrint(a, " e mais {d}", .{users.len - n}) catch "") catch {};
    return out.items;
}

// ------------------------------------------------------------------ entrada

fn select(app: *App, idx: usize) void {
    app.epick.sel = idx;
    app.epick.reveal = true;
    app.dirty = true;
}

/// Reage ou põe no campo. `keep`: a janela continua aberta (só no campo).
fn pick(app: *App, e: []const u8, keep: bool) void {
    const st = &app.epick;
    switch (st.target) {
        .react => {
            app.toggleReaction(st.channel, st.msg, e);
            app.closeOverlay();
        },
        .insert => {
            app.insertEmoji(e);
            if (keep) return;
            app.closeOverlay();
            app.focusInput();
        },
    }
}

fn jump(app: *App, secs: []const Section, i: usize) void {
    if (i < secs.len) select(app, secs[i].first);
}

pub fn onKey(app: *App, key: c.SDL_Keycode, ctrl: bool, shift: bool) void {
    const st = &app.epick;
    const in = &app.overlay_input;
    const list = build(app);
    const n = list.entries.len;
    if (n > 0 and st.sel >= n) st.sel = n - 1;
    const secs = list.sections;
    switch (key) {
        c.SDLK_BACKSPACE => {
            if (ctrl) in.killWord() else in.backspace();
            return select(app, 0);
        },
        c.SDLK_u, c.SDLK_w, c.SDLK_v => {
            if (!ctrl) return;
            if (key == c.SDLK_u) in.killToStart() else if (key == c.SDLK_w) in.killWord() else app.paste(in);
            return select(app, 0);
        },
        else => {},
    }
    if (n == 0) return;
    switch (key) {
        c.SDLK_LEFT => select(app, st.sel -| 1),
        c.SDLK_RIGHT => select(app, @min(st.sel + 1, n - 1)),
        c.SDLK_UP => select(app, vertical(secs, st.cols, st.sel, false)),
        c.SDLK_DOWN => select(app, vertical(secs, st.cols, st.sel, true)),
        c.SDLK_PAGEUP, c.SDLK_PAGEDOWN => {
            var idx = st.sel;
            var k: i32 = @max(1, st.vis - 2);
            while (k > 0) : (k -= 1) idx = vertical(secs, st.cols, idx, key == c.SDLK_PAGEDOWN);
            select(app, idx);
        },
        c.SDLK_HOME => select(app, 0),
        c.SDLK_END => select(app, n - 1),
        c.SDLK_TAB => {
            const i = sectionOf(secs, st.sel);
            jump(app, secs, if (shift) (i + secs.len - 1) % secs.len else (i + 1) % secs.len);
        },
        c.SDLK_RETURN, c.SDLK_KP_ENTER => pick(app, list.entries[st.sel].e, shift),
        else => {},
    }
}

pub fn onText(app: *App, txt: []const u8) void {
    app.overlay_input.insert(txt);
    select(app, 0);
}

pub fn click(app: *App, x: i32, y: i32) void {
    if (!app.epick.box.contains(x, y)) return app.closeOverlay();
    const hit = app.hitAt(x, y) orelse return;
    switch (hit) {
        .emoji => |h| pick(app, h.e, (c.SDL_GetModState() & c.KMOD_SHIFT) != 0),
        .emoji_section => |i| jump(app, build(app).sections, i),
        else => {},
    }
}

/// O emoji sob o mouse vira o escolhido (o rodapé mostra o nome dele).
pub fn hover(app: *App, x: i32, y: i32) void {
    const hit = app.hitAt(x, y) orelse return;
    if (hit != .emoji or hit.emoji.idx == app.epick.sel) return;
    app.epick.sel = hit.emoji.idx;
    app.dirty = true;
}

pub fn wheel(app: *App, dy: i32) void {
    app.epick.top = @max(0, app.epick.top - dy * 3);
    app.dirty = true;
}

// ------------------------------------------------------------------ testes

test "andar na grade entre seções" {
    const t = std.testing;
    const ic: Icon = .{ .emoji = "" };
    // 3 colunas: [0 1] · [2 3 4 / 5 6] · [7]
    const secs = [_]Section{
        .{ .title = "a", .icon = ic, .first = 0, .len = 2 },
        .{ .title = "b", .icon = ic, .first = 2, .len = 5 },
        .{ .title = "c", .icon = ic, .first = 7, .len = 1 },
    };
    try t.expectEqual(@as(i32, 7), totalRows(&secs, 3));
    try t.expectEqual(@as(i32, 1), rowAt(&secs, 3, 1));
    try t.expectEqual(@as(i32, 3), rowAt(&secs, 3, 4));
    try t.expectEqual(@as(i32, 4), rowAt(&secs, 3, 5));
    try t.expectEqual(@as(i32, 6), rowAt(&secs, 3, 7));
    // desce mantendo a coluna; linha curta vai para o último
    try t.expectEqual(@as(usize, 3), vertical(&secs, 3, 1, true));
    try t.expectEqual(@as(usize, 6), vertical(&secs, 3, 4, true));
    try t.expectEqual(@as(usize, 7), vertical(&secs, 3, 6, true));
    try t.expectEqual(@as(usize, 7), vertical(&secs, 3, 7, true));
    // sobe
    try t.expectEqual(@as(usize, 5), vertical(&secs, 3, 7, false));
    try t.expectEqual(@as(usize, 3), vertical(&secs, 3, 6, false));
    try t.expectEqual(@as(usize, 1), vertical(&secs, 3, 4, false));
    try t.expectEqual(@as(usize, 0), vertical(&secs, 3, 0, false));
    try t.expectEqual(@as(usize, 1), sectionOf(&secs, 6));
}

test "seção vazia some" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: Builder = .{ .a = arena.allocator() };
    b.begin("vazia", .{ .emoji = "" });
    b.begin("cheia", .{ .emoji = "" });
    b.add(.{ .e = "😀" });
    b.begin("vazia no fim", .{ .emoji = "" });
    b.end();
    try std.testing.expectEqual(@as(usize, 1), b.sections.items.len);
    try std.testing.expectEqualStrings("cheia", b.sections.items[0].title);
    try std.testing.expectEqual(@as(usize, 1), b.sections.items[0].len);
}

test "id de emoji do servidor" {
    try std.testing.expect(isCustomId("01HEMOJISOL000000000000000"));
    try std.testing.expect(!isCustomId("😂"));
    try std.testing.expect(!isCustomId("joy"));
}
