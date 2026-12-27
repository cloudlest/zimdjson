const std = @import("std");
const zimdjson = @import("zimdjson");
const Parser = zimdjson.ondemand.StreamParser(.default);

var depth: usize = 0;

fn printDepth(w: *std.Io.Writer) !void {
    try w.writeByte('\n');
    for (0..depth) |_| try w.writeAll("  ");
}

fn walk(w: *std.Io.Writer, v: Parser.Value) !void {
    const any = try v.asAny();
    switch (any) {
        .object => |c| {
            try w.writeByte('{');
            depth += 1;
            var size: usize = 0;
            var it = c.iterator();
            while (try it.next()) |field| : (size += 1) {
                try printDepth(w);
                try w.print("{s}: ", .{try field.key.getTemporal()});
                try walk(w, field.value);
            }
            depth -= 1;
            if (size != 0) try printDepth(w);
            try w.writeByte('}');
        },
        .array => |c| {
            try w.writeByte('[');
            depth += 1;
            var size: usize = 0;
            var it = c.iterator();
            while (try it.next()) |value| : (size += 1) {
                try printDepth(w);
                try walk(w, value);
            }
            depth -= 1;
            if (size != 0) try printDepth(w);
            try w.writeByte(']');
        },
        .string => |value| try w.print("\"{s}\"", .{try value.getTemporal()}),
        .number => |value| switch (value) {
            inline else => |n| try w.print("{}", .{n}),
        },
        .bool => |value| try w.print("{}", .{value}),
        .null => try w.writeAll("null"),
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len <= 1) return;

    var parser = Parser.init;
    defer parser.deinit(allocator);

    const file = try std.Io.Dir.cwd().openFile(io, args[1], .{});
    defer file.close(io);

    var read_buf: [4096]u8 = undefined;
    var file_reader = file.reader(io, &read_buf);

    var out_buf: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &out_buf);

    const json = try parser.parseFromReader(allocator, &file_reader.interface);
    try walk(&stdout_writer.interface, json.asValue());
    try stdout_writer.interface.flush();
}
