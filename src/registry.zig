//! Per-user registration of the thumbnail provider. Whatever handler was registered
//! before (e.g. PowerToys) is remembered and put back on uninstall.
const std = @import("std");
const windows = std.os.windows;
const HKEY = windows.HKEY;
const L = std.unicode.utf8ToUtf16LeStringLiteral;

const clsid = "{0D421560-8CB1-449B-A622-E48F91570D67}";
pub const CLSID_ThumbnailProvider = windows.GUID.parse(clsid);

const class_key = L("CLSID\\" ++ clsid);
const extensions = .{ ".svg", ".svgz" };
const thumbnail_handler = "\\ShellEx\\{E357FCCD-A995-4576-B01F-234630154E96}";

pub const Error = error{Registry};

/// `classes` is HKCU\Software\Classes, except in tests.
pub fn register(classes: HKEY, dll_path: [:0]const u16) Error!void {
    errdefer unregister(classes) catch {};
    {
        const key = try create(classes, class_key);
        defer _ = RegCloseKey(key);
        try set(key, null, L("VecPeek thumbnail provider"));
        const server = try create(key, L("InprocServer32"));
        defer _ = RegCloseKey(server);
        try set(server, null, dll_path);
        try set(server, L("ThreadingModel"), L("Apartment"));
    }
    inline for (extensions) |ext| {
        const key = try create(classes, L(ext ++ thumbnail_handler));
        defer _ = RegCloseKey(key);
        var buf: [256]u16 = undefined;
        if (get(key, null, &buf)) |previous| {
            if (!isOurs(previous)) {
                const class = try create(classes, class_key);
                defer _ = RegCloseKey(class);
                try set(class, L("Previous" ++ ext), previous);
            }
        }
        try set(key, null, L(clsid));
    }
}

pub fn unregister(classes: HKEY) Error!void {
    inline for (extensions) |ext| {
        const path = L(ext ++ thumbnail_handler);
        var buf: [256]u16 = undefined;
        const ours = if (open(classes, path)) |key| blk: {
            defer _ = RegCloseKey(key);
            break :blk if (get(key, null, &buf)) |current| isOurs(current) else false;
        } else false;
        // Leave it alone if another program has taken over since.
        if (ours) {
            const previous = if (open(classes, class_key)) |class| blk: {
                defer _ = RegCloseKey(class);
                break :blk get(class, L("Previous" ++ ext), &buf);
            } else null;
            if (previous) |value| {
                const key = try create(classes, path);
                defer _ = RegCloseKey(key);
                try set(key, null, value);
            } else if (RegDeleteTreeW(classes, path) != 0) return error.Registry;
        }
    }
    const result = RegDeleteTreeW(classes, class_key);
    if (result != 0 and result != 2) return error.Registry; // 2: not registered
}

pub fn openUserClasses() Error!HKEY {
    return create(windows.HKEY_CURRENT_USER, L("Software\\Classes"));
}

pub fn close(key: HKEY) void {
    _ = RegCloseKey(key);
}

fn isOurs(value: []const u16) bool {
    return std.os.windows.eqlIgnoreCaseWTF16(value, L(clsid));
}

fn create(parent: HKEY, path: [*:0]const u16) Error!HKEY {
    var key: HKEY = undefined;
    const read_write = 0x2001F;
    if (RegCreateKeyExW(parent, path, 0, null, 0, read_write, null, &key, null) != 0) return error.Registry;
    return key;
}

fn open(parent: HKEY, path: [*:0]const u16) ?HKEY {
    var key: HKEY = undefined;
    return if (RegOpenKeyExW(parent, path, 0, 0x20019, &key) == 0) key else null;
}

fn set(key: HKEY, name: ?[*:0]const u16, value: [:0]const u16) Error!void {
    const bytes: u32 = @intCast((value.len + 1) * 2);
    if (RegSetValueExW(key, name, 0, 1, @ptrCast(value.ptr), bytes) != 0) return error.Registry;
}

fn get(key: HKEY, name: ?[*:0]const u16, buf: []u16) ?[:0]const u16 {
    var size: u32 = @intCast(buf.len * 2);
    const rrf_rt_reg_sz = 2; // always null-terminates
    if (RegGetValueW(key, null, name, rrf_rt_reg_sz, null, buf.ptr, &size) != 0 or size < 4) return null;
    return buf[0 .. size / 2 - 1 :0];
}

extern "advapi32" fn RegCreateKeyExW(HKEY, [*:0]const u16, u32, ?*anyopaque, u32, u32, ?*anyopaque, *HKEY, ?*u32) callconv(.winapi) i32;
extern "advapi32" fn RegOpenKeyExW(HKEY, [*:0]const u16, u32, u32, *HKEY) callconv(.winapi) i32;
extern "advapi32" fn RegSetValueExW(HKEY, ?[*:0]const u16, u32, u32, [*]const u8, u32) callconv(.winapi) i32;
extern "advapi32" fn RegGetValueW(HKEY, ?[*:0]const u16, ?[*:0]const u16, u32, ?*u32, ?*anyopaque, *u32) callconv(.winapi) i32;
extern "advapi32" fn RegDeleteTreeW(HKEY, [*:0]const u16) callconv(.winapi) i32;
extern "advapi32" fn RegCloseKey(HKEY) callconv(.winapi) i32;

test "register, re-register and unregister restore the previous handler" {
    // A scratch key of our own; the real file associations are never touched.
    const scratch = L("Software\\VecPeekUnitTest");
    const root = try create(windows.HKEY_CURRENT_USER, scratch);
    defer {
        _ = RegCloseKey(root);
        _ = RegDeleteTreeW(windows.HKEY_CURRENT_USER, scratch);
    }
    const svg_path = L(".svg" ++ thumbnail_handler);
    const old = L("{10144713-1526-46C9-88DA-1FB52807A9FF}");
    var buf: [256]u16 = undefined;
    {
        const key = try create(root, svg_path);
        defer _ = RegCloseKey(key);
        try set(key, null, old);

        try register(root, L("C:\\x\\svg.dll"));
        try register(root, L("C:\\y\\svg.dll"));
        try std.testing.expect(isOurs(get(key, null, &buf).?));
        const server = open(root, L("CLSID\\" ++ clsid ++ "\\InprocServer32")).?;
        defer _ = RegCloseKey(server);
        try std.testing.expectEqualSlices(u16, L("C:\\y\\svg.dll"), get(server, null, &buf).?);

        try unregister(root);
        try std.testing.expectEqualSlices(u16, old, get(key, null, &buf).?);
    }
    try std.testing.expectEqual(null, open(root, class_key));
    try std.testing.expectEqual(null, open(root, L(".svgz" ++ thumbnail_handler)));

    // Someone else took over after us: leave their value in place.
    try register(root, L("C:\\x\\svg.dll"));
    const key = try create(root, svg_path);
    defer _ = RegCloseKey(key);
    try set(key, null, L("{other}"));
    try unregister(root);
    try std.testing.expectEqualSlices(u16, L("{other}"), get(key, null, &buf).?);
    try unregister(root); // not registered: no error
}
