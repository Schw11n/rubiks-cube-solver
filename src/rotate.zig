// Whole-cube rotations, so the two-phase search can try each of the three
// choices of phase-1 axis (U/D, F/B, R/L): the same cube viewed from another
// side often solves shorter. A rotation relabels colours so the result still
// parses as a canonical facelet string; moves found on the rotated cube map
// back through faceMap[newFace] = oldFace.
// 1:1 port of src/rotate.ts — no algorithm change.

const cube_mod = @import("cube.zig");
const Cube = cube_mod.Cube;
const FACES = cube_mod.FACES;

const NORMALS: [6][3]i32 = .{
    .{ 0, 1, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 },
    .{ 0, -1, 0 }, .{ -1, 0, 0 }, .{ 0, 0, -1 },
};

/// Cubie position of a facelet (its sticker's corner/edge slot).
fn pos(idx: i32) [3]i32 {
    const f = @divTrunc(idx, 9);
    const r = @divTrunc(@mod(idx, 9), 3);
    const c = @mod(idx, 3);
    switch (f) {
        0 => return .{ c - 1, 1, r - 1 }, // U
        1 => return .{ 1, 1 - r, 1 - c }, // R
        2 => return .{ c - 1, 1 - r, 1 }, // F
        3 => return .{ c - 1, -1, 1 - r }, // D
        4 => return .{ -1, 1 - r, c - 1 }, // L
        else => return .{ 1 - c, 1 - r, -1 }, // B
    }
}

fn faceOfNormal(n: [3]i32) i32 {
    for (NORMALS, 0..) |norm, i| {
        if (norm[0] == n[0] and norm[1] == n[1] and norm[2] == n[2]) return @intCast(i);
    }
    return -1;
}

/// keyOf[(posCode * 6) + normalFace] = facelet index, built at comptime.
const KEY_OF: [27 * 6]i32 = blk: {
    var a: [27 * 6]i32 = undefined;
    for (&a) |*x| x.* = -1;
    for (0..54) |i| {
        const p = pos(@intCast(i));
        const n = NORMALS[@divTrunc(i, 9)];
        const code = (@as(usize, @intCast(p[0] + 1)) * 9 + @as(usize, @intCast(p[1] + 1)) * 3 + @as(usize, @intCast(p[2] + 1))) * 6 + @as(usize, @intCast(faceOfNormal(n)));
        a[code] = @intCast(i);
    }
    break :blk a;
};

fn keyOf(p: [3]i32, n: [3]i32) i32 {
    const code = (@as(usize, @intCast(p[0] + 1)) * 9 + @as(usize, @intCast(p[1] + 1)) * 3 + @as(usize, @intCast(p[2] + 1))) * 6 + @as(usize, @intCast(faceOfNormal(n)));
    return KEY_OF[code];
}

const VecFn = *const fn ([3]i32) [3]i32;
const Rotation = struct { R: VecFn, Rinv: VecFn };

fn idVec(v: [3]i32) [3]i32 {
    return v;
}
fn rxVec(v: [3]i32) [3]i32 {
    return .{ v[0], -v[2], v[1] };
}
fn rxInvVec(v: [3]i32) [3]i32 {
    return .{ v[0], v[2], -v[1] };
}
fn rzVec(v: [3]i32) [3]i32 {
    return .{ -v[1], v[0], v[2] };
}
fn rzInvVec(v: [3]i32) [3]i32 {
    return .{ v[1], -v[0], v[2] };
}

/// The three rotations that put a different axis on top.
pub const ROTATIONS: [3]Rotation = .{
    .{ .R = &idVec, .Rinv = &idVec },
    .{ .R = &rxVec, .Rinv = &rxInvVec },
    .{ .R = &rzVec, .Rinv = &rzInvVec },
};

pub const RotateResult = struct { cube: Cube, faceMap: [6]i32 };

/// Rotate a cube by `rot`; returns the rotated cube + move face map.
pub fn rotateCube(cube: *const Cube, rot: *const Rotation) RotateResult {
    var str: [54]u8 = undefined;
    cube.toFacelets(&str);
    var colorMap: [6]i32 = undefined;
    for (NORMALS, 0..) |n, i| colorMap[i] = faceOfNormal(rot.R(n));
    var out: [54]i32 = undefined;
    for (0..54) |i| {
        const p = rot.Rinv(pos(@intCast(i)));
        const n = rot.Rinv(NORMALS[@divTrunc(i, 9)]);
        const oldColor = str[@intCast(keyOf(p, n))];
        out[i] = colorMap[@intCast(cube_mod.faceIndex(oldColor).?)];
    }
    var faceMap: [6]i32 = undefined;
    for (NORMALS, 0..) |n, i| faceMap[i] = faceOfNormal(rot.Rinv(n));
    const rotated = Cube.fromFaceletIdx(&out) orelse unreachable;
    return .{ .cube = rotated, .faceMap = faceMap };
}

/// Map moves found on a rotated cube back to the original cube's faces.
pub fn unrotateMoves(moves: []const i32, faceMap: *const [6]i32, out: []i32) void {
    for (moves, 0..) |m, i| {
        out[i] = faceMap[@intCast(@divTrunc(m, 3))] * 3 + @mod(m, 3);
    }
}
