const std = @import("std");
const parser = @import("../psd/parser.zig");
const config = @import("../config.zig");

/// Facts the preview overlay reports. Kept separate from `parser.Document` so
/// the text layout can be tested without decoding a PSD file.
pub const Info = struct {
    width: u32,
    height: u32,
    color_mode: u16,
    depth: u16,
};

pub fn infoFrom(document: parser.Document) Info {
    return .{
        .width = document.width,
        .height = document.height,
        .color_mode = document.color_mode,
        .depth = document.depth,
    };
}

/// Converts the preview scale into the integer percentage shown in the overlay.
pub fn zoomPercent(scale: f32) u32 {
    if (!(scale > 0.0)) return 0;
    const percent = scale * 100.0;
    if (percent >= 9999.0) return 9999;
    return @intFromFloat(percent + 0.5);
}

/// Scales a metric expressed at `config.reference_dpi` to the DPI reported by
/// `GetDeviceCaps(LOGPIXELSX)`. Never returns zero, so margins and font heights
/// stay drawable.
pub fn scaleMetric(value: i32, dpi: i32) i32 {
    if (dpi <= 0) return @max(1, value);
    const scaled = @divTrunc(value * dpi, @as(i32, @intCast(config.reference_dpi)));
    return @max(1, scaled);
}

/// Renders `label: value` rows separated by newlines into `buffer` and returns
/// the used slice. Fails when the text does not fit, which the caller treats as
/// "draw no overlay" instead of truncating.
pub fn format(buffer: []u8, info: Info, zoom_percent: u32) error{NoSpaceLeft}![]const u8 {
    var writer = std.Io.Writer.fixed(buffer);
    writer.print("Size: {d} x {d}\n", .{ info.width, info.height }) catch return error.NoSpaceLeft;
    writer.print("Mode: {s}\n", .{parser.colorModeName(info.color_mode)}) catch return error.NoSpaceLeft;
    writer.print("Depth: {d}-bit\n", .{info.depth}) catch return error.NoSpaceLeft;
    writer.print("Zoom: {d}%", .{zoom_percent}) catch return error.NoSpaceLeft;
    return writer.buffered();
}

test "overlay text reports size, mode, depth and zoom" {
    var buffer: [128]u8 = undefined;
    const info = Info{ .width = 4096, .height = 2048, .color_mode = 3, .depth = 16 };
    const text = try format(&buffer, info, 25);
    try std.testing.expectEqualStrings("Size: 4096 x 2048\nMode: RGB\nDepth: 16-bit\nZoom: 25%", text);

    const lab = try format(&buffer, .{ .width = 1, .height = 1, .color_mode = 9, .depth = 8 }, 100);
    try std.testing.expectEqualStrings("Size: 1 x 1\nMode: Lab\nDepth: 8-bit\nZoom: 100%", lab);

    const unknown = try format(&buffer, .{ .width = 8, .height = 8, .color_mode = 99, .depth = 32 }, 400);
    try std.testing.expectEqualStrings("Size: 8 x 8\nMode: Unknown\nDepth: 32-bit\nZoom: 400%", unknown);
}

test "overlay text fails instead of truncating" {
    var tiny: [16]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, format(&tiny, .{ .width = 1024, .height = 768, .color_mode = 3, .depth = 8 }, 100));
}

test "metrics scale with the window DPI" {
    try std.testing.expectEqual(@as(i32, 8), scaleMetric(8, 96));
    try std.testing.expectEqual(@as(i32, 12), scaleMetric(8, 144));
    try std.testing.expectEqual(@as(i32, 16), scaleMetric(8, 192));
    try std.testing.expectEqual(@as(i32, 21), scaleMetric(14, 144));
    // Unknown DPI keeps the reference metric instead of collapsing to zero.
    try std.testing.expectEqual(@as(i32, 8), scaleMetric(8, 0));
    try std.testing.expectEqual(@as(i32, 1), scaleMetric(1, 0));
}

test "zoom percentages round and clamp" {
    try std.testing.expectEqual(@as(u32, 100), zoomPercent(1.0));
    try std.testing.expectEqual(@as(u32, 25), zoomPercent(0.25));
    try std.testing.expectEqual(@as(u32, 13), zoomPercent(0.125));
    try std.testing.expectEqual(@as(u32, 120), zoomPercent(1.2));
    try std.testing.expectEqual(@as(u32, 9999), zoomPercent(500.0));
    try std.testing.expectEqual(@as(u32, 0), zoomPercent(0.0));
    try std.testing.expectEqual(@as(u32, 0), zoomPercent(-1.0));
}
