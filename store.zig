const std = @import("std");

pub const Store = struct {
    allocator: std.mem.Allocator,
    map: std.StringHashMap([]u8),

    pub fn init(allocator: std.mem.Allocator) Store {
        return .{
            .allocator = allocator,
            .map = std.StringHashMap([]u8).init(allocator),
        };
    }
    pub fn deinit(self: *Store) void {
        self.clear();
        self.map.deinit();
    }
    // keys and values are copied, the caller's buffer gets reused for the next line
    pub fn set(self: *Store, key: []const u8, value: []const u8) !void {
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);

        // already there: keep the old key, swap the value
        if (self.map.getPtr(key)) |old_value| {
            self.allocator.free(old_value.*);
            old_value.* = value_copy;
            return;
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        try self.map.put(key_copy, value_copy);
    }
    pub fn get(self: *Store, key: []const u8) ?[]const u8 {
        return self.map.get(key);
    }
    pub fn del(self: *Store, key: []const u8) bool {
        const removed = self.map.fetchRemove(key) orelse return false;
        self.allocator.free(removed.key);
        self.allocator.free(removed.value);
        return true;
    }
    pub fn count(self: *Store) usize {
        return self.map.count();
    }
    pub fn clear(self: *Store) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.map.clearRetainingCapacity();
    }
    // caller frees the list, not the keys. keys still belong to the store
    pub fn keys(self: *Store, allocator: std.mem.Allocator) ![][]const u8 {
        const res = try allocator.alloc([]const u8, self.map.count());
        var it = self.map.keyIterator();
        var idx: usize = 0;
        while (it.next()) |key| : (idx += 1) res[idx] = key.*;
        std.mem.sort([]const u8, res, {}, lessThan);
        return res;
    }
    fn lessThan(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.lessThan(u8, a, b);
    }
};

const testing = std.testing;

test "set_get" {
    var db = Store.init(testing.allocator);
    defer db.deinit();
    try db.set("name", "zig");
    try testing.expectEqualStrings("zig", db.get("name").?);
    try testing.expect(db.get("missing") == null);
}

test "replace" {
    var db = Store.init(testing.allocator);
    defer db.deinit();
    try db.set("name", "zig");
    try db.set("name", "zegis");
    try testing.expectEqualStrings("zegis", db.get("name").?);
    try testing.expectEqual(@as(usize, 1), db.count());
}

// the progress 2 problem: store must not point into the caller's buffer
test "owns_copy" {
    var db = Store.init(testing.allocator);
    defer db.deinit();
    var buf = "key=value".*;
    try db.set(buf[0..3], buf[4..]);
    @memset(&buf, 'x');
    try testing.expectEqualStrings("value", db.get("key").?);
}

test "del" {
    var db = Store.init(testing.allocator);
    defer db.deinit();
    try db.set("a", "1");
    try testing.expect(db.del("a"));
    try testing.expect(!db.del("a"));
    try testing.expect(db.get("a") == null);
    try testing.expectEqual(@as(usize, 0), db.count());
}

test "keys_sorted" {
    var db = Store.init(testing.allocator);
    defer db.deinit();
    try db.set("b", "2");
    try db.set("c", "3");
    try db.set("a", "1");
    const res = try db.keys(testing.allocator);
    defer testing.allocator.free(res);
    try testing.expectEqual(@as(usize, 3), res.len);
    try testing.expectEqualStrings("a", res[0]);
    try testing.expectEqualStrings("b", res[1]);
    try testing.expectEqualStrings("c", res[2]);
}

test "clear" {
    var db = Store.init(testing.allocator);
    defer db.deinit();
    try db.set("a", "1");
    try db.set("b", "2");
    db.clear();
    try testing.expectEqual(@as(usize, 0), db.count());
    try db.set("a", "3");
    try testing.expectEqualStrings("3", db.get("a").?);
}
