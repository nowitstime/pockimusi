const std = @import("std");

const core_cflags = [_][]const u8{
    "-std=c11",
    "-ffp-contract=off",
    "-fno-math-errno",
    "-fvisibility=hidden",
    "-Wall",
    "-Wextra",
    "-Werror=implicit-function-declaration",
};

const host_cflags = [_][]const u8{
    "-std=c11",
    "-ffp-contract=off",
    "-fno-math-errno",
    "-fvisibility=hidden",
    "-Wall",
    "-Wextra",
    "-Wno-unused-function",
    "-Wno-unused-parameter",
};

fn addCoreSources(b: *std.Build, mod: *std.Build.Module, include_host_miniaudio: bool, is_windows_dll: bool, tune_a53: bool) void {
    mod.addIncludePath(b.path("include"));
    mod.addIncludePath(b.path("src"));
    mod.addIncludePath(b.path("third_party"));

    var flags = std.ArrayList([]const u8).init(b.allocator);
    flags.appendSlice(&core_cflags) catch @panic("OOM");
    if (is_windows_dll) {
        flags.append("-DPOCKIDSP_BUILDING_DLL=1") catch @panic("OOM");
    }
    if (tune_a53) {
        flags.append("-mtune=cortex-a53") catch @panic("OOM");
    }

    const core_sources = [_][]const u8{
        "src/engine.c",
        "src/presets.c",
        "src/voice_sub.c",
        "src/voice_fm.c",
        "src/voice_formant.c",
        "src/voice_ks.c",
        "src/voice_wave.c",
        "src/voice_drum.c",
        "src/drum_pcm_gen.c",
        "src/fx_track.c",
        "src/bus_master.c",
    };
    for (core_sources) |src| {
        mod.addCSourceFile(.{
            .file = b.path(src),
            .flags = flags.items,
        });
    }

    if (include_host_miniaudio) {
        var hflags = std.ArrayList([]const u8).init(b.allocator);
        hflags.appendSlice(&host_cflags) catch @panic("OOM");
        if (is_windows_dll) {
            hflags.append("-DPOCKIDSP_BUILDING_DLL=1") catch @panic("OOM");
        }
        if (tune_a53) {
            hflags.append("-mtune=cortex-a53") catch @panic("OOM");
        }
        mod.addCSourceFile(.{
            .file = b.path("src/host_miniaudio.c"),
            .flags = hflags.items,
        });
        mod.addCSourceFile(.{
            .file = b.path("src/fast_keys.c"),
            .flags = hflags.items,
        });
    }
}

fn linkPlatformAudio(lib: *std.Build.Step.Compile, os_tag: std.Target.Os.Tag) void {
    lib.linkLibC();
    switch (os_tag) {
        .linux => {
            lib.linkSystemLibrary("pthread");
            lib.linkSystemLibrary("dl");
            lib.linkSystemLibrary("m");
        },
        .windows => {
            lib.linkSystemLibrary("ole32");
            lib.linkSystemLibrary("winmm");
        },
        .macos => {
            // miniaudio dlopens CoreAudio/AudioToolbox at runtime when MA_NO_RUNTIME_LINKING is not set,
            // allowing cross-compilation from Linux without an Apple SDK!
        },
        else => {},
    }
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseFast });

    // -------------------------------------------------------------------------
    // 1. Host shared library (default `zig build`)
    // -------------------------------------------------------------------------
    const host_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    const is_win = target.result.os.tag == .windows;
    addCoreSources(b, host_mod, true, is_win, false);
    const host_lib = b.addLibrary(.{
        .linkage = .dynamic,
        .name = "pockidsp",
        .root_module = host_mod,
    });
    linkPlatformAudio(host_lib, target.result.os.tag);
    b.installArtifact(host_lib);

    // -------------------------------------------------------------------------
    // 2. Native C unit tests (`zig build test`)
    //    Notice: engine.c links zero libm; -lm is only for test_dsp.c reference checks
    // -------------------------------------------------------------------------
    const test_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseSafe,
    });
    addCoreSources(b, test_mod, false, false, false);
    test_mod.addCSourceFile(.{
        .file = b.path("tests/test_dsp.c"),
        .flags = &core_cflags,
    });
    const test_exe = b.addExecutable(.{
        .name = "test_dsp",
        .root_module = test_mod,
    });
    test_exe.linkLibC();
    if (target.result.os.tag == .linux) test_exe.linkSystemLibrary("m");

    const run_tests = b.addRunArtifact(test_exe);
    const test_step = b.step("test", "Build and run native C DSP unit tests");
    test_step.dependOn(&run_tests.step);

    // -------------------------------------------------------------------------
    // 3. Worst-case 24-voice + FX CPU benchmark (`zig build bench`)
    // -------------------------------------------------------------------------
    const bench_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
    });
    addCoreSources(b, bench_mod, false, false, false);
    bench_mod.addCSourceFile(.{
        .file = b.path("tests/bench_dsp.c"),
        .flags = &core_cflags,
    });
    const bench_exe = b.addExecutable(.{
        .name = "bench_dsp",
        .root_module = bench_mod,
    });
    bench_exe.linkLibC();

    const run_bench = b.addRunArtifact(bench_exe);
    if (b.args) |args| run_bench.addArgs(args);
    const bench_step = b.step("bench", "Run worst-case 24-voice + FX DSP benchmark");
    bench_step.dependOn(&run_bench.step);

    // -------------------------------------------------------------------------
    // 4. Cross-compile all release targets (`zig build libs`)
    //    Outputs under zig-out/libs/<target-dir>/
    // -------------------------------------------------------------------------
    const libs_step = b.step("libs", "Cross-compile shared libs (Linux/Win/macOS) + wasm32");

    const CrossTarget = struct {
        dir: []const u8,
        query: std.Target.Query,
        with_miniaudio: bool,
        tune_a53: bool = false,
    };

    const targets = [_]CrossTarget{
        .{
            .dir = "linux-x86_64",
            .query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu, .glibc_version = .{ .major = 2, .minor = 31, .patch = 0 } },
            .with_miniaudio = true,
        },
        .{
            .dir = "linux-aarch64",
            .query = .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .gnu, .glibc_version = .{ .major = 2, .minor = 31, .patch = 0 } },
            .with_miniaudio = true,
            .tune_a53 = true,
        },
        .{
            .dir = "windows-x64",
            .query = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
            .with_miniaudio = true,
        },
        .{
            .dir = "macos-x86_64",
            .query = .{ .cpu_arch = .x86_64, .os_tag = .macos },
            .with_miniaudio = false, // core-only without Apple SDK; macOS CI or SDK adds Shim B
        },
        .{
            .dir = "macos-aarch64",
            .query = .{ .cpu_arch = .aarch64, .os_tag = .macos },
            .with_miniaudio = false,
        },
    };

    for (targets) |ct| {
        const rt = b.resolveTargetQuery(ct.query);
        const m = b.createModule(.{
            .target = rt,
            .optimize = .ReleaseFast,
            .strip = true,
        });
        addCoreSources(b, m, ct.with_miniaudio, rt.result.os.tag == .windows, ct.tune_a53);
        if (!ct.with_miniaudio) {
            m.addCSourceFile(.{
                .file = b.path("src/host_stub.c"),
                .flags = &core_cflags,
            });
        }
        const lib = b.addLibrary(.{
            .linkage = .dynamic,
            .name = "pockidsp",
            .root_module = m,
        });
        if (ct.with_miniaudio) {
            linkPlatformAudio(lib, rt.result.os.tag);
        } else {
            lib.linkLibC();
        }
        const inst = b.addInstallArtifact(lib, .{
            .dest_dir = .{ .override = .{ .custom = b.fmt("libs/{s}", .{ct.dir}) } },
        });
        libs_step.dependOn(&inst.step);
    }

    // Android aarch64 (Snapdragon laptop / Android phones): libc-free -fPIC shared
    // object with zero bionic/NDK dependency (uses Shim A QueueableSource in LÖVE).
    const android_target = b.resolveTargetQuery(.{
        .cpu_arch = .aarch64,
        .os_tag = .linux,
        .abi = .none,
    });
    const android_mod = b.createModule(.{
        .target = android_target,
        .optimize = .ReleaseFast,
        .strip = true,
        .pic = true,
    });
    addCoreSources(b, android_mod, false, false, false);
    android_mod.addCSourceFile(.{
        .file = b.path("src/host_stub.c"),
        .flags = &core_cflags,
    });
    android_mod.addCSourceFile(.{
        .file = b.path("src/freestanding_rt.c"),
        .flags = &core_cflags,
    });
    const android_lib = b.addLibrary(.{
        .linkage = .dynamic,
        .name = "pockidsp",
        .root_module = android_mod,
    });
    const android_inst = b.addInstallArtifact(android_lib, .{
        .dest_dir = .{ .override = .{ .custom = "libs/android-aarch64" } },
    });
    libs_step.dependOn(&android_inst.step);

    // Standalone RG35XX (aarch64-linux-gnu.2.31) benchmark executable
    const rg_target = b.resolveTargetQuery(.{
        .cpu_arch = .aarch64,
        .os_tag = .linux,
        .abi = .gnu,
        .glibc_version = .{ .major = 2, .minor = 31, .patch = 0 },
    });
    const rg_bench_mod = b.createModule(.{
        .target = rg_target,
        .optimize = .ReleaseFast,
    });
    addCoreSources(b, rg_bench_mod, false, false, true);
    rg_bench_mod.addCSourceFile(.{
        .file = b.path("tests/bench_dsp.c"),
        .flags = &core_cflags,
    });
    const rg_bench = b.addExecutable(.{
        .name = "bench_dsp_aarch64",
        .root_module = rg_bench_mod,
    });
    rg_bench.linkLibC();
    const rg_inst = b.addInstallArtifact(rg_bench, .{
        .dest_dir = .{ .override = .{ .custom = "libs/linux-aarch64" } },
    });
    libs_step.dependOn(&rg_inst.step);

    // WebAssembly freestanding core (zero imports, zero libc!)
    // ReleaseFast + modern universally-supported WASM features (bulk-memory,
    // nontrapping-fptoint, sign-ext) for 2-3x faster AudioWorklet DSP.
    const wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
        .cpu_features_add = std.Target.wasm.featureSet(&.{
            .bulk_memory,
            .nontrapping_fptoint,
            .sign_ext,
        }),
    });
    const wasm_mod = b.createModule(.{
        .target = wasm_target,
        .optimize = .ReleaseFast,
        .strip = true,
    });
    addCoreSources(b, wasm_mod, false, false, false);
    wasm_mod.addCSourceFile(.{
        .file = b.path("src/wasm_exports.c"),
        .flags = &core_cflags,
    });
    const wasm_exe = b.addExecutable(.{
        .name = "pockidsp",
        .root_module = wasm_mod,
    });
    wasm_exe.entry = .disabled;
    wasm_exe.rdynamic = true;
    const wasm_inst = b.addInstallArtifact(wasm_exe, .{
        .dest_dir = .{ .override = .{ .custom = "libs/wasm" } },
    });
    libs_step.dependOn(&wasm_inst.step);

    const wasm_step = b.step("wasm", "Build standalone wasm32-freestanding pockidsp.wasm");
    wasm_step.dependOn(&wasm_inst.step);

    // -------------------------------------------------------------------------
    // 5. Build all libs & pack them into pockimusi/Pockimusi.love (`zig build love`)
    // -------------------------------------------------------------------------
    const love_step = b.step("love", "Build native libs and package self-contained Pockimusi.love");
    const pack_cmd = b.addSystemCommand(&.{
        "python3",
        "../build.py",
        "--native-libs",
        b.getInstallPath(.prefix, "libs"),
    });
    pack_cmd.step.dependOn(libs_step);
    love_step.dependOn(&pack_cmd.step);
}
