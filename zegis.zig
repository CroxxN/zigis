// REFERENCE: https://redis.io/docs/latest/commands/
// reply format follows redis-cli: OK, "value", (nil), (integer) n, (error) ERR ...

const std = @import("std");
const Io = std.Io;
const Store = @import("store.zig").Store;
const persist = @import("persist.zig");

// saved next to wherever zegis is run from
const DB_FILE = "zegis.db";
// words per line. line itself is capped by the 4096 byte stdin buffer
const MAX_ARGS = 64;

const help_text =
    \\SET key value      save a value
    \\GET key            read a value
    \\DEL key [key ...]  delete keys
    \\EXISTS key         1 if the key exists
    \\INCR key           add 1 to an integer value
    \\DECR key           subtract 1 from an integer value
    \\KEYS               list all keys
    \\DBSIZE             number of keys
    \\FLUSHALL           delete every key
    \\SAVE               write the data to zegis.db
    \\HELP               show this message
    \\QUIT               save and exit
    \\
;

const Context = struct {
    db: *Store,
    io: Io,
    out: *Io.Writer,
};

// split on whitespace. "quoted words" stay together, \" \\ and \n work inside quotes
// words are written into `buf` since escapes change the text, so no allocation
fn tokenize(line: []const u8, buf: []u8, args: [][]const u8) !usize {
    var argc: usize = 0;
    var len: usize = 0;
    var i: usize = 0;
    while (true) {
        while (i < line.len and std.ascii.isWhitespace(line[i])) i += 1;
        if (i == line.len) return argc;
        if (argc == args.len) return error.TooManyArgs;

        const start = len;
        if (line[i] == '"') {
            i += 1;
            while (true) : (i += 1) {
                if (i == line.len) return error.UnbalancedQuotes; // ran off the end
                var c = line[i];
                if (c == '"') break;
                if (c == '\\' and i + 1 < line.len) {
                    i += 1;
                    c = if (line[i] == 'n') '\n' else line[i];
                }
                buf[len] = c;
                len += 1;
            }
            i += 1; // closing quote
        } else {
            while (i < line.len and !std.ascii.isWhitespace(line[i])) : (i += 1) {
                buf[len] = line[i];
                len += 1;
            }
        }
        args[argc] = buf[start..len];
        argc += 1;
    }
}

// commands are case insensitive like redis
fn is(name: []const u8, cmd: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, cmd);
}
fn arity(ctx: Context, args: []const []const u8, n: usize) !bool {
    if (args.len == n) return true;
    try ctx.out.print("(error) ERR wrong number of arguments for '{s}' command\n", .{args[0]});
    return false;
}

// INCR/DECR. missing key counts as 0, overflow is an error instead of wrapping
fn add(ctx: Context, key: []const u8, delta: i64) !void {
    const old = ctx.db.get(key) orelse "0";
    const n = std.fmt.parseInt(i64, old, 10) catch {
        try ctx.out.writeAll("(error) ERR value is not an integer or out of range\n");
        return;
    };
    const res = std.math.add(i64, n, delta) catch {
        try ctx.out.writeAll("(error) ERR increment or decrement would overflow\n");
        return;
    };
    var buf: [32]u8 = undefined;
    try ctx.db.set(key, try std.fmt.bufPrint(&buf, "{d}", .{res}));
    try ctx.out.print("(integer) {d}\n", .{res});
}

// false means quit
fn run(ctx: Context, args: []const []const u8) !bool {
    const cmd = args[0];
    const out = ctx.out;

    if (is(cmd, "SET")) {
        if (!try arity(ctx, args, 3)) return true;
        try ctx.db.set(args[1], args[2]);
        try out.writeAll("OK\n");
    } else if (is(cmd, "GET")) {
        if (!try arity(ctx, args, 2)) return true;
        if (ctx.db.get(args[1])) |value|
            try out.print("\"{s}\"\n", .{value})
        else
            try out.writeAll("(nil)\n");
    } else if (is(cmd, "DEL")) {
        if (args.len < 2) return arity(ctx, args, 2);
        var removed: usize = 0;
        for (args[1..]) |key| {
            if (ctx.db.del(key)) removed += 1;
        }
        try out.print("(integer) {d}\n", .{removed});
    } else if (is(cmd, "EXISTS")) {
        if (!try arity(ctx, args, 2)) return true;
        try out.print("(integer) {d}\n", .{@intFromBool(ctx.db.get(args[1]) != null)});
    } else if (is(cmd, "INCR")) {
        if (!try arity(ctx, args, 2)) return true;
        try add(ctx, args[1], 1);
    } else if (is(cmd, "DECR")) {
        if (!try arity(ctx, args, 2)) return true;
        try add(ctx, args[1], -1);
    } else if (is(cmd, "KEYS")) {
        const list = try ctx.db.keys(ctx.db.allocator);
        defer ctx.db.allocator.free(list);
        if (list.len == 0) try out.writeAll("(empty array)\n");
        for (list, 1..) |key, idx| try out.print("{d}) \"{s}\"\n", .{ idx, key });
    } else if (is(cmd, "DBSIZE")) {
        try out.print("(integer) {d}\n", .{ctx.db.count()});
    } else if (is(cmd, "FLUSHALL")) {
        ctx.db.clear();
        try out.writeAll("OK\n");
    } else if (is(cmd, "SAVE")) {
        persist.save(ctx.db, ctx.io, Io.Dir.cwd(), DB_FILE) catch |err| {
            try out.print("(error) ERR could not save: {s}\n", .{@errorName(err)});
            return true;
        };
        try out.writeAll("OK\n");
    } else if (is(cmd, "HELP")) {
        try out.writeAll(help_text);
    } else if (is(cmd, "QUIT") or is(cmd, "EXIT")) {
        return false;
    } else {
        try out.print("(error) ERR unknown command '{s}', type HELP\n", .{cmd});
    }
    return true;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    var out_buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &out_buf);
    const out = &stdout.interface;

    var in_buf: [4096]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &in_buf);
    const in = &stdin.interface;
    // piped input (./zegis < file) gets no banner or prompt, just replies
    const tty = try Io.File.stdin().isTty(io);

    var db = Store.init(init.gpa);
    defer db.deinit();

    // a broken db file shouldn't stop us from starting
    const loaded = persist.load(&db, io, Io.Dir.cwd(), DB_FILE) catch |err| blk: {
        try out.print("could not load {s}: {s}\n", .{ DB_FILE, @errorName(err) });
        break :blk 0;
    };
    if (tty) try out.print("zegis, loaded {d} keys from {s}, type HELP for commands\n", .{ loaded, DB_FILE });

    const ctx = Context{ .db = &db, .io = io, .out = out };
    var word_buf: [4096]u8 = undefined;
    var args: [MAX_ARGS][]const u8 = undefined;

    while (true) {
        if (tty) try out.writeAll("zegis> ");
        try out.flush(); // prompt won't show otherwise

        const line = in.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                try out.writeAll("(error) ERR line too long\n");
                _ = try in.discardDelimiterInclusive('\n');
                continue;
            },
            else => return err,
        } orelse break; // ctrl-d

        const argc = tokenize(line, &word_buf, &args) catch |err| {
            const msg = switch (err) {
                error.UnbalancedQuotes => "unbalanced quotes",
                error.TooManyArgs => "too many arguments",
            };
            try out.print("(error) ERR {s}\n", .{msg});
            continue;
        };
        if (argc == 0) continue;
        if (!try run(ctx, args[0..argc])) break;
    }

    // QUIT and ctrl-d both save
    persist.save(&db, io, Io.Dir.cwd(), DB_FILE) catch |err|
        try out.print("could not save {s}: {s}\n", .{ DB_FILE, @errorName(err) });
    if (tty) try out.writeAll("bye\n");
    try out.flush();
}

const testing = std.testing;

test "tokenize" {
    var buf: [256]u8 = undefined;
    var args: [8][]const u8 = undefined;
    const n = try tokenize("  SET  greeting \"hello \\\"world\\\"\" ", &buf, &args);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqualStrings("SET", args[0]);
    try testing.expectEqualStrings("greeting", args[1]);
    try testing.expectEqualStrings("hello \"world\"", args[2]);
}

test "tokenize_errors" {
    var buf: [256]u8 = undefined;
    var args: [2][]const u8 = undefined;
    try testing.expectError(error.UnbalancedQuotes, tokenize("a \"oops", &buf, &args));
    try testing.expectError(error.TooManyArgs, tokenize("a b c", &buf, &args));
    try testing.expectEqual(@as(usize, 0), try tokenize("   ", &buf, &args));
}

// pull in the other files' tests so `zig test zegis.zig` runs everything
test {
    _ = @import("store.zig");
    _ = @import("persist.zig");
}
