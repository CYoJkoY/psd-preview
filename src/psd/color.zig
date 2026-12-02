const std = @import("std");

pub fn premultiply(channel: u8, alpha: u8) u8 {
    return @intCast((@as(u16, channel) * alpha + 127) / 255);
}

pub fn sample8(data: []const u8, index: usize) u8 {
    return data[index];
}

pub fn sample16(data: []const u8, index: usize) u8 {
    const offset = index * 2;
    return data[offset];
}

pub fn sample32(data: []const u8, index: usize) u8 {
    const offset = index * 4;
    var bytes: [4]u8 = undefined;
    @memcpy(&bytes, data[offset .. offset + 4]);
    const value = @as(f32, @bitCast(std.mem.readInt(u32, &bytes, .big)));
    const clamped = std.math.clamp(value, 0.0, 1.0);
    return @intFromFloat(std.math.pow(f32, clamped, 1.0 / 2.2) * 255.0 + 0.5);
}

/// PSD 32-bit alpha is linear coverage, not sRGB-encoded color. Applying the
/// color gamma curve to it would make soft edges too opaque.
pub fn sample32Linear(data: []const u8, index: usize) u8 {
    const offset = index * 4;
    var bytes: [4]u8 = undefined;
    @memcpy(&bytes, data[offset .. offset + 4]);
    const value = @as(f32, @bitCast(std.mem.readInt(u32, &bytes, .big)));
    const clamped = std.math.clamp(value, 0.0, 1.0);
    return @intFromFloat(clamped * 255.0 + 0.5);
}

pub fn cmykToRgb(c: u8, m: u8, y: u8, k: u8) [3]u8 {
    return .{
        @intCast((@as(u16, c) * k + 127) / 255),
        @intCast((@as(u16, m) * k + 127) / 255),
        @intCast((@as(u16, y) * k + 127) / 255),
    };
}

/// Inverse of the CIE Lab lightness function, with the usual 216/24389 knee.
fn labInverse(value: f32) f32 {
    const cube = value * value * value;
    if (cube > 216.0 / 24389.0) return cube;
    return (116.0 * value - 16.0) / (24389.0 / 27.0);
}

fn encodeSrgbLinear(value: f32) u8 {
    const clamped = std.math.clamp(value, 0.0, 1.0);
    const encoded = if (clamped <= 0.0031308)
        12.92 * clamped
    else
        1.055 * std.math.pow(f32, clamped, 1.0 / 2.4) - 0.055;
    return @intFromFloat(std.math.clamp(encoded, 0.0, 1.0) * 255.0 + 0.5);
}

/// Converts one PSD Lab pixel to sRGB. Photoshop stores L* 0..100 scaled to
/// 0..255 and the a/b axes as signed bytes biased by 128, so 16-bit files can
/// reuse this through the raw high byte of each sample. The colorimetry is the
/// standard D50 Lab path: Lab -> XYZ -> linear sRGB -> sRGB transfer curve.
pub fn labToRgb(l: u8, a: u8, b: u8) [3]u8 {
    const lightness = @as(f32, @floatFromInt(l)) * (100.0 / 255.0);
    const a_star = @as(f32, @floatFromInt(a)) - 128.0;
    const b_star = @as(f32, @floatFromInt(b)) - 128.0;
    const fy = (lightness + 16.0) / 116.0;
    const fx = fy + a_star / 500.0;
    const fz = fy - b_star / 200.0;
    // D50 reference white, so the matrix below is already chromatically adapted.
    const x = 0.9642 * labInverse(fx);
    const y = labInverse(fy);
    const z = 0.8249 * labInverse(fz);
    return .{
        encodeSrgbLinear(3.1338561 * x - 1.6168667 * y - 0.4906146 * z),
        encodeSrgbLinear(-0.9787684 * x + 1.9161415 * y + 0.0334540 * z),
        encodeSrgbLinear(0.0719453 * x - 0.2289914 * y + 1.4052427 * z),
    };
}

test "lab helpers match the D50 reference points" {
    try std.testing.expectEqual([3]u8{ 255, 255, 255 }, labToRgb(255, 128, 128));
    try std.testing.expectEqual([3]u8{ 0, 0, 0 }, labToRgb(0, 128, 128));
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, labToRgb(138, 209, 198));
    const gray = labToRgb(137, 128, 128);
    try std.testing.expectApproxEqAbs(@as(f32, 128.0), @as(f32, @floatFromInt(gray[0])), 1.0);
    try std.testing.expectEqual(gray[0], gray[1]);
    try std.testing.expectEqual(gray[0], gray[2]);
}

test "color helpers use PSD conventions" {
    try std.testing.expectEqual(@as(u8, 128), premultiply(255, 128));
    try std.testing.expectEqual([3]u8{ 0, 128, 255 }, cmykToRgb(0, 128, 255, 255));
    var linear_alpha: [4]u8 = undefined;
    std.mem.writeInt(u32, &linear_alpha, @bitCast(@as(f32, 0.5)), .big);
    try std.testing.expectEqual(@as(u8, 128), sample32Linear(&linear_alpha, 0));
}
