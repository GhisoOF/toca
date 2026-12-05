//! Para crash "do nada" deixar rastro no log (stderr):
//! - pilha alternativa na thread principal: o tratador de segfault do Zig
//!   (SA_ONSTACK) consegue imprimir o rastro mesmo num estouro de pilha;
//! - sinais que matariam o toca calado (HUP, ABRT, XCPU…) escrevem o nome
//!   no stderr e seguem o efeito padrão (o código de saída continua 128+N).
//! Só funções seguras dentro de tratador de sinal: write(2), sigaction, raise.
const std = @import("std");
const linux = std.os.linux;

var alt_stack: [256 * 1024]u8 align(16) = undefined;

const Sig = struct { sig: linux.SIG, name: []const u8 };
const watched = [_]Sig{
    .{ .sig = .HUP, .name = "SIGHUP (terminal/sessão fechou)" },
    .{ .sig = .ABRT, .name = "SIGABRT (abort de biblioteca C)" },
    .{ .sig = .XCPU, .name = "SIGXCPU (limite de CPU)" },
    .{ .sig = .XFSZ, .name = "SIGXFSZ (limite de arquivo)" },
    .{ .sig = .USR1, .name = "SIGUSR1" },
    .{ .sig = .USR2, .name = "SIGUSR2" },
    .{ .sig = .ALRM, .name = "SIGALRM" },
    .{ .sig = .VTALRM, .name = "SIGVTALRM" },
    .{ .sig = .PROF, .name = "SIGPROF" },
    .{ .sig = .SYS, .name = "SIGSYS (syscall barrada)" },
};

/// SIGINT/SIGTERM: o laço principal vê e sai normalmente (salvando estado),
/// registrando qual chegou. 0 = nenhum.
pub var quit_signal = std.atomic.Value(u8).init(0);

fn onQuitSignal(sig: linux.SIG) callconv(.c) void {
    quit_signal.store(@intCast(@backingInt(sig)), .release);
}

pub fn quitSignalName() ?[]const u8 {
    return switch (quit_signal.load(.acquire)) {
        0 => null,
        @backingInt(linux.SIG.INT) => "SIGINT (Ctrl+C no terminal que abriu o toca)",
        @backingInt(linux.SIG.TERM) => "SIGTERM (pedido de encerrar de outro processo)",
        else => "sinal de saída",
    };
}

pub fn install() void {
    for ([_]linux.SIG{ .INT, .TERM }) |s| {
        const act: linux.Sigaction = .{ .handler = .{ .handler = onQuitSignal }, .mask = linux.sigemptyset(), .flags = linux.SA.RESTART };
        _ = linux.sigaction(s, &act, null);
    }
    const ss: linux.stack_t = .{ .sp = &alt_stack, .flags = 0, .size = alt_stack.len };
    _ = linux.sigaltstack(&ss, null);
    for (watched) |w| {
        const act: linux.Sigaction = .{
            .handler = .{ .handler = onSignal },
            .mask = linux.sigemptyset(),
            .flags = linux.SA.ONSTACK | linux.SA.RESETHAND,
        };
        _ = linux.sigaction(w.sig, &act, null);
    }
}

fn say(s: []const u8) void {
    _ = linux.write(2, s.ptr, s.len);
}

fn onSignal(sig: linux.SIG) callconv(.c) void {
    say("\ntoca: morto pelo sinal ");
    for (watched) |w| if (w.sig == sig) say(w.name);
    say("\n");
    // RESETHAND já voltou ao padrão: reenviar aplica o efeito normal
    _ = linux.kill(linux.getpid(), sig);
}
