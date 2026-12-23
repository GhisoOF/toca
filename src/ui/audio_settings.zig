//! Tela de configurações de áudio (F3, paleta ou /audio): microfone, saída,
//! ganho com medidor, volume geral, modo do microfone (aberto ou aperte para
//! falar), tecla do push-to-talk e "entrar mudo". Tudo vale na hora — também
//! no meio de uma call — e fica salvo no config.json.
const std = @import("std");
const i18n = @import("../i18n.zig");
const c = @import("c");
const appm = @import("../app.zig");
const App = appm.App;
const audio = @import("../voice/audio.zig");
const views = @import("views.zig");
const grid_mod = @import("grid.zig");
const width = @import("width.zig");
const Rect = grid_mod.Rect;
const Color = @import("../theme/color.zig").Color;

pub const Row = enum { mic, out, gain, volume, mode, ptt_key, join_muted };
const rows = std.enums.values(Row);

/// Limites dos ajustes em % (o mixer aceita até 200%: ganho para microfones
/// baixos e volume para quem fala baixo).
pub const max_pct = 200;
const step = 10;

pub const State = struct {
    sel: usize = 0,
    /// listas de dispositivos (refeitas a cada abertura)
    arena: ?std.heap.ArenaAllocator = null,
    mics: []const [:0]const u8 = &.{},
    outs: []const [:0]const u8 = &.{},
    /// medidor do microfone quando não há call (na call, o nível vem da sessão)
    meter: audio.Meter = .{},
    /// esperando a próxima tecla para virar a tecla do push-to-talk
    capturing: bool = false,
    sdl_audio: bool = false,
};

pub fn open(app: *App) void {
    const st = &app.asettings;
    close(app);
    st.* = .{};
    if (c.SDL_InitSubSystem(c.SDL_INIT_AUDIO) == 0) {
        st.sdl_audio = true;
        st.arena = .init(app.gpa);
        const a = st.arena.?.allocator();
        st.mics = audio.listDevices(a, true);
        st.outs = audio.listDevices(a, false);
        if (app.voice == null) {
            st.meter.gain_pct.store(app.cfg.mic_gain, .release);
            st.meter.open(cfgDevice(a, app.cfg.mic_device));
        }
    }
    app.openOverlay(.audio);
}

/// Chamado ao fechar o overlay: solta o microfone e o subsistema de áudio.
pub fn close(app: *App) void {
    const st = &app.asettings;
    st.meter.close();
    if (st.arena) |*ar| ar.deinit();
    st.arena = null;
    st.mics = &.{};
    st.outs = &.{};
    st.capturing = false;
    if (st.sdl_audio) c.SDL_QuitSubSystem(c.SDL_INIT_AUDIO);
    st.sdl_audio = false;
}

fn cfgDevice(a: std.mem.Allocator, name: ?[]const u8) ?[:0]const u8 {
    const n = name orelse return null;
    return a.dupeSentinel(u8, n, 0) catch null;
}

pub fn onKey(app: *App, key: c.SDL_Keycode) void {
    const st = &app.asettings;
    if (st.capturing) {
        st.capturing = false;
        if (key == c.SDLK_ESCAPE) return;
        const name = std.mem.span(c.SDL_GetKeyName(key));
        if (name.len == 0) return app.setNotice("tecla sem nome; escolha outra", .{}, true);
        app.setPttKey(name);
        return;
    }
    switch (key) {
        c.SDLK_UP => st.sel = (st.sel + rows.len - 1) % rows.len,
        c.SDLK_DOWN, c.SDLK_TAB => st.sel = (st.sel + 1) % rows.len,
        c.SDLK_LEFT => adjust(app, -1),
        c.SDLK_RIGHT => adjust(app, 1),
        c.SDLK_RETURN, c.SDLK_KP_ENTER, c.SDLK_SPACE => switch (rows[st.sel]) {
            .ptt_key => st.capturing = true,
            else => adjust(app, 1),
        },
        else => {},
    }
}

fn adjust(app: *App, dir: i32) void {
    const st = &app.asettings;
    switch (rows[st.sel]) {
        .mic => app.setAudioDevice(true, cycle(st.mics, app.cfg.mic_device, dir)),
        .out => app.setAudioDevice(false, cycle(st.outs, app.cfg.out_device, dir)),
        .gain => app.setMicGain(stepPct(app.cfg.mic_gain, dir)),
        .volume => app.setOutVolume(stepPct(app.cfg.out_volume, dir)),
        .mode => app.setPtt(!app.pttMode()),
        .ptt_key => st.capturing = true,
        .join_muted => {
            app.cfg.join_muted = !app.cfg.join_muted;
            app.saveConfig();
        },
    }
}

pub fn stepPct(cur: u16, dir: i32) u16 {
    const v: i32 = @as(i32, @min(cur, max_pct)) + dir * step;
    return @intCast(std.math.clamp(v, 0, max_pct));
}

/// Próximo dispositivo da lista; o "padrão do sistema" (null) vem antes do
/// primeiro. Um nome salvo que não está na lista (desconectado) conta como
/// se fosse o padrão: o próximo é o primeiro da lista.
pub fn cycle(list: []const [:0]const u8, cur: ?[]const u8, dir: i32) ?[]const u8 {
    const n: i32 = @intCast(list.len);
    var idx: i32 = -1; // -1 = padrão
    if (cur) |name| {
        idx = for (list, 0..) |d, i| {
            if (std.mem.eql(u8, d, name)) break @intCast(i);
        } else -1;
    }
    const next = @mod(idx + 1 + dir, n + 1) - 1;
    return if (next < 0) null else list[@intCast(next)];
}

test "ciclo de dispositivos" {
    const l: []const [:0]const u8 = &.{ "A", "B" };
    try std.testing.expectEqualStrings("A", cycle(l, null, 1).?);
    try std.testing.expectEqualStrings("B", cycle(l, "A", 1).?);
    try std.testing.expect(cycle(l, "B", 1) == null); // volta ao padrão
    try std.testing.expectEqualStrings("B", cycle(l, null, -1).?);
    try std.testing.expectEqualStrings("A", cycle(l, "sumiu", 1).?);
    try std.testing.expect(cycle(&.{}, null, 1) == null);
}

test "passo de porcentagem" {
    try std.testing.expectEqual(@as(u16, 110), stepPct(100, 1));
    try std.testing.expectEqual(@as(u16, 0), stepPct(5, -1));
    try std.testing.expectEqual(@as(u16, 200), stepPct(200, 1));
    try std.testing.expectEqual(@as(u16, 200), stepPct(250, 0));
}

// ---------------------------------------------------------------- desenho

/// Barra horizontal de `cells` células: parte cheia em `fg`, trilho em `bg`.
fn drawBar(g: *grid_mod.Grid, x: i32, y: i32, frac: f32, cells: i32, fg: Color, bg: Color) i32 {
    const full: i32 = @intFromFloat(std.math.clamp(frac, 0, 1) * @as(f32, @floatFromInt(cells)) + 0.5);
    g.fill(.{ .x = x, .y = y, .w = cells, .h = 1 }, bg);
    if (full > 0) g.fill(.{ .x = x, .y = y, .w = full, .h = 1 }, fg);
    return cells;
}

const bar_cells = 20;

/// Nível RMS → fração da barra (escala em dB, -60..0, como os medidores de
/// clientes de voz: fala normal fica no meio).
pub fn levelFrac(rms: f32) f32 {
    if (rms <= 0.001) return 0;
    const db = 20 * std.math.log10(rms);
    return std.math.clamp((db + 60) / 60, 0, 1);
}

pub fn draw(app: *App) void {
    const g = &app.grid;
    const t = &app.theme;
    const a = app.fa();
    const st = &app.asettings;
    g.cursor = null;
    const inner = views.overlayBox(app, 70, @as(i32, @intCast(rows.len)) + 6, i18n.tr("áudio"));
    const label_w = 18;
    const val_x = inner.x + 1 + label_w;
    const val_w = inner.x + inner.w - val_x - 1;
    var y = inner.y;
    for (rows, 0..) |row, i| {
        const sel = i == st.sel;
        if (sel) g.fill(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, t.tuiColor(.selection_bg));
        if (sel) g.put(inner.x, y, width.firstCp(t.glyph(.selected)) orelse '>', t.get(.accent), null, .{});
        _ = g.text(inner.x + 1, y, label(row), .{ .fg = if (sel) t.get(.foreground) else t.get(.secondary_foreground), .style = .{ .bold = sel } });
        const fg = if (sel) t.get(.accent) else t.get(.foreground);
        var x = val_x;
        // "◂ " só na linha escolhida; nas outras o espaço mantém o alinhamento
        if (sel and row != .ptt_key) x += g.text(x, y, "◂ ", .{ .fg = t.get(.accent) }) else x += 2;
        switch (row) {
            .gain, .volume => {
                const v = @min(if (row == .gain) app.cfg.mic_gain else app.cfg.out_volume, max_pct);
                x += drawBar(g, x, y, @as(f32, @floatFromInt(v)) / max_pct, bar_cells, fg, t.get(.block));
                x += g.text(x, y, std.fmt.allocPrint(a, " {d}%", .{v}) catch "", .{ .fg = fg });
            },
            else => x += g.text(x, y, value(app, a, row), .{ .fg = fg, .max = val_w - 4 }),
        }
        if (sel and row != .ptt_key) _ = g.text(x, y, " ▸", .{ .fg = t.get(.accent) });
        app.addHit(.{ .x = inner.x, .y = y, .w = inner.w, .h = 1 }, .{ .audio_row = @intCast(i) });
        y += 1;
        // medidor logo abaixo do ganho
        if (row == .gain) {
            const lvl = if (app.voice) |v| v.inLevel() else st.meter.value();
            const muted_now = app.voice != null and app.voice_muted and !app.voice_ptt_held;
            _ = g.text(inner.x + 3, y, i18n.tr("nível"), .{ .fg = t.get(.tertiary_foreground) });
            const no_mic = app.voice == null and st.meter.dev == 0;
            if (no_mic) {
                _ = g.text(val_x, y, i18n.tr("sem microfone"), .{ .fg = t.get(.@"error"), .style = .{ .italic = true } });
            } else {
                // alinhado com a barra do ganho (depois do "◂ ")
                const bx = val_x + 2;
                const x2 = bx + drawBar(g, bx, y, levelFrac(lvl), bar_cells, if (muted_now) t.get(.tertiary_foreground) else t.get(.success), t.get(.block));
                if (muted_now) _ = g.text(x2 + 1, y, i18n.tr("(mudo)"), .{ .fg = t.get(.tertiary_foreground) });
            }
            y += 1;
        }
    }
    y += 1;
    if (st.capturing) {
        _ = g.text(inner.x + 1, y, i18n.tr("aperte a tecla do push-to-talk agora"), .{ .fg = t.get(.warning), .max = inner.w - 2 });
        y += 1;
    }
    const acts: []const views.Act = if (st.capturing)
        &.{views.act_esc_cancel}
    else
        &.{ views.act_nav, views.actKey(c.SDLK_LEFT, "←", ""), views.actKey(c.SDLK_RIGHT, "→", i18n.tr("ajusta")), views.actKey(c.SDLK_RETURN, "Enter", i18n.tr("muda a tecla do push-to-talk")), views.act_esc_close };
    const ar = views.actRows(inner.w - 2, acts);
    y += views.drawActs(app, .{ .x = inner.x + 1, .y = y, .w = inner.w - 2, .h = ar }, acts);
    const where = if (app.voice != null) i18n.tr("vale na hora, também nesta call") else i18n.tr("fora de call: o medidor usa o microfone escolhido");
    _ = g.text(inner.x + 1, y, where, .{ .fg = t.get(.tertiary_foreground), .style = .{ .italic = true }, .max = inner.w - 2 });
}

fn label(row: Row) []const u8 {
    return switch (row) {
        .mic => i18n.tr("Microfone"),
        .out => i18n.tr("Saída"),
        .gain => i18n.tr("Ganho do mic"),
        .volume => i18n.tr("Volume geral"),
        .mode => i18n.tr("Modo do mic"),
        .ptt_key => i18n.tr("Tecla (falar)"),
        .join_muted => i18n.tr("Entrar mudo"),
    };
}

fn devName(a: std.mem.Allocator, list: []const [:0]const u8, cur: ?[]const u8) []const u8 {
    const n = cur orelse return i18n.tr("padrão do sistema");
    for (list) |d| if (std.mem.eql(u8, d, n)) return width.sanitize(a, n) catch n;
    return i18n.allocPrint(a, "{s} (desconectado)", .{width.sanitize(a, n) catch n}) catch n;
}

fn value(app: *App, a: std.mem.Allocator, row: Row) []const u8 {
    const st = &app.asettings;
    return switch (row) {
        .mic => devName(a, st.mics, app.cfg.mic_device),
        .out => devName(a, st.outs, app.cfg.out_device),
        .gain, .volume => "",
        .mode => if (app.pttMode()) i18n.tr("aperte para falar") else i18n.tr("sempre aberto (M muta)"),
        .ptt_key => if (st.capturing) "…" else i18n.allocPrint(a, "{s}  [Enter troca]", .{app.cfg.ptt_key}) catch app.cfg.ptt_key,
        .join_muted => if (app.cfg.join_muted) i18n.tr("sim") else i18n.tr("não"),
    };
}
