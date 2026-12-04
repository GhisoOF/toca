//! Isolamento do processo que decodifica imagens remotas.
//!
//! Depois de `enter()` o processo só consegue: ler/escrever nos fds que já
//! tem (o pipe com o pai), pedir/devolver memória (sem PROT_EXEC) e sair.
//! Qualquer outra syscall (abrir arquivo, socket, exec, fork, ptrace…) mata o
//! processo na hora (SECCOMP_RET_KILL_PROCESS). Limites de memória e CPU
//! seguram imagens feitas para estourar recursos.
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

pub const supported = builtin.os.tag == .linux and builtin.cpu.arch == .x86_64;

pub const Limits = struct {
    /// heap + mmaps privados (RLIMIT_DATA)
    data_bytes: u64 = 512 * 1024 * 1024,
    cpu_seconds: u64 = 20,
    /// diagnóstico: em vez de matar, mostra no stderr qual syscall foi barrada
    trap: bool = false,
};

const SockFilter = extern struct { code: u16, jt: u8, jf: u8, k: u32 };
const SockFprog = extern struct { len: u16, filter: [*]const SockFilter };

// opcodes BPF clássicos
const LD_W_ABS = 0x00 | 0x00 | 0x20;
const JMP_JEQ_K = 0x05 | 0x10 | 0x00;
const JMP_JSET_K = 0x05 | 0x40 | 0x00;
const RET_K = 0x06 | 0x00;

fn stmt(code: u16, k: u32) SockFilter {
    return .{ .code = code, .jt = 0, .jf = 0, .k = k };
}
fn jump(code: u16, k: u32, jt: u8, jf: u8) SockFilter {
    return .{ .code = code, .jt = jt, .jf = jf, .k = k };
}

const AUDIT_ARCH_X86_64: u32 = 0xC000003E;
const RET_KILL = linux.SECCOMP.RET.KILL_PROCESS;
const RET_ALLOW = linux.SECCOMP.RET.ALLOW;
const PROT_EXEC: u32 = 0x4;

// offsets em seccomp_data
const off_nr = @offsetOf(linux.SECCOMP.data, "nr");
const off_arch = @offsetOf(linux.SECCOMP.data, "arch");
const off_arg2 = @offsetOf(linux.SECCOMP.data, "arg2"); // prot do mmap (32 bits baixos)

/// syscalls liberadas (sem argumentos a checar)
const allowed = [_]linux.SYS{ .read, .write, .munmap, .brk, .mremap, .madvise, .exit, .exit_group, .rt_sigreturn };

/// Programa BPF: arquitetura certa → syscall na lista → ok; mmap sem PROT_EXEC → ok; resto → mata.
pub fn program(deny: u32) [5 + allowed.len * 2 + 4]SockFilter {
    var p: [5 + allowed.len * 2 + 4]SockFilter = undefined;
    var i: usize = 0;
    p[i] = stmt(LD_W_ABS, off_arch);
    i += 1;
    p[i] = jump(JMP_JEQ_K, AUDIT_ARCH_X86_64, 1, 0);
    i += 1;
    p[i] = stmt(RET_K, RET_KILL);
    i += 1;
    p[i] = stmt(LD_W_ABS, off_nr);
    i += 1;
    for (allowed) |sys| {
        p[i] = jump(JMP_JEQ_K, @intCast(@backingInt(sys)), 0, 1);
        p[i + 1] = stmt(RET_K, RET_ALLOW);
        i += 2;
    }
    // mmap: só sem PROT_EXEC (nada de gerar código executável)
    p[i] = jump(JMP_JEQ_K, @intCast(@backingInt(linux.SYS.mmap)), 0, 3);
    p[i + 1] = stmt(LD_W_ABS, off_arg2);
    p[i + 2] = jump(JMP_JSET_K, PROT_EXEC, 1, 0);
    p[i + 3] = stmt(RET_K, RET_ALLOW);
    i += 4;
    p[i] = stmt(RET_K, deny);
    i += 1;
    std.debug.assert(i == p.len);
    return p;
}

fn setLimit(res: linux.rlimit_resource, v: u64) !void {
    const lim: linux.rlimit = .{ .cur = v, .max = v };
    if (linux.errno(linux.setrlimit(res, &lim)) != .SUCCESS) return error.Rlimit;
}

/// Fecha fds herdados, aplica limites e instala o seccomp. Irreversível.
pub fn enter(limits: Limits) !void {
    if (!supported) return error.Unsupported;
    // nada herdado além de stdin/stdout/stderr (sockets do X11, etc.)
    _ = linux.close_range(3, std.math.maxInt(linux.fd_t), .{ .UNSHARE = false, .CLOEXEC = false });
    try setLimit(.DATA, limits.data_bytes);
    try setLimit(.CPU, limits.cpu_seconds);
    try setLimit(.CORE, 0);
    try setLimit(.FSIZE, 0);
    try setLimit(.NOFILE, 3);
    try setLimit(.NPROC, 0);
    if (linux.errno(linux.prctl(@backingInt(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0)) != .SUCCESS) return error.NoNewPrivs;
    // sem dump de memória nem ptrace por outros processos do usuário
    _ = linux.prctl(@backingInt(linux.PR.SET_DUMPABLE), 0, 0, 0, 0);
    if (limits.trap) installTrap();
    const prog = program(if (limits.trap) linux.SECCOMP.RET.TRAP else RET_KILL);
    const fprog: SockFprog = .{ .len = prog.len, .filter = &prog };
    if (linux.errno(linux.seccomp(linux.SECCOMP.SET_MODE_FILTER, 0, &fprog)) != .SUCCESS) return error.Seccomp;
}

fn onSigsys(_: linux.SIG, info: *const linux.siginfo_t, _: ?*anyopaque) callconv(.c) void {
    var b: [64]u8 = undefined;
    const nr = info.fields.sigsys.syscall;
    const msg = std.fmt.bufPrint(&b, "seccomp: syscall {d} barrada\n", .{nr}) catch "seccomp\n";
    _ = linux.write(2, msg.ptr, msg.len);
    linux.exit_group(72);
}

fn installTrap() void {
    const act: linux.Sigaction = .{ .handler = .{ .sigaction = onSigsys }, .mask = linux.sigemptyset(), .flags = linux.SA.SIGINFO };
    _ = linux.sigaction(.SYS, &act, null);
}

// ------------------------------------------------------------------ testes

fn forkAndWait(comptime child: fn () void) !u32 {
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.Fork;
    if (pid == 0) {
        child();
        linux.exit_group(0);
    }
    var status: i32 = 0;
    _ = linux.waitpid(@intCast(pid), &status, 0);
    return @bitCast(status);
}

fn childForbidden() void {
    enter(.{}) catch linux.exit_group(10);
    // getpid não está na lista: o kernel mata com SIGSYS
    _ = linux.getpid();
    linux.exit_group(11);
}

fn childAllowed() void {
    enter(.{}) catch linux.exit_group(10);
    const p = std.heap.c_allocator.alloc(u8, 4 * 1024 * 1024) catch linux.exit_group(12);
    @memset(p, 1);
    std.heap.c_allocator.free(p);
    _ = linux.write(2, "", 0);
    linux.exit_group(0);
}

fn childExecMmap() void {
    enter(.{}) catch linux.exit_group(10);
    _ = linux.mmap(null, 4096, .{ .READ = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    linux.exit_group(11);
}

fn childOpen() void {
    enter(.{}) catch linux.exit_group(10);
    _ = linux.open("/etc/passwd", .{}, 0);
    linux.exit_group(11);
}

test "seccomp: syscall proibida mata o processo" {
    if (!supported) return error.SkipZigTest;
    inline for (.{ childForbidden, childExecMmap, childOpen }) |f| {
        const st = try forkAndWait(f);
        try std.testing.expect(linux.W.IFSIGNALED(st));
        try std.testing.expectEqual(linux.SIG.SYS, linux.W.TERMSIG(st));
    }
}

test "seccomp: memória, escrita e saída continuam funcionando" {
    if (!supported) return error.SkipZigTest;
    const st = try forkAndWait(childAllowed);
    try std.testing.expect(linux.W.IFEXITED(st));
    try std.testing.expectEqual(@as(u32, 0), linux.W.EXITSTATUS(st));
}
