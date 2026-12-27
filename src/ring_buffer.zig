const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const posix = std.posix;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const native_os = builtin.os.tag;
const w = std.os.windows;

pub const default_chunk_length = 1024 * 64;
const min_chunk_length = if (native_os == .windows) 1024 * 64 else std.heap.page_size_min;

pub const Error =
    std.posix.MemFdCreateError ||
    TruncateError ||
    std.posix.MMapError ||
    error{ PathAlreadyExists, NameTooLong, Unexpected };

const TruncateError = error{
    FileTooBig,
    InputOutput,
    PermissionDenied,
    FileBusy,
    NonResizable,
    Unexpected,
};

fn ftruncate(fd: posix.fd_t, length: usize) TruncateError!void {
    const ftruncate_sym = if (posix.lfs64_abi) posix.system.ftruncate64 else posix.system.ftruncate;
    while (true) {
        switch (posix.errno(ftruncate_sym(fd, @intCast(length)))) {
            .SUCCESS => return,
            .INTR => continue,
            .FBIG => return error.FileTooBig,
            .IO => return error.InputOutput,
            .PERM => return error.PermissionDenied,
            .TXTBSY => return error.FileBusy,
            .INVAL => return error.NonResizable,
            else => |err| return posix.unexpectedErrno(err),
        }
    }
}

fn closeFd(fd: posix.fd_t) void {
    std.Io.Threaded.closeFd(fd);
}

pub fn RingBuffer(comptime T: type, comptime length: usize) type {
    const byte_len = @sizeOf(T) * length;
    assert(byte_len >= min_chunk_length and std.math.isPowerOfTwo(byte_len));
    assert(if (native_os == .macos) byte_len <= 1024 * 1024 * 4 else true);

    return struct {
        const Self = @This();
        pub const capacity = length;

        base: Buffer,

        const Buffer = struct {
            buffer: [*]align(std.heap.page_size_min) u8,
            handle: if (native_os == .windows) w.HANDLE else posix.fd_t,

            pub fn init() Error!Buffer {
                switch (native_os) {
                    .windows => {
                        if (!(builtin.os.isAtLeast(native_os, .win10) orelse false))
                            @compileError("Streaming capabilities are supported on Windows 10 and later");

                        // from https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/nf-memoryapi-virtualalloc2#examples
                        const MEM_RESERVE: w.ULONG = 0x02000;
                        const MEM_RESERVE_PLACEHOLDER: w.ULONG = 0x40000;
                        const MEM_REPLACE_PLACEHOLDER: w.ULONG = 0x04000;
                        const MEM_PRESERVE_PLACEHOLDER: w.ULONG = 0x00002;
                        const MEM_RELEASE: w.ULONG = 0x08000;
                        const PAGE_NOACCESS: w.ULONG = @bitCast(w.PAGE{ .NOACCESS = true });
                        const PAGE_READWRITE: w.ULONG = @bitCast(w.PAGE{ .READWRITE = true });

                        const buffer: [*]align(std.heap.page_size_min) u8 = @alignCast(@ptrCast(VirtualAlloc2(
                            null,
                            null,
                            byte_len * 2,
                            MEM_RESERVE | MEM_RESERVE_PLACEHOLDER,
                            PAGE_NOACCESS,
                            null,
                            0,
                        ) orelse return w.unexpectedError(w.GetLastError())));

                        var free_buffer = true;
                        defer if (free_buffer) {
                            _ = VirtualFree(buffer, 0, MEM_RELEASE);
                        };

                        _ = VirtualFree(buffer, byte_len, MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER);

                        var free_mirror = true;
                        defer if (free_mirror) {
                            _ = VirtualFree(buffer + byte_len, 0, MEM_RELEASE);
                        };

                        const handle = CreateFileMappingW(
                            w.INVALID_HANDLE_VALUE,
                            null,
                            PAGE_READWRITE,
                            0,
                            byte_len,
                            null,
                        ) orelse return w.unexpectedError(w.GetLastError());
                        errdefer w.CloseHandle(handle);

                        const mirror1 = MapViewOfFile3(
                            handle,
                            null,
                            buffer,
                            0,
                            byte_len,
                            MEM_REPLACE_PLACEHOLDER,
                            PAGE_READWRITE,
                            null,
                            0,
                        ) orelse return w.unexpectedError(w.GetLastError());
                        errdefer assert(UnmapViewOfFileEx(mirror1, 0) != .FALSE);
                        free_buffer = false;

                        const mirror2 = MapViewOfFile3(
                            handle,
                            null,
                            buffer + byte_len,
                            0,
                            byte_len,
                            MEM_REPLACE_PLACEHOLDER,
                            PAGE_READWRITE,
                            null,
                            0,
                        ) orelse return w.unexpectedError(w.GetLastError());
                        errdefer assert(UnmapViewOfFileEx(mirror2, 0) != .FALSE);
                        free_mirror = false;

                        return .{ .buffer = buffer, .handle = handle };
                    },
                    .macos => {
                        // taken from https://github.com/marler8997/zigx/blob/master/src/DoubleBuffer.zig

                        const pshmnamlen = 31;
                        const shm_prefix = "zimdrb_"; // 7
                        const base64_len = pshmnamlen - shm_prefix.len; // 24
                        const encoder: std.base64.Base64Encoder = comptime .init(std.base64.url_safe_alphabet_chars, '=');
                        var encoded_buffer: [pshmnamlen + 1]u8 = undefined;
                        @memcpy(encoded_buffer[0..shm_prefix.len], shm_prefix);
                        var rand_bytes: [18]u8 = undefined; // 18 is the required bytes for 24 base64 encoded bytes
                        std.c.arc4random_buf(&rand_bytes, rand_bytes.len);
                        const encoded = encoder.encode(encoded_buffer[shm_prefix.len..], &rand_bytes);
                        assert(encoded.len == base64_len);
                        encoded_buffer[pshmnamlen] = 0;
                        const name: [*:0]const u8 = @ptrCast(encoded_buffer[0 .. shm_prefix.len + encoded.len]);

                        const handle = std.c.shm_open(
                            name,
                            @bitCast(std.posix.O{
                                .ACCMODE = .RDWR,
                                .CREAT = true,
                                .EXCL = true,
                            }),
                            @as(std.c.mode_t, std.posix.S.IRUSR | std.posix.S.IWUSR),
                        );
                        if (handle == -1) switch (@as(std.posix.E, @enumFromInt(std.c._errno().*))) {
                            .EXIST => return error.PathAlreadyExists,
                            .NAMETOOLONG => return error.NameTooLong,
                            else => |err| return std.posix.unexpectedErrno(err),
                        };
                        errdefer closeFd(handle);

                        try ftruncate(handle, byte_len);

                        const buffer = try posix.mmap(
                            null,
                            byte_len * 2,
                            .{ .READ = true, .WRITE = true },
                            .{
                                .TYPE = .PRIVATE,
                                .ANONYMOUS = true,
                            },
                            -1,
                            0,
                        );
                        errdefer posix.munmap(buffer);

                        _ = try posix.mmap(
                            @alignCast(buffer.ptr),
                            byte_len,
                            .{ .READ = true, .WRITE = true },
                            .{
                                .TYPE = .SHARED,
                                .FIXED = true,
                            },
                            handle,
                            0,
                        );

                        _ = try posix.mmap(
                            @alignCast(buffer.ptr + byte_len),
                            byte_len,
                            .{ .READ = true, .WRITE = true },
                            .{
                                .TYPE = .SHARED,
                                .FIXED = true,
                            },
                            handle,
                            0,
                        );

                        return .{ .buffer = buffer.ptr, .handle = handle };
                    },
                    else => {
                        const handle = try posix.memfd_create("zimdjson_ringbuffer", posix.FD_CLOEXEC);
                        errdefer closeFd(handle);
                        try ftruncate(handle, byte_len);

                        const buffer = try posix.mmap(
                            null,
                            byte_len * 2,
                            .{ .READ = true, .WRITE = true },
                            .{
                                .TYPE = .PRIVATE,
                                .ANONYMOUS = true,
                            },
                            -1,
                            0,
                        );
                        errdefer posix.munmap(buffer);

                        _ = try posix.mmap(
                            @alignCast(buffer.ptr),
                            byte_len,
                            .{ .READ = true, .WRITE = true },
                            .{
                                .TYPE = .SHARED,
                                .FIXED = true,
                            },
                            handle,
                            0,
                        );

                        _ = try posix.mmap(
                            @alignCast(buffer.ptr + byte_len),
                            byte_len,
                            .{ .READ = true, .WRITE = true },
                            .{
                                .TYPE = .SHARED,
                                .FIXED = true,
                            },
                            handle,
                            0,
                        );

                        return .{ .buffer = buffer.ptr, .handle = handle };
                    },
                }
            }
            pub fn deinit(self: Buffer) void {
                switch (native_os) {
                    .windows => {
                        assert(UnmapViewOfFile(self.buffer) != .FALSE);
                        assert(UnmapViewOfFile(self.buffer + byte_len) != .FALSE);
                        w.CloseHandle(self.handle);
                    },
                    else => {
                        posix.munmap(self.buffer[0 .. byte_len * 2]);
                        closeFd(self.handle);
                    },
                }
            }
        };

        pub fn init() Error!Self {
            return .{
                .base = try .init(),
            };
        }

        pub fn deinit(self: Self) void {
            self.base.deinit();
        }

        pub inline fn ptr(self: Self) [*]T {
            return @ptrCast(self.base.buffer);
        }

        pub inline fn mask(_: Self, n: usize) usize {
            return n & (length - 1);
        }
    };
}

extern "kernel32" fn VirtualFree(lpAddress: w.LPVOID, dwSize: w.SIZE_T, dwFreeType: w.DWORD) callconv(.winapi) w.BOOL;
extern "api-ms-win-core-memory-l1-1-6" fn VirtualAlloc2(Process: ?w.HANDLE, BaseAddress: ?w.PVOID, Size: w.SIZE_T, AllocationType: w.ULONG, PageProtection: w.ULONG, ExtendedParameters: ?*anyopaque, ParameterCount: w.ULONG) callconv(.winapi) ?w.PVOID;
extern "api-ms-win-core-memory-l1-1-6" fn CreateFileMappingW(hFile: w.HANDLE, lpFileMappingAttributes: ?*anyopaque, flProtect: w.DWORD, dwMaximumSizeHigh: w.DWORD, dwMaximumSizeLow: w.DWORD, lpName: ?w.LPCWSTR) callconv(.winapi) ?w.HANDLE;
extern "api-ms-win-core-memory-l1-1-6" fn MapViewOfFile3(FileMapping: w.HANDLE, Process: ?w.HANDLE, BaseAddress: w.PVOID, Offset: w.ULONG64, ViewSize: w.SIZE_T, AllocationType: w.ULONG, PageProtection: w.ULONG, ExtendedParameters: ?*anyopaque, ParameterCount: w.ULONG) callconv(.winapi) ?w.PVOID;
extern "api-ms-win-core-memory-l1-1-6" fn UnmapViewOfFileEx(BaseAddress: w.PVOID, UnmapFlags: w.ULONG) callconv(.winapi) w.BOOL;
extern "api-ms-win-core-memory-l1-1-6" fn UnmapViewOfFile(lpBaseAddress: w.LPCVOID) callconv(.winapi) w.BOOL;
