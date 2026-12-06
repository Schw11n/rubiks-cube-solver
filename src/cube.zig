// Cubie model of the 3x3x3 cube: corner/edge permutation + orientation,
// the 18 moves, facelet-string parsing (Kociemba order U,R,F,D,L,B).
// 1:1 port of src/cube.ts — no algorithm change.

pub const FACES: [6]u8 = .{ 'U', 'R', 'F', 'D', 'L', 'B' };

pub const URF = 0;
pub const UFL = 1;
pub const ULB = 2;
pub const UBR = 3;
pub const DFR = 4;
pub const DLF = 5;
pub const DBL = 6;
pub const DRB = 7;
pub const UR = 0;
pub const UF = 1;
pub const UL = 2;
pub const UB = 3;
pub const DR = 4;
pub const DF = 5;
pub const DL = 6;
pub const DB = 7;
pub const FR = 8;
pub const FL = 9;
pub const BL = 10;
pub const BR = 11;

pub const MoveDef = struct {
    cp: [8]i32,
    co: [8]i32,
    ep: [12]i32,
    eo: [12]i32,
};

/// The six clockwise face turns: cubie permutation + orientation deltas.
pub const BASIC: [6]MoveDef = .{
    .{ // U
        .cp = .{ UBR, URF, UFL, ULB, DFR, DLF, DBL, DRB },
        .co = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
        .ep = .{ UB, UR, UF, UL, DR, DF, DL, DB, FR, FL, BL, BR },
        .eo = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    },
    .{ // R
        .cp = .{ DFR, UFL, ULB, URF, DRB, DLF, DBL, UBR },
        .co = .{ 2, 0, 0, 1, 1, 0, 0, 2 },
        .ep = .{ FR, UF, UL, UB, BR, DF, DL, DB, DR, FL, BL, UR },
        .eo = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    },
    .{ // F
        .cp = .{ UFL, DLF, ULB, UBR, URF, DFR, DBL, DRB },
        .co = .{ 1, 2, 0, 0, 2, 1, 0, 0 },
        .ep = .{ UR, FL, UL, UB, DR, FR, DL, DB, UF, DF, BL, BR },
        .eo = .{ 0, 1, 0, 0, 0, 1, 0, 0, 1, 1, 0, 0 },
    },
    .{ // D
        .cp = .{ URF, UFL, ULB, UBR, DLF, DBL, DRB, DFR },
        .co = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
        .ep = .{ UR, UF, UL, UB, DF, DL, DB, DR, FR, FL, BL, BR },
        .eo = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    },
    .{ // L
        .cp = .{ URF, ULB, DBL, UBR, DFR, UFL, DLF, DRB },
        .co = .{ 0, 1, 2, 0, 0, 2, 1, 0 },
        .ep = .{ UR, UF, BL, UB, DR, DF, FL, DB, FR, UL, DL, BR },
        .eo = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
    },
    .{ // B
        .cp = .{ URF, UFL, UBR, DRB, DFR, DLF, ULB, DBL },
        .co = .{ 0, 0, 1, 2, 0, 0, 2, 1 },
        .ep = .{ UR, UF, UL, BR, DR, DF, DL, BL, FR, FL, UB, DB },
        .eo = .{ 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 1, 1 },
    },
};

fn fl(face: usize, n: usize) usize {
    return 9 * face + n - 1;
}

pub const CORNER_FACELET: [8][3]usize = .{
    .{ fl(0, 9), fl(1, 1), fl(2, 3) },
    .{ fl(0, 7), fl(2, 1), fl(4, 3) },
    .{ fl(0, 1), fl(4, 1), fl(5, 3) },
    .{ fl(0, 3), fl(5, 1), fl(1, 3) },
    .{ fl(3, 3), fl(2, 9), fl(1, 7) },
    .{ fl(3, 1), fl(4, 9), fl(2, 7) },
    .{ fl(3, 7), fl(5, 9), fl(4, 7) },
    .{ fl(3, 9), fl(1, 9), fl(5, 7) },
};
pub const EDGE_FACELET: [12][2]usize = .{
    .{ fl(0, 6), fl(1, 2) },
    .{ fl(0, 8), fl(2, 2) },
    .{ fl(0, 4), fl(4, 2) },
    .{ fl(0, 2), fl(5, 2) },
    .{ fl(3, 6), fl(1, 8) },
    .{ fl(3, 2), fl(2, 8) },
    .{ fl(3, 4), fl(4, 8) },
    .{ fl(3, 8), fl(5, 8) },
    .{ fl(2, 6), fl(1, 4) },
    .{ fl(2, 4), fl(4, 6) },
    .{ fl(5, 6), fl(4, 4) },
    .{ fl(5, 4), fl(1, 6) },
};

/// Corner/edge colours as face indices (0=U,1=R,2=F,3=D,4=L,5=B).
pub const CORNER_COLOR: [8][3]i32 = .{
    .{ 0, 1, 2 }, .{ 0, 2, 4 }, .{ 0, 4, 5 }, .{ 0, 5, 1 },
    .{ 3, 2, 1 }, .{ 3, 4, 2 }, .{ 3, 5, 4 }, .{ 3, 1, 5 },
};
pub const EDGE_COLOR: [12][2]i32 = .{
    .{ 0, 1 }, .{ 0, 2 }, .{ 0, 4 }, .{ 0, 5 },
    .{ 3, 1 }, .{ 3, 2 }, .{ 3, 4 }, .{ 3, 5 },
    .{ 2, 1 }, .{ 2, 4 }, .{ 5, 4 }, .{ 5, 1 },
};

pub fn faceIndex(ch: u8) ?i32 {
    for (FACES, 0..) |fc, i| {
        if (fc == ch) return @intCast(i);
    }
    return null;
}

pub const Cube = struct {
    cp: [8]i32 = .{ 0, 1, 2, 3, 4, 5, 6, 7 },
    co: [8]i32 = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    ep: [12]i32 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 },
    eo: [12]i32 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },

    pub fn clone(self: Cube) Cube {
        return self;
    }

    pub fn cornerMultiply(self: *Cube, m: *const MoveDef) void {
        var cp: [8]i32 = undefined;
        var co: [8]i32 = undefined;
        for (0..8) |to| {
            const from: usize = @intCast(m.cp[to]);
            cp[to] = self.cp[from];
            co[to] = @mod(self.co[from] + m.co[to], 3);
        }
        self.cp = cp;
        self.co = co;
    }

    pub fn edgeMultiply(self: *Cube, m: *const MoveDef) void {
        var ep: [12]i32 = undefined;
        var eo: [12]i32 = undefined;
        for (0..12) |to| {
            const from: usize = @intCast(m.ep[to]);
            ep[to] = self.ep[from];
            eo[to] = @mod(self.eo[from] + m.eo[to], 2);
        }
        self.ep = ep;
        self.eo = eo;
    }

    /// Apply move number m = face*3 + power (0 quarter, 1 half, 2 counter-quarter).
    pub fn turn(self: *Cube, m: i32) void {
        const face = &BASIC[@intCast(@divTrunc(m, 3))];
        var k: i32 = 0;
        while (k <= @mod(m, 3)) : (k += 1) {
            self.cornerMultiply(face);
            self.edgeMultiply(face);
        }
    }

    pub fn apply(self: *Cube, moves: []const i32) void {
        for (moves) |m| self.turn(m);
    }

    /// The inverse cube: undoing this cube's scramble. Corner orientation is
    /// negated, edge orientation kept (a flip is its own inverse).
    pub fn inverse(self: *const Cube) Cube {
        var inv = Cube{};
        for (0..8) |i| {
            const cpi: usize = @intCast(self.cp[i]);
            inv.cp[cpi] = @intCast(i);
            inv.co[cpi] = @mod(3 - self.co[i], 3);
        }
        for (0..12) |i| {
            const epi: usize = @intCast(self.ep[i]);
            inv.ep[epi] = @intCast(i);
            inv.eo[epi] = self.eo[i];
        }
        return inv;
    }

    pub fn isSolved(self: *const Cube) bool {
        for (0..8) |i| {
            if (self.cp[i] != @as(i32, @intCast(i)) or self.co[i] != 0) return false;
        }
        for (0..12) |i| {
            if (self.ep[i] != @as(i32, @intCast(i)) or self.eo[i] != 0) return false;
        }
        return true;
    }

    /// Facelets as face indices (0..5), Kociemba order U,R,F,D,L,B.
    pub fn toFaceletIdx(self: *const Cube, out: *[54]i32) void {
        for (0..6) |i| out[9 * i + 4] = @intCast(i);
        for (0..8) |i| {
            for (0..3) |n| {
                out[CORNER_FACELET[i][@mod(n + @as(usize, @intCast(self.co[i])), 3)]] = CORNER_COLOR[@intCast(self.cp[i])][n];
            }
        }
        for (0..12) |i| {
            for (0..2) |n| {
                out[EDGE_FACELET[i][@mod(n + @as(usize, @intCast(self.eo[i])), 2)]] = EDGE_COLOR[@intCast(self.ep[i])][n];
            }
        }
    }

    pub fn toFacelets(self: *const Cube, out: *[54]u8) void {
        var idx: [54]i32 = undefined;
        self.toFaceletIdx(&idx);
        for (0..54) |i| out[i] = FACES[@intCast(idx[i])];
    }

    /// Parse a 54-char facelet string (as face indices). Returns null when
    /// the string names no cube. Mirrors Cube.fromFacelets in cube.ts.
    pub fn fromFaceletIdx(s: *const [54]i32) ?Cube {
        for (0..6) |i| {
            if (s[9 * i + 4] != @as(i32, @intCast(i))) return null;
        }
        var c = Cube{};
        var seenC: [8]bool = .{ false, false, false, false, false, false, false, false };
        for (0..8) |i| {
            var ori: usize = 0;
            while (ori < 3 and s[CORNER_FACELET[i][ori]] != 0 and s[CORNER_FACELET[i][ori]] != 3) ori += 1;
            if (ori == 3) return null;
            const col1 = s[CORNER_FACELET[i][@mod(ori + 1, 3)]];
            const col2 = s[CORNER_FACELET[i][@mod(ori + 2, 3)]];
            const first = s[CORNER_FACELET[i][ori]];
            var j: ?usize = null;
            for (0..8) |k| {
                if (CORNER_COLOR[k][0] == first and CORNER_COLOR[k][1] == col1 and CORNER_COLOR[k][2] == col2) {
                    j = k;
                    break;
                }
            }
            if (j == null or seenC[j.?]) return null;
            seenC[j.?] = true;
            c.cp[i] = @intCast(j.?);
            c.co[i] = @intCast(ori);
        }
        var seenE: [12]bool = .{ false, false, false, false, false, false, false, false, false, false, false, false };
        for (0..12) |i| {
            const a = s[EDGE_FACELET[i][0]];
            const b = s[EDGE_FACELET[i][1]];
            var j: ?usize = null;
            var o: i32 = 0;
            for (0..12) |k| {
                if (EDGE_COLOR[k][0] == a and EDGE_COLOR[k][1] == b) {
                    j = k;
                    break;
                }
            }
            if (j == null) {
                for (0..12) |k| {
                    if (EDGE_COLOR[k][0] == b and EDGE_COLOR[k][1] == a) {
                        j = k;
                        break;
                    }
                }
                o = 1;
            }
            if (j == null or seenE[j.?]) return null;
            seenE[j.?] = true;
            c.ep[i] = @intCast(j.?);
            c.eo[i] = o;
        }
        var back: [54]i32 = undefined;
        c.toFaceletIdx(&back);
        for (0..54) |i| {
            if (back[i] != s[i]) return null;
        }
        return c;
    }

    /// Parse a 54-byte facelet string of 'U','R','F','D','L','B' chars.
    pub fn fromFacelets(s: *const [54]u8) ?Cube {
        var idx: [54]i32 = undefined;
        for (0..54) |i| {
            const fi = faceIndex(s[i]) orelse return null;
            idx[i] = fi;
        }
        return fromFaceletIdx(&idx);
    }
};

/// Invert a move list: reverse the order, swap each quarter turn with its
/// counter-turn (half turns stay). Writes into out (same length as moves).
pub fn invertMoves(moves: []const i32, out: []i32) void {
    for (0..moves.len) |i| {
        const m = moves[moves.len - 1 - i];
        const p = @mod(m, 3);
        out[i] = m - p + if (p == 1) @as(i32, 1) else 2 - p;
    }
}
