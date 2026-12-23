//! Visualizador de imagens: `v` numa mensagem ou clique na imagem abre o
//! anexo grande, ocupando a janela. ←/→ passam pelas imagens do canal (na
//! ordem do chat), `o` abre o original no navegador (com a confirmação de
//! sempre) e Esc/q/clique fora fecham.
//!
//! Usa o mesmo preview do Autumn (até 1280 px), decodificado de novo num
//! tamanho maior (tag `attachments_full`; os bytes vêm do cache em disco).
//! Enquanto ele não chega, mostra a versão do chat ampliada.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const App = @import("../app.zig").App;
const model = @import("../net/model.zig");
const api = @import("../net/api.zig");
const sys = @import("../util/sys.zig");
const Rect = @import("grid.zig").Rect;
const Color = @import("../theme/color.zig").Color;

pub const State = struct {
    /// id do anexo aberto (os ids do Autumn têm até ~50 caracteres)
    id_buf: [96]u8 = undefined,
    id_len: usize = 0,

    pub fn id(s: *const State) []const u8 {
        return s.id_buf[0..s.id_len];
    }
};

/// Uma imagem do canal aberto: mensagem (índice na lista) e anexo.
const Item = struct { msg: usize, file: *const model.File };

/// Imagens do canal aberto, da mais velha para a mais nova (ordem do chat).
fn items(app: *App) []Item {
    const a = app.fa();
    var out: std.ArrayList(Item) = .empty;
    for (app.currentMessages(), 0..) |*m, i| for (m.attachments orelse &.{}) |*f| {
        if (f._id.len == 0 or f.imageSize() == null) continue;
        out.append(a, .{ .msg = i, .file = f }) catch break;
    };
    return out.items;
}

fn current(app: *App, list: []const Item) ?usize {
    for (list, 0..) |it, i| if (std.mem.eql(u8, it.file._id, app.viewer.id())) return i;
    return null;
}

/// Abre na `n`-ésima imagem da mensagem `msg_sel` (contada da mais recente,
/// como `App.msg_sel`). Sem imagem: aviso.
pub fn openAt(app: *App, msg_sel: usize, n: usize) void {
    const list = app.currentMessages();
    if (msg_sel >= list.len) return;
    const m = &list[list.len - 1 - msg_sel];
    var k: usize = 0;
    for (m.attachments orelse &.{}) |*f| {
        if (f._id.len == 0 or f.imageSize() == null) continue;
        if (k == n) return show(app, f);
        k += 1;
    }
    app.setNotice("essa mensagem não tem imagem", .{}, false);
}

fn show(app: *App, f: *const model.File) void {
    if (app.media.mode == .off) return app.setNotice("imagens desligadas (media \"off\" no config)", .{}, true);
    if (f._id.len > app.viewer.id_buf.len) return;
    @memcpy(app.viewer.id_buf[0..f._id.len], f._id);
    app.viewer.id_len = f._id.len;
    // no modo "click", abrir conta como pedir para ver
    app.media.reveal(&.{f.*});
    if (app.overlay != .image_view) app.openOverlay(.image_view);
}

fn step(app: *App, d: i32) void {
    const list = items(app);
    if (list.len == 0) return app.closeOverlay();
    const cur: i32 = @intCast(current(app, list) orelse 0);
    const n: i32 = @intCast(list.len);
    const next = std.math.clamp(cur + d, 0, n - 1);
    if (next == cur) return app.setNotice("{s}", .{if (d < 0) i18n.tr("primeira imagem carregada do canal") else i18n.tr("última imagem do canal")}, false);
    const it = list[@intCast(next)];
    show(app, it.file);
    // acompanha no chat (ao fechar, a mensagem da imagem fica selecionada)
    app.msg_sel = app.currentMessages().len - 1 - it.msg;
    app.reveal_sel = true;
}

fn openOriginal(app: *App) void {
    const au = app.autumn_url orelse return;
    const list = items(app);
    const i = current(app, list) orelse return;
    const f = list[i].file;
    var nb: [512]u8 = undefined;
    const name = api.percentEncode(&nb, f.filename[0..@min(f.filename.len, 160)]) orelse "arquivo";
    const url = std.fmt.allocPrint(app.fa(), "{s}/attachments/{s}/{s}", .{ std.mem.trimEnd(u8, au, "/"), f._id, name }) catch return;
    app.closeOverlay();
    app.confirmOpenUrl(url);
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    switch (key) {
        c.SDLK_LEFT, c.SDLK_h, c.SDLK_k, c.SDLK_UP, c.SDLK_PAGEUP => step(app, -1),
        c.SDLK_RIGHT, c.SDLK_l, c.SDLK_j, c.SDLK_DOWN, c.SDLK_PAGEDOWN, c.SDLK_SPACE => step(app, 1),
        c.SDLK_HOME => step(app, -1_000_000),
        c.SDLK_END => step(app, 1_000_000),
        c.SDLK_o, c.SDLK_RETURN, c.SDLK_KP_ENTER => openOriginal(app),
        c.SDLK_q, c.SDLK_v => app.closeOverlay(),
        else => {},
    }
}

/// Clique: metade esquerda volta, direita avança; fora da imagem fecha.
pub fn click(app: *App, x: i32, y: i32) void {
    const r = last_img;
    if (r.w <= 0 or !r.contains(x, y)) return app.closeOverlay();
    step(app, if (x < r.x + @divTrunc(r.w, 2)) -1 else 1);
}

/// Roda do mouse: imagem anterior/próxima.
pub fn wheel(app: *App, dy: i32) void {
    if (dy != 0) step(app, if (dy > 0) -1 else 1);
}

/// retângulo (em células) da imagem no último frame, para o clique
var last_img: Rect = .{};

/// Colunas×linhas para caber em max_cols×max_rows mantendo a proporção.
/// Pode ampliar até 3× (imagens pequenas não ficam um selo no meio da tela).
pub fn fitCells(img_w: u32, img_h: u32, cw: i32, ch: i32, max_cols: i32, max_rows: i32) struct { cols: i32, rows: i32 } {
    if (img_w == 0 or img_h == 0 or cw <= 0 or ch <= 0 or max_cols <= 0 or max_rows <= 0) return .{ .cols = 0, .rows = 0 };
    const fw: f32 = @floatFromInt(img_w);
    const fh: f32 = @floatFromInt(img_h);
    const scale = @min(@min(@as(f32, @floatFromInt(max_cols * cw)) / fw, @as(f32, @floatFromInt(max_rows * ch)) / fh), 3.0);
    const cols: i32 = @intFromFloat(@round(fw * scale / @as(f32, @floatFromInt(cw))));
    const rows: i32 = @intFromFloat(@round(fh * scale / @as(f32, @floatFromInt(ch))));
    return .{ .cols = std.math.clamp(cols, 1, max_cols), .rows = std.math.clamp(rows, 1, max_rows) };
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    g.cursor = null;
    last_img = .{};
    const area = g.bounds();
    g.occlude(area);
    g.fill(area, t.get(.background).mix(Color.black, 160));
    const list = items(app);
    const i = current(app, list) orelse {
        _ = g.text(area.x + 2, area.y + 1, i18n.tr("a imagem saiu da lista do canal · Esc fecha"), .{ .fg = t.get(.tertiary_foreground) });
        return;
    };
    const f = list[i].file;
    const m = &app.currentMessages()[list[i].msg];
    const sz = f.imageSize().?;
    const sid = if (app.currentChannel()) |cc| cc.server else null;

    // cabeçalho: posição, nome, tamanho, autor e data
    const lt = sys.localTime(model.ulidTimestamp(m._id) orelse 0);
    var sb: [32]u8 = undefined;
    const head = std.fmt.allocPrint(a, " {d}/{d}  {s}  ·  {d}×{d}  {s}  ·  {s}  {d:0>2}/{d:0>2} {d:0>2}:{d:0>2}", .{
        i + 1,                                list.len,
        f.filename,                           sz.w,
        sz.h,                                 sys.fmtSize(&sb, f.size),
        app.store.displayName(m.author, sid), lt.day,
        lt.mon,                               lt.hour,
        lt.min,
    }) catch "";
    _ = g.text(area.x + 1, area.y, head, .{ .fg = t.get(.foreground), .style = .{ .bold = true }, .max = area.w - 2 });
    const views = @import("views.zig");
    const acts = [_]views.Act{ views.actKey(c.SDLK_LEFT, "←", ""), views.actKey(c.SDLK_RIGHT, "→", i18n.tr("outras imagens do canal")), views.actKey(c.SDLK_RETURN, "o / Enter", i18n.tr("abre o original no navegador")), views.act_esc_close };
    const ar = views.actRows(area.w - 2, &acts);
    _ = views.drawActsBg(app, .{ .x = area.x + 1, .y = area.y + area.h - ar, .w = area.w - 2, .h = ar }, &acts, app.theme.get(.background));

    const box: Rect = .{ .x = area.x + 1, .y = area.y + 2, .w = area.w - 2, .h = area.h - 4 };
    const cells = fitCells(sz.w, sz.h, app.font.cell_w, app.font.cell_h, box.w, box.h);
    if (cells.rows == 0) return;
    const x = box.x + @divTrunc(box.w - cells.cols, 2);
    const y = box.y + @divTrunc(box.h - cells.rows, 2);
    last_img = .{ .x = x, .y = y, .w = cells.cols, .h = cells.rows };
    const key: ?[]const u8 = switch (app.media.lookup(.attachments_full, f._id)) {
        .ready => |r| r.key,
        .failed => |why| {
            _ = g.text(x, y, i18n.allocPrint(a, "imagem não exibida: {s} — o abre no navegador", .{why}) catch "", .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = box.w });
            return;
        },
        // enquanto a grande não chega: a do chat (se já estiver pronta)
        else => switch (app.media.lookup(.attachments, f._id)) {
            .ready => |r| r.key,
            else => null,
        },
    };
    const k = key orelse {
        _ = g.text(x, y, i18n.tr("carregando imagem…"), .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = box.w });
        return;
    };
    var row: i32 = 0;
    while (row < cells.rows) : (row += 1) g.image(.{
        .key = k,
        .rect = .{ .x = x, .y = y + row, .w = cells.cols, .h = 1 },
        .band = @intCast(row),
        .bands = @intCast(cells.rows),
        .total_w = cells.cols,
    });
}

test "encaixe do visualizador" {
    // 1280×720 em 100×40 células de 10×20 px: limita pela largura
    const a = fitCells(1280, 720, 10, 20, 100, 40);
    try std.testing.expectEqual(@as(i32, 100), a.cols);
    try std.testing.expectEqual(@as(i32, 28), a.rows);
    // retrato: limita pela altura
    const b = fitCells(600, 1200, 10, 20, 100, 40);
    try std.testing.expectEqual(@as(i32, 40), b.rows);
    try std.testing.expectEqual(@as(i32, 40), b.cols);
    // pequena: amplia no máximo 3×
    const s = fitCells(40, 20, 10, 20, 100, 40);
    try std.testing.expectEqual(@as(i32, 12), s.cols);
    try std.testing.expectEqual(@as(i32, 3), s.rows);
    try std.testing.expectEqual(@as(i32, 0), fitCells(0, 10, 10, 20, 100, 40).cols);
}
