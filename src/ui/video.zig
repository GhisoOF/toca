//! Escolha do driver de vídeo do SDL (Wayland ou X11) antes do SDL_Init.
//!
//! O SDL2 prefere X11 mesmo numa sessão Wayland, e aí o toca roda pelo
//! XWayland: no Hyprland, arrastar um arquivo do Thunar chega com o caminho
//! vazio. Numa sessão Wayland usamos o driver nativo (com X11 de reserva).
const std = @import("std");

/// Dica para `SDL_HINT_VIDEODRIVER`, ou null para deixar o SDL decidir.
/// `pref` vem do config.json ("auto", "wayland" ou "x11"). `SDL_VIDEODRIVER`
/// no ambiente sempre vence (o próprio SDL o lê, então não mexemos).
pub fn pick(pref: []const u8, sdl_env: ?[]const u8, wayland_display: ?[]const u8) ?[:0]const u8 {
    if (nonEmpty(sdl_env)) return null;
    if (std.mem.eql(u8, pref, "x11")) return "x11";
    if (std.mem.eql(u8, pref, "wayland")) return "wayland,x11";
    // "auto" (ou valor desconhecido): segue a sessão
    if (nonEmpty(wayland_display)) return "wayland,x11";
    return null;
}

fn nonEmpty(s: ?[]const u8) bool {
    return if (s) |v| v.len > 0 else false;
}

test "driver de vídeo pela sessão" {
    const eq = std.testing.expectEqualStrings;
    try eq("wayland,x11", pick("auto", null, "wayland-1").?);
    try std.testing.expect(pick("auto", null, null) == null); // X11 puro
    try std.testing.expect(pick("auto", null, "") == null);
    try eq("x11", pick("x11", null, "wayland-1").?);
    try eq("wayland,x11", pick("wayland", null, null).?);
    try std.testing.expect(pick("x11", "wayland", "wayland-1") == null); // ambiente vence
    try eq("wayland,x11", pick("qualquer", "", "wayland-1").?);
}
