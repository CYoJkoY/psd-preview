const std = @import("std");
const builtin = @import("builtin");
const parser = @import("psd/parser.zig");
const packbits = parser.packbits_helpers;
const color = parser.color_helpers;
const thumbnail = @import("render/thumbnail.zig");
const rendering = @import("render/rendering.zig");
const wic = @import("render/wic.zig");
const overlay = @import("render/overlay.zig");
const abi = @import("com/abi.zig");
const Handler = @import("com/handler.zig").Handler;

test {
    _ = @import("render/thumbnail.zig");
    _ = @import("render/rendering.zig");
    _ = @import("com/abi.zig");
}

fn appendInt(comptime T: type, list: *std.ArrayList(u8), value: T) !void {
    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .big);
    try list.appendSlice(std.testing.allocator, &bytes);
}

fn appendFloat32(list: *std.ArrayList(u8), value: f32) !void {
    try appendInt(u32, list, @bitCast(value));
}

fn adler32(data: []const u8) u32 {
    const modulus: u32 = 65521;
    var low: u32 = 1;
    var high: u32 = 0;
    for (data) |byte| {
        low = (low + byte) % modulus;
        high = (high + low) % modulus;
    }
    return (high << 16) | low;
}

/// Writes a zlib stream that stores `data` in uncompressed deflate blocks, so
/// the ZIP tests do not depend on the behavioural details of the compressor.
/// Unlike the rest of the file format, deflate lengths are little-endian and the
/// Adler-32 trailer is big-endian.
fn appendZlibStored(list: *std.ArrayList(u8), data: []const u8) !void {
    const allocator = std.testing.allocator;
    try list.appendSlice(allocator, &.{ 0x78, 0x01 });
    var remaining = data;
    while (true) {
        const chunk = @min(remaining.len, 65535);
        const is_final = chunk == remaining.len;
        const length: u16 = @intCast(chunk);
        try list.appendSlice(allocator, &.{
            if (is_final) 0x01 else 0x00,
            @truncate(length),
            @truncate(length >> 8),
            @truncate(~length),
            @truncate(~length >> 8),
        });
        try list.appendSlice(allocator, remaining[0..chunk]);
        remaining = remaining[chunk..];
        if (is_final) break;
    }
    const checksum = adler32(data);
    try list.appendSlice(allocator, &.{
        @truncate(checksum >> 24),
        @truncate(checksum >> 16),
        @truncate(checksum >> 8),
        @truncate(checksum),
    });
}

/// Inverse of the 32-bit predictor: interleaved samples are split into four byte
/// lanes and each row becomes the running difference of that planar row.
fn encodePrediction32(allocator: std.mem.Allocator, row: []const u8, width: usize) ![]u8 {
    var planar = try allocator.alloc(u8, width * 4);
    defer allocator.free(planar);
    for (0..width) |column| {
        for (0..4) |lane| planar[lane * width + column] = row[column * 4 + lane];
    }
    const encoded = try allocator.alloc(u8, width * 4);
    encoded[0] = planar[0];
    for (1..width * 4) |index| encoded[index] = planar[index] -% planar[index - 1];
    return encoded;
}

fn header(list: *std.ArrayList(u8), version: u16, channels: u16, height: u32, width: u32, depth: u16, mode: u16) !void {
    try list.appendSlice(std.testing.allocator, "8BPS");
    try appendInt(u16, list, version);
    try list.appendSlice(std.testing.allocator, &[_]u8{ 0, 0, 0, 0, 0, 0 });
    try appendInt(u16, list, channels);
    try appendInt(u32, list, height);
    try appendInt(u32, list, width);
    try appendInt(u16, list, depth);
    try appendInt(u16, list, mode);
}

fn finishSections(list: *std.ArrayList(u8), version: u16, resources: []const u8) !void {
    try appendInt(u32, list, 0);
    try appendInt(u32, list, @intCast(resources.len));
    try list.appendSlice(std.testing.allocator, resources);
    if (version == 1) {
        try appendInt(u32, list, 0);
    } else {
        try appendInt(u64, list, 0);
    }
}

test "Lab composite decodes through the D50 reference path" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 1, 2, 8, 9);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try psd.appendSlice(std.testing.allocator, &.{ 255, 138 });
    try psd.appendSlice(std.testing.allocator, &.{ 128, 209 });
    try psd.appendSlice(std.testing.allocator, &.{ 128, 198 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(@as(u16, 9), document.color_mode);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255, 0, 0, 255, 255 }, document.pixels.?);
}

test "Lab 16-bit samples use their high byte" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 1, 1, 16, 9);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try appendInt(u16, &psd, 0xff00);
    try appendInt(u16, &psd, 0x8080);
    try appendInt(u16, &psd, 0x8080);
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, document.pixels.?);
}

test "duotone composite renders as grayscale" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 1, 1, 2, 8, 8);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try psd.appendSlice(std.testing.allocator, &.{ 40, 200 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 40, 40, 40, 255, 200, 200, 200, 255 }, document.pixels.?);
}

test "multichannel composite uses the first channel as grayscale" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 1, 2, 8, 7);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try psd.appendSlice(std.testing.allocator, &.{ 10, 20 });
    try psd.appendSlice(std.testing.allocator, &.{ 255, 0 });
    try psd.appendSlice(std.testing.allocator, &.{ 0, 255 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 10, 10, 10, 255, 20, 20, 20, 255 }, document.pixels.?);
}

test "Lab rejects unverifiable depths and short channel counts" {
    var deep = std.ArrayList(u8).empty;
    defer deep.deinit(std.testing.allocator);
    try header(&deep, 1, 3, 1, 1, 32, 9);
    try finishSections(&deep, 1, &.{});
    try appendInt(u16, &deep, 0);
    try std.testing.expectError(error.UnsupportedColorMode, parser.parse(std.testing.allocator, deep.items));

    var narrow = std.ArrayList(u8).empty;
    defer narrow.deinit(std.testing.allocator);
    try header(&narrow, 1, 2, 1, 1, 8, 9);
    try finishSections(&narrow, 1, &.{});
    try appendInt(u16, &narrow, 0);
    try std.testing.expectError(error.InvalidChannelCount, parser.parse(std.testing.allocator, narrow.items));
}

/// Builds one `8BIM` resource block with a zero-length name.
fn appendResource(list: *std.ArrayList(u8), id: u16, payload: []const u8) !void {
    try list.appendSlice(std.testing.allocator, "8BIM");
    try appendInt(u16, list, id);
    try list.appendSlice(std.testing.allocator, &.{ 0, 0 });
    try appendInt(u32, list, @intCast(payload.len));
    try list.appendSlice(std.testing.allocator, payload);
    if ((payload.len & 1) != 0) try list.append(std.testing.allocator, 0);
}

fn jpegThumbnailPayload(bytes: []const u8) !std.ArrayList(u8) {
    var payload = std.ArrayList(u8).empty;
    try appendInt(u32, &payload, 1);
    try appendInt(u32, &payload, 8);
    try appendInt(u32, &payload, 8);
    try appendInt(u32, &payload, 24);
    try appendInt(u32, &payload, @intCast(bytes.len));
    try appendInt(u32, &payload, @intCast(bytes.len));
    try appendInt(u16, &payload, 24);
    try appendInt(u16, &payload, 1);
    try payload.appendSlice(std.testing.allocator, bytes);
    return payload;
}

fn rawThumbnailPayload(width: u32, height: u32, stride: u32, bytes_per_pixel: u16, pixels: []const u8) !std.ArrayList(u8) {
    var payload = std.ArrayList(u8).empty;
    try appendInt(u32, &payload, 0);
    try appendInt(u32, &payload, width);
    try appendInt(u32, &payload, height);
    try appendInt(u32, &payload, stride);
    try appendInt(u32, &payload, @intCast(pixels.len));
    try appendInt(u32, &payload, @intCast(pixels.len));
    try appendInt(u16, &payload, bytes_per_pixel);
    try appendInt(u16, &payload, 1);
    try payload.appendSlice(std.testing.allocator, pixels);
    return payload;
}

test "Fant scaling is planned only when WIC can help" {
    try std.testing.expect(wic.wantsFantScale(2048, 1024, 256, 128));
    try std.testing.expect(!wic.wantsFantScale(256, 128, 256, 128));
    try std.testing.expect(!wic.wantsFantScale(256, 128, 512, 256));
    // The geometry the scaler is asked for, and the nearest-neighbour fallback
    // that runs when WIC is unavailable, share the same size math.
    const fallback = thumbnail.thumbnailSize(2048, 1024, 256);
    try std.testing.expectEqual(@as(u32, 256), fallback.width);
    try std.testing.expectEqual(@as(u32, 128), fallback.height);
}

test "overlay text follows the parsed document header" {
    var jpeg_payload = std.ArrayList(u8).empty;
    defer jpeg_payload.deinit(std.testing.allocator);
    try appendInt(u32, &jpeg_payload, 1);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 6);
    try appendInt(u16, &jpeg_payload, 24);
    try appendInt(u16, &jpeg_payload, 1);
    try jpeg_payload.appendSlice(std.testing.allocator, "JPEG!!");
    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(std.testing.allocator);
    try appendResource(&resources, 0x040c, jpeg_payload.items);

    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 2, 4, 4096, 8192, 16, 4);
    try finishSections(&psd, 2, resources.items);
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(@as(u16, 4), document.channels);

    var buffer: [128]u8 = undefined;
    const text = try overlay.format(&buffer, overlay.infoFrom(document), overlay.zoomPercent(0.25));
    try std.testing.expectEqualStrings("Size: 8192 x 4096\nMode: CMYK\nDepth: 16-bit\nZoom: 25%", text);
}

test "legacy 0x0409 raw thumbnail block yields the expected pixels" {
    const allocator = std.testing.allocator;
    const raw_pixels = [_]u8{
        10, 20, 30, 40,  50,  60,  0, 0,
        70, 80, 90, 100, 110, 120, 0, 0,
    };
    var payload = try rawThumbnailPayload(2, 2, 8, 24, &raw_pixels);
    defer payload.deinit(allocator);
    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(allocator);
    try appendResource(&resources, 0x0409, payload.items);

    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try header(&psd, 1, 3, 1, 1, 8, 3);
    try finishSections(&psd, 1, resources.items);
    var document = try parser.parse(allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.embedded_raw, document.source);
    const raw = document.raw_thumbnail.?;
    try std.testing.expectEqual(@as(u32, 2), raw.width);
    try std.testing.expectEqual(@as(u32, 2), raw.height);
    try std.testing.expectEqual(@as(u32, 8), raw.stride);
    try std.testing.expectEqual(@as(u16, 24), raw.bytes_per_pixel);
    const bgra = try thumbnail.bgrToBgra(allocator, raw.data, raw.width, raw.height, raw.stride, raw.bytes_per_pixel);
    defer allocator.free(bgra);
    try std.testing.expectEqualSlices(u8, &.{
        10, 20, 30, 255, 40,  50,  60,  255,
        70, 80, 90, 255, 100, 110, 120, 255,
    }, bgra);
}

test "legacy thumbnail blocks lose to the JPEG block and reject bad strides" {
    const allocator = std.testing.allocator;
    const raw_pixels = [_]u8{ 1, 2, 3, 4, 5, 6, 0, 0 };
    var payload = try rawThumbnailPayload(2, 1, 8, 24, &raw_pixels);
    defer payload.deinit(allocator);

    var jpeg_payload = std.ArrayList(u8).empty;
    defer jpeg_payload.deinit(allocator);
    try appendInt(u32, &jpeg_payload, 1);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 0);
    try appendInt(u32, &jpeg_payload, 6);
    try appendInt(u16, &jpeg_payload, 24);
    try appendInt(u16, &jpeg_payload, 1);
    try jpeg_payload.appendSlice(allocator, "JPEG!!");

    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(allocator);
    try appendResource(&resources, 0x0409, payload.items);
    try appendResource(&resources, 0x040c, jpeg_payload.items);
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try header(&psd, 1, 3, 1, 1, 8, 3);
    try finishSections(&psd, 1, resources.items);
    var document = try parser.parse(allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.embedded_jpeg, document.source);

    const narrow_stride = [_]u8{ 1, 2, 3, 4 };
    var broken = try rawThumbnailPayload(2, 1, 4, 24, &narrow_stride);
    defer broken.deinit(allocator);
    var broken_resources = std.ArrayList(u8).empty;
    defer broken_resources.deinit(allocator);
    try appendResource(&broken_resources, 0x0409, broken.items);
    var broken_psd = std.ArrayList(u8).empty;
    defer broken_psd.deinit(allocator);
    try header(&broken_psd, 1, 3, 1, 1, 8, 3);
    try finishSections(&broken_psd, 1, broken_resources.items);
    try std.testing.expectError(error.CorruptResource, parser.parse(allocator, broken_psd.items));
}

test "raw RGB composite becomes premultiplied BGRA" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 2, 2, 8, 3);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try psd.appendSlice(std.testing.allocator, &.{ 255, 0, 10, 20 });
    try psd.appendSlice(std.testing.allocator, &.{ 0, 255, 30, 40 });
    try psd.appendSlice(std.testing.allocator, &.{ 0, 0, 255, 255 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.composite, document.source);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255, 0, 255, 0, 255, 255, 30, 10, 255, 255, 40, 20, 255 }, document.pixels.?);
}

test "embedded JPEG resource is selected before composite decode" {
    var payload = std.ArrayList(u8).empty;
    defer payload.deinit(std.testing.allocator);
    try appendInt(u32, &payload, 1);
    try appendInt(u32, &payload, 0);
    try appendInt(u32, &payload, 0);
    try appendInt(u32, &payload, 0);
    try appendInt(u32, &payload, 0);
    try appendInt(u32, &payload, 6);
    try appendInt(u16, &payload, 24);
    try appendInt(u16, &payload, 1);
    try payload.appendSlice(std.testing.allocator, "JPEG!!");
    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(std.testing.allocator);
    try resources.appendSlice(std.testing.allocator, "8BIM");
    try appendInt(u16, &resources, 0x040c);
    try resources.appendSlice(std.testing.allocator, &.{ 0, 0 });
    try appendInt(u32, &resources, @intCast(payload.items.len));
    try resources.appendSlice(std.testing.allocator, payload.items);
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 10, 20, 8, 3);
    try finishSections(&psd, 1, resources.items);
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.embedded_jpeg, document.source);
    try std.testing.expectEqualSlices(u8, "JPEG!!", document.jpeg.?);
    try std.testing.expectEqual(@as(u32, 20), document.width);
}

test "PSB packbits rows decode with 32-bit row table" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 2, 3, 1, 2, 8, 3);
    try finishSections(&psd, 2, &.{});
    try appendInt(u16, &psd, 1);
    for (0..3) |_| {
        try appendInt(u32, &psd, 3);
    }
    for (0..3) |_| {
        try psd.appendSlice(std.testing.allocator, &.{ 1, 0, 255 });
    }
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255, 255, 255, 255, 255 }, document.pixels.?);
}

test "CMYK uses inverted ink channels" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 4, 1, 1, 8, 4);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try psd.appendSlice(std.testing.allocator, &.{ 255, 255, 255, 255 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, document.pixels.?);
}

test "grayscale composite uses channel zero and channel one alpha" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 2, 1, 2, 8, 1);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try psd.appendSlice(std.testing.allocator, &.{ 200, 100 });
    try psd.appendSlice(std.testing.allocator, &.{ 128, 0 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 100, 100, 100, 128, 0, 0, 0, 0 }, document.pixels.?);
}

test "truncated and oversized documents fail closed" {
    try std.testing.expectError(error.InvalidSignature, parser.parse(std.testing.allocator, "nope"));
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 1, 1, 8, 3);
    try std.testing.expectError(error.Truncated, parser.parse(std.testing.allocator, psd.items));
}

test "packbits rejects output overrun" {
    var output: [2]u8 = undefined;
    try std.testing.expectError(error.OutputOverflow, packbits.decodeRow(&.{ 2, 1, 2, 3 }, &output));
}

test "unknown color modes fail closed" {
    for ([_]u16{ 5, 6, 10 }) |mode| {
        var psd = std.ArrayList(u8).empty;
        defer psd.deinit(std.testing.allocator);
        try header(&psd, 1, 4, 1, 1, 8, mode);
        try std.testing.expectError(error.UnsupportedColorMode, parser.parse(std.testing.allocator, psd.items));
    }
}

test "RGB and CMYK require their color channels" {
    var rgb = std.ArrayList(u8).empty;
    defer rgb.deinit(std.testing.allocator);
    try header(&rgb, 1, 2, 1, 1, 8, 3);
    try std.testing.expectError(error.InvalidChannelCount, parser.parse(std.testing.allocator, rgb.items));

    var cmyk = std.ArrayList(u8).empty;
    defer cmyk.deinit(std.testing.allocator);
    try header(&cmyk, 1, 3, 1, 1, 8, 4);
    try std.testing.expectError(error.InvalidChannelCount, parser.parse(std.testing.allocator, cmyk.items));
}

test "32-bit float alpha is sampled linearly" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 4, 1, 1, 32, 3);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 0);
    try appendFloat32(&psd, 1.0);
    try appendFloat32(&psd, 0.0);
    try appendFloat32(&psd, 0.0);
    try appendFloat32(&psd, 0.5);
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 128, 128 }, document.pixels.?);
}

test "malformed resource payload is rejected" {
    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(std.testing.allocator);
    try resources.appendSlice(std.testing.allocator, "8BIM");
    try appendInt(u16, &resources, 0x040c);
    try resources.appendSlice(std.testing.allocator, &.{ 10, 1, 2, 3, 4 });
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 1, 1, 8, 3);
    try finishSections(&psd, 1, resources.items);
    try std.testing.expectError(error.CorruptResource, parser.parse(std.testing.allocator, psd.items));
}

test "truncated PSB layer section fails closed" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 2, 3, 1, 1, 8, 3);
    try appendInt(u32, &psd, 0);
    try appendInt(u32, &psd, 0);
    try appendInt(u64, &psd, 4096);
    try std.testing.expectError(error.Truncated, parser.parse(std.testing.allocator, psd.items));

    var overflow = std.ArrayList(u8).empty;
    defer overflow.deinit(std.testing.allocator);
    try header(&overflow, 2, 3, 1, 1, 8, 3);
    try appendInt(u32, &overflow, 0);
    try appendInt(u32, &overflow, 0);
    try appendInt(u64, &overflow, std.math.maxInt(u64));
    try std.testing.expectError(error.Truncated, parser.parse(std.testing.allocator, overflow.items));
}

test "premultiply rounds correctly" {
    try std.testing.expectEqual(@as(u8, 1), color.premultiply(1, 128));
    try std.testing.expectEqual(@as(u8, 255), color.premultiply(255, 255));
}

test "ZIP compression inflates channel planes" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 3, 1, 2, 8, 3);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 2);
    try appendZlibStored(&psd, &.{ 255, 0, 0, 255, 10, 30 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.composite, document.source);
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 255, 255, 30, 255, 0, 255 }, document.pixels.?);
}

test "ZIP prediction undoes byte deltas" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 1, 1, 2, 8, 1);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 3);
    // 100 then 120 as running differences.
    try appendZlibStored(&psd, &.{ 100, 20 });
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 100, 100, 100, 255, 120, 120, 120, 255 }, document.pixels.?);
}

test "ZIP prediction undoes 16-bit sample deltas" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 1, 1, 2, 16, 1);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 3);
    var payload = std.ArrayList(u8).empty;
    defer payload.deinit(std.testing.allocator);
    try appendInt(u16, &payload, 0x4000);
    try appendInt(u16, &payload, 0x0001);
    try appendZlibStored(&psd, payload.items);
    var document = try parser.parse(std.testing.allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 64, 64, 64, 255, 64, 64, 64, 255 }, document.pixels.?);
}

test "ZIP prediction undoes 32-bit plane deltas" {
    const allocator = std.testing.allocator;
    var planes = std.ArrayList(u8).empty;
    defer planes.deinit(allocator);
    var red_row = std.ArrayList(u8).empty;
    defer red_row.deinit(allocator);
    try appendFloat32(&red_row, 1.0);
    try appendFloat32(&red_row, 0.0);
    var green_row = std.ArrayList(u8).empty;
    defer green_row.deinit(allocator);
    try appendFloat32(&green_row, 0.0);
    try appendFloat32(&green_row, 1.0);
    const blue_row = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0 };
    const red_encoded = try encodePrediction32(allocator, red_row.items, 2);
    defer allocator.free(red_encoded);
    const green_encoded = try encodePrediction32(allocator, green_row.items, 2);
    defer allocator.free(green_encoded);
    const blue_encoded = try encodePrediction32(allocator, &blue_row, 2);
    defer allocator.free(blue_encoded);
    try planes.appendSlice(allocator, red_encoded);
    try planes.appendSlice(allocator, green_encoded);
    try planes.appendSlice(allocator, blue_encoded);

    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try header(&psd, 1, 3, 1, 2, 32, 3);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 3);
    try appendZlibStored(&psd, planes.items);
    var document = try parser.parse(allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255, 0, 255, 0, 255 }, document.pixels.?);
}

test "ZIP without prediction keeps 32-bit samples interleaved" {
    const allocator = std.testing.allocator;
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try header(&psd, 1, 3, 1, 1, 32, 3);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 2);
    var planes = std.ArrayList(u8).empty;
    defer planes.deinit(allocator);
    try appendFloat32(&planes, 1.0);
    try appendFloat32(&planes, 0.0);
    try appendFloat32(&planes, 0.0);
    try appendZlibStored(&psd, planes.items);
    var document = try parser.parse(allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, document.pixels.?);
}

test "32-bit prediction follows the documented byte-planar delta" {
    const allocator = std.testing.allocator;
    // One 32-bit row with two samples (1.0 then 0.0). The stored layout is the
    // four byte planes of the row, delta encoded against the previous byte of
    // the same row (TIFF Technical Note 3, as in GIMP's decode_32_bit_predictor):
    //   planes  3F 00 | 80 00 | 00 00 | 00 00
    //   deltas  3F C1 | 80 80 | 00 00 | 00 00
    // The bytes below are those hand-derived deltas, not output of the encoder
    // helper used by the round-trip tests above.
    var planes = [_]u8{ 0x3F, 0xC1, 0x80, 0x80, 0x00, 0x00, 0x00, 0x00 };
    try parser.undoPrediction(allocator, &planes, 2, 1, 1, 8, 32);
    try std.testing.expectEqualSlices(u8, &.{ 0x3F, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, &planes);
}

test "16-bit prediction adds big-endian sample deltas" {
    const allocator = std.testing.allocator;
    // 0x4001 followed by a delta of 0x0001, hand-written as big-endian bytes.
    var planes = [_]u8{ 0x40, 0x01, 0x00, 0x01 };
    try parser.undoPrediction(allocator, &planes, 2, 1, 1, 4, 16);
    try std.testing.expectEqualSlices(u8, &.{ 0x40, 0x01, 0x40, 0x02 }, &planes);
}

test "corrupt ZIP data and unknown compression fail closed" {
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(std.testing.allocator);
    try header(&psd, 1, 1, 1, 2, 8, 1);
    try finishSections(&psd, 1, &.{});
    try appendInt(u16, &psd, 2);
    try psd.appendSlice(std.testing.allocator, "not a zlib stream");
    try std.testing.expectError(error.CorruptZip, parser.parse(std.testing.allocator, psd.items));

    var short = std.ArrayList(u8).empty;
    defer short.deinit(std.testing.allocator);
    try header(&short, 1, 1, 1, 2, 8, 1);
    try finishSections(&short, 1, &.{});
    try appendInt(u16, &short, 3);
    try appendZlibStored(&short, &.{5});
    try std.testing.expectError(error.CorruptZip, parser.parse(std.testing.allocator, short.items));

    var unknown = std.ArrayList(u8).empty;
    defer unknown.deinit(std.testing.allocator);
    try header(&unknown, 1, 1, 1, 1, 8, 1);
    try finishSections(&unknown, 1, &.{});
    try appendInt(u16, &unknown, 4);
    try std.testing.expectError(error.UnsupportedCompression, parser.parse(std.testing.allocator, unknown.items));
}

/// 8x8 solid red JPEG, 287 bytes. It is stored as an escaped literal so the test
/// suite needs no binary fixture, stays ASCII, and cannot be mangled by line
/// ending normalisation.
const red_jpeg_fixture =
    "\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01" ++
    "\x00\x01\x00\x00\xff\xdb\x00C\x00\x10\x0b\x0c\x0e\x0c\x0a\x10" ++
    "\x0e\x0d\x0e\x12\x11\x10\x13\x18(\x1a\x18\x16\x16\x181#" ++
    "%\x1d(:3=<9387@H\x5cN@" ++
    "DWE78PmQW_bghg>M" ++
    "qypdx\x5cegc\xff\xdb\x00C\x01\x11\x12" ++
    "\x12\x18\x15\x18/\x1a\x1a/cB8Bcccc" ++
    "cccccccccccccccc" ++
    "cccccccccccccccc" ++
    "cccccccccccccc\xff\xc0" ++
    "\x00\x11\x08\x00\x08\x00\x08\x03\x01\x22\x00\x02\x11\x01\x03\x11" ++
    "\x01\xff\xc4\x00\x15\x00\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x05\xff\xc4\x00\x14\x10\x01\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xc4" ++
    "\x00\x15\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x05\x06\xff\xc4\x00\x14\x11\x01\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xda\x00\x0c\x03" ++
    "\x01\x00\x02\x11\x03\x11\x00?\x00\x8a\x00\xb5\xe3\xff\xd9";

extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, flags: u32) callconv(.winapi) i32;
extern "ole32" fn CoUninitialize() callconv(.winapi) void;
extern "shlwapi" fn SHCreateMemStream(data: [*]const u8, length: u32) callconv(.winapi) ?*abi.IStream;
extern "user32" fn GetParent(window: abi.HWND) callconv(.winapi) ?abi.HWND;
extern "user32" fn GetAncestor(window: abi.HWND, flags: u32) callconv(.winapi) ?abi.HWND;
extern "user32" fn GetWindow(window: abi.HWND, command: u32) callconv(.winapi) ?abi.HWND;
extern "user32" fn GetWindowRect(window: abi.HWND, rect: *abi.RECT) callconv(.winapi) i32;
extern "user32" fn MapWindowPoints(from: ?abi.HWND, to: ?abi.HWND, points: *abi.RECT, count: u32) callconv(.winapi) i32;
extern "user32" fn IsWindow(window: abi.HWND) callconv(.winapi) i32;
extern "user32" fn GetWindowDpiAwarenessContext(window: abi.HWND) callconv(.winapi) ?*anyopaque;
extern "user32" fn GetThreadDpiAwarenessContext() callconv(.winapi) ?*anyopaque;
extern "user32" fn SetThreadDpiAwarenessContext(context: *anyopaque) callconv(.winapi) ?*anyopaque;
extern "user32" fn AreDpiAwarenessContextsEqual(first: *anyopaque, second: *anyopaque) callconv(.winapi) i32;
extern "user32" fn SendMessageW(window: abi.HWND, message: u32, wparam: usize, lparam: isize) callconv(.winapi) isize;
extern "user32" fn ClientToScreen(window: abi.HWND, point: *MouseTestPoint) callconv(.winapi) i32;

const MouseTestPoint = extern struct { x: i32, y: i32 };

fn mouseMessagePosition(horizontal: i16, vertical: i16) isize {
    return @as(u32, @as(u16, @bitCast(horizontal))) | (@as(u32, @as(u16, @bitCast(vertical))) << 16);
}

fn createPreviewTestHost() !abi.HWND {
    const class_name = std.unicode.utf8ToUtf16LeStringLiteral("STATIC");
    return rendering.user32.CreateWindowExW(0, class_name, class_name, 0, 0, 0, 640, 480, null, null, null, null) orelse error.CreateHostFailed;
}

fn expectEmbeddedPreview(handler: *Handler, host: abi.HWND, rect: abi.RECT) !abi.HWND {
    const host_context = GetWindowDpiAwarenessContext(host) orelse return error.MissingHostDpiContext;
    const previous_context = SetThreadDpiAwarenessContext(host_context) orelse return error.SetDpiContextFailed;
    defer _ = SetThreadDpiAwarenessContext(previous_context);
    const child = handler.child_window orelse return error.MissingPreviewWindow;
    const style = rendering.user32.GetWindowLongPtrW(child, -16);
    try std.testing.expect(style & 0x40000000 != 0);
    try std.testing.expect(style & 0x80000000 == 0);
    try std.testing.expectEqual(host, GetParent(child));
    try std.testing.expectEqual(host, GetAncestor(child, 2));
    try std.testing.expectEqual(@as(?abi.HWND, null), GetWindow(child, 4));
    var bounds: abi.RECT = undefined;
    try std.testing.expect(GetWindowRect(child, &bounds) != 0);
    _ = MapWindowPoints(null, host, &bounds, 2);
    try std.testing.expectEqualDeep(rect, bounds);
    return child;
}

test "preview stays inside the host pane across DPI contexts resize and reparenting" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const initialized = CoInitializeEx(null, 0x2);
    defer if (initialized >= 0) CoUninitialize();

    const unaware_context: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
    const system_context: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
    const previous_context = SetThreadDpiAwarenessContext(unaware_context) orelse return error.SetDpiContextFailed;
    defer _ = SetThreadDpiAwarenessContext(previous_context);
    const host = try createPreviewTestHost();
    defer _ = rendering.user32.DestroyWindow(host);
    const replacement_host = try createPreviewTestHost();
    defer _ = rendering.user32.DestroyWindow(replacement_host);
    _ = SetThreadDpiAwarenessContext(system_context) orelse return error.SetDpiContextFailed;

    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try grayscaleDocument(&psd, &.{});
    const stream = SHCreateMemStream(psd.items.ptr, @intCast(psd.items.len)) orelse return error.CreateStreamFailed;
    defer _ = stream.vtable.Release(stream);
    const handler = try Handler.create(allocator);
    defer _ = handler.initialize.vtable.Release(&handler.initialize);
    try std.testing.expectEqual(abi.S_OK, handler.initialize.vtable.Initialize(&handler.initialize, stream, 0));

    const preview = &handler.preview;
    const rect = abi.RECT{ .left = 7, .top = 11, .right = 327, .bottom = 251 };
    try std.testing.expectEqual(abi.S_OK, preview.vtable.SetWindow(preview, host, &rect));
    try std.testing.expect(AreDpiAwarenessContextsEqual(GetThreadDpiAwarenessContext().?, system_context) != 0);
    _ = try expectEmbeddedPreview(handler, host, rect);
    try std.testing.expectEqual(abi.S_OK, preview.vtable.DoPreview(preview));
    try std.testing.expect(AreDpiAwarenessContextsEqual(GetThreadDpiAwarenessContext().?, system_context) != 0);
    const child = try expectEmbeddedPreview(handler, host, rect);
    try std.testing.expect(handler.document != null);

    const resized = abi.RECT{ .left = 13, .top = 17, .right = 213, .bottom = 197 };
    try std.testing.expectEqual(abi.S_OK, preview.vtable.SetRect(preview, &resized));
    try std.testing.expect(AreDpiAwarenessContextsEqual(GetThreadDpiAwarenessContext().?, system_context) != 0);
    try std.testing.expectEqual(child, try expectEmbeddedPreview(handler, host, resized));

    try std.testing.expectEqual(abi.S_OK, preview.vtable.SetWindow(preview, replacement_host, &resized));
    const replacement_child = try expectEmbeddedPreview(handler, replacement_host, resized);
    try std.testing.expectEqual(abi.S_OK, preview.vtable.Unload(preview));
    try std.testing.expectEqual(@as(?abi.HWND, null), handler.child_window);
    try std.testing.expectEqual(@as(i32, 0), IsWindow(replacement_child));
    try std.testing.expect(handler.document == null);
}

test "preview mouse messages preserve dragging distances and zoom from the fitted scale" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const host = try createPreviewTestHost();
    defer _ = rendering.user32.DestroyWindow(host);
    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try grayscaleDocument(&psd, &.{});
    const stream = SHCreateMemStream(psd.items.ptr, @intCast(psd.items.len)) orelse return error.CreateStreamFailed;
    defer _ = stream.vtable.Release(stream);
    const handler = try Handler.create(allocator);
    defer _ = handler.initialize.vtable.Release(&handler.initialize);
    try std.testing.expectEqual(abi.S_OK, handler.initialize.vtable.Initialize(&handler.initialize, stream, 0));
    const preview = &handler.preview;
    const rect = abi.RECT{ .left = 0, .top = 0, .right = 320, .bottom = 240 };
    try std.testing.expectEqual(abi.S_OK, preview.vtable.SetWindow(preview, host, &rect));
    try std.testing.expectEqual(abi.S_OK, preview.vtable.DoPreview(preview));
    const child = handler.child_window orelse return error.MissingPreviewWindow;

    const pixels = try allocator.alloc(u8, 1600 * 1200 * 4);
    @memset(pixels, 255);
    const document = &handler.document.?;
    if (document.pixels) |previous_pixels| allocator.free(previous_pixels);
    document.pixels = pixels;
    document.width = 1600;
    document.height = 1200;

    _ = SendMessageW(child, 0x0201, 1, mouseMessagePosition(100, 100));
    _ = SendMessageW(child, 0x0200, 1, mouseMessagePosition(120, 115));
    _ = SendMessageW(child, 0x0202, 0, mouseMessagePosition(120, 115));
    try std.testing.expectEqual(@as(i32, 20), handler.view.viewport.offset_x);
    try std.testing.expectEqual(@as(i32, 15), handler.view.viewport.offset_y);
    try std.testing.expect(!handler.view.dragging);

    _ = SendMessageW(child, 0x0201, 1, mouseMessagePosition(120, 115));
    _ = SendMessageW(child, 0x0200, 1, mouseMessagePosition(-10, -5));
    _ = SendMessageW(child, 0x0202, 0, mouseMessagePosition(-10, -5));
    try std.testing.expectEqual(@as(i32, -110), handler.view.viewport.offset_x);
    try std.testing.expectEqual(@as(i32, -105), handler.view.viewport.offset_y);

    handler.view = .{};
    var point = MouseTestPoint{ .x = 80, .y = 60 };
    try std.testing.expect(ClientToScreen(child, &point) != 0);
    const position = mouseMessagePosition(@intCast(point.x), @intCast(point.y));
    _ = SendMessageW(child, 0x020a, @as(usize, 120) << 16, position);
    try std.testing.expect(!handler.view.fit);
    try std.testing.expectApproxEqAbs(@as(f32, 0.24), handler.view.viewport.scale, 0.00001);
    try std.testing.expect(@abs(handler.view.viewport.offset_x - 16) <= 1);
    try std.testing.expect(@abs(handler.view.viewport.offset_y - 12) <= 1);

    _ = SendMessageW(child, 0x020a, @as(usize, @as(u16, @bitCast(@as(i16, -120)))) << 16, position);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), handler.view.viewport.scale, 0.00001);
    try std.testing.expect(@abs(handler.view.viewport.offset_x) <= 1);
    try std.testing.expect(@abs(handler.view.viewport.offset_y) <= 1);
}

// Exercises the real Windows Imaging Component path, so a wrong vtable slot or
// pixel format GUID fails the suite instead of only degrading thumbnails.
test "the imaging path decodes and downscales a real JPEG" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const initialized = CoInitializeEx(null, 0x2); // COINIT_APARTMENTTHREADED
    defer if (initialized >= 0) CoUninitialize();

    const full = try wic.decodeJpeg(allocator, red_jpeg_fixture);
    defer allocator.free(full.pixels);
    try std.testing.expectEqual(@as(u32, 8), full.width);
    try std.testing.expectEqual(@as(u32, 8), full.height);
    try std.testing.expect(!full.scaled);
    try std.testing.expectEqual(@as(usize, 8 * 8 * 4), full.pixels.len);
    const corner = full.pixels[0..4];
    try std.testing.expectEqual(@as(u8, 255), corner[3]); // opaque alpha
    try std.testing.expect(corner[2] > 200); // BGRA: red stays in byte 2
    try std.testing.expect(corner[0] < 40);
    try std.testing.expect(corner[1] < 40);

    const half = try wic.decodeJpegScaled(allocator, red_jpeg_fixture, 4);
    defer allocator.free(half.pixels);
    try std.testing.expectEqual(@as(u32, 4), half.width);
    try std.testing.expectEqual(@as(u32, 4), half.height);
    try std.testing.expectEqual(@as(usize, 4 * 4 * 4), half.pixels.len);
    try std.testing.expect(half.scaled);

    var source = try allocator.alloc(u8, 8 * 8 * 4);
    defer allocator.free(source);
    var index: usize = 0;
    while (index < 8 * 8) : (index += 1) {
        source[index * 4] = 0;
        source[index * 4 + 1] = 0;
        source[index * 4 + 2] = 255;
        source[index * 4 + 3] = 255;
    }
    const scaled = try wic.scaleBgra(allocator, source, 8, 8, 4, 4);
    defer allocator.free(scaled);
    try std.testing.expectEqual(@as(usize, 4 * 4 * 4), scaled.len);
    try std.testing.expectEqual(@as(u8, 255), scaled[3]);
    try std.testing.expect(scaled[2] > 200);
}

/// Appends a 2x2 grayscale document so the thumbnail entry point can be called
/// with a real parsed document. The caller keeps the buffer alive because
/// `Document` borrows the bytes it was parsed from.
fn grayscaleDocument(list: *std.ArrayList(u8), resources: []const u8) !void {
    try header(list, 1, 1, 2, 2, 8, 1);
    try finishSections(list, 1, resources);
    try appendInt(u16, list, 0);
    try list.appendSlice(std.testing.allocator, &.{ 0, 64, 128, 255 });
}

test "the thumbnail entry point renders the embedded JPEG" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const initialized = CoInitializeEx(null, 0x2);
    defer if (initialized >= 0) CoUninitialize();

    // Both thumbnail blocks share the 28-byte header; format 1 means JPEG.
    var payload = try jpegThumbnailPayload(red_jpeg_fixture);
    defer payload.deinit(allocator);
    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(allocator);
    try appendResource(&resources, 0x040C, payload.items);

    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try grayscaleDocument(&psd, resources.items);
    var document = try parser.parse(allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.embedded_jpeg, document.source);

    const bitmap = try rendering.createThumbnail(allocator, document, 256);
    defer _ = rendering.gdi32.DeleteObject(@ptrCast(bitmap));
    try std.testing.expect(@intFromPtr(bitmap) != 0);
}

test "a damaged embedded JPEG fails closed instead of guessing" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const allocator = std.testing.allocator;
    const initialized = CoInitializeEx(null, 0x2);
    defer if (initialized >= 0) CoUninitialize();

    var payload = try jpegThumbnailPayload("not a jpeg at all");
    defer payload.deinit(allocator);
    var resources = std.ArrayList(u8).empty;
    defer resources.deinit(allocator);
    try appendResource(&resources, 0x040C, payload.items);

    var psd = std.ArrayList(u8).empty;
    defer psd.deinit(allocator);
    try grayscaleDocument(&psd, resources.items);
    var document = try parser.parse(allocator, psd.items);
    defer document.deinit();
    try std.testing.expectEqual(parser.Source.embedded_jpeg, document.source);

    // The parser stops at the embedded preview, so there is no composite data to
    // fall back on and a damaged block has to surface as a failure.
    try std.testing.expectError(error.DecodeFailed, rendering.createThumbnail(allocator, document, 256));
}
