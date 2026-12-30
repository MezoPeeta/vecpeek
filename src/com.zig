//! The few COM and shell declarations we need, shared by the DLL and its test host.
const std = @import("std");
const windows = std.os.windows;

pub const GUID = windows.GUID;
pub const HRESULT = i32;
pub const HBITMAP = *opaque {};

pub const S_OK: HRESULT = 0;
pub const S_FALSE: HRESULT = 1;
pub const E_NOINTERFACE = hr(0x80004002);
pub const E_POINTER = hr(0x80004003);
pub const E_FAIL = hr(0x80004005);
pub const E_UNEXPECTED = hr(0x8000FFFF);
pub const E_OUTOFMEMORY = hr(0x8007000E);
pub const E_INVALIDARG = hr(0x80070057);
pub const ERROR_ALREADY_INITIALIZED = hr(0x800704DF);
pub const ERROR_TIMEOUT = hr(0x800705B4);
pub const ERROR_FILE_TOO_LARGE = hr(0x800700DF);
pub const CLASS_E_NOAGGREGATION = hr(0x80040110);
pub const CLASS_E_CLASSNOTAVAILABLE = hr(0x80040111);

fn hr(code: u32) HRESULT {
    return @bitCast(code);
}

pub const IID_IUnknown = GUID.parse("{00000000-0000-0000-C000-000000000046}");
pub const IID_IClassFactory = GUID.parse("{00000001-0000-0000-C000-000000000046}");
pub const IID_IThumbnailProvider = GUID.parse("{E357FCCD-A995-4576-B01F-234630154E96}");
pub const IID_IInitializeWithStream = GUID.parse("{B824B49D-22AC-4161-AC8A-9916E8FA3F7F}");

pub fn eql(a: *const GUID, b: GUID) bool {
    return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(&b));
}

pub const WTSAT_ARGB: u32 = 2;

fn Unknown(comptime Self: type) type {
    return extern struct {
        QueryInterface: *const fn (*Self, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*Self) callconv(.winapi) u32,
        Release: *const fn (*Self) callconv(.winapi) u32,
    };
}

pub const IClassFactory = extern struct {
    vtable: *const VTable,
    pub const VTable = extern struct {
        base: Unknown(IClassFactory),
        CreateInstance: *const fn (*IClassFactory, ?*anyopaque, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        LockServer: *const fn (*IClassFactory, i32) callconv(.winapi) HRESULT,
    };
};

pub const IThumbnailProvider = extern struct {
    vtable: *const VTable,
    pub const VTable = extern struct {
        base: Unknown(IThumbnailProvider),
        GetThumbnail: *const fn (*IThumbnailProvider, u32, ?*?HBITMAP, ?*u32) callconv(.winapi) HRESULT,
    };
};

pub const IInitializeWithStream = extern struct {
    vtable: *const VTable,
    pub const VTable = extern struct {
        base: Unknown(IInitializeWithStream),
        Initialize: *const fn (*IInitializeWithStream, ?*IStream, u32) callconv(.winapi) HRESULT,
    };
};

/// Only the leading methods; we never call the rest.
pub const IStream = extern struct {
    vtable: *const VTable,
    pub const VTable = extern struct {
        base: Unknown(IStream),
        Read: *const fn (*IStream, [*]u8, u32, ?*u32) callconv(.winapi) HRESULT,
    };
};

pub const BITMAPINFOHEADER = extern struct {
    biSize: u32 = @sizeOf(BITMAPINFOHEADER),
    biWidth: i32,
    biHeight: i32,
    biPlanes: u16 = 1,
    biBitCount: u16 = 32,
    biCompression: u32 = 0,
    biSizeImage: u32 = 0,
    biXPelsPerMeter: i32 = 0,
    biYPelsPerMeter: i32 = 0,
    biClrUsed: u32 = 0,
    biClrImportant: u32 = 0,
};

pub extern "gdi32" fn CreateDIBSection(?*anyopaque, *const BITMAPINFOHEADER, u32, *?[*]u8, ?*anyopaque, u32) callconv(.winapi) ?HBITMAP;
pub extern "gdi32" fn DeleteObject(HBITMAP) callconv(.winapi) i32;
