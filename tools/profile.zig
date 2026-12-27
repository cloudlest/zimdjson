const std = @import("std");
const zimdjson = @import("zimdjson");
const tracy = @import("tracy");
const Parser = zimdjson.ondemand.FullParser(.reader_only);

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len <= 1) return;

    var tracy_alloc = tracy.tracyAllocator(std.heap.c_allocator);
    const allocator = tracy_alloc.allocator();

    const path = args[1];

    var parser = Parser.init;
    defer parser.deinit(allocator);

    var read_buf: [4096]u8 = undefined;
    while (true) {
        var tracer = tracy.traceNamed(@src(), "parser");
        defer tracer.end();
        const file = try std.Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        var file_reader = file.reader(io, &read_buf);
        _ = try parser.parseFromReader(allocator, &file_reader.interface);
    }
}
