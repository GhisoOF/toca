const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // ReleaseSafe por padrão: mantém checagem de limites e overflow em produção.
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const ldc_prefix = b.option([]const u8, "libdatachannel-prefix", "prefixo onde a libdatachannel está instalada (se não estiver no sistema)");

    const tc = b.addTranslateC(.{ .root_source_file = b.path("src/c.h"), .target = target, .optimize = optimize });
    if (ldc_prefix) |p| tc.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ p, "include" }) });
    // libwebp/libpng/libturbojpeg: só o processo isolado `toca --decode-helper` usa;
    // vpx: decodificação de vídeo só no `toca --video-helper`
    // "SDL2" e "libpng16" (e não "sdl2"/"libpng"): o Zig procura o nome na lista
    // do pkg-config, e Fedora/openSUSE só listam sdl2-compat e libpng16. Sem
    // achar, ele usa -lSDL2, que é o nome certo do arquivo.
    const libs = [_][]const u8{ "SDL2", "freetype2", "fontconfig", "opus", "libwebp", "libpng16", "libturbojpeg", "vpx", "x11", "xext", "dbus-1", "libpipewire-0.3" };
    for (libs) |l| tc.linkSystemLibrary(l, .{});
    const c_mod = tc.createModule();

    const strip = b.option(bool, "strip", "remove símbolos de depuração (padrão: sim em release)") orelse (optimize != .debug);
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = strip,
    });
    exe_mod.addImport("c", c_mod);
    for (libs) |l| exe_mod.linkSystemLibrary(l, .{});
    if (ldc_prefix) |p| {
        exe_mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
        exe_mod.addRPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
    }
    exe_mod.linkSystemLibrary("datachannel", .{ .use_pkg_config = .no });
    // PipeWire da transmissão no Wayland (macros SPA: em C)
    exe_mod.addCSourceFile(.{ .file = b.path("src/capture/pw_shim.c"), .flags = &.{ "-std=c11", "-D_GNU_SOURCE" } });
    exe_mod.addCSourceFile(.{ .file = b.path("src/capture/v4l2_shim.c"), .flags = &.{ "-std=c11", "-D_GNU_SOURCE" } });

    const opts = b.addOptions();
    opts.addOption(bool, "lean_alloc", b.option(bool, "lean-alloc", "usa malloc da libc em vez do allocator seguro do std (menos RAM)") orelse false);
    exe_mod.addOptions("build_options", opts);

    const exe = b.addExecutable(.{ .name = "toca", .root_module = exe_mod });
    b.installArtifact(exe);
    // ícone do menu de aplicativos. A entrada (.desktop) quem grava é o
    // `toca --install-desktop`, com o caminho completo do binário: o build
    // não sabe o prefixo na configuração e o menu pode não ter ~/.local/bin
    // no PATH. (O ebuild instala o packaging/toca.desktop, que em /usr/bin acha.)
    b.installFile("packaging/toca.svg", "share/icons/hicolor/scalable/apps/toca.svg");

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Executa o toca").dependOn(&run.step);

    // ferramenta de teste da voz (precisa de um livekit-server --dev local)
    const lib_mod = b.createModule(.{ .root_source_file = b.path("src/lib.zig"), .target = target, .optimize = optimize, .link_libc = true });
    lib_mod.addImport("c", c_mod);
    const probe_mod = b.createModule(.{ .root_source_file = b.path("tests/voice_probe.zig"), .target = target, .optimize = optimize, .link_libc = true });
    probe_mod.addImport("toca", lib_mod);
    for (libs) |l| probe_mod.linkSystemLibrary(l, .{});
    if (ldc_prefix) |p| {
        probe_mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
        probe_mod.addRPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
    }
    probe_mod.linkSystemLibrary("datachannel", .{ .use_pkg_config = .no });
    const probe = b.addExecutable(.{ .name = "voice-probe", .root_module = probe_mod });
    const voice_step = b.step("voice-probe", "Compila os testes de voz (loopback e LiveKit)");
    voice_step.dependOn(&b.addInstallArtifact(probe, .{}).step);

    const loop_mod = b.createModule(.{ .root_source_file = b.path("tests/rtc_loopback.zig"), .target = target, .optimize = optimize, .link_libc = true });
    loop_mod.addImport("toca", lib_mod);
    for (libs) |l| loop_mod.linkSystemLibrary(l, .{});
    if (ldc_prefix) |p| {
        loop_mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
        loop_mod.addRPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
    }
    loop_mod.linkSystemLibrary("datachannel", .{ .use_pkg_config = .no });
    const loop = b.addExecutable(.{ .name = "rtc-loopback", .root_module = loop_mod });
    const vloop_mod = b.createModule(.{ .root_source_file = b.path("tests/video_loopback.zig"), .target = target, .optimize = optimize, .link_libc = true });
    vloop_mod.addImport("toca", lib_mod);
    for (libs) |l| vloop_mod.linkSystemLibrary(l, .{});
    if (ldc_prefix) |p| {
        vloop_mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
        vloop_mod.addRPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
    }
    vloop_mod.linkSystemLibrary("datachannel", .{ .use_pkg_config = .no });
    // PipeWire da transmissão no Wayland (macros SPA: em C)
    vloop_mod.addCSourceFile(.{ .file = b.path("src/capture/pw_shim.c"), .flags = &.{ "-std=c11", "-D_GNU_SOURCE" } });
    vloop_mod.addCSourceFile(.{ .file = b.path("src/capture/v4l2_shim.c"), .flags = &.{ "-std=c11", "-D_GNU_SOURCE" } });
    voice_step.dependOn(&b.addInstallArtifact(b.addExecutable(.{ .name = "video-loopback", .root_module = vloop_mod }), .{}).step);
    const pc_mod = b.createModule(.{ .root_source_file = b.path("tests/proto_check.zig"), .target = target, .optimize = optimize, .link_libc = true });
    pc_mod.addImport("toca", lib_mod);
    for (libs) |l| pc_mod.linkSystemLibrary(l, .{});
    if (ldc_prefix) |p| {
        pc_mod.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
        pc_mod.addRPath(.{ .cwd_relative = b.pathJoin(&.{ p, "lib" }) });
    }
    pc_mod.linkSystemLibrary("datachannel", .{ .use_pkg_config = .no });
    voice_step.dependOn(&b.addInstallArtifact(b.addExecutable(.{ .name = "proto-check", .root_module = pc_mod }), .{}).step);
    voice_step.dependOn(&b.addInstallArtifact(loop, .{}).step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.addImport("c", c_mod);
    for (libs) |l| test_mod.linkSystemLibrary(l, .{});
    test_mod.addCSourceFile(.{ .file = b.path("src/capture/pw_shim.c"), .flags = &.{ "-std=c11", "-D_GNU_SOURCE" } });
    test_mod.addCSourceFile(.{ .file = b.path("src/capture/v4l2_shim.c"), .flags = &.{ "-std=c11", "-D_GNU_SOURCE" } });
    const tests = b.addTest(.{ .root_module = test_mod });
    b.step("test", "Testes unitários").dependOn(&b.addRunArtifact(tests).step);
}
