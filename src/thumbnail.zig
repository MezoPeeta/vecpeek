//! Explorer thumbnail provider (vecpeek.dll).
//!
//! Explorer hosts this in a dllhost.exe process because we initialize from a stream,
//! so a crash here cannot take Explorer down.
const std = @import("std");
const com = @import("com.zig");
const svg = @import("svg.zig");
const registry = @import("registry.zig");
const windows = std.os.windows;
const HRESULT = com.HRESULT;

/// Not smp_allocator: requests are allocated on Explorer's thread and freed on a worker's,
/// and it never reuses that memory, leaking about 32 KB per file with text.
const gpa = std.heap.page_allocator;

const max_file = 64 << 20;
const max_size = 2560;
const time_limit: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } };
/// Rendering can't be interrupted, so a timed-out thread is left behind. Past this
/// many, stop accepting work instead of tying up more cores.
const max_abandoned = 3;

/// Only for locks and waiting, which this instance supports from any thread.
const io = std.Io.Threaded.global_single_threaded.io();

/// Tells Zig not to export its own entry point, so the C runtime's is used. resvg needs
/// the runtime to be initialized.
pub const _DllMainCRTStartup = {};

// --- Provider object -------------------------------------------------------

const Provider = struct {
    thumbnail: com.IThumbnailProvider = .{ .vtable = &thumbnail_vtable },
    initialize: com.IInitializeWithStream = .{ .vtable = &initialize_vtable },
    refs: std.atomic.Value(u32) = .init(1),
    stream: ?*com.IStream = null,

    const thumbnail_vtable: com.IThumbnailProvider.VTable = .{
        .base = .{
            .QueryInterface = Methods(com.IThumbnailProvider, "thumbnail").queryInterface,
            .AddRef = Methods(com.IThumbnailProvider, "thumbnail").addRef,
            .Release = Methods(com.IThumbnailProvider, "thumbnail").release,
        },
        .GetThumbnail = getThumbnail,
    };
    const initialize_vtable: com.IInitializeWithStream.VTable = .{
        .base = .{
            .QueryInterface = Methods(com.IInitializeWithStream, "initialize").queryInterface,
            .AddRef = Methods(com.IInitializeWithStream, "initialize").addRef,
            .Release = Methods(com.IInitializeWithStream, "initialize").release,
        },
        .Initialize = initializeWithStream,
    };

    /// IUnknown for one of the interfaces, recovering the object from its field.
    fn Methods(comptime Interface: type, comptime field: []const u8) type {
        return struct {
            fn queryInterface(this: *Interface, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
                const self: *Provider = @alignCast(@fieldParentPtr(field, this));
                return self.query(iid, out);
            }
            fn addRef(this: *Interface) callconv(.winapi) u32 {
                const self: *Provider = @alignCast(@fieldParentPtr(field, this));
                return self.refs.fetchAdd(1, .monotonic) + 1;
            }
            fn release(this: *Interface) callconv(.winapi) u32 {
                const self: *Provider = @alignCast(@fieldParentPtr(field, this));
                return self.unref();
            }
        };
    }

    fn query(self: *Provider, iid: *const com.GUID, out: *?*anyopaque) HRESULT {
        out.* = null;
        if (com.eql(iid, com.IID_IUnknown) or com.eql(iid, com.IID_IThumbnailProvider)) {
            out.* = &self.thumbnail;
        } else if (com.eql(iid, com.IID_IInitializeWithStream)) {
            out.* = &self.initialize;
        } else return com.E_NOINTERFACE;
        _ = self.refs.fetchAdd(1, .monotonic);
        return com.S_OK;
    }

    fn unref(self: *Provider) u32 {
        const left = self.refs.fetchSub(1, .acq_rel) - 1;
        if (left == 0) {
            if (self.stream) |s| _ = s.vtable.base.Release(s);
            gpa.destroy(self);
        }
        return left;
    }

    fn initializeWithStream(this: *com.IInitializeWithStream, stream: ?*com.IStream, _: u32) callconv(.winapi) HRESULT {
        const self: *Provider = @alignCast(@fieldParentPtr("initialize", this));
        const s = stream orelse return com.E_POINTER;
        if (self.stream != null) return com.ERROR_ALREADY_INITIALIZED;
        _ = s.vtable.base.AddRef(s);
        self.stream = s;
        return com.S_OK;
    }

    fn getThumbnail(this: *com.IThumbnailProvider, cx: u32, bitmap: ?*?com.HBITMAP, alpha: ?*u32) callconv(.winapi) HRESULT {
        const self: *Provider = @alignCast(@fieldParentPtr("thumbnail", this));
        const out = bitmap orelse return com.E_POINTER;
        const alpha_out = alpha orelse return com.E_POINTER;
        out.* = null;
        if (cx == 0) return com.E_INVALIDARG;
        const stream = self.stream orelse return com.E_UNEXPECTED;
        out.* = thumbnailFrom(stream, @min(cx, max_size)) catch |err| return switch (err) {
            error.OutOfMemory => com.E_OUTOFMEMORY,
            error.Timeout => com.ERROR_TIMEOUT,
            error.TooLarge => com.ERROR_FILE_TOO_LARGE,
            else => com.E_FAIL,
        };
        alpha_out.* = com.WTSAT_ARGB;
        return com.S_OK;
    }
};

fn thumbnailFrom(stream: *com.IStream, cx: u32) !com.HBITMAP {
    const job = try gpa.create(Job);
    job.* = .{ .data = &.{}, .cx = cx };
    defer job.unref();
    job.data = try readAll(stream);
    try job.run();
    return toBitmap(job.pixels, job.width, job.height);
}

fn readAll(stream: *com.IStream) ![]const u8 {
    var data: std.ArrayList(u8) = .empty;
    errdefer data.deinit(gpa);
    while (true) {
        try data.ensureUnusedCapacity(gpa, 64 << 10);
        const free = data.unusedCapacitySlice();
        var got: u32 = 0;
        const result = stream.vtable.Read(stream, free.ptr, @intCast(@min(free.len, 1 << 20)), &got);
        if (result < 0) return error.ReadFailed;
        if (got == 0) return data.toOwnedSlice(gpa);
        data.items.len += got;
        if (data.items.len > max_file) return error.TooLarge;
    }
}

/// Copies premultiplied RGBA into a top-down premultiplied BGRA bitmap.
fn toBitmap(rgba: []const u8, width: u32, height: u32) !com.HBITMAP {
    const header: com.BITMAPINFOHEADER = .{ .biWidth = @intCast(width), .biHeight = -@as(i32, @intCast(height)) };
    var bits: ?[*]u8 = null;
    const bitmap = com.CreateDIBSection(null, &header, 0, &bits, null, 0) orelse return error.OutOfMemory;
    const dst: []align(4) u32 = @as([*]u32, @ptrCast(@alignCast(bits.?)))[0 .. @as(usize, width) * height];
    const src = std.mem.bytesAsSlice(u32, rgba);
    for (dst, src) |*d, s| d.* = (s & 0xFF00FF00) | ((s & 0xFF) << 16) | ((s >> 16) & 0xFF);
    return bitmap;
}

// --- Rendering on a worker thread ------------------------------------------

var renderer_lock: std.Io.Mutex = .init;
var renderer: ?svg.Renderer = null;
var abandoned: std.atomic.Value(u32) = .init(0);

/// Shared by the caller and its worker, so either may outlive the other.
const Job = struct {
    data: []const u8,
    cx: u32,
    refs: std.atomic.Value(u32) = .init(1),
    done: std.Io.Event = .unset,
    failure: ?anyerror = null,
    pixels: []u8 = &.{},
    width: u32 = 0,
    height: u32 = 0,

    fn run(self: *Job) !void {
        if (abandoned.load(.monotonic) >= max_abandoned) return error.Busy;
        _ = self.refs.fetchAdd(1, .monotonic);
        // A deep stack, because nested documents make the parser recurse.
        const thread = std.Thread.spawn(.{ .stack_size = 16 << 20 }, worker, .{self}) catch |err| {
            self.unref();
            return err;
        };
        thread.detach();
        self.done.waitTimeout(io, time_limit) catch {
            _ = abandoned.fetchAdd(1, .monotonic);
            return error.Timeout;
        };
        if (self.failure) |err| return err;
    }

    fn worker(self: *Job) void {
        self.render() catch |err| {
            self.failure = err;
        };
        self.done.set(io);
        self.unref();
    }

    fn render(self: *Job) !void {
        const tree = blk: {
            renderer_lock.lockUncancelable(io);
            defer renderer_lock.unlock(io);
            if (renderer == null) renderer = try .init(gpa);
            break :blk try renderer.?.parse(self.data);
        };
        defer tree.deinit();
        self.width, self.height = tree.fit(self.cx);
        self.pixels = try gpa.alloc(u8, @as(usize, self.width) * self.height * 4);
        tree.render(self.width, self.height, self.pixels);
    }

    fn unref(self: *Job) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        gpa.free(self.data);
        gpa.free(self.pixels);
        gpa.destroy(self);
    }
};

// --- Class factory and DLL exports -----------------------------------------

const factory_vtable: com.IClassFactory.VTable = .{
    .base = .{ .QueryInterface = factoryQuery, .AddRef = factoryRef, .Release = factoryRef },
    .CreateInstance = createInstance,
    .LockServer = lockServer,
};
var factory: com.IClassFactory = .{ .vtable = &factory_vtable };

fn factoryQuery(this: *com.IClassFactory, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
    const known = com.eql(iid, com.IID_IUnknown) or com.eql(iid, com.IID_IClassFactory);
    out.* = if (known) this else null;
    return if (known) com.S_OK else com.E_NOINTERFACE;
}

/// The factory is static, so its reference count doesn't matter.
fn factoryRef(_: *com.IClassFactory) callconv(.winapi) u32 {
    return 1;
}

fn createInstance(_: *com.IClassFactory, outer: ?*anyopaque, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
    out.* = null;
    if (outer != null) return com.CLASS_E_NOAGGREGATION;
    const provider = gpa.create(Provider) catch return com.E_OUTOFMEMORY;
    provider.* = .{};
    defer _ = provider.unref();
    return provider.query(iid, out);
}

fn lockServer(_: *com.IClassFactory, _: i32) callconv(.winapi) HRESULT {
    return com.S_OK;
}

export fn DllGetClassObject(class: *const com.GUID, iid: *const com.GUID, out: *?*anyopaque) callconv(.winapi) HRESULT {
    out.* = null;
    if (!com.eql(class, registry.CLSID_ThumbnailProvider)) return com.CLASS_E_CLASSNOTAVAILABLE;
    return factoryQuery(&factory, iid, out);
}

/// Never unload: workers may still be running, and the loaded fonts are worth keeping.
/// The host process exits by itself when idle.
export fn DllCanUnloadNow() callconv(.winapi) HRESULT {
    return com.S_FALSE;
}

/// regsvr32 vecpeek.dll
export fn DllRegisterServer() callconv(.winapi) HRESULT {
    var buf: [windows.PATH_MAX_WIDE + 1]u16 = undefined;
    var module: windows.HMODULE = undefined;
    const from_address_unchanged_refcount = 0x4 | 0x2;
    if (GetModuleHandleExW(from_address_unchanged_refcount, &DllRegisterServer, &module) == 0) return com.E_FAIL;
    const len = GetModuleFileNameW(module, &buf, buf.len);
    if (len == 0 or len >= buf.len) return com.E_FAIL;
    buf[len] = 0;
    return changeRegistration(buf[0..len :0]);
}

/// regsvr32 /u vecpeek.dll
export fn DllUnregisterServer() callconv(.winapi) HRESULT {
    return changeRegistration(null);
}

fn changeRegistration(dll_path: ?[:0]const u16) HRESULT {
    const classes = registry.openUserClasses() catch return com.E_FAIL;
    defer registry.close(classes);
    if (dll_path) |path|
        registry.register(classes, path) catch return com.E_FAIL
    else
        registry.unregister(classes) catch return com.E_FAIL;
    SHChangeNotify(0x08000000, 0, null, null); // SHCNE_ASSOCCHANGED
    return com.S_OK;
}

extern "kernel32" fn GetModuleHandleExW(u32, *const anyopaque, *windows.HMODULE) callconv(.winapi) i32;
extern "kernel32" fn GetModuleFileNameW(windows.HMODULE, [*]u16, u32) callconv(.winapi) u32;
extern "shell32" fn SHChangeNotify(i32, u32, ?*const anyopaque, ?*const anyopaque) callconv(.winapi) void;

test {
    _ = registry;
}
