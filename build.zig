const std = @import("std");

/// Build resvg first (see README.md); this links its static library.
const resvg_dir = "vendor/resvg-0.51.0";

pub fn build(b: *std.Build) void {
    // The Rust static library is built for the MSVC ABI, so we must match it.
    const target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .msvc },
    });
    const optimize = b.option(std.builtin.Optimize, "optimize", "Default: fast") orelse .fast;
    const strip = b.option(bool, "strip", "Leave out debug info");
    const test_step = b.step("test", "Run unit tests");

    // The Explorer extension.
    const thumbnail = resvgModule(b, "src/thumbnail.zig", target, optimize, false);
    linkStaticCrt(b, thumbnail);
    thumbnail.strip = strip;
    for ([_][]const u8{ "gdi32", "shell32" }) |lib| thumbnail.linkSystemLibrary(lib, .{});
    b.installArtifact(b.addLibrary(.{ .name = "vecpeek", .linkage = .dynamic, .root_module = thumbnail }));
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = thumbnail })).step);

    // Renderer benchmark.
    const bench = resvgModule(b, "src/bench.zig", target, optimize, true);
    b.installArtifact(b.addExecutable(.{ .name = "svgbench", .root_module = bench }));
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bench })).step);

    // Loads the DLL the way Explorer does.
    const host = b.createModule(.{
        .root_source_file = b.path("tests/host.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "com", .module = b.createModule(.{ .root_source_file = b.path("src/com.zig") }) }},
    });
    for ([_][]const u8{ "gdi32", "user32", "ole32", "shlwapi" }) |lib| host.linkSystemLibrary(lib, .{});
    b.installArtifact(b.addExecutable(.{ .name = "host", .root_module = host }));
}

fn resvgModule(
    b: *std.Build,
    root: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    link_libc: bool,
) *std.Build.Module {
    const mod = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = link_libc,
    });
    const header = b.addTranslateC(.{
        .root_source_file = b.path(resvg_dir ++ "/crates/c-api/resvg.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = link_libc,
    });
    mod.addImport("resvg", header.createModule());
    mod.addObjectFile(b.path(resvg_dir ++ "/target/release/resvg.lib"));
    // From `rustc --print native-static-libs`, plus advapi32 for the registry.
    for ([_][]const u8{ "kernel32", "ntdll", "userenv", "ws2_32", "dbghelp", "synchronization", "advapi32" }) |lib| {
        mod.linkSystemLibrary(lib, .{});
    }
    return mod;
}

/// Zig always gives a DLL the dynamic C runtime, which would make it depend on
/// vcruntime140.dll and clash with resvg's static one. Link the static one ourselves.
fn linkStaticCrt(b: *std.Build, mod: *std.Build.Module) void {
    const sdk = std.zig.WindowsSdk.find(b.allocator, b.graph.io, .x86_64, &b.graph.environ_map) catch @panic("Windows SDK not found");
    const kit = sdk.windows10sdk orelse @panic("Windows 10/11 SDK not found");
    const lib = b.fmt("{s}\\Lib\\{s}", .{ kit.path, kit.version });
    mod.addLibraryPath(.{ .cwd_relative = sdk.msvc_lib_dir orelse @panic("MSVC build tools not found") });
    mod.addLibraryPath(.{ .cwd_relative = b.fmt("{s}\\ucrt\\x64", .{lib}) });
    mod.addLibraryPath(.{ .cwd_relative = b.fmt("{s}\\um\\x64", .{lib}) });
    for ([_][]const u8{ "libcmt", "libvcruntime", "libucrt" }) |name| mod.linkSystemLibrary(name, .{});
}
