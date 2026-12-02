const std = @import("std");
const abi = @import("../com/abi.zig");
const config = @import("../config.zig");
const pixels = @import("pixels.zig");
const thumbnail_math = @import("thumbnail.zig");

const HRESULT = abi.HRESULT;
const GUID = abi.GUID;
const IStream = abi.IStream;

pub const imaging_factory_clsid = GUID.parse("{CACAF262-9370-4615-A13B-9F5539DA4C0A}");
pub const imaging_factory_iid = GUID.parse("{EC5EC8A9-C395-4314-9C77-54D7A935FF70}");
pub const pixel_format_32bppBGRA = GUID.parse("{6FDDC324-4E03-4BFE-B185-3D77768DC90F}");

pub const IWICImagingFactory = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*IWICImagingFactory) callconv(abi.WINAPI) u32,
        CreateDecoderFromFilename: *const anyopaque,
        CreateDecoderFromStream: *const fn (*IWICImagingFactory, *IStream, ?*const GUID, u32, *?*IWICBitmapDecoder) callconv(abi.WINAPI) HRESULT,
        CreateDecoderFromFileHandle: *const anyopaque,
        CreateComponentInfo: *const anyopaque,
        CreateDecoder: *const anyopaque,
        CreateEncoder: *const anyopaque,
        CreatePalette: *const anyopaque,
        CreateFormatConverter: *const fn (*IWICImagingFactory, *?*IWICFormatConverter) callconv(abi.WINAPI) HRESULT,
        CreateBitmapScaler: *const fn (*IWICImagingFactory, *?*IWICBitmapScaler) callconv(abi.WINAPI) HRESULT,
        CreateBitmapClipper: *const anyopaque,
        CreateBitmapFlipRotator: *const anyopaque,
        CreateStream: *const anyopaque,
        CreateColorContext: *const anyopaque,
        CreateColorTransformer: *const anyopaque,
        CreateBitmap: *const anyopaque,
        CreateBitmapFromSource: *const anyopaque,
        CreateBitmapFromSourceRect: *const anyopaque,
        CreateBitmapFromMemory: *const fn (*IWICImagingFactory, u32, u32, *const GUID, u32, u32, [*]const u8, *?*IWICBitmapSource) callconv(abi.WINAPI) HRESULT,
    };
};

pub const IWICBitmapDecoder = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*IWICBitmapDecoder) callconv(abi.WINAPI) u32,
        QueryCapability: *const anyopaque,
        Initialize: *const anyopaque,
        GetContainerFormat: *const anyopaque,
        GetDecoderInfo: *const anyopaque,
        CopyPalette: *const anyopaque,
        GetMetadataQueryReader: *const anyopaque,
        GetPreview: *const anyopaque,
        GetColorContexts: *const anyopaque,
        GetThumbnail: *const anyopaque,
        GetFrameCount: *const fn (*IWICBitmapDecoder, *u32) callconv(abi.WINAPI) HRESULT,
        GetFrame: *const fn (*IWICBitmapDecoder, u32, *?*IWICBitmapFrameDecode) callconv(abi.WINAPI) HRESULT,
    };
};

pub const IWICBitmapSource = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*IWICBitmapSource) callconv(abi.WINAPI) u32,
        GetSize: *const fn (*IWICBitmapSource, *u32, *u32) callconv(abi.WINAPI) HRESULT,
        GetPixelFormat: *const fn (*IWICBitmapSource, *GUID) callconv(abi.WINAPI) HRESULT,
        GetResolution: *const anyopaque,
        CopyPalette: *const anyopaque,
        CopyPixels: *const fn (*IWICBitmapSource, ?*const WICRect, u32, u32, [*]u8) callconv(abi.WINAPI) HRESULT,
    };
};

pub const IWICBitmapFrameDecode = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*IWICBitmapFrameDecode) callconv(abi.WINAPI) u32,
        GetSize: *const fn (*IWICBitmapFrameDecode, *u32, *u32) callconv(abi.WINAPI) HRESULT,
        GetPixelFormat: *const anyopaque,
        GetResolution: *const anyopaque,
        CopyPalette: *const anyopaque,
        CopyPixels: *const anyopaque,
        GetMetadataQueryReader: *const anyopaque,
        GetColorContexts: *const anyopaque,
        GetThumbnail: *const anyopaque,
    };
};

pub const IWICFormatConverter = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*IWICFormatConverter) callconv(abi.WINAPI) u32,
        GetSize: *const fn (*IWICFormatConverter, *u32, *u32) callconv(abi.WINAPI) HRESULT,
        GetPixelFormat: *const anyopaque,
        GetResolution: *const anyopaque,
        CopyPalette: *const anyopaque,
        CopyPixels: *const fn (*IWICFormatConverter, ?*const WICRect, u32, u32, [*]u8) callconv(abi.WINAPI) HRESULT,
        Initialize: *const fn (*IWICFormatConverter, *IWICBitmapSource, *const GUID, u32, ?*const anyopaque, f64, u32) callconv(abi.WINAPI) HRESULT,
        CanConvert: *const fn (*IWICFormatConverter, *const GUID, *const GUID, *u8) callconv(abi.WINAPI) HRESULT,
    };
};

pub const IWICBitmapScaler = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        QueryInterface: *const anyopaque,
        AddRef: *const anyopaque,
        Release: *const fn (*IWICBitmapScaler) callconv(abi.WINAPI) u32,
        GetSize: *const fn (*IWICBitmapScaler, *u32, *u32) callconv(abi.WINAPI) HRESULT,
        GetPixelFormat: *const anyopaque,
        GetResolution: *const anyopaque,
        CopyPalette: *const anyopaque,
        CopyPixels: *const fn (*IWICBitmapScaler, ?*const WICRect, u32, u32, [*]u8) callconv(abi.WINAPI) HRESULT,
        Initialize: *const fn (*IWICBitmapScaler, *IWICBitmapSource, u32, u32, u32) callconv(abi.WINAPI) HRESULT,
    };
};

pub const WICRect = extern struct { x: i32, y: i32, width: i32, height: i32 };

/// `WICBitmapInterpolationMode` values; Fant is tuned for downscales.
pub const interpolation_fant: u32 = 3;

/// `WICBitmapDitherTypeNone`. Dithering only applies to indexed destinations.
const dither_none: u32 = 0;

extern "ole32" fn CoCreateInstance(class_id: *const GUID, outer: ?*anyopaque, context: u32, interface_id: *const GUID, object: *?*anyopaque) callconv(abi.WINAPI) HRESULT;
extern "shlwapi" fn SHCreateMemStream(data: [*]const u8, length: u32) callconv(abi.WINAPI) ?*IStream;

pub const DecodedImage = struct {
    width: u32,
    height: u32,
    pixels: []u8,
    /// True when WIC's Fant scaler already produced the requested size, so the
    /// caller must not resample again.
    scaled: bool = false,
};

/// The Fant kernel is tuned for downscales. Asking WIC to scale to the same or
/// a larger size costs an extra copy and looks no better than the local
/// resampler, so those requests stay on the nearest-neighbour path.
pub fn wantsFantScale(source_width: u32, source_height: u32, target_width: u32, target_height: u32) bool {
    if (target_width == 0 or target_height == 0) return false;
    return target_width < source_width and target_height < source_height;
}

pub const ScalePath = enum { wic_fant, nearest_neighbor };

/// Chooses between the WIC scaler and the local resampler. `fant_available` is
/// false when the host cannot create the scaler, which is what the fallback
/// tests exercise.
pub fn planScale(source_width: u32, source_height: u32, target_width: u32, target_height: u32, fant_available: bool) ScalePath {
    if (!fant_available) return .nearest_neighbor;
    return if (wantsFantScale(source_width, source_height, target_width, target_height)) .wic_fant else .nearest_neighbor;
}

fn initializeFactory(factory: *?*IWICImagingFactory) error{DecodeFailed}!void {
    var created: ?*IWICImagingFactory = null;
    if (CoCreateInstance(&imaging_factory_clsid, null, 0x1, &imaging_factory_iid, @ptrCast(&created)) != abi.S_OK) {
        return error.DecodeFailed;
    }
    factory.* = created orelse return error.DecodeFailed;
}

fn decodeJpegSource(factory: *IWICImagingFactory, jpeg: []const u8, converter: *?*IWICFormatConverter) error{DecodeFailed}!void {
    const jpeg_length = std.math.cast(u32, jpeg.len) orelse return error.DecodeFailed;
    const stream = SHCreateMemStream(jpeg.ptr, jpeg_length) orelse return error.DecodeFailed;
    defer _ = stream.vtable.Release(stream);
    var decoder: ?*IWICBitmapDecoder = null;
    if (factory.vtable.CreateDecoderFromStream(factory, stream, null, 0, &decoder) != abi.S_OK) return error.DecodeFailed;
    const active_decoder = decoder orelse return error.DecodeFailed;
    defer _ = active_decoder.vtable.Release(active_decoder);
    var frame_count: u32 = 0;
    if (active_decoder.vtable.GetFrameCount(active_decoder, &frame_count) != abi.S_OK or frame_count == 0) return error.DecodeFailed;
    var frame: ?*IWICBitmapFrameDecode = null;
    if (active_decoder.vtable.GetFrame(active_decoder, 0, &frame) != abi.S_OK) return error.DecodeFailed;
    const active_frame = frame orelse return error.DecodeFailed;
    defer _ = active_frame.vtable.Release(active_frame);
    var created_converter: ?*IWICFormatConverter = null;
    if (factory.vtable.CreateFormatConverter(factory, &created_converter) != abi.S_OK) return error.DecodeFailed;
    const created = created_converter orelse return error.DecodeFailed;
    converter.* = created;
    // A 32-bpp BGRA destination needs no dithering and no palette, and WIC writes
    // through the format GUID, so it gets a writable copy instead of the
    // read-only module constant.
    var destination_format = pixel_format_32bppBGRA;
    if (created.vtable.Initialize(created, @ptrCast(active_frame), &destination_format, dither_none, null, 0.0, 0) != abi.S_OK) {
        _ = created.vtable.Release(created);
        converter.* = null;
        return error.DecodeFailed;
    }
}

pub fn decodeJpeg(allocator: std.mem.Allocator, jpeg: []const u8) error{ OutOfMemory, DecodeFailed }!DecodedImage {
    var factory: ?*IWICImagingFactory = null;
    try initializeFactory(&factory);
    const active_factory = factory orelse return error.DecodeFailed;
    defer _ = active_factory.vtable.Release(active_factory);
    var converter: ?*IWICFormatConverter = null;
    try decodeJpegSource(active_factory, jpeg, &converter);
    const active_converter = converter orelse return error.DecodeFailed;
    defer _ = active_converter.vtable.Release(active_converter);
    return readConverter(allocator, active_converter);
}

/// Decodes the embedded JPEG and, for a true downscale, lets the WIC Fant
/// scaler produce the thumbnail size in the same pass. The target box is derived
/// from the decoded frame rather than from the PSD header, because the embedded
/// JPEG can legitimately have a different size than the document. `scaled ==
/// false` means the scaler was skipped or failed and the caller must resample the
/// full-size buffer itself.
pub fn decodeJpegScaled(
    allocator: std.mem.Allocator,
    jpeg: []const u8,
    requested_size: u32,
) error{ OutOfMemory, DecodeFailed }!DecodedImage {
    var factory: ?*IWICImagingFactory = null;
    try initializeFactory(&factory);
    const active_factory = factory orelse return error.DecodeFailed;
    defer _ = active_factory.vtable.Release(active_factory);
    var converter: ?*IWICFormatConverter = null;
    try decodeJpegSource(active_factory, jpeg, &converter);
    const active_converter = converter orelse return error.DecodeFailed;
    defer _ = active_converter.vtable.Release(active_converter);

    var width: u32 = 0;
    var height: u32 = 0;
    if (active_converter.vtable.GetSize(active_converter, &width, &height) != abi.S_OK) return error.DecodeFailed;
    if (width == 0 or height == 0 or width > config.max_image_dimension or height > config.max_image_dimension) return error.DecodeFailed;
    const target = thumbnail_math.thumbnailSize(width, height, requested_size);
    if (wantsFantScale(width, height, target.width, target.height)) {
        if (scaleSource(allocator, active_factory, @ptrCast(active_converter), target.width, target.height)) |scaled| {
            return scaled;
        } else |_| {}
    }
    return readConverter(allocator, active_converter);
}

/// Downscales in-memory BGRA through the WIC Fant scaler. Returns an error when
/// WIC is unavailable so the caller can fall back to `resizedBgra`.
pub fn scaleBgra(
    allocator: std.mem.Allocator,
    source: []const u8,
    source_width: u32,
    source_height: u32,
    target_width: u32,
    target_height: u32,
) error{ OutOfMemory, DecodeFailed, InvalidImage }![]u8 {
    if (!wantsFantScale(source_width, source_height, target_width, target_height)) return error.InvalidImage;
    const source_stride = pixels.bgraStride(source_width) catch return error.InvalidImage;
    const source_bytes = pixels.bgraBytes(source_width, source_height) catch return error.InvalidImage;
    if (source.len < source_bytes) return error.InvalidImage;
    const buffer_size = std.math.cast(u32, source_bytes) orelse return error.InvalidImage;

    var factory: ?*IWICImagingFactory = null;
    try initializeFactory(&factory);
    const active_factory = factory orelse return error.DecodeFailed;
    defer _ = active_factory.vtable.Release(active_factory);

    var bitmap: ?*IWICBitmapSource = null;
    if (active_factory.vtable.CreateBitmapFromMemory(active_factory, source_width, source_height, &pixel_format_32bppBGRA, source_stride, buffer_size, source.ptr, &bitmap) != abi.S_OK) {
        return error.DecodeFailed;
    }
    const source_bitmap = bitmap orelse return error.DecodeFailed;
    defer _ = source_bitmap.vtable.Release(source_bitmap);

    const scaled = try scaleSource(allocator, active_factory, source_bitmap, target_width, target_height);
    if (!scaled.scaled) return error.DecodeFailed;
    return scaled.pixels;
}

fn readConverter(allocator: std.mem.Allocator, converter: *IWICFormatConverter) error{ OutOfMemory, DecodeFailed }!DecodedImage {
    var width: u32 = 0;
    var height: u32 = 0;
    if (converter.vtable.GetSize(converter, &width, &height) != abi.S_OK) return error.DecodeFailed;
    if (width == 0 or height == 0 or width > config.max_image_dimension or height > config.max_image_dimension) return error.DecodeFailed;
    const stride = pixels.bgraStride(width) catch return error.DecodeFailed;
    const byte_count = pixels.bgraBytes(width, height) catch return error.DecodeFailed;
    const image_bytes = std.math.cast(u32, byte_count) orelse return error.DecodeFailed;
    const output = try allocator.alloc(u8, byte_count);
    errdefer allocator.free(output);
    if (converter.vtable.CopyPixels(converter, null, stride, image_bytes, output.ptr) != abi.S_OK) return error.DecodeFailed;
    return .{ .width = width, .height = height, .pixels = output };
}

fn scaleSource(
    allocator: std.mem.Allocator,
    factory: *IWICImagingFactory,
    source: *IWICBitmapSource,
    target_width: u32,
    target_height: u32,
) error{ OutOfMemory, DecodeFailed }!DecodedImage {
    const stride = pixels.bgraStride(target_width) catch return error.DecodeFailed;
    const byte_count = pixels.bgraBytes(target_width, target_height) catch return error.DecodeFailed;
    const image_bytes = std.math.cast(u32, byte_count) orelse return error.DecodeFailed;

    var scaler: ?*IWICBitmapScaler = null;
    if (factory.vtable.CreateBitmapScaler(factory, &scaler) != abi.S_OK) return error.DecodeFailed;
    const active_scaler = scaler orelse return error.DecodeFailed;
    defer _ = active_scaler.vtable.Release(active_scaler);
    if (active_scaler.vtable.Initialize(active_scaler, source, target_width, target_height, interpolation_fant) != abi.S_OK) {
        return error.DecodeFailed;
    }
    const output = try allocator.alloc(u8, byte_count);
    errdefer allocator.free(output);
    if (active_scaler.vtable.CopyPixels(active_scaler, null, stride, image_bytes, output.ptr) != abi.S_OK) return error.DecodeFailed;
    return .{ .width = target_width, .height = target_height, .pixels = output, .scaled = true };
}

test "Fant scaling is only planned for real downscales" {
    try std.testing.expect(wantsFantScale(1024, 1024, 256, 256));
    try std.testing.expect(!wantsFantScale(256, 256, 256, 256));
    try std.testing.expect(!wantsFantScale(256, 256, 512, 512));
    try std.testing.expect(!wantsFantScale(1024, 1024, 0, 256));
    try std.testing.expect(!wantsFantScale(1024, 512, 256, 512));

    try std.testing.expectEqual(ScalePath.wic_fant, planScale(1024, 1024, 256, 256, true));
    try std.testing.expectEqual(ScalePath.nearest_neighbor, planScale(1024, 1024, 256, 256, false));
    try std.testing.expectEqual(ScalePath.nearest_neighbor, planScale(256, 256, 256, 256, true));
    try std.testing.expectEqual(ScalePath.nearest_neighbor, planScale(64, 64, 128, 128, true));
}
