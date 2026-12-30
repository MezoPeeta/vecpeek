//! Finds the font files a document needs from the registry's list of installed fonts,
//! so we don't have to open every font on the system.
const std = @import("std");
const windows = std.os.windows;
const Allocator = std.mem.Allocator;

const Font = struct { name: []const u8, path: [:0]const u8 };

/// Installed fonts by full name ("Arial Bold Italic"), one entry per name.
pub const Index = struct {
    fonts: []const Font,

    pub fn load(arena: Allocator) Allocator.Error!Index {
        var fonts: std.ArrayList(Font) = .empty;
        const environ: std.process.Environ = .{ .block = .global };
        const root = environ.getAlloc(arena, "SystemRoot") catch "C:\\Windows";
        for ([_]windows.HKEY{ windows.HKEY_LOCAL_MACHINE, windows.HKEY_CURRENT_USER }) |hive|
            try readKey(arena, hive, root, &fonts);
        return .{ .fonts = fonts.items };
    }

    /// Calls `ctx.add(path)` for every face of `family`, e.g. "Arial" and "Arial Bold".
    fn each(self: Index, family: []const u8, ctx: anytype) void {
        for (self.fonts) |font| {
            if (!std.ascii.startsWithIgnoreCase(font.name, family)) continue;
            if (font.name.len == family.len or font.name[family.len] == ' ') ctx.add(font.path);
        }
    }

    /// Reports the files needed for the text in `svg`. Returns false when the document
    /// uses a script we have no font list for, and every font should be loaded instead.
    pub fn select(self: Index, svg: []const u8, ctx: anytype) bool {
        // resvg's default family first, then a sans fallback. Between them they cover
        // Latin, Greek, Cyrillic, Hebrew and Arabic.
        self.each("Times New Roman", ctx);
        self.each("Arial", ctx);
        var names: FamilyIterator = .{ .text = svg };
        while (names.next()) |name| self.each(generic(name), ctx);

        const scripts = findScripts(svg);
        inline for (script_fonts) |entry| {
            if (@field(scripts, entry[0])) for (entry[1]) |family| self.each(family, ctx);
        }
        return !scripts.other;
    }
};

/// Same mapping as resvg's defaults.
fn generic(name: []const u8) []const u8 {
    const map = std.StaticStringMap([]const u8).initComptime(.{
        .{ "serif", "Times New Roman" }, .{ "sans-serif", "Arial" }, .{ "monospace", "Courier New" },
        .{ "cursive", "Comic Sans MS" }, .{ "fantasy", "Impact" },
    });
    return map.get(name) orelse name;
}

const script_fonts = .{
    .{ "symbols", [_][]const u8{ "Segoe UI Symbol", "Cambria Math" } },
    .{ "emoji", [_][]const u8{ "Segoe UI Emoji", "Segoe UI Symbol" } },
    .{ "kana", [_][]const u8{ "Yu Gothic", "MS Gothic" } },
    .{ "han", [_][]const u8{ "Microsoft YaHei", "SimSun" } },
    .{ "hangul", [_][]const u8{"Malgun Gothic"} },
    .{ "indic", [_][]const u8{"Nirmala"} },
    .{ "thai_lao_khmer", [_][]const u8{"Leelawadee UI"} },
};

const Scripts = struct {
    symbols: bool = false,
    emoji: bool = false,
    kana: bool = false,
    han: bool = false,
    hangul: bool = false,
    indic: bool = false,
    thai_lao_khmer: bool = false,
    other: bool = false,

    fn add(self: *Scripts, cp: u32) void {
        switch (cp) {
            0...0x06FF, 0x0750...0x077F, 0x1E00...0x20CF, 0xFB00...0xFDFF, 0xFE00...0xFE0F, 0xFE70...0xFEFF => {},
            0x0900...0x0DFF => self.indic = true,
            0x0E00...0x0EFF, 0x1780...0x17FF => self.thai_lao_khmer = true,
            0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF => self.hangul = true,
            0x2100...0x2BFF => self.symbols = true,
            0x3040...0x30FF => self.kana = true,
            0x2E80...0x303F, 0x3190...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF => self.han = true,
            0x1F000...0x1FAFF => self.emoji = true,
            else => self.other = true,
        }
    }
};

fn findScripts(svg: []const u8) Scripts {
    var scripts: Scripts = .{};
    var i: usize = 0;
    while (i < svg.len) {
        if (svg[i] == '&' and i + 2 < svg.len and svg[i + 1] == '#') { // &#1234; or &#x4d2;
            const hex = svg[i + 2] == 'x';
            const start = i + 2 + @as(usize, @intFromBool(hex));
            const end = std.mem.indexOfScalarPos(u8, svg, start, ';') orelse return scripts;
            if (std.fmt.parseInt(u32, svg[start..end], if (hex) 16 else 10)) |cp| scripts.add(cp) else |_| {}
            i = start;
        } else if (svg[i] < 0x80) {
            i += 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(svg[i]) catch return scripts;
            if (i + len > svg.len) return scripts;
            scripts.add(std.unicode.utf8Decode(svg[i..][0..len]) catch return scripts);
            i += len;
        }
    }
    return scripts;
}

/// Yields every family named by `font-family` or the `font` shorthand, in attributes or CSS.
const FamilyIterator = struct {
    text: []const u8,
    pos: usize = 0,
    list: std.mem.SplitIterator(u8, .scalar) = std.mem.splitScalar(u8, "", ','),
    shorthand: bool = false,

    fn next(self: *FamilyIterator) ?[]const u8 {
        while (true) {
            if (self.list.next()) |item| {
                var name = item;
                if (self.shorthand) { // "bold 12px/1.2 Arial": the family follows the size
                    self.shorthand = false;
                    const digit = std.mem.indexOfAny(u8, name, "0123456789") orelse continue;
                    const space = std.mem.indexOfScalarPos(u8, name, digit, ' ') orelse continue;
                    name = name[space..];
                }
                name = std.mem.trim(u8, name, " \t\r\n'\"");
                if (name.len > 0) return name;
                continue;
            }
            const p = std.mem.indexOfPos(u8, self.text, self.pos, "font") orelse return null;
            self.pos = p + 4;
            const rest = self.text[p + 4 ..];
            const is_family = std.mem.startsWith(u8, rest, "-family");
            var v: usize = if (is_family) 7 else 0;
            while (v < rest.len and rest[v] == ' ') v += 1;
            if (v >= rest.len or (rest[v] != ':' and rest[v] != '=')) continue;
            const attribute = rest[v] == '=';
            v += 1;
            while (v < rest.len and rest[v] == ' ') v += 1;
            var stop: []const u8 = ";}<>";
            if (attribute) {
                if (v >= rest.len) continue;
                stop = if (rest[v] == '\'') "'" else "\"";
                v += 1;
            }
            const end = valueEnd(rest, v, stop);
            self.shorthand = !is_family;
            self.list = std.mem.splitScalar(u8, unquoteEntities(rest[v..end]), ',');
        }
    }

    /// CSS values may contain `&quot;`, whose `;` does not end them, and quoted names.
    /// In a style attribute the value also ends at the attribute's own closing quote,
    /// which unlike an opening one directly follows other text.
    fn valueEnd(text: []const u8, start: usize, stop: []const u8) usize {
        const is_css = stop.len > 1;
        var quote: u8 = 0;
        var i = start;
        while (i < text.len) : (i += 1) {
            const ch = text[i];
            if (std.mem.startsWith(u8, text[i..], "&quot;") or std.mem.startsWith(u8, text[i..], "&apos;")) {
                i += 5;
            } else if (quote != 0 and ch == quote) {
                quote = 0;
            } else if (is_css and quote == 0 and (ch == '"' or ch == '\'')) {
                if (i > start and std.mem.indexOfScalar(u8, " \t\r\n,", text[i - 1]) == null) return i;
                quote = ch;
            } else if (std.mem.indexOfScalar(u8, stop, ch) != null) return i;
        }
        return text.len;
    }

    /// A single `&quot;Family&quot;, generic` is by far the common case: drop the first pair.
    fn unquoteEntities(value: []const u8) []const u8 {
        for ([_][]const u8{ "&quot;", "&apos;" }) |entity| {
            if (!std.mem.startsWith(u8, value, entity)) continue;
            const inner = value[entity.len..];
            return inner[0 .. std.mem.indexOf(u8, inner, entity) orelse inner.len];
        }
        return value;
    }
};

// --- Registry --------------------------------------------------------------

extern "advapi32" fn RegOpenKeyExW(windows.HKEY, [*:0]const u16, u32, u32, *windows.HKEY) callconv(.winapi) i32;
extern "advapi32" fn RegEnumValueW(windows.HKEY, u32, [*]u16, *u32, ?*u32, ?*u32, ?[*]u8, ?*u32) callconv(.winapi) i32;
extern "advapi32" fn RegCloseKey(windows.HKEY) callconv(.winapi) i32;

fn readKey(arena: Allocator, hive: windows.HKEY, root: []const u8, fonts: *std.ArrayList(Font)) Allocator.Error!void {
    const subkey = std.unicode.utf8ToUtf16LeStringLiteral("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts");
    const key_read = 0x20019;
    const reg_sz = 1;
    var key: windows.HKEY = undefined;
    if (RegOpenKeyExW(hive, subkey, 0, key_read, &key) != 0) return;
    defer _ = RegCloseKey(key);

    var index: u32 = 0;
    while (true) : (index += 1) {
        var name_buf: [512]u16 = undefined;
        var data_buf: [1024]u16 = undefined;
        var name_len: u32 = name_buf.len;
        var data_len: u32 = @sizeOf(@TypeOf(data_buf));
        var kind: u32 = 0;
        switch (RegEnumValueW(key, index, &name_buf, &name_len, null, &kind, @ptrCast(&data_buf), &data_len)) {
            0 => {},
            234 => continue, // ERROR_MORE_DATA: an absurdly long entry
            else => return,
        }
        if (kind != reg_sz) continue;
        const names = std.unicode.utf16LeToUtf8Alloc(arena, name_buf[0..name_len]) catch continue;
        const file16 = std.mem.trimEnd(u16, data_buf[0 .. data_len / 2], &.{0});
        const file = std.unicode.utf16LeToUtf8Alloc(arena, file16) catch continue;
        // Machine-wide fonts are listed by file name, per-user ones by full path.
        const path = if (std.fs.path.isAbsoluteWindows(file))
            try arena.dupeSentinel(u8, file, 0)
        else
            try std.fmt.allocPrintSentinel(arena, "{s}\\Fonts\\{s}", .{ root, file }, 0);

        // "Cambria & Cambria Math (TrueType)" lists every face in a collection.
        const end = std.mem.lastIndexOf(u8, names, " (") orelse names.len;
        var parts = std.mem.splitSequence(u8, names[0..end], " & ");
        while (parts.next()) |name| try fonts.append(arena, .{ .name = name, .path = path });
    }
}

// --- Tests -----------------------------------------------------------------

fn expectFamilies(expected: []const []const u8, text: []const u8) !void {
    var it: FamilyIterator = .{ .text = text };
    for (expected) |name| try std.testing.expectEqualStrings(name, it.next() orelse "(none)");
    try std.testing.expectEqual(null, it.next());
}

test FamilyIterator {
    try expectFamilies(&.{ "Open Sans", "serif" }, "<text font-family=\"'Open Sans', serif\">");
    try expectFamilies(&.{"Arial"}, "<text style=\"font-family: Arial; fill:red\">");
    try expectFamilies(&.{ "Fira Code", "monospace" }, "<style>.a{font:bold 12px/1.2 \"Fira Code\",monospace}</style>");
    try expectFamilies(&.{"Segoe UI"}, "<text style=\"font-family:&quot;Segoe UI&quot;;x:y\">");
    try expectFamilies(&.{"Georgia"}, "<text style='font:italic 40px Georgia'>Hello</text>");
    try expectFamilies(&.{"Arial"}, "<text style=\"font-family:Arial\" x=\"1\">Hello</text>");
    try expectFamilies(&.{ "A B", "serif" }, "<text style=\"font-family:'A B', serif\" x=\"1\">");
    try expectFamilies(&.{}, "<text font-size=\"12\" font");
    try expectFamilies(&.{}, "font-family=");
}

test findScripts {
    try std.testing.expectEqual(Scripts{}, findScripts("Hello \u{645}\u{631} \u{44f}"));
    try std.testing.expect(findScripts("\u{3042}").kana);
    try std.testing.expect(findScripts("&#x1F600;").emoji);
    try std.testing.expect(findScripts("\u{10A0}").other);
}
