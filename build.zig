const std = @import("std");

const BuildInput = struct {
    devkitarm: []const u8,
    gcc_arm_sysroot: []const u8,
    target: std.Build.ResolvedTarget,
};

const release_install_dir: std.Build.InstallDir = .{ .custom = "release" };

pub fn build(b: *std.Build) !void {
    const devkitarm = b.option([]const u8, "devkitarm", "devkitarm location") orelse "/opt/devkitpro/devkitARM";
    const major_version: u32 = b.option(u32, "major_version", "for release, the major version") orelse 999;
    const minor_version = b.option([]const u8, "minor_version", "for release, the minor version") orelse "unknown";
    const gcc_arm_sysroot = b.pathJoin(&.{ devkitarm, "arm-none-eabi" });

    if (major_version > 999) {
        @panic("Error: major version can't be more than 999");
    }
    if (minor_version.len > 15) {
        @panic("Error: minor version can't be more than 15 characters long");
    }

    const query = try std.Build.parseTargetQuery(.{
        .arch_os_abi = "thumbeb-freestanding-eabi",
        .cpu_features = "arm926ej_s",
    });
    const target = b.resolveTargetQuery(query);
    const native_target = b.resolveTargetQuery(.{});

    const input: BuildInput = .{
        .devkitarm = devkitarm,
        .gcc_arm_sysroot = gcc_arm_sysroot,
        .target = target,
    };

    const cios_lib = try setup_cios(b, &input);
    const usb_lib = try setup_usblib(b, &input);
    const stripios = setup_stripios(b);

    const release_step = b.step("makerelease", "make release");
    const build_dir = b.fmt("d2x-v{d}-{s}", .{ major_version, minor_version });

    const configure_info: ConfigureInput = .{
        .b = b,
        .input = &input,
        .cios = cios_lib,
        .usblib = usb_lib,
        .stripios = stripios,
        .release_step = release_step,
        .build_dir = build_dir,
    };
    dip.exec(&configure_info);
    ehci.exec(&configure_info);
    es.exec(&configure_info);
    fat.exec(&configure_info);
    ffs.exec(&configure_info);
    mload.exec(&configure_info);
    usb.exec(&configure_info);

    const release_subst = b.addExecutable(.{
        .name = "release-subst",
        .root_module = b.createModule(.{
            .root_source_file = b.path("release-subst/main.zig"),
            .target = native_target,
        }),
    });

    replaceVars(b, "ciosmaps.xml", major_version, minor_version, release_step, release_subst);
    replaceVars(b, "ciosmaps-vWii.xml", major_version, minor_version, release_step, release_subst);
    replaceVars(b, "ReadMe.txt", major_version, minor_version, release_step, release_subst);

    const copy_changelog = b.addInstallFileWithDir(b.path("data/Changelog.txt"), release_install_dir, "Changelog.txt");

    release_step.dependOn(&copy_changelog.step);
}

fn replaceVars(b: *std.Build, filename: []const u8, major: u32, minor: []const u8, release_step: *std.Build.Step, release_subst: *std.Build.Step.Compile) void {
    const file = b.path(b.pathJoin(&.{ "data", filename }));
    const run_step = b.addRunArtifact(release_subst);
    run_step.addFileArg(file);
    const output = run_step.addOutputFileArg(filename);
    run_step.addArg(b.fmt("{d}", .{major}));
    run_step.addArg(minor);

    const install_step = b.addInstallFileWithDir(
        output,
        release_install_dir,
        filename,
    );

    release_step.dependOn(&install_step.step);
}

fn setup_cios(b: *std.Build, input: *const BuildInput) !*std.Build.Step.Compile {
    const library = b.addLibrary(.{
        .name = "cios",
        .root_module = b.createModule(.{
            .optimize = .ReleaseSmall,
            .target = input.target,
            .omit_frame_pointer = true,
            .unwind_tables = .none,
        }),
    });
    library.root_module.no_builtin = true;
    // do not remove this or else you will spend all evening figuring out why ehci-module and usb-module don't compile
    library.link_function_sections = true;
    library.addIncludePath(b.path("source/cios-lib"));

    // depends on devkitarm install
    addSharedLibraries(b, library.root_module, input);

    library.root_module.addCSourceFiles(.{
        .root = b.path("source/cios-lib"),
        .files = &.{
            "direct_syscalls.S",
            "fat_tools.c",
            "ios.c",
            "ipc.c",
            "isfs.c",
            "libc.c",
            "log.c",
            "mem.c",
            "sdhc_server.c",
            "sdio.c",
            "stealth.c",
            "str_utils.c",
            "swi_mload.c",
            "syscalls_dbg.c",
            "syscalls.S",
            "timer.c",
            "tools.S",
            "vsprintf.c",
            "libwbfs/libwbfs.c",
            "libwbfs/rijndael.c",
            "libwbfs/wiidisc.c",
        },
        .flags = &.{ "-Wall", "-Wstrict-prototypes", "-fno-unwind-tables" },
    });

    //library.installHeadersDirectory(b.path("source/cios-lib"), "", .{});
    //library.installHeadersDirectory(b.path("source/cios-lib/libwbfs"), "libwbfs", .{});

    return library;
}

fn setup_usblib(b: *std.Build, input: *const BuildInput) !*std.Build.Step.Compile {
    const library = b.addLibrary(.{
        .name = "usblib",
        .root_module = b.createModule(.{
            .optimize = .ReleaseSmall,
            .target = input.target,
            .omit_frame_pointer = true,
            .unwind_tables = .none,
        }),
    });
    library.root_module.no_builtin = true;
    library.link_function_sections = true;
    library.addIncludePath(b.path("source/cios-lib"));
    library.addIncludePath(b.path("source/usb-lib"));

    addSharedLibraries(b, library.root_module, input);

    library.addCSourceFile(.{
        .file = b.path("source/usb-lib/usbstorage.c"),
        .flags = &.{ "-Wall", "-Wstrict-prototypes", "-fno-unwind-tables" },
    });

    return library;
}

fn addBuildTime(b: *std.Build, module: *std.Build.Module) void {
    var outCode: u8 = 0;
    const v = b.runAllowFail(&.{ "git", "log", "-1", "--pretty=%ct" }, &outCode, .Ignore) catch
        b.fmt("{0d}", .{std.time.timestamp()});
    const x = b.fmt("@{0s}", .{std.mem.trimRight(u8, v, &.{ '\n', '\r' })});

    const date = b.fmt("\"{0s}\"", .{std.mem.trimRight(u8, b.run(&.{ "date", "-u", "-d", x, "+'%b %e %Y'" }), &.{ '\n', '\r' })});
    const time = b.fmt("\"{0s}\"", .{std.mem.trimRight(u8, b.run(&.{ "date", "-u", "-d", x, "+'%H:%M:%S'" }), &.{ '\n', '\r' })});

    module.addCMacro("__TIME__", time);
    module.addCMacro("__DATE__", date);
}

const ModuleInfo = struct {
    name: []const u8,
    sources: []const []const u8,
    additional_flags: []const []const u8,
    release_name: []const u8,
    extra_includes: []const []const u8 = &.{},
    strip_addr: ?u32 = null,
    has_module: bool = false,
    link_usb: bool = true,
};

const ConfigureInput = struct {
    b: *std.Build,
    input: *const BuildInput,
    cios: *std.Build.Step.Compile,
    usblib: *std.Build.Step.Compile,
    stripios: *std.Build.Step.Compile,
    release_step: *std.Build.Step,
    build_dir: []const u8,
};

const dip = setup_module(.{
    .name = "dip-plugin",
    .sources = &.{
        "config.c",
        "dip_calls.S",
        "dip.c",
        "dma.c",
        "fat.c",
        "frag.c",
        "main.c",
        "patches.c",
        "plugin.c",
        "sdhc.c",
        "start.S",
        "wbfs.c",
        // "riiv_patches.c",
    },
    .additional_flags = &.{},
    .release_name = "DIPP",
});

const ehci = setup_module(.{
    .name = "ehci-module",
    .sources = &.{
        "loop.c",
        "main.c",
        "start.S",
        "tinyehci.c",
        "usb_os.c",
        "wbfs.c",
    },
    .additional_flags = &.{"-Wstrict-prototypes"},
    .extra_includes = &.{"source/ehci-module/tinyehci"},
    .release_name = "EHCI",
    .link_usb = false,
});

const es = setup_module(.{
    .name = "es-plugin",
    .sources = &.{
        "config.c",
        "di.c",
        "es_calls.S",
        "main.c",
        "patches.c",
        "plugin.c",
        "start.S",
    },
    .additional_flags = &.{},
    .release_name = "ES",
});

const fat = setup_module(.{
    .name = "fat-module",
    .sources = &.{
        "ccsbcs.c",
        "diskio.c",
        "fat_wrapper.c",
        "ff.c",
        "led.c",
        "main.c",
        "start.S",
        "syscall.c",
    },
    .additional_flags = &.{},
    .release_name = "FAT",
});

const ffs = setup_module(.{
    .name = "ffs-plugin",
    .sources = &.{
        "iop.c",
        "fat.c",
        "fs_calls.S",
        "fs_dump.c",
        "fs_tools.c",
        "iop_calls.S",
        "main.c",
        "patches.c",
        "plugin.c",
        "start.S",
    },
    .additional_flags = &.{},
    .release_name = "FFSP",
});

const mload = setup_module(.{
    .name = "mload-module",
    .sources = &.{
        "debug.c",
        "detect.c",
        "elf.c",
        "gecko.c",
        "gpio.c",
        "main.c",
        "patches.c",
        "start.S",
        "swi_asm.S",
        "swi.c",
        "tid.c",
    },
    .additional_flags = &.{},
    .release_name = "MLOAD",
    .strip_addr = 0x13700000,
});

const usb = setup_module(.{
    .name = "usb-module",
    .sources = &.{
        "main.c",
        "start.S",
        "usb2.c",
        "usbglue.c",
        "usbstorage.c",
        "wbfs.c",
    },
    .additional_flags = &.{},
    .release_name = "USBS",
    .link_usb = false,
});

fn setup_module(comptime info: ModuleInfo) type {
    return struct {
        pub fn exec(
            configure_info: *const ConfigureInput,
        ) void {
            _ = configure_module(
                configure_info,
                &info,
            );
        }
    };
}

fn addSharedLibraries(b: *std.Build, module: *std.Build.Module, input: *const BuildInput) void {
    // REQUIRED, or else build fails
    module.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ input.gcc_arm_sysroot, "include" }) });
    // module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ input.gcc_arm_sysroot, "lib" }) });
}

fn setup_stripios(b: *std.Build) *std.Build.Step.Compile {
    const native_target = b.resolveTargetQuery(.{});
    const stripios = b.addExecutable(.{
        .name = "stripios",
        .root_module = b.createModule(.{
            .target = native_target,
        }),
    });
    stripios.linkLibCpp();
    stripios.addCSourceFile(.{
        .file = b.path("stripios_src/main.cpp"),
    });

    return stripios;
}

fn configure_module(
    configure_info: *const ConfigureInput,
    info: *const ModuleInfo,
) std.Build.LazyPath {
    const b = configure_info.b;
    const cios = configure_info.cios;
    const stripios = configure_info.stripios;
    const input = configure_info.input;
    const build_dir = configure_info.build_dir;
    const release_step = configure_info.release_step;

    const out_module = b.createModule(.{
        .optimize = .ReleaseSmall,
        .target = input.target,
        .omit_frame_pointer = true,
        .unwind_tables = .none,
        .strip = true,
    });
    // i will harm myself and others if i see .ARM.exidx in the output
    out_module.error_tracing = false;

    addBuildTime(b, out_module);

    const out = b.addExecutable(.{
        .name = b.fmt("{0s}.elf.orig", .{info.name}),
        .root_module = out_module,
    });

    out.linkLibrary(cios);
    if (info.link_usb) {
        out.linkLibrary(configure_info.usblib);
        out.addIncludePath(b.path("source/usb-lib/"));
    }

    out.root_module.no_builtin = true;
    out.link_function_sections = true;
    out.addIncludePath(b.path(b.fmt("source/{0s}/", .{info.name})));
    out.addIncludePath(b.path("source/cios-lib"));

    for (info.extra_includes) |incl| {
        out.addIncludePath(b.path(incl));
    }

    addSharedLibraries(b, out.root_module, input);

    const flags = std.mem.concat(
        b.allocator,
        []const u8,
        &.{ &.{ "-Wall", "-Wno-address-of-packed-member", "-Wno-builtin-macro-redefined", "-fno-unwind-tables", "-fno-exceptions" }, info.additional_flags },
    ) catch @panic("OOM");
    out.addCSourceFiles(.{
        .root = b.path(b.pathJoin(&.{ "source", info.name })),
        .files = info.sources,
        .flags = flags,
    });

    out.setLinkerScript(b.path(b.pathJoin(&.{ "source", info.name, "link.ld" })));

    out.link_gc_sections = true;
    out.linkage = .static;

    const install_step = b.addInstallArtifact(out, .{ .dest_dir = .{ .override = .bin } });

    b.getInstallStep().dependOn(&install_step.step);

    const strip_step = b.addRunArtifact(stripios);
    strip_step.addArtifactArg(out);
    const stripped_file_name = b.fmt("{0s}.elf", .{info.name});
    const stripped_file = strip_step.addOutputFileArg(stripped_file_name);
    if (info.strip_addr) |addr| {
        strip_step.addArg("strip");
        strip_step.addArg(b.fmt("0x{x}", .{addr}));
    }

    const install_stripped_file = b.addInstallBinFile(stripped_file, stripped_file_name);

    b.getInstallStep().dependOn(&install_stripped_file.step);

    const release_file = b.addInstallFileWithDir(stripped_file, release_install_dir, b.pathJoin(&.{ build_dir, b.fmt("{s}.app", .{info.release_name}) }));

    release_step.dependOn(&release_file.step);

    return stripped_file;
}
