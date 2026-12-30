//! Turns raw file bytes into UTF-8 SVG text that resvg accepts, working around
//! things browsers tolerate and resvg does not. Text that needs no fix is not copied.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Upper bound for decompressed and rewritten documents.
const max_text = 256 << 20;

pub const Error = error{ NotUtf8, MalformedGzip, TooLarge, OutOfMemory };

/// Things resvg cannot draw; the UI should offer to open the file in a browser.
pub const Features = struct {
    animated: bool = false,
    html: bool = false,
};

/// `arena` owns every allocation; the result may alias `raw`.
pub fn prepare(arena: Allocator, raw: []const u8) Error![]const u8 {
    var text = raw;
    if (std.mem.startsWith(u8, text, "\x1f\x8b")) text = try gunzip(arena, text);
    text = try toUtf8(arena, text);
    // Some exporters write "img/png"; browsers sniff the data, resvg trusts the label.
    if (contains(text, "data:img/"))
        text = try std.mem.replaceOwned(u8, arena, text, "data:img/", "data:image/");
    return resolveVariables(arena, text);
}

pub fn detect(text: []const u8) Features {
    return .{
        .animated = contains(text, "<animate") or contains(text, "<set ") or contains(text, "@keyframes"),
        // Illustrator adds foreignObject for its own data, so require XHTML too.
        .html = contains(text, "foreignObject") and contains(text, "http://www.w3.org/1999/xhtml"),
    };
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

fn gunzip(arena: Allocator, data: []const u8) Error![]const u8 {
    var in: std.Io.Reader = .fixed(data);
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var stream: std.compress.flate.Decompress = .init(&in, .gzip, window);
    return stream.reader.allocRemaining(arena, .limited(max_text)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.StreamTooLong => error.TooLarge,
        error.ReadFailed => error.MalformedGzip,
    };
}

fn toUtf8(arena: Allocator, data: []const u8) Error![]const u8 {
    if (std.mem.startsWith(u8, data, "\xff\xfe")) return utf16(arena, data[2..], .little);
    if (std.mem.startsWith(u8, data, "\xfe\xff")) return utf16(arena, data[2..], .big);
    if (std.mem.startsWith(u8, data, "<\x00")) return utf16(arena, data, .little);
    if (std.mem.startsWith(u8, data, "\x00<")) return utf16(arena, data, .big);
    if (std.unicode.utf8ValidateSlice(data)) return data;

    // Old exporters use Latin-1. Only accept it for something that looks like XML.
    const start = std.mem.trimStart(u8, data, " \t\r\n");
    if (start.len == 0 or start[0] != '<' or std.mem.indexOfScalar(u8, data, 0) != null)
        return error.NotUtf8;
    var out: std.ArrayList(u8) = try .initCapacity(arena, data.len * 2);
    for (data) |byte| {
        if (byte < 0x80) {
            out.appendAssumeCapacity(byte);
        } else {
            out.appendSliceAssumeCapacity(&.{ 0xC0 | (byte >> 6), 0x80 | (byte & 0x3F) });
        }
    }
    return out.items;
}

fn utf16(arena: Allocator, data: []const u8, endian: std.builtin.Endian) Error![]const u8 {
    const units = try arena.alloc(u16, data.len / 2);
    for (units, 0..) |*unit, i|
        unit.* = std.mem.nativeToLittle(u16, std.mem.readInt(u16, data[i * 2 ..][0..2], endian));
    return std.unicode.utf16LeToUtf8Alloc(arena, units) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.NotUtf8,
    };
}

// --- CSS variables ---------------------------------------------------------
//
// Definitions are document-wide: ones on the root element win, otherwise the first
// one does. Redefining a variable per element or in @media is not supported.

const Variable = struct { value: []const u8, on_root: bool };
const Variables = std.StringHashMapUnmanaged(Variable);

fn resolveVariables(arena: Allocator, text: []const u8) Error![]const u8 {
    if (!contains(text, "var(")) return text;
    var vars: Variables = .empty;
    try collectVariables(arena, text, &vars);
    var out: std.ArrayList(u8) = .empty;
    const limit = text.len * 4 + (1 << 20);
    try expand(arena, &out, text, &vars, 0, false, @min(limit, max_text));
    return out.items;
}

fn collectVariables(arena: Allocator, text: []const u8, vars: *Variables) Error!void {
    var i: usize = 0;
    var is_root = true;
    while (std.mem.indexOfScalarPos(u8, text, i, '<')) |lt| {
        const rest = text[lt..];
        if (std.mem.startsWith(u8, rest, "<!--")) {
            i = (std.mem.indexOfPos(u8, text, lt + 4, "-->") orelse return) + 3;
            continue;
        }
        if (std.mem.startsWith(u8, rest, "<![CDATA[")) {
            i = (std.mem.indexOfPos(u8, text, lt, "]]>") orelse return) + 3;
            continue;
        }
        if (rest.len < 2 or rest[1] == '!' or rest[1] == '?' or rest[1] == '/') {
            i = lt + 1;
            continue;
        }

        const name_end = std.mem.indexOfAnyPos(u8, text, lt, " \t\r\n/>") orelse return;
        var j = name_end;
        while (true) {
            j = std.mem.indexOfAnyPos(u8, text, j, "\"'>") orelse return;
            if (text[j] == '>') break;
            const close = std.mem.indexOfScalarPos(u8, text, j + 1, text[j]) orelse return;
            const before = std.mem.trimEnd(u8, text[name_end..j], " \t\r\n=");
            if (std.mem.endsWith(u8, before, "style") and before.len > 5 and std.ascii.isWhitespace(before[before.len - 6]))
                try collectDeclarations(arena, text[j + 1 .. close], is_root, vars);
            j = close + 1;
        }
        is_root = false;
        i = j + 1;

        const name = text[lt + 1 .. name_end];
        const local = name[if (std.mem.indexOfScalar(u8, name, ':')) |c| c + 1 else 0..];
        if (std.mem.eql(u8, local, "style") and text[j - 1] != '/') {
            const end = std.mem.indexOfPos(u8, text, i, "</") orelse return;
            try collectSheet(arena, try stripComments(arena, text[i..end]), vars, 0);
            i = end;
        }
    }
}

fn stripComments(arena: Allocator, css: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, css.len);
    var i: usize = 0;
    while (i < css.len) {
        const rest = css[i..];
        if (std.mem.startsWith(u8, rest, "/*")) {
            i = (std.mem.indexOfPos(u8, css, i + 2, "*/") orelse break) + 2;
        } else if (std.mem.startsWith(u8, rest, "<![CDATA[")) {
            i += 9;
        } else if (std.mem.startsWith(u8, rest, "]]>")) {
            i += 3;
        } else {
            out.appendAssumeCapacity(css[i]);
            i += 1;
        }
    }
    return out.items;
}

fn collectSheet(arena: Allocator, css: []const u8, vars: *Variables, depth: u8) Error!void {
    if (depth > 8) return;
    var i: usize = 0;
    while (std.mem.indexOfAnyPos(u8, css, i, "{;")) |p| {
        const prelude = std.mem.trim(u8, css[i..p], " \t\r\n");
        if (css[p] == ';') { // @import and friends
            i = p + 1;
            continue;
        }
        const end = matching(css, p, '{', '}') orelse css.len;
        const body = css[p + 1 .. end];
        i = @min(end + 1, css.len);
        if (std.mem.startsWith(u8, prelude, "@")) {
            if (std.mem.startsWith(u8, prelude, "@supports") or std.mem.startsWith(u8, prelude, "@layer"))
                try collectSheet(arena, body, vars, depth + 1);
            continue; // @media is skipped: the plain (light) value is the one to show
        }
        const on_root = contains(prelude, ":root") or std.mem.eql(u8, prelude, "svg") or std.mem.eql(u8, prelude, "*");
        try collectDeclarations(arena, body, on_root, vars);
    }
}

fn collectDeclarations(arena: Allocator, body: []const u8, on_root: bool, vars: *Variables) Error!void {
    var start: usize = 0;
    while (start < body.len) {
        const end = declarationEnd(body, start);
        const decl = std.mem.trim(u8, body[start..end], " \t\r\n");
        start = end + 1;
        if (!std.mem.startsWith(u8, decl, "--")) continue;
        const colon = std.mem.indexOfScalar(u8, decl, ':') orelse continue;
        const name = std.mem.trimEnd(u8, decl[0..colon], " \t\r\n");
        var value = decl[colon + 1 ..];
        if (std.mem.lastIndexOfScalar(u8, value, '!')) |bang| value = value[0..bang];
        value = std.mem.trim(u8, value, " \t\r\n");
        if (std.mem.indexOfScalar(u8, value, '<') != null) continue; // would break the XML

        const slot = try vars.getOrPut(arena, name);
        if (!slot.found_existing or on_root) slot.value_ptr.* = .{ .value = value, .on_root = on_root };
    }
}

/// Index of the `;` ending the declaration, ignoring those in quotes, parentheses or `&quot;`.
fn declarationEnd(body: []const u8, start: usize) usize {
    var quote: u8 = 0;
    var parens: usize = 0;
    var i = start;
    while (i < body.len) : (i += 1) {
        const ch = body[i];
        if (ch == '&') {
            const limit = @min(body.len, i + 9);
            if (std.mem.indexOfScalar(u8, body[i..limit], ';')) |semi| i += semi;
        } else if (quote != 0) {
            if (ch == quote) quote = 0;
        } else switch (ch) {
            '"', '\'' => quote = ch,
            '(' => parens += 1,
            ')' => parens -|= 1,
            ';' => if (parens == 0) return i,
            else => {},
        }
    }
    return body.len;
}

fn matching(text: []const u8, open_at: usize, open: u8, close: u8) ?usize {
    var depth: usize = 0;
    for (text[open_at..], open_at..) |ch, i| {
        if (ch == open) depth += 1;
        if (ch == close) {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}

/// Appends `text` to `out` with every `var(--name, fallback)` replaced.
/// References that can't be resolved are left alone, as is anything past the limits.
fn expand(
    arena: Allocator,
    out: *std.ArrayList(u8),
    text: []const u8,
    vars: *const Variables,
    depth: u8,
    in_cdata: bool,
    limit: usize,
) Error!void {
    var cdata = in_cdata;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, text, i, "var(")) |p| {
        const skipped = text[i..p];
        const opened = std.mem.lastIndexOf(u8, skipped, "<![CDATA[");
        const closed = std.mem.lastIndexOf(u8, skipped, "]]>");
        if (opened) |o| {
            cdata = if (closed) |cl| cl < o else true;
        } else if (closed != null) cdata = false;
        try append(arena, out, skipped, depth, cdata);

        const end = matching(text, p + 3, '(', ')') orelse {
            i = p;
            break;
        };
        const args = text[p + 4 .. end];
        const comma = std.mem.indexOfScalar(u8, args, ',');
        const name = std.mem.trim(u8, args[0 .. comma orelse args.len], " \t\r\n");
        const replacement: ?[]const u8 = if (vars.get(name)) |v|
            v.value
        else if (comma) |at|
            std.mem.trim(u8, args[at + 1 ..], " \t\r\n")
        else
            null;

        const is_ident_tail = p > 0 and (std.ascii.isAlphanumeric(text[p - 1]) or text[p - 1] == '-');
        if (replacement == null or is_ident_tail or depth >= 8 or out.items.len > limit) {
            try append(arena, out, text[p .. end + 1], depth, cdata);
        } else {
            try expand(arena, out, replacement.?, vars, depth + 1, cdata, limit);
        }
        i = end + 1;
    }
    try append(arena, out, text[i..], depth, cdata);
}

/// Substituted text (depth > 0) may land inside a quoted attribute, so escape quotes there.
fn append(arena: Allocator, out: *std.ArrayList(u8), text: []const u8, depth: u8, cdata: bool) Error!void {
    if (depth == 0 or cdata) return out.appendSlice(arena, text);
    for (text) |ch| switch (ch) {
        '"' => try out.appendSlice(arena, "&quot;"),
        '\'' => try out.appendSlice(arena, "&apos;"),
        else => try out.append(arena, ch),
    };
}

// --- Tests -----------------------------------------------------------------

fn expectPrepared(expected: []const u8, raw: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(expected, try prepare(arena.allocator(), raw));
}

test "encodings" {
    try expectPrepared("<a/>", "<a/>");
    try expectPrepared("<a/>", "\xff\xfe<\x00a\x00/\x00>\x00");
    try expectPrepared("<a/>", "\xfe\xff\x00<\x00a\x00/\x00>");
    try expectPrepared("<a/>", "<\x00a\x00/\x00>\x00");
    try expectPrepared("<a>\u{e9}</a>", "<a>\xe9</a>");
    try std.testing.expectError(error.NotUtf8, expectPrepared("", "b-\x88\x00\x01)"));
    try std.testing.expectError(error.MalformedGzip, expectPrepared("", "\x1f\x8b\x08\x00garbage"));
}

test "image label" {
    try expectPrepared("<i h=\"data:image/png;base64,AA\"/>", "<i h=\"data:img/png;base64,AA\"/>");
}

test "css variables" {
    // Root wins over classes, dark mode is ignored, fallbacks and nesting work.
    try expectPrepared(
        "<svg><style>:root{--c:red;--d:red}.x{--c:blue}@media (prefers-color-scheme:dark){:root{--c:white}}</style><a fill=\"red\" b=\"red\" c=\"tan\" d=\"var(--no)\"/></svg>",
        "<svg><style>:root{--c:red;--d:var(--c)}.x{--c:blue}@media (prefers-color-scheme:dark){:root{--c:white}}</style><a fill=\"var(--c)\" b=\"var( --d )\" c=\"var(--no, tan)\" d=\"var(--no)\"/></svg>",
    );
    // Inline definitions, quotes escaped inside attributes.
    try expectPrepared(
        "<svg style='--f:\"A B\";--c:rgb(1,2,3)'><a f='&quot;A B&quot;' c='rgb(1,2,3)'/></svg>",
        "<svg style='--f:\"A B\";--c:rgb(1,2,3)'><a f='var(--f)' c='var(--c)'/></svg>",
    );
    // Comments and CDATA.
    try expectPrepared(
        "<svg><style><![CDATA[/*x*/:root{/*y*/--c:'q'}.a{f:'q'}]]></style></svg>",
        "<svg><style><![CDATA[/*x*/:root{/*y*/--c:'q'}.a{f:var(--c)}]]></style></svg>",
    );
}

fn repeat(comptime text: []const u8, comptime count: usize) *const [text.len * count]u8 {
    return comptime blk: {
        const copies: [count][text.len]u8 = @splat(text[0..text.len].*);
        break :blk @ptrCast(&copies);
    };
}

test "malformed and hostile variables terminate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inputs = [_][]const u8{
        "<svg fill='var(--a'/>",   "<svg style='--a:var(--a)' fill='var(--a)'/>",
        "<svg><style>:root{--a:1", "<svg style='--a:var(--b);--b:var(--a)' x='var(--a)'",
        "var(",                    "<",
        "<svg",                    "<style>{{{</style>var(--x)",
        "<svg style='--a:" ++ repeat("var(--b)", 40) ++ ";--b:" ++ repeat("var(--c)", 40) ++ ";--c:" ++ repeat("var(--d)", 40) ++
            ";--d:" ++ repeat("var(--e)", 40) ++ ";--e:" ++ repeat("x", 40) ++ "' f='var(--a)'/>",
    };
    for (inputs) |input| {
        const out = try prepare(arena.allocator(), input);
        try std.testing.expect(out.len < 8 << 20);
    }
}

test detect {
    try std.testing.expect(detect("<svg><animate/></svg>").animated);
    try std.testing.expect(detect("<svg><foreignObject><p xmlns=\"http://www.w3.org/1999/xhtml\"/>").html);
    try std.testing.expectEqual(Features{}, detect("<svg><switch><foreignObject/></switch></svg>"));
}
