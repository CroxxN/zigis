const std = @import("std");
const Io = std.Io;
const Store = @import("store.zig").Store;

// record format: "<key len> <value len>\n<key><value>\n"
// lengths instead of a separator, so values can hold spaces, quotes or newlines
pub fn save(db: *Store, io: Io, dir: Io.Dir, path: []const u8) !void {
    const file = try dir.createFile(io, path, .{});
    defer file.close(io);

    var buf: [4096]u8 = undefined;
    var fw = file.writerStreaming(io, &buf);
    const w = &fw.interface;

    var it = db.map.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        try w.print("{d} {d}\n{s}{s}\n", .{ key.len, value.len, key, value });
    }
    try w.flush();
}

// returns how many keys got loaded. no file yet is just an empty store
pub fn load(db: *Store, io: Io, dir: Io.Dir, path: []const u8) !usize {
    const data = dir.readFileAlloc(io, path, db.allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return 0,
        else => return err,
    };
    defer db.allocator.free(data);

    var n: usize = 0;
    var pos: usize = 0;
    while (pos < data.len) {
        // header
        const nl = std.mem.indexOfScalarPos(u8, data, pos, '\n') orelse return error.BadFile;
        var header = std.mem.splitScalar(u8, data[pos..nl], ' ');
        const klen = try std.fmt.parseInt(usize, header.next() orelse return error.BadFile, 10);
        const vlen = try std.fmt.parseInt(usize, header.next() orelse return error.BadFile, 10);
        pos = nl + 1;

        // body, +1 for the trailing newline
        if (pos + klen + vlen + 1 > data.len) return error.BadFile;
        const key = data[pos .. pos + klen];
        const value = data[pos + klen .. pos + klen + vlen];
        pos += klen + vlen + 1;

        try db.set(key, value);
        n += 1;
    }
    return n;
}

const testing = std.testing;

test "save_load" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var db = Store.init(testing.allocator);
    defer db.deinit();
    try db.set("name", "zegis");
    try db.set("greeting", "hello world");
    try db.set("multi", "line\none");
    try db.set("empty", "");
    try save(&db, testing.io, tmp.dir, "test.db");

    var db2 = Store.init(testing.allocator);
    defer db2.deinit();
    try testing.expectEqual(@as(usize, 4), try load(&db2, testing.io, tmp.dir, "test.db"));
    try testing.expectEqualStrings("zegis", db2.get("name").?);
    try testing.expectEqualStrings("hello world", db2.get("greeting").?);
    try testing.expectEqualStrings("line\none", db2.get("multi").?);
    try testing.expectEqualStrings("", db2.get("empty").?);
}

test "missing_file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var db = Store.init(testing.allocator);
    defer db.deinit();
    try testing.expectEqual(@as(usize, 0), try load(&db, testing.io, tmp.dir, "nope.db"));
}

// cut off halfway through a record
test "bad_file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.db", .data = "5 5\nabc" });

    var db = Store.init(testing.allocator);
    defer db.deinit();
    try testing.expectError(error.BadFile, load(&db, testing.io, tmp.dir, "bad.db"));
}
