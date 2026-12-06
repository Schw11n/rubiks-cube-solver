// bench/bfs_core.zig — Depth-9 truncated FlipUDSlice x Twist pruning table.
//
// Table: 64,430 symmetry classes of the (flip 2048 x slice 495) pair, times
// twist 2,187 -> 140,908,410 entries, 4-bit packed (~70.5 MB). BFS from
// depth 0 to depth 8 marks exact distances 0..9; unmarked entries (15) mean
// "distance >= 10" (admissible by construction).
//
// CORRECTNESS NOTE — the index is (class, twist of the CANONICAL
// representative), NOT (class, raw twist). A symmetry g that maps the
// (flip,slice) pair to its canonical representative also moves the twist,
// so two states with the same class and the same raw twist can have
// different phase-1 distances. The lookup therefore canonicalizes: given
// (f, s, t), find g = sym_to_canon[f,s] (the symmetry mapping the pair to
// its canonical representative), set t_base = twistConj[g][t], and read
// table[class * 2187 + t0].
//
// STABILIZER SUBTLETY (found by the dbg2 check, 2026-12-06): t0 is NOT
// just twistConj[g*][t] for the SMALLEST g* mapping the pair to canonical.
// If the canonical pair has a nontrivial stabilizer, different choices of
// g* give different twists (e.g. canonical pair (0,139) has stabilizer
// {0,1,8,9}, moving twist 460 to {460,1140,169,268}), so "smallest g*"
// maps one cube orbit to up to 4 different table indices and the BFS
// distances go wrong (observed: table=6 vs true=4). The correct canonical
// twist is the MINIMUM over the stabilizer orbit:
//   t0 = min { twistConj[s][t_base] : s in Stab(canon_pair[class]) }.
// The candidate set is the same for every state in a cube orbit (it only
// depends on the orbit), so its minimum is conjugation-invariant and the
// index is well-defined. Only ~3% of classes (2,033 of 64,430) have a
// nontrivial stabilizer, so the fast path (mask == 1) costs nothing.
//
// BFS scheme: per-class frontier bitsets (2187 bits = 35 u64s per class).
// Outer loops are (class, move); the inner loop is over the set twists of
// the class, so writes land in one ~280-byte row at a time. A `seen`
// bitset prevents ever overwriting an earlier (shorter) depth. The 4-bit
// table itself is written once per level from the next frontier. Memory:
// table 70.5 MB + 3 bitsets 54 MB + transition tables ~6 MB + class maps
// ~5 MB + solver tables ~12 MB = ~148 MB, far under the 512 MB limit.
//
// Pure logic only: no printing, no clock, no process exit. All fallible
// steps return a mismatch/error count (0 = ok) so both the native driver
// (bfs.zig) and the WASM driver (bfs_wasm.zig) can use this file.

const std = @import("std");
const cube_mod = @import("cube.zig");
const tables_mod = @import("tables.zig");
const Cube = cube_mod.Cube;
const BASIC = cube_mod.BASIC;

pub const N_FLIP = 2048;
pub const N_SLICE = 495;
pub const N_FS = N_FLIP * N_SLICE; // 1_013_760
pub const N_SYM = 16;
pub const N_TWIST = 2187;
pub const N_CLASS = 64430;
pub const N_STATE: usize = N_CLASS * N_TWIST; // 140_908_410
pub const TABLE_BYTES: usize = (N_STATE + 1) / 2; // 70_454_205
pub const WORDS_PER_ROW = 35; // ceil(2187 / 64)
pub const MAX_DEPTH = 9;
pub const UNMARKED: u8 = 15;

// ---- geometry helpers (copied from bench/sym.zig, verified there) ----
const MID: [12][3]i32 = .{
    .{ 1, 1, 0 }, .{ 0, 1, 1 }, .{ -1, 1, 0 }, .{ 0, 1, -1 },
    .{ 1, -1, 0 }, .{ 0, -1, 1 }, .{ -1, -1, 0 }, .{ 0, -1, -1 },
    .{ 1, 0, 1 }, .{ -1, 0, 1 }, .{ -1, 0, -1 }, .{ 1, 0, -1 },
};
const NORMALS: [6][3]i32 = .{
    .{ 0, 1, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 },
    .{ 0, -1, 0 }, .{ -1, 0, 0 }, .{ 0, 0, -1 },
};

fn faceletPos(idx: i32) [3]i32 {
    const f = @divTrunc(idx, 9);
    const r = @divTrunc(@mod(idx, 9), 3);
    const c = @mod(idx, 3);
    switch (f) {
        0 => return .{ c - 1, 1, r - 1 },
        1 => return .{ 1, 1 - r, 1 - c },
        2 => return .{ c - 1, 1 - r, 1 },
        3 => return .{ c - 1, -1, 1 - r },
        4 => return .{ -1, 1 - r, c - 1 },
        else => return .{ 1 - c, 1 - r, -1 },
    }
}

fn faceOfNormal(n: [3]i32) i32 {
    for (NORMALS, 0..) |norm, i| {
        if (norm[0] == n[0] and norm[1] == n[1] and norm[2] == n[2]) return @intCast(i);
    }
    return -1;
}

fn applyMat(m: [3][3]i32, v: [3]i32) [3]i32 {
    return .{
        m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
        m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
        m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    };
}

fn matDet(m: [3][3]i32) i32 {
    return m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
        m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
        m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
}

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

fn sliceRankAsc(sub: [4]i32) i32 {
    return cnk(11 - sub[3], 1) + cnk(11 - sub[2], 2) + cnk(11 - sub[1], 3) + cnk(11 - sub[0], 4);
}

fn sliceUnrank(s: i32, out: *[4]i32) void {
    var rem = s;
    var x: i32 = 3;
    var n: usize = 0;
    var jj: i32 = 0;
    while (jj <= 11) : (jj += 1) {
        const c = cnk(11 - jj, x + 1);
        if (rem >= c) {
            out[n] = jj;
            n += 1;
            rem -= c;
            x -= 1;
            if (n == 4) break;
        }
    }
}

fn flipDecode(f: i32, eo: *[12]i32) void {
    var v = f;
    var sum: i32 = 0;
    var i: i32 = 10;
    while (i >= 0) : (i -= 1) {
        eo[@intCast(i)] = @mod(v, 2);
        sum += eo[@intCast(i)];
        v = @divTrunc(v, 2);
    }
    eo[11] = @mod(sum, 2);
}

fn flipToE12(f: i32) i32 {
    var eo: [12]i32 = undefined;
    flipDecode(f, &eo);
    var e: i32 = 0;
    for (0..12) |i| e |= eo[i] << @intCast(i);
    return e;
}

fn e12ToFlip(e: i32) i32 {
    var v: i32 = 0;
    var i: i32 = 0;
    while (i <= 10) : (i += 1) {
        const bit = @mod(@divTrunc(e, @as(i32, 1) << @intCast(i)), 2);
        v = 2 * v + bit;
    }
    return v;
}

fn sort4(a: *[4]i32) void {
    var i: usize = 0;
    while (i < 4) : (i += 1) {
        var j: usize = i + 1;
        while (j < 4) : (j += 1) {
            if (a[j] < a[i]) {
                const t = a[i];
                a[i] = a[j];
                a[j] = t;
            }
        }
    }
}

fn twistSet(co: *[8]i32, t: i32) void {
    var v = t;
    var sum: i32 = 0;
    var i: i32 = 6;
    while (i >= 0) : (i -= 1) {
        const o = @mod(v, 3);
        v = @divTrunc(v, 3);
        co[@intCast(i)] = o;
        sum += o;
    }
    co[7] = @mod(3 - @mod(sum, 3), 3);
}

fn twistGet(co: *const [8]i32) i32 {
    var v: i32 = 0;
    for (0..7) |i| v = 3 * v + co[i];
    return v;
}

// ---- symmetry globals (built by buildSymmetry) ----
pub var sym_mat: [N_SYM][3][3]i32 = undefined;
pub var sym_perm: [N_SYM][12]i32 = undefined;
pub var sym_swap: [N_SYM]bool = undefined;
pub var sym_fperm: [N_SYM][54]i32 = undefined;
var slice_trans: [N_SYM][N_SLICE]i32 = undefined;
var bit_perm: [N_SYM][4096]i32 = undefined;
var toggle_mask: [N_SYM][N_SLICE]i32 = undefined;
var e12_of_flip: [N_FLIP]i32 = undefined;
var flip_of_e12: [4096]i32 = undefined;

/// Conjugated flip coordinate of pair (f, s) under symmetry g.
pub fn flipConj(g: usize, f: i32, s: i32) i32 {
    const e = bit_perm[g][@intCast(e12_of_flip[@intCast(f)])] ^ toggle_mask[g][@intCast(s)];
    return flip_of_e12[@intCast(e)];
}

/// Conjugated slice coordinate of slice s under symmetry g.
pub fn sliceConj(g: usize, s: i32) i32 {
    return slice_trans[g][@intCast(s)];
}

/// Geometric conjugation of a cube's facelets under symmetry g.
fn conjugateFacelets(c: *const Cube, g: usize, out: *[54]i32) void {
    var fl: [54]i32 = undefined;
    c.toFaceletIdx(&fl);
    var nfl: [54]i32 = undefined;
    for (0..54) |j| nfl[@intCast(sym_fperm[g][j])] = fl[j];
    for (0..54) |j| {
        const col: usize = @intCast(nfl[j]);
        out[j] = faceOfNormal(applyMat(sym_mat[g], NORMALS[col]));
    }
}

/// Conjugate a whole cube by symmetry g (geometric facelet conjugation +
/// relabelling). Returns null if the result does not parse (never for a
/// valid cube).
pub fn conjugateCube(c: *const Cube, g: usize) ?Cube {
    var rfl: [54]i32 = undefined;
    conjugateFacelets(c, g, &rfl);
    return Cube.fromFaceletIdx(&rfl);
}

// ---- class maps ----
pub var class_of: [N_FS]i32 = undefined;
pub var sym_to_canon: [N_FS]u8 = undefined;
pub var canon_pair: [N_CLASS]i32 = undefined; // f*495+s of the canonical rep
pub var class_count: i32 = 0;

// ---- twist conjugation ----
pub var twist_conj: [N_SYM][N_TWIST]i32 = undefined;
// stab_mask[class]: bitmask of the symmetries fixing canon_pair[class].
// Used for the stabilizer-minimum canonical twist (see header note).
pub var stab_mask: [N_CLASS]u16 = undefined;
// twist_move_conj[g][m][t] = twistConj[g][ twistMove[t][m] ] (one lookup per
// BFS transition instead of two). 16*18*2187 i32 = 2.5 MB.
pub var twist_move_conj: [N_SYM][18][N_TWIST]i32 = undefined;

// ---- class transitions: (class, move) -> (successor class, symmetry) ----
pub var trans_class: [N_CLASS * 18]i32 = undefined;
pub var trans_sym: [N_CLASS * 18]u8 = undefined;

// ---- BFS table + bitsets ----
pub var table: [TABLE_BYTES]u8 = undefined;
var bits_a: [N_CLASS * WORDS_PER_ROW]u64 = undefined;
var bits_b: [N_CLASS * WORDS_PER_ROW]u64 = undefined;
var seen_bits: [N_CLASS * WORDS_PER_ROW]u64 = undefined;
var cur_ptr: *[N_CLASS * WORDS_PER_ROW]u64 = &bits_a;
var next_ptr: *[N_CLASS * WORDS_PER_ROW]u64 = &bits_b;
pub var depth_count: [MAX_DEPTH + 1]i64 = undefined;
pub var total_marked: i64 = 0;
pub var transitions: i64 = 0;

/// Enumerate the 16 D4h matrices and build slice_trans / bit_perm /
/// toggle_mask / e12 maps. Returns error count (0 = ok).
pub fn buildSymmetry() u32 {
    var bad: u32 = 0;
    var g: usize = 0;
    for ([_]i32{ 1, -1 }) |ey| {
        for ([_]bool{ false, true }) |swap| {
            for ([_]i32{ 1, -1 }) |sx| {
                for ([_]i32{ 1, -1 }) |sz| {
                    var m: [3][3]i32 = undefined;
                    const cx: [3]i32 = if (swap) .{ 0, 0, sx } else .{ sx, 0, 0 };
                    const cy: [3]i32 = .{ 0, ey, 0 };
                    const cz: [3]i32 = if (swap) .{ sz, 0, 0 } else .{ 0, 0, sz };
                    for (0..3) |r| {
                        m[r][0] = cx[r];
                        m[r][1] = cy[r];
                        m[r][2] = cz[r];
                    }
                    sym_mat[g] = m;
                    sym_swap[g] = swap;
                    _ = matDet(m);
                    for (0..12) |i| {
                        const mp = applyMat(m, MID[i]);
                        var found: i32 = -1;
                        for (0..12) |j| {
                            if (MID[j][0] == mp[0] and MID[j][1] == mp[1] and MID[j][2] == mp[2]) found = @intCast(j);
                        }
                        if (found < 0) {
                            bad += 1;
                        } else {
                            sym_perm[g][i] = found;
                        }
                    }
                    for (0..54) |j| {
                        const p = faceletPos(@intCast(j));
                        const n = NORMALS[@divTrunc(j, 9)];
                        const mp = applyMat(m, p);
                        const mn = applyMat(m, n);
                        var found: i32 = -1;
                        for (0..54) |k| {
                            if (faceletPos(@intCast(k))[0] == mp[0] and faceletPos(@intCast(k))[1] == mp[1] and faceletPos(@intCast(k))[2] == mp[2] and NORMALS[@divTrunc(k, 9)][0] == mn[0] and NORMALS[@divTrunc(k, 9)][1] == mn[1] and NORMALS[@divTrunc(k, 9)][2] == mn[2]) found = @intCast(k);
                        }
                        if (found < 0) {
                            bad += 1;
                        } else {
                            sym_fperm[g][j] = found;
                        }
                    }
                    g += 1;
                }
            }
        }
    }
    for (0..N_SYM) |gg| {
        var seen_p: [12]bool = undefined;
        for (0..12) |i| seen_p[i] = false;
        for (0..12) |i| {
            const p = sym_perm[gg][i];
            if (seen_p[@intCast(p)]) bad += 1;
            seen_p[@intCast(p)] = true;
            if ((i >= 8) != (p >= 8)) bad += 1;
        }
    }
    for (0..N_SYM) |gg| {
        for (0..N_SLICE) |s| {
            var sub: [4]i32 = undefined;
            sliceUnrank(@intCast(s), &sub);
            var mapped: [4]i32 = undefined;
            for (0..4) |k| mapped[k] = sym_perm[gg][@intCast(sub[k])];
            sort4(&mapped);
            slice_trans[gg][s] = sliceRankAsc(mapped);
            var mask: i32 = 0;
            if (sym_swap[gg]) {
                for (0..12) |pp| {
                    var in_s = false;
                    for (sub) |q| {
                        if (q == @as(i32, @intCast(pp))) in_s = true;
                    }
                    const is_mid = pp >= 8;
                    if (in_s != is_mid) mask |= @as(i32, 1) << @intCast(sym_perm[gg][pp]);
                }
            }
            toggle_mask[gg][s] = mask;
        }
        for (0..4096) |e| {
            var pe: i32 = 0;
            for (0..12) |i| {
                if (@mod(@divTrunc(@as(i32, @intCast(e)), @as(i32, 1) << @intCast(i)), 2) == 1) {
                    pe |= @as(i32, 1) << @intCast(sym_perm[gg][i]);
                }
            }
            bit_perm[gg][e] = pe;
        }
    }
    for (0..N_FLIP) |f| e12_of_flip[f] = flipToE12(@intCast(f));
    for (0..4096) |e| flip_of_e12[e] = e12ToFlip(@intCast(e));
    return bad;
}

/// Facelet ground-truth validation of the conjugation action (same check as
/// bench/sym.zig section 5). Returns mismatch count (0 = ok).
pub fn validateFacelet() u32 {
    var bad: u32 = 0;
    const test_flips = [_]i32{ 0, 1, 2, 1023, 2047, 1234 };
    for (0..N_SYM) |gg| {
        for (0..N_SLICE) |s| {
            for (test_flips) |f| {
                const c = testCube(f, @intCast(s));
                var rfl: [54]i32 = undefined;
                conjugateFacelets(&c, gg, &rfl);
                const c2 = Cube.fromFaceletIdx(&rfl) orelse {
                    bad += 1;
                    continue;
                };
                const flip2 = tables_mod.flipOf(&c2);
                const slice2 = @divTrunc(tables_mod.FRtoBRof(&c2), 24);
                if (flip2 != flipConj(gg, f, @intCast(s)) or slice2 != slice_trans[gg][s]) bad += 1;
            }
        }
    }
    return bad;
}

fn testCube(f: i32, s: i32) Cube {
    var sub: [4]i32 = undefined;
    sliceUnrank(s, &sub);
    var ep: [12]i32 = undefined;
    var a: i32 = 0;
    var b: i32 = 8;
    for (0..12) |i| {
        var in_slice = false;
        for (sub) |p| {
            if (p == @as(i32, @intCast(i))) in_slice = true;
        }
        if (in_slice) {
            ep[i] = b;
            b += 1;
        } else {
            ep[i] = a;
            a += 1;
        }
    }
    var inv: i32 = 0;
    for (0..12) |i| {
        for (i + 1..12) |j| {
            if (ep[i] > ep[j]) inv += 1;
        }
    }
    if (@mod(inv, 2) == 1) {
        var first: ?usize = null;
        var second: ?usize = null;
        for (0..12) |i| {
            var in_slice = false;
            for (sub) |p| {
                if (p == @as(i32, @intCast(i))) in_slice = true;
            }
            if (!in_slice) {
                if (first == null) {
                    first = i;
                } else {
                    second = i;
                    break;
                }
            }
        }
        const t = ep[first.?];
        ep[first.?] = ep[second.?];
        ep[second.?] = t;
    }
    var eo: [12]i32 = undefined;
    flipDecode(f, &eo);
    return Cube{
        .cp = .{ 0, 1, 2, 3, 4, 5, 6, 7 },
        .co = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
        .ep = ep,
        .eo = eo,
    };
}

/// Build class_of / sym_to_canon / canon_pair in one pass over all pairs.
/// Returns the class count (must be 64430).
pub fn buildClassMaps() i32 {
    var count: i32 = 0;
    for (0..N_FLIP) |f| {
        for (0..N_SLICE) |s| {
            const idx: i32 = @intCast(f * N_SLICE + s);
            var canon: i32 = std.math.maxInt(i32);
            var gstar: u8 = 0;
            for (0..N_SYM) |gg| {
                const img = flipConj(gg, @intCast(f), @intCast(s)) * N_SLICE + slice_trans[gg][s];
                if (img < canon) {
                    canon = img;
                    gstar = @intCast(gg);
                }
            }
            if (canon == idx) {
                canon_pair[@intCast(count)] = idx;
                class_of[@intCast(idx)] = count;
                sym_to_canon[@intCast(idx)] = gstar;
                count += 1;
            } else {
                class_of[@intCast(idx)] = class_of[@intCast(canon)];
                sym_to_canon[@intCast(idx)] = gstar;
            }
        }
    }
    class_count = count;
    return count;
}

/// Build twistConj[g][t] geometrically: cube with twist t (identity
/// permutation), conjugated by g, twist read back. Returns error count
/// (parse failures + non-permutation maps).
pub fn buildTwistConj() u32 {
    var bad: u32 = 0;
    for (0..N_SYM) |g| {
        for (0..N_TWIST) |t| {
            var c = Cube{};
            twistSet(&c.co, @intCast(t));
            var rfl: [54]i32 = undefined;
            conjugateFacelets(&c, g, &rfl);
            const c2 = Cube.fromFaceletIdx(&rfl) orelse {
                bad += 1;
                twist_conj[g][t] = -1;
                continue;
            };
            twist_conj[g][t] = twistGet(&c2.co);
        }
        var seen: [N_TWIST]bool = undefined;
        @memset(seen[0..], false);
        for (0..N_TWIST) |t| {
            const v = twist_conj[g][t];
            if (v < 0 or v >= N_TWIST) {
                bad += 1;
            } else if (seen[@intCast(v)]) {
                bad += 1;
            } else {
                seen[@intCast(v)] = true;
            }
        }
    }
    return bad;
}

/// Twist-conjugation independence check: twistConj[g][t] must not depend on
/// the corner permutation. Conjugate cubes with twist t under random corner
/// permutations and compare against the identity-permutation result.
/// Returns mismatch count (0 = ok). Needs a deterministic RNG seed.
pub fn checkTwistIndependence(trials_per_g: i32, seed: u64) u32 {
    var bad: u32 = 0;
    var st: u64 = seed;
    const rnd = struct {
        fn next(s: *u64) u64 {
            s.* = s.* *% 6364136223846793005 +% 1442695040888963407;
            return s.* >> 33;
        }
    }.next;
    for (0..N_SYM) |g| {
        var tr: i32 = 0;
        while (tr < trials_per_g) : (tr += 1) {
            const t: i32 = @intCast(rnd(&st) % N_TWIST);
            var perm: [8]i32 = .{ 0, 1, 2, 3, 4, 5, 6, 7 };
            var i: usize = 8;
            while (i > 1) : (i -= 1) {
                const j: usize = @intCast(rnd(&st) % @as(u64, @intCast(i)));
                const tmp = perm[i - 1];
                perm[i - 1] = perm[j];
                perm[j] = tmp;
            }
            var c = Cube{};
            c.cp = perm;
            twistSet(&c.co, t);
            var rfl: [54]i32 = undefined;
            conjugateFacelets(&c, g, &rfl);
            const c2 = Cube.fromFaceletIdx(&rfl) orelse {
                bad += 1;
                continue;
            };
            if (twistGet(&c2.co) != twist_conj[g][@intCast(t)]) bad += 1;
        }
    }
    return bad;
}

/// Build stab_mask: for each class, the symmetries fixing its canonical
/// pair. Returns error count (identity must fix every pair).
pub fn buildStabMask() u32 {
    var bad: u32 = 0;
    for (0..N_CLASS) |cc| {
        const pair = canon_pair[cc];
        const f0 = @divTrunc(pair, N_SLICE);
        const s0 = @mod(pair, N_SLICE);
        var mask: u16 = 0;
        for (0..N_SYM) |g| {
            if (flipConj(g, f0, s0) == f0 and slice_trans[g][@intCast(s0)] == s0) {
                mask |= @as(u16, 1) << @intCast(g);
            }
        }
        stab_mask[cc] = mask;
        if ((mask & 1) == 0) bad += 1;
    }
    return bad;
}

/// Canonical twist: minimum of twistConj[s][t_base] over the stabilizer of
/// the class's canonical pair. Conjugation-invariant by construction (the
/// candidate set depends only on the cube's orbit). Fast path when the
/// stabilizer is trivial (mask == 1, ~97% of classes).
pub fn canonTwist(class: i32, t_base: i32) i32 {
    const mask = stab_mask[@intCast(class)];
    if (mask == 1) return t_base;
    var best = t_base;
    var mm = mask;
    while (mm != 0) {
        const gg: usize = @ctz(mm);
        const v = twist_conj[gg][@intCast(t_base)];
        if (v < best) best = v;
        mm &= mm - 1;
    }
    return best;
}

/// Empirical check that twistConj is a group homomorphism:
/// twistConj[g1*g2] == twistConj[g1] o twistConj[g2]. Returns mismatch count.
pub fn checkTwistHomomorphism() u32 {
    var bad: u32 = 0;
    for (0..N_SYM) |g1| {
        for (0..N_SYM) |g2| {
            var prod: [3][3]i32 = undefined;
            for (0..3) |r| {
                for (0..3) |cc| {
                    var v: i32 = 0;
                    for (0..3) |k| v += sym_mat[g1][r][k] * sym_mat[g2][k][cc];
                    prod[r][cc] = v;
                }
            }
            var g12: i32 = -1;
            for (0..N_SYM) |g| {
                var eq = true;
                for (0..3) |r| {
                    for (0..3) |cc| {
                        if (sym_mat[g][r][cc] != prod[r][cc]) eq = false;
                    }
                }
                if (eq) g12 = @intCast(g);
            }
            if (g12 < 0) {
                bad += 1;
                continue;
            }
            for (0..N_TWIST) |t| {
                if (twist_conj[@intCast(g12)][t] != twist_conj[g1][@intCast(twist_conj[g2][t])]) bad += 1;
            }
        }
    }
    return bad;
}

/// Build trans_class / trans_sym and twist_move_conj. Returns error count.
pub fn buildTrans() u32 {
    var bad: u32 = 0;
    for (0..N_CLASS) |cc| {
        const pair = canon_pair[cc];
        const f0 = @divTrunc(pair, N_SLICE);
        const s0 = @mod(pair, N_SLICE);
        for (0..18) |m| {
            const f1 = tables_mod.flip[@intCast(f0 * 18 + @as(i32, @intCast(m)))];
            const s1 = tables_mod.sliceMove[@intCast(s0 * 18 + @as(i32, @intCast(m)))];
            const idx1 = f1 * N_SLICE + s1;
            trans_class[cc * 18 + m] = class_of[@intCast(idx1)];
            trans_sym[cc * 18 + m] = sym_to_canon[@intCast(idx1)];
        }
    }
    for (0..N_SYM) |g| {
        for (0..18) |m| {
            for (0..N_TWIST) |t| {
                const t1 = tables_mod.twist[@intCast(@as(i32, @intCast(t)) * 18 + @as(i32, @intCast(m)))];
                const t2 = twist_conj[g][@intCast(t1)];
                if (t2 < 0 or t2 >= N_TWIST) bad += 1;
                twist_move_conj[g][m][t] = t2;
            }
        }
    }
    // Sanity: solved class must be 0 with canonical pair (0,0).
    if (class_count != N_CLASS) bad += 1;
    if (canon_pair[0] != 0) bad += 1;
    return bad;
}

// ---- 4-bit table access ----
pub fn tableGet(idx: usize) u8 {
    const byte = table[idx >> 1];
    return if ((idx & 1) == 0) byte & 0x0F else byte >> 4;
}

fn tableSet(idx: usize, v: u8) void {
    if ((idx & 1) == 0) {
        table[idx >> 1] = (table[idx >> 1] & 0xF0) | v;
    } else {
        table[idx >> 1] = (table[idx >> 1] & 0x0F) | (v << 4);
    }
}

/// Canonicalized lookup: exact phase-1 distance (0..9) or 15 (>= 10).
pub fn lookup(f: i32, s: i32, t: i32) u8 {
    const idx = f * N_SLICE + s;
    const c = class_of[@intCast(idx)];
    const g = sym_to_canon[@intCast(idx)];
    const t_base = twist_conj[@intCast(g)][@intCast(t)];
    const t0 = canonTwist(c, t_base);
    return tableGet(@intCast(c * N_TWIST + t0));
}

fn bitIsSet(bits: []const u64, class: usize, twist: i32) bool {
    const w: usize = @intCast(@divTrunc(twist, 64));
    const b: u6 = @intCast(@mod(twist, 64));
    return (bits[class * WORDS_PER_ROW + w] >> b) & 1 == 1;
}

fn bitSet(bits: []u64, class: usize, twist: i32) void {
    const w: usize = @intCast(@divTrunc(twist, 64));
    const b: u6 = @intCast(@mod(twist, 64));
    bits[class * WORDS_PER_ROW + w] |= @as(u64, 1) << b;
}

/// The BFS. Expands levels 0..8, marking depths 0..9. Fills depth_count,
/// total_marked, transitions.
pub fn bfs() void {
    @memset(table[0..], 0xFF);
    @memset(cur_ptr[0..], 0);
    @memset(next_ptr[0..], 0);
    @memset(seen_bits[0..], 0);
    for (0..MAX_DEPTH + 1) |i| depth_count[i] = 0;
    total_marked = 0;
    transitions = 0;
    bitSet(cur_ptr[0..], 0, 0);
    bitSet(seen_bits[0..], 0, 0);
    tableSet(0, 0);
    depth_count[0] = 1;
    total_marked = 1;

    var depth: i32 = 0;
    while (depth < MAX_DEPTH) : (depth += 1) {
        var level_new: i64 = 0;
        var level_trans: i64 = 0;
        for (0..N_CLASS) |cc| {
            // Extract the set twists of this class's current frontier once.
            var list: [N_TWIST]i32 = undefined;
            var n: usize = 0;
            for (0..WORDS_PER_ROW) |w| {
                var word = cur_ptr[cc * WORDS_PER_ROW + w];
                while (word != 0) {
                    const b = @ctz(word);
                    list[n] = @intCast(w * 64 + b);
                    n += 1;
                    word &= word - 1;
                }
            }
            if (n == 0) continue;
            for (0..18) |m| {
                const c2: usize = @intCast(trans_class[cc * 18 + m]);
                const g2: usize = @intCast(trans_sym[cc * 18 + m]);
                for (0..n) |k| {
                    const t_base = twist_move_conj[g2][m][@intCast(list[k])];
                    // Stabilizer-minimum canonical twist (see header note).
                    const t2 = canonTwist(@intCast(c2), t_base);
                    level_trans += 1;
                    if (!bitIsSet(seen_bits[0..], c2, t2)) {
                        bitSet(seen_bits[0..], c2, t2);
                        bitSet(next_ptr[0..], c2, t2);
                        level_new += 1;
                    }
                }
            }
        }
        transitions += level_trans;
        // Write the new frontier into the table with depth+1.
        for (0..N_CLASS) |cc| {
            for (0..WORDS_PER_ROW) |w| {
                var word = next_ptr[cc * WORDS_PER_ROW + w];
                while (word != 0) {
                    const b = @ctz(word);
                    const t2: i32 = @intCast(w * 64 + b);
                    tableSet(cc * @as(usize, N_TWIST) + @as(usize, @intCast(t2)), @intCast(depth + 1));
                    word &= word - 1;
                }
            }
        }
        depth_count[@intCast(depth + 1)] = level_new;
        total_marked += level_new;
        // Swap cur/next (pointer swap, no copying) and clear the new next.
        const tmp = cur_ptr;
        cur_ptr = next_ptr;
        next_ptr = tmp;
        @memset(next_ptr[0..], 0);
        if (level_new == 0) break;
    }
}

/// FNV-1a 64-bit checksum over the packed table bytes (for native/WASM
/// cross-checks that the two builds produced the identical table).
pub fn tableChecksum() u64 {
    var h: u64 = 0xcbf29ce484222325;
    // NOTE: iterate a SLICE — `for (table)` over the array value would copy
    // the 70 MB array onto the stack and overflow it (8 MB default).
    for (table[0..]) |b| {
        h ^= b;
        h *%= 0x100000001b3;
    }
    return h;
}

/// Admissibility sample: for n random (flip, slice, twist) triples, a
/// marked table value must be >= max(sliceTwist, sliceFlip). Returns the
/// number of violations (any violation = overestimate = fatal bug).
pub fn admissibilitySample(n: i32, seed: u64) u32 {
    var bad: u32 = 0;
    var st: u64 = seed;
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        st = st *% 6364136223846793005 +% 1442695040888963407;
        const f: i32 = @intCast((st >> 33) % N_FLIP);
        st = st *% 6364136223846793005 +% 1442695040888963407;
        const s: i32 = @intCast((st >> 33) % N_SLICE);
        st = st *% 6364136223846793005 +% 1442695040888963407;
        const t: i32 = @intCast((st >> 33) % N_TWIST);
        const v = lookup(f, s, t);
        if (v != UNMARKED) {
            const a = tables_mod.sliceTwist[@intCast(N_SLICE * t + s)];
            const b = tables_mod.sliceFlip[@intCast(N_SLICE * f + s)];
            const mx = if (a > b) a else b;
            if (v < mx) bad += 1;
        }
    }
    return bad;
}

// ---- IDDFS exactness check (independent of the new table) ----
var iddfs_nodes: i64 = 0;
var iddfs_cap: i64 = 0;
var iddfs_cap_hit: bool = false;

fn iddfsDfs(f: i32, s: i32, t: i32, rem: i32, last: i32) bool {
    if (f == 0 and s == 0 and t == 0) return true;
    if (rem == 0) return false;
    const a = tables_mod.sliceTwist[@intCast(N_SLICE * t + s)];
    const b = tables_mod.sliceFlip[@intCast(N_SLICE * f + s)];
    const h = if (a > b) a else b;
    if (h > rem) return false;
    iddfs_nodes += 1;
    if (iddfs_nodes > iddfs_cap) {
        iddfs_cap_hit = true;
        return false;
    }
    const next = tables_mod.NEXT1[@intCast(last)];
    for (0..next.len) |k| {
        const m = next.moves[k];
        const f1 = tables_mod.flip[@intCast(f * 18 + m)];
        const s1 = tables_mod.sliceMove[@intCast(s * 18 + m)];
        const t1 = tables_mod.twist[@intCast(t * 18 + m)];
        if (iddfsDfs(f1, s1, t1, rem - 1, @divTrunc(m, 3))) return true;
        if (iddfs_cap_hit) return false;
    }
    return false;
}

/// True optimal phase-1 distance of (f, s, t) by iterative deepening with
/// the split tables as heuristic. Returns -1 if the node cap is hit, -2 if
/// no solution is found within depth 12 (should never happen).
pub fn iddfsOptimal(f: i32, s: i32, t: i32, cap: i64) i32 {
    const a = tables_mod.sliceTwist[@intCast(N_SLICE * t + s)];
    const b = tables_mod.sliceFlip[@intCast(N_SLICE * f + s)];
    var limit: i32 = if (a > b) a else b;
    while (limit <= 12) : (limit += 1) {
        iddfs_nodes = 0;
        iddfs_cap = cap;
        iddfs_cap_hit = false;
        if (iddfsDfs(f, s, t, limit, 6)) return limit;
        if (iddfs_cap_hit) return -1;
    }
    return -2;
}

pub fn iddfsNodes() i64 {
    return iddfs_nodes;
}

// ---- solver integration (Increment 1) ----
// This file is a copy of bench/bfs_core.zig plus the init wrapper below.
// Build the full table once; requires tables.initTables() first.
// Idempotent. big_status is 0 on success, else the first failing step:
// 1 symmetry, 2 class maps (count != 64430), 3 twistConj, 4 stabMask,
// 5 transitions.
pub var big_built: bool = false;
pub var big_status: i32 = -1;

pub fn initBigTable() void {
    if (big_built) return;
    var st: i32 = -1;
    if (buildSymmetry() != 0) {
        st = 1;
    } else if (buildClassMaps() != N_CLASS) {
        st = 2;
    } else if (buildTwistConj() != 0) {
        st = 3;
    } else if (buildStabMask() != 0) {
        st = 4;
    } else if (buildTrans() != 0) {
        st = 5;
    } else {
        bfs();
        st = 0;
    }
    big_status = st;
    big_built = true;
}
