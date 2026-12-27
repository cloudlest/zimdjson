const std = @import("std");
const ondemand = @import("zimdjson").ondemand;
const parse_number_fxx = @import("parse_number_fxx").path;

fn testFrom(comptime set: []const u8) !void {
    // std.debug.print("START:   {s}\n", .{set});
    const path = parse_number_fxx ++ "/data/" ++ set ++ ".txt";
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var parser = ondemand.FullParser(.default).init;
    defer parser.deinit(allocator);
    const buf = try allocator.alloc(u8, 2048);
    defer allocator.free(buf);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var reader = file.reader(io, buf);
    var i: usize = 1;
    while (try reader.interface.takeDelimiter('\n')) |raw_line| : (i += 1) {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const expected = line[4 + 8 + 2 ..][0..16];
        var actual_buf: [16]u8 = undefined;
        const str = line[4 + 8 + 16 + 3 ..];
        var document = try parser.parseFromSlice(allocator, str);
        const float = document.asDouble() catch |err| switch (err) {
            error.NumberOutOfRange => std.math.inf(f64),
            error.InvalidNumberLiteral, error.IncorrectType => {
                // std.debug.print("ignoring invalid number {:0>6}: {s}\n", .{ i, str });
                continue;
            },
            else => return err,
        };
        const actual = try std.fmt.bufPrint(&actual_buf, "{X:0>16}", .{@as(u64, @bitCast(float))});
        std.testing.expectEqualStrings(expected, actual) catch {
            std.debug.print("FAIL: {} {s}\n", .{ i, str });
            @breakpoint();
        };
    }
    // std.debug.print("END:     {s}\n\n", .{set});
}

test "exhaustive-float16" {
    try testFrom("exhaustive-float16");
}

test "freetype-2-7" {
    try testFrom("freetype-2-7");
}

test "google-double-conversion" {
    try testFrom("google-double-conversion");
}

test "google-wuffs" {
    try testFrom("google-wuffs");
}

test "ibm-fpgen" {
    try testFrom("ibm-fpgen");
}

test "lemire-fast-double-parser" {
    try testFrom("lemire-fast-double-parser");
}

test "lemire-fast-float" {
    try testFrom("lemire-fast-float");
}

test "more-test-cases" {
    try testFrom("more-test-cases");
}

test "remyoudompheng-fptest-0" {
    try testFrom("remyoudompheng-fptest-0");
}

test "remyoudompheng-fptest-1" {
    try testFrom("remyoudompheng-fptest-1");
}

test "remyoudompheng-fptest-2" {
    try testFrom("remyoudompheng-fptest-2");
}

test "remyoudompheng-fptest-3" {
    try testFrom("remyoudompheng-fptest-3");
}

test "tencent-rapidjson" {
    try testFrom("tencent-rapidjson");
}

test "ulfjack-ryu" {
    try testFrom("ulfjack-ryu");
}
