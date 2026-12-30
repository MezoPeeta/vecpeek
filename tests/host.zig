//! host <vecpeek.dll> <size> <list.txt> <sheet.bmp> [--times]
//!
//! Loads the DLL and drives it through COM the way Explorer does, without registering
//! it: checks the interface rules, renders every file, then hammers it from 8 threads
//! while watching for leaks. With --times, only prints the microseconds for each file.
const std = @import("std");
const com = @import("com");
const windows = std.os.windows;

const clsid = com.GUID.parse("{0D421560-8CB1-449B-A622-E48F91570D67}");
const columns = 10;
const gpa = std.heap.smp_allocator;

const GetClassObject = *const fn (*const com.GUID, *const com.GUID, *?*anyopaque) callconv(.winapi) i32;
extern "shlwapi" fn SHCreateMemStream(?[*]const u8, u32) callconv(.winapi) ?*com.IStream;
extern "gdi32" fn GetObjectW(com.HBITMAP, i32, *Bitmap) callconv(.winapi) i32;
extern "user32" fn GetGuiResources(windows.HANDLE, u32) callconv(.winapi) u32;
extern "ole32" fn CoInitializeEx(?*anyopaque, u32) callconv(.winapi) i32;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;

const Bitmap = extern struct { type: i32, width: i32, height: i32, stride: i32, planes: u16, bpp: u16, bits: ?[*]const u8 };

extern "kernel32" fn LoadLibraryW([*:0]const u16) callconv(.winapi) ?windows.HMODULE;
extern "kernel32" fn GetProcAddress(windows.HMODULE, [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn K32GetProcessMemoryInfo(windows.HANDLE, *MemoryCounters, u32) callconv(.winapi) i32;

const MemoryCounters = extern struct {
    size: u32 = @sizeOf(MemoryCounters),
    page_faults: u32 = 0,
    /// Peak and current working set, then four paged and non-paged pool sizes.
    other: [6]usize = @splat(0),
    pagefile: usize = 0,
    peak_pagefile: usize = 0,
};

var io: std.Io = undefined;
var factory: *com.IClassFactory = undefined;

const Timer = struct {
    start: std.Io.Timestamp,

    fn begin() Timer {
        return .{ .start = std.Io.Clock.awake.now(io) };
    }
    fn read(self: Timer) u64 {
        return @intCast(self.start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
    }
};

fn expect(ok: bool, comptime what: []const u8) void {
    std.debug.print("{s}  {s}\n", .{ if (ok) "pass" else "FAIL", what });
    if (!ok) failures += 1;
}
var failures: u32 = 0;

fn create() *com.IThumbnailProvider {
    var out: ?*anyopaque = null;
    std.debug.assert(factory.vtable.CreateInstance(factory, null, &com.IID_IThumbnailProvider, &out) == 0);
    return @ptrCast(@alignCast(out.?));
}

fn initialize(provider: *com.IThumbnailProvider, data: []const u8) i32 {
    var out: ?*anyopaque = null;
    std.debug.assert(provider.vtable.base.QueryInterface(provider, &com.IID_IInitializeWithStream, &out) == 0);
    const init: *com.IInitializeWithStream = @ptrCast(@alignCast(out.?));
    defer _ = init.vtable.base.Release(init);
    const stream = SHCreateMemStream(data.ptr, @intCast(data.len)).?;
    defer _ = stream.vtable.base.Release(stream);
    return init.vtable.Initialize(init, stream, 0);
}

const Result = struct { hr: i32, bitmap: ?com.HBITMAP = null, refs_left: u32 = 0 };

fn thumbnail(data: []const u8, size: u32) Result {
    const provider = create();
    var result: Result = .{ .hr = initialize(provider, data) };
    if (result.hr == 0) {
        var alpha: u32 = 0;
        result.hr = provider.vtable.GetThumbnail(provider, size, &result.bitmap, &alpha);
        if (result.hr == 0 and alpha != com.WTSAT_ARGB) result.hr = com.E_FAIL;
    }
    result.refs_left = provider.vtable.base.Release(provider);
    return result;
}

fn checkRules() void {
    const good = "<svg xmlns='http://www.w3.org/2000/svg' width='200' height='100'><rect width='200' height='100' fill='#80ff0000'/><rect width='100' height='100' fill='rgb(255,0,0)' fill-opacity='.5'/></svg>";
    var out: ?*anyopaque = null;
    expect(factory.vtable.CreateInstance(factory, factory, &com.IID_IUnknown, &out) == com.CLASS_E_NOAGGREGATION, "aggregation refused");
    expect(factory.vtable.CreateInstance(factory, null, &clsid, &out) == com.E_NOINTERFACE and out == null, "unknown interface refused");

    const p = create();
    var bitmap: ?com.HBITMAP = null;
    var alpha: u32 = 0;
    expect(p.vtable.GetThumbnail(p, 64, &bitmap, &alpha) == com.E_UNEXPECTED, "GetThumbnail before Initialize refused");
    expect(initialize(p, good) == 0, "Initialize");
    expect(initialize(p, good) == com.ERROR_ALREADY_INITIALIZED, "second Initialize refused");
    expect(p.vtable.GetThumbnail(p, 0, &bitmap, &alpha) == com.E_INVALIDARG, "size 0 refused");
    expect(p.vtable.GetThumbnail(p, 64, null, &alpha) == com.E_POINTER, "null output refused");
    expect(p.vtable.GetThumbnail(p, 64, &bitmap, &alpha) == 0, "GetThumbnail");
    var info: Bitmap = undefined;
    _ = GetObjectW(bitmap.?, @sizeOf(Bitmap), &info);
    expect(info.width == 64 and info.height == 32 and info.bpp == 32, "2:1 image gives a 64x32 bitmap");
    const px = info.bits.?[(16 * 64 + 16) * 4 ..][0..4];
    expect(px[2] >= 126 and px[2] <= 129 and px[0] <= 1 and px[3] >= 126 and px[3] <= 129, "half-transparent red is premultiplied BGRA");
    _ = com.DeleteObject(bitmap.?);
    expect(p.vtable.base.Release(p) == 0, "object freed");
}

fn repeat(comptime text: []const u8, comptime count: usize) *const [text.len * count]u8 {
    return comptime blk: {
        const copies: [count][text.len]u8 = @splat(text[0..text.len].*);
        break :blk @ptrCast(&copies);
    };
}

fn checkBadInput(dir: []const u8) !void {
    for ([_][]const u8{ "", "x", "<svg", "\x1f\x8b", "\xff\xfe", "<svg xmlns='http://www.w3.org/2000/svg' width='0' height='0'/>" }) |bad| {
        const r = thumbnail(bad, 64);
        if (r.hr >= 0 or r.bitmap != null) expect(false, "bad input is refused");
    }
    expect(true, "bad input is refused");

    // Deep nesting: must not crash the process.
    const deep = "<svg xmlns='http://www.w3.org/2000/svg' width='9' height='9'>" ++ repeat("<g opacity='.9'>", 20000) ++ "<rect width='9' height='9'/>" ++ repeat("</g>", 20000) ++ "</svg>";
    const nested = thumbnail(deep, 64);
    if (nested.bitmap) |b| _ = com.DeleteObject(b);
    expect(true, "20,000 nested groups survive");

    // An SVG must not be able to pull in other files.
    const path = try std.fs.path.join(gpa, &.{ dir, "external.svg" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = "<svg xmlns='http://www.w3.org/2000/svg' width='9' height='9'><rect width='9' height='9'/></svg>" });
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};
    const doc = try std.fmt.allocPrint(gpa, "<svg xmlns='http://www.w3.org/2000/svg' width='9' height='9'><image href='{s}' width='9' height='9'/></svg>", .{path});
    const r = thumbnail(doc, 9);
    var empty = false;
    if (r.bitmap) |b| {
        var info: Bitmap = undefined;
        _ = GetObjectW(b, @sizeOf(Bitmap), &info);
        empty = std.mem.allEqual(u8, info.bits.?[0..@intCast(info.stride * info.height)], 0);
        _ = com.DeleteObject(b);
    }
    expect(empty, "linked file is not opened");
}

fn hammer(files: []const []const u8, rounds: usize, offset: usize, errors: *std.atomic.Value(u32)) void {
    _ = CoInitializeEx(null, 2);
    defer CoUninitialize();
    for (0..rounds) |round| for (0..files.len) |i| {
        const r = thumbnail(files[(i + offset + round) % files.len], 96);
        if (r.bitmap) |b| _ = com.DeleteObject(b);
        if (r.refs_left != 0) _ = errors.fetchAdd(1, .monotonic);
    };
}

fn memory() !usize {
    var counters: MemoryCounters = .{};
    if (K32GetProcessMemoryInfo(windows.GetCurrentProcess(), &counters, counters.size) == 0) return error.MemoryInfo;
    return counters.pagefile;
}

fn stress(files: []const []const u8) !void {
    var errors: std.atomic.Value(u32) = .init(0);
    var before: usize = 0;
    var before_gdi: u32 = 0;
    // The first pass warms up fonts and allocators; only later growth is a leak.
    const rounds = [_]usize{ 4, 12, 12 };
    for (rounds, 0..) |count, pass| {
        var threads: [8]std.Thread = undefined;
        const timer: Timer = .begin();
        for (&threads, 0..) |*t, i| t.* = try std.Thread.spawn(.{}, hammer, .{ files, count, i * 7, &errors });
        for (threads) |t| t.join();
        const total = threads.len * count * files.len;
        const ns = timer.read();
        const now = try memory();
        const gdi = GetGuiResources(windows.GetCurrentProcess(), 0);
        std.debug.print("      {d} thumbnails on 8 threads: {d:.0}/s, memory {d} MB, GDI objects {d}\n", .{
            total, @as(f64, @floatFromInt(total)) / (@as(f64, @floatFromInt(ns)) / 1e9), now >> 20, gdi,
        });
        if (pass == 0) {
            before = now;
            before_gdi = gdi;
        } else {
            expect(now < before + (6 << 20), "no memory growth");
            expect(gdi <= before_gdi, "no GDI leak");
        }
    }
    expect(errors.load(.monotonic) == 0, "every object released under load");
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const size = try std.fmt.parseInt(u32, args[2], 10);
    _ = CoInitializeEx(null, 2);

    var timer: Timer = .begin();
    const dll = LoadLibraryW(try std.unicode.wtf8ToWtf16LeAllocZ(gpa, args[1])) orelse return error.DllNotLoaded;
    const getClass: GetClassObject = @ptrCast(GetProcAddress(dll, "DllGetClassObject") orelse return error.MissingExport);
    std.debug.print("      DLL loaded in {d} us\n", .{timer.read() / 1000});
    var out: ?*anyopaque = null;
    expect(getClass(&com.IID_IUnknown, &com.IID_IClassFactory, &out) == com.CLASS_E_CLASSNOTAVAILABLE, "other classes refused");
    if (getClass(&clsid, &com.IID_IClassFactory, &out) != 0) return error.NoFactory;
    factory = @ptrCast(@alignCast(out.?));

    const only_times = args.len > 5;
    if (!only_times) checkRules();
    if (!only_times) try checkBadInput(std.fs.path.dirname(args[4]) orelse ".");

    const list = try std.Io.Dir.cwd().readFileAlloc(io, args[3], gpa, .limited(16 << 20));
    var files: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |path| try files.append(gpa, try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 << 20)));

    const width = columns * size;
    const height: u32 = @intCast((files.items.len + columns - 1) / columns * size);
    const sheet = try gpa.alloc(u8, @as(usize, width) * height * 4);
    @memset(sheet, 255);
    var ok: usize = 0;
    var times: std.ArrayList(u64) = .empty;
    for (files.items, 0..) |data, i| {
        timer = .begin();
        const r = thumbnail(data, size);
        try times.append(gpa, timer.read() / 1000);
        if (only_times) std.debug.print("time {d}\n", .{times.items[i]});
        const b = r.bitmap orelse continue;
        defer _ = com.DeleteObject(b);
        ok += 1;
        var info: Bitmap = undefined;
        _ = GetObjectW(b, @sizeOf(Bitmap), &info);
        const w: usize = @intCast(info.width);
        const h: usize = @intCast(info.height);
        const x0 = i % columns * size + (size - w) / 2;
        const y0 = i / columns * size + (size - h) / 2;
        for (0..h) |y| for (0..w) |x| {
            const s = info.bits.?[(y * w + x) * 4 ..][0..4];
            const d = sheet[((y0 + y) * width + x0 + x) * 4 ..][0..4];
            for (d[0..3], s[0..3]) |*dst, src| dst.* = src +| (255 - s[3]);
        };
    }
    if (only_times) return;
    std.mem.sort(u64, times.items, {}, std.sort.asc(u64));
    std.debug.print("      {d}/{d} files gave a thumbnail; median {d} us, slowest {d} us\n", .{
        ok, files.items.len, times.items[times.items.len / 2], times.items[times.items.len - 1],
    });
    try writeBmp(args[4], sheet, width, height);

    try stress(files.items[0..@min(files.items.len, 100)]);
    if (failures > 0) std.process.exit(1);
}

fn writeBmp(path: []const u8, bgra: []const u8, w: u32, h: u32) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var head: [14]u8 = @splat(0);
    head[0..2].* = "BM".*;
    std.mem.writeInt(u32, head[2..6], @intCast(54 + bgra.len), .little);
    std.mem.writeInt(u32, head[10..14], 54, .little);
    const info: com.BITMAPINFOHEADER = .{ .biWidth = @intCast(w), .biHeight = -@as(i32, @intCast(h)) };
    try file.writeStreamingAll(io, &head);
    try file.writeStreamingAll(io, std.mem.asBytes(&info));
    try file.writeStreamingAll(io, bgra);
}
