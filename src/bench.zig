//! svgbench <size> <repeats> <list.txt> [sheet.bmp]
//!
//! Renders every file named in list.txt (one path per line) and prints a TSV row
//! per file. With sheet.bmp, also writes all results as a grid on white, 10 per row,
//! so it can be compared with the same grid rendered by a browser.
const std = @import("std");
const svg = @import("svg.zig");

const columns = 10;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4) {
        std.debug.print("usage: svgbench <size> <repeats> <list.txt> [sheet.bmp]\n", .{});
        std.process.exit(2);
    }
    const size = try std.fmt.parseInt(u32, args[1], 10);
    const repeats = @max(1, try std.fmt.parseInt(u32, args[2], 10));
    const list = try std.Io.Dir.cwd().readFileAlloc(io, args[3], gpa, .limited(16 << 20));

    var files: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, list, "\r\n");
    while (lines.next()) |line| try files.append(gpa, line);

    const pixels = try gpa.alloc(u8, @as(usize, size) * size * 4);
    const rows = (files.items.len + columns - 1) / columns;
    const sheet_w = columns * size;
    const sheet = try gpa.alloc(u8, @as(usize, sheet_w) * rows * size * 4);
    @memset(sheet, 255);

    var out_buf: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);
    const out = &stdout.interface;
    try out.print("status\tbytes\ttext\tbrowser\tfirst_us\tparse_us\trender_us\tpath\n", .{});

    var renderer = try svg.Renderer.init(gpa);
    defer renderer.deinit();
    // For checking font selection against a full scan.
    if (init.environ_map.contains("SVGBENCH_ALL_FONTS")) renderer.loadAllFonts();
    const parse_ns = try gpa.alloc(u64, repeats);
    const render_ns = try gpa.alloc(u64, repeats);

    for (files.items, 0..) |path, index| {
        const data = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(256 << 20)) catch |err| {
            try out.print("{s}\t0\t0\t0\t0\t0\t0\t{s}\n", .{ @errorName(err), path });
            continue;
        };
        defer gpa.free(data);

        var status: []const u8 = "ok";
        var has_text = false;
        var browser = false;
        for (parse_ns, render_ns) |*p, *r| {
            const start = std.Io.Clock.awake.now(io);
            const tree = renderer.parse(data) catch |err| {
                status = @errorName(err);
                break;
            };
            defer tree.deinit();
            const parsed = std.Io.Clock.awake.now(io);
            p.* = @intCast(start.durationTo(parsed).nanoseconds);
            has_text = tree.has_text;
            browser = tree.features.animated or tree.features.html;
            tree.render(size, size, pixels);
            r.* = @intCast(parsed.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
        }
        if (!std.mem.eql(u8, status, "ok")) {
            try out.print("{s}\t{d}\t0\t0\t0\t0\t0\t{s}\n", .{ status, data.len, path });
            continue;
        }
        const first = parse_ns[0] + render_ns[0];
        try out.print("ok\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{s}\n", .{
            data.len,
            @intFromBool(has_text),
            @intFromBool(browser),
            first / 1000,
            median(parse_ns) / 1000,
            median(render_ns) / 1000,
            path,
        });
        blit(sheet, sheet_w, pixels, size, index);
    }
    try out.flush();

    if (args.len > 4) try writeBmp(io, args[4], sheet, sheet_w, @intCast(rows * size));
}

fn median(values: []u64) u64 {
    std.mem.sort(u64, values, {}, std.sort.asc(u64));
    return values[values.len / 2];
}

/// Composites premultiplied RGBA onto the white sheet, stored as BGRA.
fn blit(sheet: []u8, sheet_w: usize, px: []const u8, size: usize, index: usize) void {
    const x0 = (index % columns) * size;
    const y0 = (index / columns) * size;
    for (0..size) |y| for (0..size) |x| {
        const s = px[(y * size + x) * 4 ..][0..4];
        const d = sheet[((y0 + y) * sheet_w + x0 + x) * 4 ..][0..4];
        const white = 255 - s[3];
        d.* = .{ s[2] +| white, s[1] +| white, s[0] +| white, 255 };
    };
}

fn writeBmp(io: std.Io, path: []const u8, bgra: []const u8, w: u32, h: u32) !void {
    var header: [54]u8 = @splat(0);
    header[0..2].* = "BM".*;
    std.mem.writeInt(u32, header[2..6], @intCast(54 + bgra.len), .little);
    std.mem.writeInt(u32, header[10..14], 54, .little);
    std.mem.writeInt(u32, header[14..18], 40, .little);
    std.mem.writeInt(i32, header[18..22], @intCast(w), .little);
    std.mem.writeInt(i32, header[22..26], -@as(i32, @intCast(h)), .little); // top-down
    std.mem.writeInt(u16, header[26..28], 1, .little);
    std.mem.writeInt(u16, header[28..30], 32, .little);
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, &header);
    try file.writeStreamingAll(io, bgra);
}

test {
    _ = svg;
}
