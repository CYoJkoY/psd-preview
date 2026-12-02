const std = @import("std");
const color = @import("color.zig");
const packbits = @import("packbits.zig");
const config = @import("../config.zig");

pub const color_helpers = color;
pub const packbits_helpers = packbits;

pub const Error = error{
    OutOfMemory,
    InvalidSignature,
    InvalidVersion,
    InvalidDimensions,
    UnsupportedColorMode,
    UnsupportedDepth,
    InvalidChannelCount,
    UnsupportedCompression,
    Truncated,
    CorruptResource,
    CorruptPackBits,
    CorruptZip,
    SizeOverflow,
    DecodeBudgetExceeded,
};

pub const Source = enum { embedded_jpeg, embedded_raw, composite };

/// Short English name for a PSD color mode, used by the preview info overlay.
pub fn colorModeName(mode: u16) []const u8 {
    return switch (mode) {
        0 => "Bitmap",
        1 => "Grayscale",
        2 => "Indexed",
        3 => "RGB",
        4 => "CMYK",
        7 => "Multichannel",
        8 => "Duotone",
        9 => "Lab",
        else => "Unknown",
    };
}

/// Legacy Photoshop 5 `0x0409` thumbnail: uncompressed BGR rows. The row stride
/// is padded, and a 32-bit row keeps an unused fourth byte, so the alpha byte is
/// synthesized rather than read.
pub const RawThumbnail = struct {
    width: u32,
    height: u32,
    stride: u32,
    bytes_per_pixel: u16,
    data: []const u8,
};

pub const Document = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    channels: u16,
    depth: u16,
    color_mode: u16,
    source: Source,
    jpeg: ?[]const u8 = null,
    raw_thumbnail: ?RawThumbnail = null,
    pixels: ?[]u8 = null,

    pub fn deinit(self: *Document) void {
        if (self.pixels) |pixels| self.allocator.free(pixels);
        self.* = undefined;
    }
};

const Reader = struct {
    data: []const u8,
    offset: usize = 0,

    fn remaining(self: *const Reader) usize {
        return self.data.len - self.offset;
    }

    fn take(self: *Reader, count: usize) Error![]const u8 {
        if (count > self.remaining()) return error.Truncated;
        const result = self.data[self.offset .. self.offset + count];
        self.offset += count;
        return result;
    }

    fn readU16(self: *Reader) Error!u16 {
        var bytes: [2]u8 = undefined;
        @memcpy(&bytes, try self.take(2));
        return std.mem.readInt(u16, &bytes, .big);
    }

    fn readU32(self: *Reader) Error!u32 {
        var bytes: [4]u8 = undefined;
        @memcpy(&bytes, try self.take(4));
        return std.mem.readInt(u32, &bytes, .big);
    }

    fn readU64(self: *Reader) Error!u64 {
        var bytes: [8]u8 = undefined;
        @memcpy(&bytes, try self.take(8));
        return std.mem.readInt(u64, &bytes, .big);
    }

    fn skip(self: *Reader, count: usize) Error!void {
        _ = try self.take(count);
    }
};

pub fn parse(allocator: std.mem.Allocator, data: []const u8) Error!Document {
    var reader = Reader{ .data = data };
    if (!std.mem.eql(u8, try reader.take(4), "8BPS")) return error.InvalidSignature;
    const version = try reader.readU16();
    if (version != 1 and version != 2) return error.InvalidVersion;
    try reader.skip(6);
    const channels = try reader.readU16();
    const height = try reader.readU32();
    const width = try reader.readU32();
    const depth = try reader.readU16();
    const mode = try reader.readU16();
    if (width == 0 or height == 0 or width > config.max_image_dimension or height > config.max_image_dimension or channels == 0 or channels > 56) return error.InvalidDimensions;
    if (depth != 1 and depth != 8 and depth != 16 and depth != 32) return error.UnsupportedDepth;
    const minimum_channels: u16 = switch (mode) {
        0, 1, 2 => 1,
        3 => 3,
        4 => 4,
        // Duotone and multichannel documents keep a single gray composite, and
        // Lab needs its three axes. Photoshop's duotone curves and multichannel
        // spot inks live in resources this renderer does not composite.
        7, 8 => 1,
        9 => 3,
        else => return error.UnsupportedColorMode,
    };
    if (channels < minimum_channels) return error.InvalidChannelCount;
    // 32-bit Lab stores its axes as floats whose normalization is not part of
    // any published layout, so guessing would render wrong colors.
    if (mode == 9 and depth == 32) return error.UnsupportedColorMode;

    const color_data_length = try reader.readU32();
    const color_data = try reader.take(@intCast(color_data_length));
    var palette: ?[]const u8 = null;
    if (mode == 2) {
        if (color_data.len < 768) return error.Truncated;
        palette = color_data[0..768];
    }

    const resource_length = try reader.readU32();
    const resources = try reader.take(@intCast(resource_length));
    var found: Resources = .{};
    scanResources(resources, &found) catch return error.CorruptResource;
    if (found.jpeg) |jpeg| {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .channels = channels,
            .depth = depth,
            .color_mode = mode,
            .source = .embedded_jpeg,
            .jpeg = jpeg,
        };
    }
    // The uncompressed block is only a fallback: the JPEG block carries more
    // detail when a file happens to ship both.
    if (found.raw_thumbnail) |raw| {
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .channels = channels,
            .depth = depth,
            .color_mode = mode,
            .source = .embedded_raw,
            .raw_thumbnail = raw,
        };
    }

    const layer_length = if (version == 1)
        @as(usize, @intCast(try reader.readU32()))
    else
        std.math.cast(usize, try reader.readU64()) orelse return error.SizeOverflow;
    try reader.skip(layer_length);
    const compression = try reader.readU16();
    if (compression > 3) return error.UnsupportedCompression;
    const pixels = try decodeComposite(allocator, &reader, width, height, channels, depth, mode, palette, compression, version);
    return .{
        .allocator = allocator,
        .width = width,
        .height = height,
        .channels = channels,
        .depth = depth,
        .color_mode = mode,
        .source = .composite,
        .pixels = pixels,
    };
}

const Resources = struct {
    jpeg: ?[]const u8 = null,
    raw_thumbnail: ?RawThumbnail = null,
};

fn scanResources(data: []const u8, found: *Resources) !void {
    var reader = Reader{ .data = data };
    while (reader.remaining() != 0) {
        if (reader.remaining() < 12 or !std.mem.eql(u8, try reader.take(4), "8BIM")) return error.CorruptResource;
        const id = try reader.readU16();
        const name_length = @as(usize, (try reader.take(1))[0]);
        try reader.skip(name_length);
        if (((name_length + 1) & 1) != 0) try reader.skip(1);
        const size = @as(usize, @intCast(try reader.readU32()));
        const payload = try reader.take(size);
        if ((size & 1) != 0) try reader.skip(1);
        if (id == 0x040c and payload.len >= 28) {
            const format = readBigU32(payload[0..4]);
            const compressed_size = @as(usize, @intCast(readBigU32(payload[20..24])));
            if (format == 1 and compressed_size <= payload.len - 28 and compressed_size != 0) {
                found.jpeg = payload[28 .. 28 + compressed_size];
            }
        }
        if (id == 0x0409 and found.raw_thumbnail == null) {
            found.raw_thumbnail = try readRawThumbnail(payload);
        }
    }
}

fn readRawThumbnail(payload: []const u8) Error!?RawThumbnail {
    if (payload.len < 28) return null;
    // Format 1 is the JPEG layout shared with 0x040C; only raw BGR is handled.
    if (readBigU32(payload[0..4]) != 0) return null;
    const width = readBigU32(payload[4..8]);
    const height = readBigU32(payload[8..12]);
    const stride = readBigU32(payload[12..16]);
    const bytes_per_pixel = readBigU16(payload[24..26]);
    if (width == 0 or height == 0) return error.CorruptResource;
    if (width > config.max_image_dimension or height > config.max_image_dimension) return error.CorruptResource;
    if (bytes_per_pixel != 24 and bytes_per_pixel != 32) return error.CorruptResource;
    const minimum_stride = std.math.mul(u32, width, bytes_per_pixel / 8) catch return error.CorruptResource;
    if (stride < minimum_stride) return error.CorruptResource;
    const needed = std.math.mul(usize, stride, height) catch return error.CorruptResource;
    if (needed > payload.len - 28) return error.CorruptResource;
    return .{
        .width = width,
        .height = height,
        .stride = stride,
        .bytes_per_pixel = bytes_per_pixel,
        .data = payload[28 .. 28 + needed],
    };
}

fn readBigU16(bytes: []const u8) u16 {
    var fixed: [2]u8 = undefined;
    @memcpy(&fixed, bytes[0..2]);
    return std.mem.readInt(u16, &fixed, .big);
}

fn readBigU32(bytes: []const u8) u32 {
    var fixed: [4]u8 = undefined;
    @memcpy(&fixed, bytes[0..4]);
    return std.mem.readInt(u32, &fixed, .big);
}

fn mapSizeError(err: anyerror) Error {
    return switch (err) {
        error.SizeOverflow => error.SizeOverflow,
        error.DecodeBudgetExceeded => error.DecodeBudgetExceeded,
        else => error.SizeOverflow,
    };
}

fn decodeComposite(
    allocator: std.mem.Allocator,
    reader: *Reader,
    width: u32,
    height: u32,
    channels: u16,
    depth: u16,
    mode: u16,
    palette: ?[]const u8,
    compression: u16,
    version: u16,
) Error![]u8 {
    const width_usize: usize = @intCast(width);
    const height_usize: usize = @intCast(height);
    const plane_samples = std.math.mul(usize, width_usize, height_usize) catch return error.SizeOverflow;
    if (plane_samples > config.max_working_bytes) return error.DecodeBudgetExceeded;
    const channel_count: usize = @intCast(channels);
    const row_bytes = if (depth == 1) (width_usize + 7) / 8 else std.math.mul(usize, width_usize, depth / 8) catch return error.SizeOverflow;
    const plane_bytes = std.math.mul(usize, row_bytes, height_usize) catch return error.SizeOverflow;
    const all_plane_bytes = std.math.mul(usize, plane_bytes, channel_count) catch return error.SizeOverflow;
    if (all_plane_bytes > config.max_working_bytes) return error.DecodeBudgetExceeded;
    var planes = try allocator.alloc(u8, all_plane_bytes);
    defer allocator.free(planes);
    @memset(planes, 0);
    switch (compression) {
        0 => {
            const raw = try reader.take(all_plane_bytes);
            @memcpy(planes, raw);
        },
        1 => {
            const row_count = std.math.mul(usize, height_usize, channel_count) catch return error.SizeOverflow;
            const row_entry_bytes: usize = if (version == 1) 2 else 4;
            const table_bytes = std.math.mul(usize, row_count, row_entry_bytes) catch return error.SizeOverflow;
            const table = try reader.take(table_bytes);
            var table_reader = Reader{ .data = table };
            var channel: usize = 0;
            while (channel < channel_count) : (channel += 1) {
                var row: usize = 0;
                while (row < height_usize) : (row += 1) {
                    const encoded_size = if (version == 1) @as(usize, try table_reader.readU16()) else @as(usize, @intCast(try table_reader.readU32()));
                    const encoded = try reader.take(encoded_size);
                    const start = channel * plane_bytes + row * row_bytes;
                    packbits.decodeRow(encoded, planes[start .. start + row_bytes]) catch return error.CorruptPackBits;
                }
            }
        },
        // The whole composite section is exactly one zlib stream, and it
        // expands to every channel plane laid out one row after another.
        2, 3 => {
            const compressed = try reader.take(reader.remaining());
            try inflateZlib(allocator, compressed, planes);
            if (compression == 3) {
                try undoPrediction(allocator, planes, width_usize, height_usize, channel_count, row_bytes, depth);
            }
        },
        else => return error.UnsupportedCompression,
    }
    const result_size = std.math.mul(usize, plane_samples, 4) catch return error.SizeOverflow;
    const working_bytes = std.math.add(usize, all_plane_bytes, result_size) catch return error.SizeOverflow;
    if (working_bytes > config.max_working_bytes) return error.DecodeBudgetExceeded;
    var result = try allocator.alloc(u8, result_size);
    errdefer allocator.free(result);
    var pixel: usize = 0;
    while (pixel < plane_samples) : (pixel += 1) {
        const red_raw = readSample(planes, 0, pixel, depth, plane_bytes);
        var red = red_raw;
        var green = red_raw;
        var blue = red_raw;
        var alpha: u8 = 255;
        if (mode == 2) {
            const lut = palette orelse return error.Truncated;
            const palette_index: usize = red_raw;
            red = lut[palette_index];
            green = lut[256 + palette_index];
            blue = lut[512 + palette_index];
        } else if (mode == 4 and channel_count >= 4) {
            const rgb = color.cmykToRgb(
                readSample(planes, 0, pixel, depth, plane_bytes),
                readSample(planes, 1, pixel, depth, plane_bytes),
                readSample(planes, 2, pixel, depth, plane_bytes),
                readSample(planes, 3, pixel, depth, plane_bytes),
            );
            red = rgb[0];
            green = rgb[1];
            blue = rgb[2];
        } else if (mode == 9 and channel_count >= 3) {
            const values = color.labToRgb(
                readSample(planes, 0, pixel, depth, plane_bytes),
                readSample(planes, 1, pixel, depth, plane_bytes),
                readSample(planes, 2, pixel, depth, plane_bytes),
            );
            red = values[0];
            green = values[1];
            blue = values[2];
        } else if (mode == 3 and channel_count >= 3) {
            red = readSample(planes, 0, pixel, depth, plane_bytes);
            green = readSample(planes, 1, pixel, depth, plane_bytes);
            blue = readSample(planes, 2, pixel, depth, plane_bytes);
        } else if (mode == 1 or mode == 7 or mode == 8) {
            red = readSample(planes, 0, pixel, depth, plane_bytes);
            green = red;
            blue = red;
        }
        if ((mode == 3 and channel_count >= 4) or (mode == 1 and channel_count >= 2) or (mode == 4 and channel_count >= 5)) {
            alpha = readSampleLinear(planes, if (mode == 1) 1 else if (mode == 3) 3 else 4, pixel, depth, plane_bytes);
        }
        const offset = pixel * 4;
        result[offset] = color.premultiply(blue, alpha);
        result[offset + 1] = color.premultiply(green, alpha);
        result[offset + 2] = color.premultiply(red, alpha);
        result[offset + 3] = alpha;
    }
    return result;
}

/// Inflates one zlib stream into `output` and requires it to expand to exactly
/// `output.len` bytes. Photoshop occasionally writes a zeroed Adler-32 trailer;
/// when the checksum is the only failure, the raw deflate body after the 2-byte
/// zlib header is retried without the trailer.
fn inflateZlib(allocator: std.mem.Allocator, compressed: []const u8, output: []u8) Error!void {
    inflateWith(allocator, compressed, .zlib, output) catch |err| {
        if (err != error.CorruptZip or compressed.len <= 2) return err;
        return inflateWith(allocator, compressed[2..], .raw, output);
    };
}

fn inflateWith(allocator: std.mem.Allocator, compressed: []const u8, container: std.compress.flate.Container, output: []u8) Error!void {
    const flate = std.compress.flate;
    const window = allocator.alloc(u8, flate.max_window_len) catch return error.OutOfMemory;
    defer allocator.free(window);
    var input = std.Io.Reader.fixed(compressed);
    var decompress = flate.Decompress.init(&input, container, window);
    const source = &decompress.reader;
    source.readSliceAll(output) catch return error.CorruptZip;
    // Reading past the expected size also drains the stream, which is where the
    // container checksum is verified and where trailing data is detected.
    var trailing: [1]u8 = undefined;
    const extra = source.readSliceShort(&trailing) catch return error.CorruptZip;
    if (extra != 0) return error.CorruptZip;
}

/// Undoes the ZIP-with-prediction filter. Every channel row is stored as the
/// running difference to its left neighbour: byte-wise for 1/8-bit rows,
/// 16-bit big-endian samples for 16-bit rows, and a byte-plane layout for
/// 32-bit rows where the four byte lanes of a row are stored one after another.
pub fn undoPrediction(
    allocator: std.mem.Allocator,
    planes: []u8,
    width: usize,
    height: usize,
    channels: usize,
    row_bytes: usize,
    depth: u16,
) Error!void {
    const row_count = std.math.mul(usize, height, channels) catch return error.SizeOverflow;
    if (depth == 16) {
        var row_index: usize = 0;
        while (row_index < row_count) : (row_index += 1) {
            const row = planes[row_index * row_bytes ..][0..row_bytes];
            var previous = std.mem.readInt(u16, row[0..2], .big);
            var sample: usize = 1;
            while (sample < width) : (sample += 1) {
                const offset = sample * 2;
                const value = std.mem.readInt(u16, row[offset..][0..2], .big) +% previous;
                previous = value;
                std.mem.writeInt(u16, row[offset..][0..2], value, .big);
            }
        }
        return;
    }
    if (depth == 32) {
        const scratch = allocator.alloc(u8, row_bytes) catch return error.OutOfMemory;
        defer allocator.free(scratch);
        var row_index: usize = 0;
        while (row_index < row_count) : (row_index += 1) {
            const row = planes[row_index * row_bytes ..][0..row_bytes];
            var index: usize = 1;
            while (index < row.len) : (index += 1) row[index] +%= row[index - 1];
            @memcpy(scratch, row);
            var column: usize = 0;
            while (column < width) : (column += 1) {
                const offset = column * 4;
                row[offset] = scratch[column];
                row[offset + 1] = scratch[width + column];
                row[offset + 2] = scratch[2 * width + column];
                row[offset + 3] = scratch[3 * width + column];
            }
        }
        return;
    }
    var row_index: usize = 0;
    while (row_index < row_count) : (row_index += 1) {
        const row = planes[row_index * row_bytes ..][0..row_bytes];
        var index: usize = 1;
        while (index < row.len) : (index += 1) row[index] +%= row[index - 1];
    }
}

fn readSample(planes: []const u8, channel: usize, index: usize, depth: u16, plane_bytes: usize) u8 {
    const plane = planes[channel * plane_bytes .. (channel + 1) * plane_bytes];
    if (depth == 1) {
        return if ((plane[index / 8] & (@as(u8, 0x80) >> @intCast(index & 7))) != 0) 255 else 0;
    }
    if (depth == 8) return color.sample8(plane, index);
    if (depth == 16) return color.sample16(plane, index);
    return color.sample32(plane, index);
}

fn readSampleLinear(planes: []const u8, channel: usize, index: usize, depth: u16, plane_bytes: usize) u8 {
    if (depth != 32) return readSample(planes, channel, index, depth, plane_bytes);
    const plane = planes[channel * plane_bytes .. (channel + 1) * plane_bytes];
    return color.sample32Linear(plane, index);
}
