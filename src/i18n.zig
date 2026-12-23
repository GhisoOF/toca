//! Idiomas da interface: português, inglês e espanhol.
//!
//! O texto em português escrito no código é a chave; as traduções estão em
//! `i18n/table.zig`, uma linha por texto. Esquecer uma tradução é erro de
//! compilação, e marcadores ({s}, {d}…) que não batem também.
//!
//!   i18n.tr("Copiar texto")                     texto fixo
//!   i18n.allocPrint(a, "{d} membros", .{n})     texto com marcadores
//!   i18n.dyn(rotulo)                            texto fixo guardado numa tabela
const std = @import("std");
const table = @import("i18n/table.zig").entries;

pub const Lang = enum(u8) { pt, en, es };

/// Lido por todas as threads (o worker também monta avisos).
var current: std.atomic.Value(Lang) = .init(.pt);

pub fn lang() Lang {
    return current.load(.monotonic);
}

pub fn set(l: Lang) void {
    current.store(l, .monotonic);
}

/// Nome do idioma nele mesmo.
pub fn nativeName(l: Lang) []const u8 {
    return switch (l) {
        .pt => "português",
        .en => "English",
        .es => "español",
    };
}

/// Idioma do sistema: a primeira de LC_ALL, LC_MESSAGES e LANG que estiver
/// definida. O que não é português nem espanhol fica em inglês.
pub fn fromLocale(lc_all: ?[]const u8, lc_messages: ?[]const u8, lang_var: ?[]const u8) Lang {
    for ([_]?[]const u8{ lc_all, lc_messages, lang_var }) |maybe| {
        const v = maybe orelse continue;
        if (v.len == 0) continue;
        if (std.ascii.startsWithIgnoreCase(v, "pt")) return .pt;
        if (std.ascii.startsWithIgnoreCase(v, "es")) return .es;
        return .en;
    }
    return .en;
}

pub fn fromEnv(env: *const std.process.Environ.Map) Lang {
    return fromLocale(env.get("LC_ALL"), env.get("LC_MESSAGES"), env.get("LANG"));
}

/// `language` do config.json: "pt", "en", "es" ou "auto" (o do sistema).
pub fn fromConfig(value: []const u8, env: *const std.process.Environ.Map) Lang {
    return std.meta.stringToEnum(Lang, value) orelse fromEnv(env);
}

/// A tabela é ordenada pelos bytes do português: busca binária.
fn find(pt: []const u8) ?usize {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        switch (std.mem.order(u8, table[mid][0], pt)) {
            .eq => return mid,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

/// Só marcadores e pontuação ("{s}: {s}") são iguais em qualquer idioma.
fn hasText(s: []const u8) bool {
    var depth: usize = 0;
    for (s) |ch| switch (ch) {
        '{' => depth += 1,
        '}' => depth -|= 1,
        else => if (depth == 0 and (std.ascii.isAlphabetic(ch))) return true,
    };
    return false;
}

fn entry(comptime pt: []const u8) [3][]const u8 {
    @setEvalBranchQuota(1_000_000);
    if (!hasText(pt)) return .{ pt, pt, pt };
    const i = find(pt) orelse @compileError("falta a tradução em src/i18n/table.zig: \"" ++ pt ++ "\"");
    return table[i];
}

/// Texto fixo no idioma atual.
pub inline fn tr(comptime pt: []const u8) []const u8 {
    const e = comptime entry(pt);
    return e[@backingInt(lang())];
}

/// Texto que vem de uma constante (tabelas de rótulos). Fora da tabela de
/// traduções, volta como está.
pub fn dyn(pt: []const u8) []const u8 {
    const l = lang();
    if (l == .pt) return pt;
    return table[find(pt) orelse return pt][@backingInt(l)];
}

pub fn allocPrint(a: std.mem.Allocator, comptime pt: []const u8, args: anytype) std.mem.Allocator.Error![]u8 {
    const e = comptime entry(pt);
    return switch (lang()) {
        inline else => |l| std.fmt.allocPrint(a, e[@backingInt(l)], args),
    };
}

pub fn bufPrint(buf: []u8, comptime pt: []const u8, args: anytype) std.fmt.BufPrintError![]u8 {
    const e = comptime entry(pt);
    return switch (lang()) {
        inline else => |l| std.fmt.bufPrint(buf, e[@backingInt(l)], args),
    };
}

/// Para a linha de comando (stderr).
pub fn debugPrint(comptime pt: []const u8, args: anytype) void {
    const e = comptime entry(pt);
    switch (lang()) {
        inline else => |l| std.debug.print(e[@backingInt(l)], args),
    }
}

test "tabela em ordem, sem repetição e sem tradução vazia" {
    for (table, 0..) |e, i| {
        if (i > 0) try std.testing.expect(std.mem.lessThan(u8, table[i - 1][0], e[0]));
        try std.testing.expect(e[1].len > 0 and e[2].len > 0);
    }
}

test "traduzir" {
    const t = std.testing;
    defer set(.pt);
    var b: [64]u8 = undefined;
    try t.expectEqualStrings("Copiar texto", tr("Copiar texto"));
    set(.en);
    try t.expectEqualStrings("Copy text", tr("Copiar texto"));
    try t.expectEqualStrings("3 members", try bufPrint(&b, "{d} membros", .{3}));
    // a data em inglês troca a ordem dos marcadores
    try t.expectEqualStrings("May 2, 2026", try bufPrint(&b, "{d} de {s} de {d}", .{ 2, "May", 2026 }));
    set(.es);
    try t.expectEqualStrings("Copiar texto", tr("Copiar texto"));
    try t.expectEqualStrings("Miembros", dyn("Membros"));
    try t.expectEqualStrings("fora da tabela", dyn("fora da tabela"));
}

test "idioma do sistema" {
    const t = std.testing;
    try t.expectEqual(Lang.pt, fromLocale(null, null, "pt_BR.UTF-8"));
    try t.expectEqual(Lang.es, fromLocale("es_AR.UTF-8", null, "pt_BR.UTF-8"));
    try t.expectEqual(Lang.en, fromLocale("", null, "C.UTF-8"));
    try t.expectEqual(Lang.en, fromLocale(null, null, null));
}
