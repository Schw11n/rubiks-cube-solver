// Kociemba two-phase search (IDA*): phase 1 reaches the subgroup
// <U, D, R2, F2, L2, B2> (oriented, slice edges in place), phase 2 solves
// inside it. Unlike a first-solution search, this keeps looking for shorter
// solutions until its deterministic node budget is spent.
// 1:1 port of src/search.ts (hot-loop refactor) — no algorithm change.
//
// - phase1/phase2 are module-level functions over one explicit state object.
// - Phase-2 coordinates are NOT maintained in the hot loop: they are
//   computed once, by replaying the path, when the recursion reaches
//   togo == 2, and maintained normally for the last two levels only.
// - Precomputed base offsets in the phase-1 loop.

const tables = @import("tables.zig");
const cube_mod = @import("cube.zig");
const bigtable = @import("bigtable.zig");
const Cube = cube_mod.Cube;
const T = tables;

pub const SolveOpts = struct {
    maxLength: i32 = 22,
    nodes: i64 = 4_000_000_000_000,
    d2max: i32 = 10,
    p2quota: i64 = 250_000,
    d1min: i32 = 0,
    d1max: i32 = 22,
};

pub const SolveResult = struct {
    moves: [64]i32 = undefined,
    moves_len: i32 = -1,
    nodes: i64 = 0,
    complete: bool = false,
    p2cuts: i32 = 0,
};

const State = struct {
    maxLength: i32,
    budget: i64,
    d2max: i32,
    p2quota: i64,
    path: [64]i32 = undefined,
    best: [64]i32 = undefined,
    bestLen: i32,
    spent: i64 = 0,
    stop: bool = false,
    p2Limit: i64 = std.math.maxInt(i64),
    p2cut: bool = false,
    p2cuts: i32 = 0,
    // Phase-2 coordinates of the root cube, for the togo==2 replay.
    rootUrf: i32 = 0,
    rootFr: i32 = 0,
    rootParity: i32 = 0,
    rootUul: i32 = 0,
    rootUdf: i32 = 0,
};

const std = @import("std");

/// Phase-1 distance (Increment 1): the FlipUDSlice x Twist table gives the
/// exact distance 0..9, unmarked (15) means >= 10. The big table lives in
/// 70.5 MB, so a lookup costs a DRAM miss; the split tables live in ~2 MB
/// and are cache-resident. Lazy evaluation keeps the search IDENTICAL while
/// skipping the big lookup whenever the cheap bound already decides:
///   - cheap max > togo: prune on the cheap bound alone (exact >= cheap).
///   - togo == 0: cheap max == 0 iff the cube is phase-1 solved.
/// Otherwise the big table is consulted. Falls back to the split tables
/// when the big table was not built successfully (status != 0).
fn dist1(flip: i32, twist: i32, slice: i32, togo: i32) i32 {
    const a = T.sliceFlip[@intCast(T.N_SLICE * flip + slice)];
    const b = T.sliceTwist[@intCast(T.N_SLICE * twist + slice)];
    const m = if (a > b) a else b;
    if (bigtable.big_status != 0) return m;
    if (m > togo) return m;
    if (togo == 0) return 0; // m == 0 here (m > 0 handled above)
    const v = bigtable.lookup(flip, slice, twist);
    if (v != bigtable.UNMARKED) return v;
    // Unmarked: true distance >= 10; take the max (never underestimates).
    return if (m < 10) 10 else m;
}

fn dist2(urtodf: i32, urftodlf: i32, frtobr: i32, parity: i32) i32 {
    const a = T.sliceURtoDFParity[@intCast((T.N_SLICE2 * urtodf + frtobr) * 2 + parity)];
    const b = T.sliceURFtoDLFParity[@intCast((T.N_SLICE2 * urftodlf + frtobr) * 2 + parity)];
    return if (a > b) a else b;
}

fn phase2(S: *State, depth: i32, togo: i32, urtodf: i32, urftodlf: i32, frtobr: i32, parity: i32, last: i32) bool {
    S.spent += 1;
    if (S.spent > S.budget) {
        S.stop = true;
        return false;
    }
    if (S.spent > S.p2Limit) {
        S.p2cut = true;
        return false;
    }
    if (togo == 0) return dist2(urtodf, urftodlf, frtobr, parity) == 0;
    if (dist2(urtodf, urftodlf, frtobr, parity) > togo) return false;
    const next = T.NEXT2[@intCast(last)];
    for (0..next.len) |k| {
        const m: i32 = next.moves[k];
        S.path[@intCast(depth)] = m;
        if (phase2(S, depth + 1, togo - 1,
            T.URtoDF[@intCast(urtodf * 18 + m)],
            T.URFtoDLF[@intCast(urftodlf * 18 + m)],
            T.FRtoBR[@intCast(frtobr * 18 + m)],
            T.PARITY_MOVE[@intCast(parity)][@intCast(m)],
            @divTrunc(m, 3))) return true;
        if (S.stop or S.p2cut) return false;
    }
    return false;
}

fn startPhase2(S: *State, d1: i32, urftodlf: i32, frtobr: i32, parity: i32, urtoul: i32, ubtodf: i32) void {
    const urtodf = T.merge[@intCast(urtoul * 336 + ubtodf)];
    const last: i32 = if (d1 == 0) 6 else @divTrunc(S.path[@intCast(d1 - 1)], 3);
    const d2min = dist2(urtodf, urftodlf, frtobr, parity);
    S.p2Limit = S.spent + @max(@as(i64, 20000), @min(@divTrunc(S.budget - S.spent, 8), S.p2quota));
    S.p2cut = false;
    var d2 = d2min;
    while (d2 <= S.d2max and d1 + d2 < S.bestLen) : (d2 += 1) {
        if (phase2(S, d1, d2, urtodf, urftodlf, frtobr, parity, last)) {
            const len: usize = @intCast(d1 + d2);
            @memcpy(S.best[0..len], S.path[0..len]);
            S.bestLen = d1 + d2;
            return;
        }
        if (S.stop) return;
        if (S.p2cut) {
            S.p2cuts += 1;
            return;
        }
    }
}

const P2Coords = struct { urftodlf: i32, frtobr: i32, parity: i32, urtoul: i32, ubtodf: i32 };

/// Replay the phase-2 coordinates for the path taken so far (path[0..depth-1])
/// starting from the root cube's coordinates. Only called at togo == 2.
fn replayP2(S: *State, depth: i32) P2Coords {
    var urftodlf = S.rootUrf;
    var frtobr = S.rootFr;
    var parity = S.rootParity;
    var urtoul = S.rootUul;
    var ubtodf = S.rootUdf;
    for (0..@intCast(depth)) |i| {
        const m = S.path[i];
        urftodlf = T.URFtoDLF[@intCast(urftodlf * 18 + m)];
        frtobr = T.FRtoBR[@intCast(frtobr * 18 + m)];
        parity = T.PARITY_MOVE[@intCast(parity)][@intCast(m)];
        urtoul = T.URtoUL[@intCast(urtoul * 18 + m)];
        ubtodf = T.UBtoDF[@intCast(ubtodf * 18 + m)];
    }
    return .{ .urftodlf = urftodlf, .frtobr = frtobr, .parity = parity, .urtoul = urtoul, .ubtodf = ubtodf };
}

/// Phase-1 recursion. The five phase-2 coordinates are only live when
/// `hasP2` is true (togo <= 2); above that they are dummy and skipped.
fn phase1(S: *State, depth: i32, togo: i32, flip: i32, twist: i32, slice: i32, last: i32,
    urftodlf_in: i32, frtobr_in: i32, parity_in: i32, urtoul_in: i32, ubtodf_in: i32, hasP2_in: bool) void
{
    S.spent += 1;
    if (S.spent > S.budget) {
        S.stop = true;
        return;
    }
    if (togo == 0) {
        if (dist1(flip, twist, slice, 0) == 0 and (depth == 0 or T.IN_MOVES2[@intCast(S.path[@intCast(depth - 1)])] == 0)) {
            var urftodlf = urftodlf_in;
            var frtobr = frtobr_in;
            var parity = parity_in;
            var urtoul = urtoul_in;
            var ubtodf = ubtodf_in;
            if (!hasP2_in) {
                const r = replayP2(S, depth);
                urftodlf = r.urftodlf;
                frtobr = r.frtobr;
                parity = r.parity;
                urtoul = r.urtoul;
                ubtodf = r.ubtodf;
            }
            startPhase2(S, depth, urftodlf, frtobr, parity, urtoul, ubtodf);
        }
        return;
    }
    if (dist1(flip, twist, slice, togo) > togo) return;
    var urftodlf = urftodlf_in;
    var frtobr = frtobr_in;
    var parity = parity_in;
    var urtoul = urtoul_in;
    var ubtodf = ubtodf_in;
    var hasP2 = hasP2_in;
    if (!hasP2 and togo <= 2) {
        const r = replayP2(S, depth);
        urftodlf = r.urftodlf;
        frtobr = r.frtobr;
        parity = r.parity;
        urtoul = r.urtoul;
        ubtodf = r.ubtodf;
        hasP2 = true;
    }
    const next = T.NEXT1[@intCast(last)];
    const flipBase = flip * 18;
    const twistBase = twist * 18;
    const sliceBase = slice * 18;
    const urfBase = urftodlf * 18;
    const frBase = frtobr * 18;
    const uulBase = urtoul * 18;
    const udfBase = ubtodf * 18;
    for (0..next.len) |k| {
        const m: i32 = next.moves[k];
        S.path[@intCast(depth)] = m;
        if (hasP2) {
            phase1(S, depth + 1, togo - 1,
                T.flip[@intCast(flipBase + m)],
                T.twist[@intCast(twistBase + m)],
                T.sliceMove[@intCast(sliceBase + m)],
                @divTrunc(m, 3),
                T.URFtoDLF[@intCast(urfBase + m)],
                T.FRtoBR[@intCast(frBase + m)],
                T.PARITY_MOVE[@intCast(parity)][@intCast(m)],
                T.URtoUL[@intCast(uulBase + m)],
                T.UBtoDF[@intCast(udfBase + m)],
                true);
        } else {
            phase1(S, depth + 1, togo - 1,
                T.flip[@intCast(flipBase + m)],
                T.twist[@intCast(twistBase + m)],
                T.sliceMove[@intCast(sliceBase + m)],
                @divTrunc(m, 3),
                0, 0, 0, 0, 0, false);
        }
        if (S.stop) return;
    }
}

/// Shortest solution found within `maxLength` moves and `nodes` search nodes.
/// Deterministic: the budget counts search nodes, never the clock.
/// `d2max` caps phase-2 depth; `p2quota` caps the nodes a single startPhase2
/// call may spend. `complete` is true when the d1 loop finished without
/// exhausting the budget: the returned best is then the shortest solution
/// (within the d2 cap) for this cube.
pub fn solve(cube: *const Cube, opts: SolveOpts) SolveResult {
    T.initTables();
    bigtable.initBigTable();
    var S = State{
        .maxLength = opts.maxLength,
        .budget = opts.nodes,
        .d2max = opts.d2max,
        .p2quota = opts.p2quota,
        .bestLen = opts.maxLength + 1,
    };
    const flip0 = T.flipOf(cube);
    const twist0 = T.twistOf(cube);
    const frtobr0 = T.FRtoBRof(cube);
    const slice0 = @divTrunc(frtobr0, 24);
    S.rootUrf = T.URFtoDLFof(cube);
    S.rootFr = frtobr0;
    S.rootParity = T.cornerParity(cube);
    S.rootUul = T.URtoULof(cube);
    S.rootUdf = T.UBtoDFof(cube);

    var d1 = opts.d1min;
    while (d1 <= opts.d1max and d1 < S.bestLen and !S.stop) : (d1 += 1) {
        phase1(&S, 0, d1, flip0, twist0, slice0, 6, 0, 0, 0, 0, 0, false);
    }
    var res = SolveResult{
        .moves_len = -1,
        .nodes = @min(S.spent, S.budget),
        .complete = !S.stop,
        .p2cuts = S.p2cuts,
    };
    if (S.bestLen <= opts.maxLength) {
        res.moves_len = S.bestLen;
        @memcpy(res.moves[0..@intCast(S.bestLen)], S.best[0..@intCast(S.bestLen)]);
    }
    return res;
}
