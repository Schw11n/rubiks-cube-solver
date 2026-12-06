// Kociemba coordinates, move tables and pruning tables for the two-phase
// solver. All tables are generated at runtime by BFS; nothing is shipped.
// 1:1 port of src/tables.ts — no algorithm change.

const cube_mod = @import("cube.zig");
const Cube = cube_mod.Cube;
const BASIC = cube_mod.BASIC;

pub const N_TWIST = 2187;
pub const N_FLIP = 2048;
pub const N_FRtoBR = 11880;
pub const N_SLICE = 495;
pub const N_SLICE2 = 24;
pub const N_URFtoDLF = 20160;
pub const N_URtoDF = 20160;
pub const N_URtoUL = 1320;
pub const N_UBtoDF = 1320;

/// Phase 2 moves: U U2 U' R2 F2 D D2 D' L2 B2.
pub const MOVES2: [10]i32 = .{ 0, 1, 2, 4, 7, 9, 10, 11, 13, 16 };
pub const IN_MOVES2: [18]u8 = blk: {
    var a: [18]u8 = undefined;
    for (&a) |*x| x.* = 0;
    for (MOVES2) |m| a[@intCast(m)] = 1;
    break :blk a;
};

/// Parity change of the corner permutation under each of the 18 moves.
pub const PARITY_MOVE: [2][18]i32 = .{
    .{ 1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1 },
    .{ 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0 },
};

const NextList = struct { moves: [18]i8, len: usize };

fn buildNext(comptime moves: []const i32) [7]NextList {
    var out: [7]NextList = undefined;
    for (0..7) |last| {
        var list = NextList{ .moves = undefined, .len = 0 };
        for (moves) |m| {
            const f = @divTrunc(m, 3);
            if (last == 6 or (f != @as(i32, @intCast(last)) and f != @as(i32, @intCast(last)) - 3)) {
                list.moves[list.len] = @intCast(m);
                list.len += 1;
            }
        }
        out[last] = list;
    }
    return out;
}

/// Moves allowed after a move of face `last` (6 = none): no face twice in a
/// row, opposite faces only in the fixed order U-D, R-L, F-B.
pub const NEXT1: [7]NextList = buildNext(&.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17 });
pub const NEXT2: [7]NextList = buildNext(&MOVES2);

fn cnk(n: i32, k0: i32) i32 {
    if (n < k0) return 0;
    var k = k0;
    if (k > @divTrunc(n, 2)) k = n - k;
    var s: i32 = 1;
    var i = n;
    var j: i32 = 1;
    while (i != n - k) : ({
        i -= 1;
        j += 1;
    }) {
        s *= i;
        s = @divTrunc(s, j);
    }
    return s;
}

fn factorial(n: i32) i32 {
    var r: i32 = 1;
    var i: i32 = 2;
    while (i <= n) : (i += 1) r *= i;
    return r;
}

fn rotateLeft(a: []i32, l: usize, r: usize) void {
    const t = a[l];
    var i = l;
    while (i < r) : (i += 1) a[i] = a[i + 1];
    a[r] = t;
}

fn rotateRight(a: []i32, l: usize, r: usize) void {
    const t = a[r];
    var i = r;
    while (i > l) : (i -= 1) a[i] = a[i - 1];
    a[l] = t;
}

/// Coordinate for a partial permutation: the positions a set of cubies
/// occupies (combination) times their order inside (permutation).
fn PermCoord(comptime corners: bool, comptime start: i32, comptime end: i32, comptime fromEnd: bool) type {
    const maxOur: i32 = end - start;
    const maxB: i32 = factorial(maxOur + 1);
    const maxAll: i32 = if (corners) 7 else 11;
    return struct {
        const Self = @This();
        our: [maxOur + 1]i32 = undefined,

        pub fn set(self: *Self, c: *Cube, index: i32) void {
            for (0..@intCast(maxOur + 1)) |i| self.our[i] = @as(i32, @intCast(i)) + start;
            var b = @mod(index, maxB);
            var a = @divTrunc(index, maxB);
            const perm: []i32 = if (corners) c.cp[0..] else c.ep[0..];
            for (0..@intCast(maxAll + 1)) |i| perm[i] = -1;
            var j: i32 = 1;
            while (j <= maxOur) : (j += 1) {
                var k = @mod(b, j + 1);
                b = @divTrunc(b, j + 1);
                while (k > 0) : (k -= 1) rotateRight(self.our[0..], 0, @intCast(j));
            }
            var x = maxOur;
            if (fromEnd) {
                for (0..@intCast(maxAll + 1)) |jj| {
                    const c2 = cnk(maxAll - @as(i32, @intCast(jj)), x + 1);
                    if (a - c2 >= 0) {
                        perm[jj] = self.our[@intCast(maxOur - x)];
                        a -= c2;
                        x -= 1;
                    }
                }
            } else {
                var jj: i32 = maxAll;
                while (jj >= 0) : (jj -= 1) {
                    const c2 = cnk(jj, x + 1);
                    if (a - c2 >= 0) {
                        perm[@intCast(jj)] = self.our[@intCast(x)];
                        a -= c2;
                        x -= 1;
                    }
                }
            }
        }

        pub fn get(self: *Self, c: *const Cube) i32 {
            for (0..@intCast(maxOur + 1)) |i| self.our[i] = -1;
            const perm: []const i32 = if (corners) c.cp[0..] else c.ep[0..];
            var a: i32 = 0;
            var b: i32 = 0;
            var x: i32 = 0;
            if (fromEnd) {
                var jj: i32 = maxAll;
                while (jj >= 0) : (jj -= 1) {
                    if (start <= perm[@intCast(jj)] and perm[@intCast(jj)] <= end) {
                        a += cnk(maxAll - jj, x + 1);
                        self.our[@intCast(maxOur - x)] = perm[@intCast(jj)];
                        x += 1;
                    }
                }
            } else {
                for (0..@intCast(maxAll + 1)) |jj| {
                    if (start <= perm[jj] and perm[jj] <= end) {
                        a += cnk(@as(i32, @intCast(jj)), x + 1);
                        self.our[@intCast(x)] = perm[jj];
                        x += 1;
                    }
                }
            }
            var jj: i32 = maxOur;
            while (jj >= 0) : (jj -= 1) {
                var k: i32 = 0;
                while (self.our[@intCast(jj)] != start + jj) : (k += 1) rotateLeft(self.our[0..], 0, @intCast(jj));
                b = (jj + 1) * b + k;
            }
            return a * maxB + b;
        }
    };
}

const TwistCoord = struct {
    pub fn set(_: *TwistCoord, c: *Cube, v0: i32) void {
        var v = v0;
        var parity: i32 = 0;
        var i: i32 = 6;
        while (i >= 0) : (i -= 1) {
            const o = @mod(v, 3);
            v = @divTrunc(v, 3);
            c.co[@intCast(i)] = o;
            parity += o;
        }
        c.co[7] = @mod(3 - @mod(parity, 3), 3);
    }
    pub fn get(_: *TwistCoord, c: *const Cube) i32 {
        var v: i32 = 0;
        for (0..7) |i| v = 3 * v + c.co[i];
        return v;
    }
};

const FlipCoord = struct {
    pub fn set(_: *FlipCoord, c: *Cube, v0: i32) void {
        var v = v0;
        var parity: i32 = 0;
        var i: i32 = 10;
        while (i >= 0) : (i -= 1) {
            const o = @mod(v, 2);
            v = @divTrunc(v, 2);
            c.eo[@intCast(i)] = o;
            parity += o;
        }
        c.eo[11] = @mod(2 - @mod(parity, 2), 2);
    }
    pub fn get(_: *FlipCoord, c: *const Cube) i32 {
        var v: i32 = 0;
        for (0..11) |i| v = 2 * v + c.eo[i];
        return v;
    }
};

var coord_twist = TwistCoord{};
var coord_flip = FlipCoord{};
var coord_URFtoDLF = PermCoord(true, 0, 5, false){};
var coord_URtoUL = PermCoord(false, 0, 2, false){};
var coord_UBtoDF = PermCoord(false, 3, 5, false){};
var coord_URtoDF = PermCoord(false, 0, 5, false){};
var coord_FRtoBR = PermCoord(false, 8, 11, true){};

pub fn cornerParity(c: *const Cube) i32 {
    var s: i32 = 0;
    var i: i32 = 7;
    while (i >= 1) : (i -= 1) {
        var j: i32 = i - 1;
        while (j >= 0) : (j -= 1) {
            if (c.cp[@intCast(j)] > c.cp[@intCast(i)]) s += 1;
        }
    }
    return @mod(s, 2);
}

// ---- Tables (runtime-built, BSS) ----

pub var twist: [N_TWIST * 18]i32 = undefined;
pub var flip: [N_FLIP * 18]i32 = undefined;
pub var FRtoBR: [N_FRtoBR * 18]i32 = undefined;
pub var URFtoDLF: [N_URFtoDLF * 18]i32 = undefined;
pub var URtoDF: [N_URtoDF * 18]i32 = undefined;
pub var URtoUL: [N_URtoUL * 18]i32 = undefined;
pub var UBtoDF: [N_UBtoDF * 18]i32 = undefined;
pub var merge: [336 * 336]i32 = undefined;
/// Slice coordinate (0..494) after each move: sliceMove[s*18+m].
pub var sliceMove: [N_SLICE * 18]i32 = undefined;
pub var sliceTwist: [N_SLICE * N_TWIST]u8 = undefined;
pub var sliceFlip: [N_SLICE * N_FLIP]u8 = undefined;
pub var sliceURFtoDLFParity: [N_SLICE2 * N_URFtoDLF * 2]u8 = undefined;
pub var sliceURtoDFParity: [N_SLICE2 * N_URtoDF * 2]u8 = undefined;

/// BFS queue scratch, sized to the largest pruning table.
var bfs_queue: [N_SLICE * N_TWIST]i32 = undefined;

/// Move table for one coordinate: entry [i*18+m] = coordinate after move m.
fn moveTable(comptime Coord: type, coord: *Coord, comptime corners: bool, table: []i32, size: i32) void {
    var c = Cube{};
    for (0..@intCast(size)) |ii| {
        const i: i32 = @intCast(ii);
        coord.set(&c, i);
        for (0..6) |jj| {
            const j: i32 = @intCast(jj);
            for (0..3) |kk| {
                const k: i32 = @intCast(kk);
                if (corners) c.cornerMultiply(&BASIC[@intCast(j)]) else c.edgeMultiply(&BASIC[@intCast(j)]);
                table[@intCast(i * 18 + j * 3 + k)] = coord.get(&c);
            }
            if (corners) c.cornerMultiply(&BASIC[@intCast(j)]) else c.edgeMultiply(&BASIC[@intCast(j)]);
        }
    }
}

/// BFS pruning table: entry [i] = min moves to reach 0 with `moves`.
fn pruningTable(table: []u8, moves: []const i32, next: *const fn (i: i32, m: i32) i32) void {
    @memset(table, 255);
    table[0] = 0;
    bfs_queue[0] = 0;
    var head: i32 = 0;
    var tail: i32 = 1;
    var done: i32 = 1;
    var depth: i32 = 0;
    const size: i32 = @intCast(table.len);
    while (done < size) {
        depth += 1;
        const levelEnd = tail;
        while (head < levelEnd) {
            const i = bfs_queue[@intCast(head)];
            head += 1;
            for (moves) |m| {
                const j = next(i, m);
                if (table[@intCast(j)] == 255) {
                    table[@intCast(j)] = @intCast(depth);
                    done += 1;
                    bfs_queue[@intCast(tail)] = j;
                    tail += 1;
                }
            }
        }
    }
}

fn nextSliceTwist(i: i32, m: i32) i32 {
    return twist[@intCast(@divTrunc(i, N_SLICE) * 18 + m)] * N_SLICE + sliceMove[@intCast(@mod(i, N_SLICE) * 18 + m)];
}

fn nextSliceFlip(i: i32, m: i32) i32 {
    return flip[@intCast(@divTrunc(i, N_SLICE) * 18 + m)] * N_SLICE + sliceMove[@intCast(@mod(i, N_SLICE) * 18 + m)];
}

fn nextSliceURFtoDLFParity(i: i32, m: i32) i32 {
    const parity = @mod(i, 2);
    const slice = @mod(@divTrunc(i, 2), N_SLICE2);
    const c = @divTrunc(@divTrunc(i, 2), N_SLICE2);
    return (URFtoDLF[@intCast(c * 18 + m)] * N_SLICE2 + FRtoBR[@intCast(slice * 18 + m)]) * 2 + PARITY_MOVE[@intCast(parity)][@intCast(m)];
}

fn nextSliceURtoDFParity(i: i32, m: i32) i32 {
    const parity = @mod(i, 2);
    const slice = @mod(@divTrunc(i, 2), N_SLICE2);
    const c = @divTrunc(@divTrunc(i, 2), N_SLICE2);
    return (URtoDF[@intCast(c * 18 + m)] * N_SLICE2 + FRtoBR[@intCast(slice * 18 + m)]) * 2 + PARITY_MOVE[@intCast(parity)][@intCast(m)];
}

pub var tables_built: bool = false;

pub fn initTables() void {
    if (tables_built) return;
    moveTable(@TypeOf(coord_twist), &coord_twist, true, twist[0..], N_TWIST);
    moveTable(@TypeOf(coord_flip), &coord_flip, false, flip[0..], N_FLIP);
    moveTable(@TypeOf(coord_FRtoBR), &coord_FRtoBR, false, FRtoBR[0..], N_FRtoBR);
    moveTable(@TypeOf(coord_URFtoDLF), &coord_URFtoDLF, true, URFtoDLF[0..], N_URFtoDLF);
    moveTable(@TypeOf(coord_URtoDF), &coord_URtoDF, false, URtoDF[0..], N_URtoDF);
    moveTable(@TypeOf(coord_URtoUL), &coord_URtoUL, false, URtoUL[0..], N_URtoUL);
    moveTable(@TypeOf(coord_UBtoDF), &coord_UBtoDF, false, UBtoDF[0..], N_UBtoDF);
    // merge[x][y]: URtoDF index from URtoUL x and UBtoDF y (valid in phase 2,
    // where edges UR..DF all sit in positions 0..7, so x,y < 336).
    var a = Cube{};
    var b = Cube{};
    for (0..336) |xx| {
        for (0..336) |yy| {
            const x: i32 = @intCast(xx);
            const y: i32 = @intCast(yy);
            coord_URtoUL.set(&a, x);
            coord_UBtoDF.set(&b, y);
            var bad = false;
            for (0..8) |i| {
                if (a.ep[i] != -1) {
                    if (b.ep[i] != -1) {
                        bad = true;
                        break;
                    }
                    b.ep[i] = a.ep[i];
                }
            }
            merge[@intCast(x * 336 + y)] = if (bad) -1 else coord_URtoDF.get(&b);
        }
    }
    const all_moves: [18]i32 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17 };
    for (0..N_SLICE) |ss| {
        for (0..18) |mm| {
            const s: i32 = @intCast(ss);
            const m: i32 = @intCast(mm);
            sliceMove[@intCast(s * 18 + m)] = @divTrunc(FRtoBR[@intCast(s * 24 * 18 + m)], 24);
        }
    }
    pruningTable(sliceTwist[0..], all_moves[0..], &nextSliceTwist);
    pruningTable(sliceFlip[0..], all_moves[0..], &nextSliceFlip);
    pruningTable(sliceURFtoDLFParity[0..], MOVES2[0..], &nextSliceURFtoDLFParity);
    pruningTable(sliceURtoDFParity[0..], MOVES2[0..], &nextSliceURtoDFParity);
    tables_built = true;
}

/// Coordinate getters for a cube (used by search).
pub fn flipOf(c: *const Cube) i32 {
    return coord_flip.get(c);
}
pub fn twistOf(c: *const Cube) i32 {
    return coord_twist.get(c);
}
pub fn FRtoBRof(c: *const Cube) i32 {
    return coord_FRtoBR.get(c);
}
pub fn URFtoDLFof(c: *const Cube) i32 {
    return coord_URFtoDLF.get(c);
}
pub fn URtoULof(c: *const Cube) i32 {
    return coord_URtoUL.get(c);
}
pub fn UBtoDFof(c: *const Cube) i32 {
    return coord_UBtoDF.get(c);
}
