//! Thin Zig wrapper around resvg's C API.
const std = @import("std");
const fonts = @import("fonts.zig");
const prep = @import("prepare.zig");

pub const c = @cImport({
    @cInclude("resvg.h");
});

pub const Error = error{
    TooLarge,
    NotUtf8,
    MalformedGzip,
    TooManyElements,
    InvalidSize,
    ParseFailed,
    Unknown,
    OutOfMemory,
};

fn check(code: i32) Error!void {
    return switch (code) {
        c.RESVG_OK => {},
        c.RESVG_ERROR_NOT_AN_UTF8_STR => error.NotUtf8,
        c.RESVG_ERROR_MALFORMED_GZIP => error.MalformedGzip,
        c.RESVG_ERROR_ELEMENTS_LIMIT_REACHED => error.TooManyElements,
        c.RESVG_ERROR_INVALID_SIZE => error.InvalidSize,
        c.RESVG_ERROR_PARSING_FAILED => error.ParseFailed,
        else => error.Unknown,
    };
}

/// Shared parse options. Fonts are only loaded once a file needs them.
/// Not thread-safe: `parse` may add fonts to the shared options.
pub const Renderer = struct {
    opts: *c.resvg_options,
    /// Owns the font index and the keys of `loaded`.
    arena: std.heap.ArenaAllocator,
    index: ?fonts.Index = null,
    loaded: std.StringHashMapUnmanaged(void) = .empty,
    all_loaded: bool = false,

    pub fn init(gpa: std.mem.Allocator) Error!Renderer {
        return .{
            .opts = c.resvg_options_create() orelse return error.OutOfMemory,
            .arena = .init(gpa),
        };
    }

    pub fn deinit(self: *Renderer) void {
        c.resvg_options_destroy(self.opts);
        self.arena.deinit();
    }

    pub fn loadAllFonts(self: *Renderer) void {
        if (self.all_loaded) return;
        c.resvg_options_load_system_fonts(self.opts);
        self.all_loaded = true;
    }

    fn loadFontsFor(self: *Renderer, text: []const u8) Error!void {
        if (self.all_loaded) return;
        if (self.index == null) self.index = try fonts.Index.load(self.arena.allocator());
        if (!self.index.?.select(text, self)) self.loadAllFonts();
    }

    /// Called by `fonts.Index.select`.
    pub fn add(self: *Renderer, path: [:0]const u8) void {
        const slot = self.loaded.getOrPut(self.arena.allocator(), path) catch return;
        if (!slot.found_existing) _ = c.resvg_options_load_font_file(self.opts, path.ptr);
    }

    pub fn parse(self: *Renderer, raw: []const u8) Error!Tree {
        var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
        defer scratch.deinit();
        const text = try prep.prepare(scratch.allocator(), raw);
        const has_text = needsFonts(text);
        if (has_text) try self.loadFontsFor(text);
        var tree: ?*c.resvg_render_tree = null;
        try check(c.resvg_parse_tree_from_data(text.ptr, text.len, self.opts, &tree));
        return .{
            .ptr = tree orelse return error.Unknown,
            .has_text = has_text,
            .features = prep.detect(text),
        };
    }
};

pub const Tree = struct {
    ptr: *c.resvg_render_tree,
    has_text: bool,
    features: prep.Features,

    pub fn deinit(self: Tree) void {
        c.resvg_tree_destroy(self.ptr);
    }

    /// Largest width and height that fit in a `box` x `box` square, keeping proportions.
    pub fn fit(self: Tree, box: u32) struct { u32, u32 } {
        const s = c.resvg_get_image_size(self.ptr);
        const side: f32 = @floatFromInt(box);
        const scale = side / @max(s.width, s.height);
        return .{ sideLength(s.width * scale, box), sideLength(s.height * scale, box) };
    }

    fn sideLength(value: f32, box: u32) u32 {
        return @intFromFloat(std.math.clamp(@round(value), 1, @as(f32, @floatFromInt(box))));
    }

    /// Draws the image centred in a `width` x `height` premultiplied RGBA8 buffer.
    pub fn render(self: Tree, width: u32, height: u32, pixels: []u8) void {
        std.debug.assert(pixels.len == @as(usize, width) * height * 4);
        @memset(pixels, 0);
        const s = c.resvg_get_image_size(self.ptr);
        const w: f32 = @floatFromInt(width);
        const h: f32 = @floatFromInt(height);
        const scale = @min(w / s.width, h / s.height);
        const transform: c.resvg_transform = .{
            .a = scale,
            .b = 0,
            .c = 0,
            .d = scale,
            .e = (w - s.width * scale) / 2,
            .f = (h - s.height * scale) / 2,
        };
        c.resvg_render(self.ptr, transform, width, height, pixels.ptr);
    }
};

/// Cheap scan for a `<text>` element, with or without a namespace prefix.
pub fn needsFonts(data: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, data, i, "text")) |p| : (i = p + 4) {
        if (p == 0 or p + 4 >= data.len) continue;
        const before = data[p - 1];
        const after = data[p + 4];
        if ((before == '<' or before == ':') and
            (std.ascii.isWhitespace(after) or after == '>')) return true;
    }
    return false;
}

test needsFonts {
    try std.testing.expect(needsFonts("<svg><text x='1'>a</text></svg>"));
    try std.testing.expect(needsFonts("<s:svg><s:text>a</s:text></s:svg>"));
    try std.testing.expect(!needsFonts("<svg><path id=\"text\"/></svg>"));
    try std.testing.expect(!needsFonts("text"));
}

test "stroke-width on the root still renders" {
    var r = try Renderer.init(std.testing.allocator);
    defer r.deinit();
    const tree = try r.parse(
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" stroke-width="1.5" stroke="red"><path d="M0 12h24"/></svg>
    );
    defer tree.deinit();
    var px: [24 * 24 * 4]u8 = undefined;
    tree.render(24, 24, &px);
    try std.testing.expect(px[(12 * 24 + 12) * 4] > 0);
}

test "broken input is an error, not a crash" {
    var r = try Renderer.init(std.testing.allocator);
    defer r.deinit();
    try std.testing.expectError(error.ParseFailed, r.parse("<svg"));
}

test "loading only the needed fonts gives the same picture as loading all" {
    var some = try Renderer.init(std.testing.allocator);
    defer some.deinit();
    var all = try Renderer.init(std.testing.allocator);
    defer all.deinit();
    all.loadAllFonts();
    const samples = [_][]const u8{
        "font-family='Arial'>Hello",                               "font-family='Segoe UI' font-weight='bold'>Hello",
        "font-family='No Such Font'>Hello",                        ">Default serif",
        "font-family='monospace'>code",                            "font-family='Consolas, monospace'>code",
        "font-family='Arial'>\u{645}\u{631}\u{62d}\u{628}\u{627}", "style='font:italic 40px Georgia'>Hello",
        "font-family='Cambria Math'>Hello",                        "font-family='Impact'>\u{416}\u{3a9}",
    };
    for (samples) |sample| {
        const doc = try std.fmt.allocPrint(std.testing.allocator, "<svg xmlns='http://www.w3.org/2000/svg' width='200' height='200'><text y='100' font-size='40' {s}</text></svg>", .{sample});
        defer std.testing.allocator.free(doc);
        var a: [200 * 200 * 4]u8 = undefined;
        var b: [200 * 200 * 4]u8 = undefined;
        const ta = try some.parse(doc);
        defer ta.deinit();
        const tb = try all.parse(doc);
        defer tb.deinit();
        ta.render(200, 200, &a);
        tb.render(200, 200, &b);
        try std.testing.expect(!std.mem.allEqual(u8, &a, 0));
        std.testing.expectEqualSlices(u8, &b, &a) catch |err| {
            std.debug.print("differs: {s}\n", .{sample});
            return err;
        };
    }
    try std.testing.expect(!some.all_loaded);
}

test {
    _ = fonts;
    _ = prep;
}
