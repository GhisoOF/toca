//! Layout de "chips" numa linha (participantes do painel de voz): quantos
//! cabem na largura, reservando espaço para o indicador "+N" quando sobra.
const std = @import("std");

pub const gap: usize = 2;

/// Largura (colunas) do texto "+N".
pub fn moreWidth(n: usize) usize {
    var w: usize = 1; // '+'
    var x = n;
    while (true) {
        w += 1;
        x /= 10;
        if (x == 0) break;
    }
    return w;
}

/// Quantos chips (larguras em colunas, na ordem) cabem em `avail` colunas,
/// com `gap` entre eles; se nem todos cabem, garante espaço para "+N".
pub fn fit(widths: []const usize, avail: usize) usize {
    var used: usize = 0;
    var i: usize = 0;
    while (i < widths.len) : (i += 1) {
        const need = widths[i] + (if (i > 0) gap else 0);
        const rest = widths.len - i - 1;
        // depois deste ainda sobra gente: precisa caber o "+N" também
        const tail = if (rest > 0) gap + moreWidth(rest) else 0;
        if (used + need + tail > avail) {
            // não cabe este + o "+N": tenta só o "+N" dos que faltam
            break;
        }
        used += need;
    }
    return i;
}

test "+N" {
    try std.testing.expectEqual(@as(usize, 2), moreWidth(3));
    try std.testing.expectEqual(@as(usize, 3), moreWidth(12));
}

test "todos cabem" {
    try std.testing.expectEqual(@as(usize, 3), fit(&.{ 5, 5, 5 }, 19)); // 5+2+5+2+5 = 19
    try std.testing.expectEqual(@as(usize, 0), fit(&.{}, 10));
}

test "corta e reserva o +N" {
    // 5+2+5 = 12; com o 3º (19) não cabe em 18 → mostra 2 e "+1" (12+2+2 = 16 ≤ 18)
    try std.testing.expectEqual(@as(usize, 2), fit(&.{ 5, 5, 5 }, 18));
    // 5 + "+2" (2+2) = 9 cabe em 10, mas 5+2+5 + "+1" = 16 não
    try std.testing.expectEqual(@as(usize, 1), fit(&.{ 5, 5, 5 }, 10));
    // nem o primeiro com "+2" cabe → 0 (a UI mostra só "+3")
    try std.testing.expectEqual(@as(usize, 0), fit(&.{ 5, 5, 5 }, 6));
    // o último não precisa de "+N"
    try std.testing.expectEqual(@as(usize, 1), fit(&.{10}, 10));
}
