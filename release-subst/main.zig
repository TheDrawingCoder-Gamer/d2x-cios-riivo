const std = @import("std");

const Word = packed struct(u32) {
    a: u8,
    b: u8,
    c: u8,
    d: u8,
};
pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    const allocator = arena.allocator();

    var args_iterator = try std.process.argsWithAllocator(allocator);

    // skip our executable
    std.debug.assert(args_iterator.skip());

    const input_filename = args_iterator.next().?;
    const out_filename = args_iterator.next().?;
    const major_version_str = std.mem.sliceTo(args_iterator.next().?, 0);
    const minor_version = std.mem.sliceTo(args_iterator.next().?, 0);

    const major_version = try std.fmt.parseInt(u32, major_version_str, 0);
    const ios_rev = try std.fmt.allocPrint(allocator, "{d}", .{major_version + 21000});
    // those who have their endianness in the big variety.....
    const major_version_c: Word = @bitCast(std.mem.nativeToBig(u32, major_version));

    const hex_major_ver = try std.fmt.allocPrint(allocator, "0x{x:0>2},0x{x:0>2},0x{x:0>2},0x{x:0>2}", .{ major_version_c.a, major_version_c.b, major_version_c.c, major_version_c.d });
    // 16 bytes * 5 len of 0x00, minus comma on the end
    // init to zeroes
    var hex_minor_ver = std.mem.zeroes([16 * 5 - 1]u8);
    for (0..16) |i| {
        const c: u8 = if (i >= minor_version.len) 0 else minor_version[i];
        const sect = hex_minor_ver[i * 5 .. i * 5 + 4];
        _ = try std.fmt.bufPrint(sect, "0x{x:0<2}", .{c});
    }
    for (1..16) |i| {
        hex_minor_ver[i * 5 - 1] = ',';
    }

    const cwd = std.fs.cwd();
    const in_file = try cwd.openFileZ(input_filename, .{ .mode = .read_only });
    var raw_in_buf: [65565]u8 = undefined;
    const in_buf: []u8 = blk: {
        errdefer in_file.close();
        const size = try in_file.readAll(&raw_in_buf);

        break :blk raw_in_buf[0..size];
    };
    in_file.close();

    var out_file = try cwd.createFile(std.mem.sliceTo(out_filename, 0), .{});
    defer out_file.close();

    // two bufs to prevent read/write to the same struct
    var repl_buf1 = std.mem.zeroes([1024]u8);
    var repl_buf2 = std.mem.zeroes([1024]u8);

    const major_ver_template = "${MAJOR_VER}";
    const minor_ver_template = "${MINOR_VER}";
    const ios_rev_template = "${IOS_REV}";
    const hex_major_ver_template = "${HEX_MAJOR_VER}";
    const hex_minor_ver_template = "${HEX_MINOR_VER}";

    var splitterator = std.mem.splitScalar(u8, in_buf, '\n');

    while (splitterator.next()) |line| {
        // std.debug.print("{d}\n", .{line.len});
        const replace_major_size = std.mem.replacementSize(u8, line, major_ver_template, major_version_str);
        const replace_major_version_buf = repl_buf1[0..replace_major_size];
        _ = std.mem.replace(u8, line, major_ver_template, major_version_str, replace_major_version_buf);

        // alternate to buf2
        const replace_minor_size = std.mem.replacementSize(u8, replace_major_version_buf, minor_ver_template, minor_version);
        const replace_minor_buf = repl_buf2[0..replace_minor_size];
        _ = std.mem.replace(u8, replace_major_version_buf, minor_ver_template, minor_version, replace_minor_buf);

        // ... then buf1 again
        const replace_ios_size = std.mem.replacementSize(u8, replace_minor_buf, ios_rev_template, ios_rev);
        const replace_ios_buf = repl_buf1[0..replace_ios_size];
        _ = std.mem.replace(u8, replace_minor_buf, ios_rev_template, ios_rev, replace_ios_buf);

        // then buf2 again...
        const replace_hex_major_size = std.mem.replacementSize(u8, replace_ios_buf, hex_major_ver_template, hex_major_ver);
        const replace_hex_major_buf = repl_buf2[0..replace_hex_major_size];
        _ = std.mem.replace(u8, replace_ios_buf, hex_major_ver_template, hex_major_ver, replace_hex_major_buf);

        const replace_hex_minor_size = std.mem.replacementSize(u8, replace_hex_major_buf, hex_minor_ver_template, &hex_minor_ver);
        const replace_hex_minor_buf = repl_buf1[0..replace_hex_minor_size];
        _ = std.mem.replace(u8, replace_hex_major_buf, hex_minor_ver_template, &hex_minor_ver, replace_hex_minor_buf);

        _ = try out_file.write(replace_hex_minor_buf);
        _ = try out_file.write("\n");
    }
}
