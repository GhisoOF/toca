//! Ctrl+V no campo de mensagem: decide entre imagem, arquivo copiado e texto.
//!
//! Antes o toca só procurava imagem quando a área de transferência não tinha
//! texto — mas "copiar imagem" no navegador e "copiar" um arquivo no
//! gerenciador de arquivos sempre trazem texto junto (HTML, o caminho), então
//! o Ctrl+V colava texto e a imagem nunca era anexada. Agora a lista de tipos
//! é lida primeiro: imagem > arquivo (text/uri-list) > texto.
//!
//! Roda numa thread própria: se a própria janela do toca for a dona da área de
//! transferência, o xclip/wl-paste espera o loop SDL responder, e chamar daqui
//! da thread principal travaria até o tempo limite.
const std = @import("std");
const i18n = @import("i18n.zig");
const sys = @import("util/sys.zig");
const paths = @import("util/paths.zig");
const ev = @import("events.zig");
const Sink = @import("net/bonfire.zig").Sink;

pub const max_image = 20 * 1024 * 1024;

/// Tipo de imagem escolhido na lista (em ordem de preferência).
pub const ImageType = struct { mime: [:0]const u8, name: []const u8 };

const image_types = [_]ImageType{
    .{ .mime = "image/png", .name = "colado.png" },
    .{ .mime = "image/jpeg", .name = "colado.jpg" },
    .{ .mime = "image/webp", .name = "colado.webp" },
    .{ .mime = "image/gif", .name = "colado.gif" },
};

pub const Choice = union(enum) {
    image: ImageType,
    uri_list,
    text,
};

/// Escolhe o que colar a partir da lista de tipos (uma por linha, como
/// `wl-paste --list-types` e `xclip -t TARGETS -o` imprimem).
pub fn choose(types: []const u8) Choice {
    for (image_types) |it| if (hasLine(types, it.mime)) return .{ .image = it };
    if (hasLine(types, "text/uri-list")) return .uri_list;
    return .text;
}

fn hasLine(types: []const u8, want: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, types, "\r\n");
    while (it.next()) |l| if (std.mem.eql(u8, std.mem.trim(u8, l, " \t"), want)) return true;
    return false;
}

/// Primeiro `file://` de um text/uri-list (linhas com # são comentário),
/// já decodificado para caminho local. Alocado em `gpa`.
pub fn firstFile(gpa: std.mem.Allocator, list: []const u8) !?[]u8 {
    var it = std.mem.tokenizeAny(u8, list, "\r\n");
    while (it.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t");
        if (l.len == 0 or l[0] == '#' or !std.mem.startsWith(u8, l, "file:")) continue;
        if (try paths.fromFileUri(gpa, l)) |p| return p;
    }
    return null;
}

/// Confere a assinatura dos bytes (não confia no tipo anunciado).
pub fn looksLikeImage(d: []const u8) bool {
    if (@import("media/image.zig").sniff(d) != null) return true;
    return d.len >= 6 and (std.mem.eql(u8, d[0..6], "GIF87a") or std.mem.eql(u8, d[0..6], "GIF89a"));
}

/// Dispara a leitura numa thread; o resultado volta como evento
/// (`clipboard_image`, `clipboard_file` ou `clipboard_text`).
pub fn pasteAsync(gpa: std.mem.Allocator, sink: Sink, wayland: bool) !void {
    const t = try std.Thread.spawn(.{}, run, .{ gpa, sink, wayland });
    t.detach();
}

fn run(gpa: std.mem.Allocator, sink: Sink, wayland: bool) void {
    const e = ev.Event.create(gpa) catch return;
    e.kind = resolve(gpa, e.alloc(), wayland) catch |err| .{ .notice = .{
        .text = switch (err) {
            error.TooLarge => i18n.tr("imagem da área de transferência grande demais (máx. 20 MB)"),
            else => i18n.tr("não consegui ler a área de transferência"),
        },
        .err = true,
    } };
    sink.post(e);
}

fn resolve(gpa: std.mem.Allocator, a: std.mem.Allocator, wayland: bool) !ev.Kind {
    const types = (if (wayland)
        sys.captureOutput(gpa, &.{ "wl-paste", "--list-types" }, 64 * 1024, 3000)
    else
        sys.captureOutput(gpa, &.{ "xclip", "-selection", "clipboard", "-t", "TARGETS", "-o" }, 64 * 1024, 3000)) catch
        // sem a ferramenta (ou área vazia): fica o texto que o SDL tiver
        return .{ .clipboard_text = {} };
    defer gpa.free(types);
    switch (choose(types)) {
        .text => return .{ .clipboard_text = {} },
        .uri_list => {
            const list = (if (wayland)
                sys.captureOutput(gpa, &.{ "wl-paste", "--no-newline", "--type", "text/uri-list" }, 64 * 1024, 3000)
            else
                sys.captureOutput(gpa, &.{ "xclip", "-selection", "clipboard", "-t", "text/uri-list", "-o" }, 64 * 1024, 3000)) catch
                return .{ .clipboard_text = {} };
            defer gpa.free(list);
            const p = (try firstFile(gpa, list)) orelse return .{ .clipboard_text = {} };
            defer gpa.free(p);
            return .{ .clipboard_file = try a.dupe(u8, p) };
        },
        .image => |it| {
            const data = if (wayland)
                try sys.captureOutput(gpa, &.{ "wl-paste", "--no-newline", "--type", it.mime }, max_image, 5000)
            else
                try sys.captureOutput(gpa, &.{ "xclip", "-selection", "clipboard", "-t", it.mime, "-o" }, max_image, 5000);
            defer gpa.free(data);
            if (!looksLikeImage(data)) return .{ .clipboard_text = {} };
            return .{ .clipboard_image = .{ .data = try a.dupe(u8, data), .name = it.name } };
        },
    }
}

test "escolha do que colar" {
    // Firefox "copiar imagem": HTML e imagem juntos → imagem
    try std.testing.expectEqualStrings("image/png", choose("TARGETS\ntext/html\nimage/png\nUTF8_STRING\n").image.mime);
    try std.testing.expectEqualStrings("image/jpeg", choose("image/jpeg\ntext/plain").image.mime);
    // gerenciador de arquivos: caminho como texto e uri-list → arquivo
    try std.testing.expect(choose("x-special/gnome-copied-files\ntext/uri-list\ntext/plain\n") == .uri_list);
    try std.testing.expect(choose("UTF8_STRING\nTEXT\n") == .text);
    // não casa prefixo ("image/png-x" não é png)
    try std.testing.expect(choose("image/pngx\n") == .text);
}

test "primeiro arquivo de uri-list" {
    const a = std.testing.allocator;
    const p = (try firstFile(a, "# comentário\r\nhttps://x.org/a.png\r\nfile:///home/eu/Foto%201.png\r\nfile:///b.png\r\n")).?;
    defer a.free(p);
    try std.testing.expectEqualStrings("/home/eu/Foto 1.png", p);
    try std.testing.expect((try firstFile(a, "https://x.org/a.png\n")) == null);
}

test "assinatura de imagem" {
    try std.testing.expect(looksLikeImage("\x89PNG\r\n\x1a\nxxxx"));
    try std.testing.expect(looksLikeImage("GIF89a...."));
    try std.testing.expect(!looksLikeImage("<html>"));
}
