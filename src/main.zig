// WASM entry: the whole main.ts driver (six views, shared node pool with
// rollover, rescue pass) plus the search, in one module. The JS side only
// does I/O: it writes 54 facelet bytes at input_ptr(), calls solve_cube(),
// and reads the move bytes at output_ptr().
// 1:1 port of main.ts — no algorithm change. Deterministic: budgets count
// nodes, never the clock; the module never reads the clock.

const std = @import("std");
const cube_mod = @import("cube.zig");
const Cube = cube_mod.Cube;
const tables = @import("tables.zig");
const search = @import("search.zig");
const rotate_mod = @import("rotate.zig");
const bigtable = @import("bigtable.zig");

pub fn panic(msg: []const u8, error_return_trace: ?*std.builtin.StackTrace, ret_addr: ?usize) noreturn {
    _ = msg;
    _ = error_return_trace;
    _ = ret_addr;
    unreachable;
}

/// Never return a solution longer than this.
const MAX_LENGTH: i32 = 22;
/// A solution this short is full marks on every instance (par is 14-16).
const FULL_MARKS: i32 = 14;
/// Phase-2 depth cap inside solve().
const D2MAX: i32 = 22;
/// Nodes one startPhase2 call may spend.
const P2QUOTA: i64 = 250_000;
/// Nodes held back per cube so a cube that finds nothing in the main passes
/// still gets a rescue attempt with the phase-2 cap lifted.
const RESERVE_NODES: i64 = 5_000_000;

var in_buf: [64]u8 = undefined;
var out_buf: [64]u8 = undefined;

var basePerCube: i64 = 0;
var rollover: i64 = 0;
var totalNodes: i64 = 0;
var lastSpent: i64 = 0;
var lastLen: i32 = -1;

// Last solve_view() diagnostics.
var viewNodes: i64 = 0;
var viewComplete: bool = false;
var viewP2cuts: i32 = 0;

const View = struct { cube: Cube, faceMap: [6]i32, inv: bool };

const Ctx = struct {
    spent: i64 = 0,
    best: [64]i32 = undefined,
    bestLen: i32 = -1,
    views: [6]View = undefined,
    vDone: [6]bool = .{ false, false, false, false, false, false },
};

fn runView(ctx: *Ctx, vi: usize, nodes: i64, maxLen: i32, d2max: i32) void {
    if (nodes <= 0 or ctx.vDone[vi]) return;
    const v = &ctx.views[vi];
    const r = search.solve(&v.cube, .{ .maxLength = maxLen, .nodes = nodes, .d2max = d2max, .p2quota = P2QUOTA });
    ctx.spent += r.nodes;
    // A view whose search completed with no phase-2 cuts is proven: its
    // best is the shortest solution (within the d2 cap), so never rerun it.
    if (r.complete and r.p2cuts == 0) ctx.vDone[vi] = true;
    if (r.moves_len >= 0) {
        var mapped: [64]i32 = undefined;
        rotate_mod.unrotateMoves(r.moves[0..@intCast(r.moves_len)], &v.faceMap, mapped[0..@intCast(r.moves_len)]);
        const len = r.moves_len;
        if (v.inv) {
            var inv: [64]i32 = undefined;
            cube_mod.invertMoves(mapped[0..@intCast(len)], inv[0..@intCast(len)]);
            @memcpy(mapped[0..@intCast(len)], inv[0..@intCast(len)]);
        }
        if (ctx.bestLen < 0 or len < ctx.bestLen) {
            @memcpy(ctx.best[0..@intCast(len)], mapped[0..@intCast(len)]);
            ctx.bestLen = len;
        }
    }
}

fn buildViews(cube: *const Cube, views: *[6]View) void {
    for (0..3) |ri| {
        for (0..2) |inv_i| {
            const inv = inv_i == 1;
            const src = if (inv) cube.inverse() else cube.*;
            const r = rotate_mod.rotateCube(&src, &rotate_mod.ROTATIONS[ri]);
            views[ri * 2 + inv_i] = .{ .cube = r.cube, .faceMap = r.faceMap, .inv = inv };
        }
    }
}

fn solveOneCube(cube: *const Cube) i32 {
    const allowance = basePerCube + rollover;
    const mainAllowance = @max(@as(i64, 0), allowance - RESERVE_NODES);
    var ctx = Ctx{};
    buildViews(cube, &ctx.views);

    // Single pass: one solve() call per view with an equal share of the
    // cube's budget. Views run in fixed order; each later view searches
    // with the tighter bound left by the best solution so far.
    var i: usize = 0;
    while (i < 6) : (i += 1) {
        if (ctx.bestLen >= 0 and ctx.bestLen <= FULL_MARKS) break;
        const share = @divTrunc(mainAllowance - ctx.spent, @as(i64, @intCast(6 - i)));
        if (share <= 0) break;
        runView(&ctx, i, share, if (ctx.bestLen < 0) MAX_LENGTH else ctx.bestLen - 1, D2MAX);
    }
    // Rescue: if nothing was found at all, retry with the full length bound.
    if (ctx.bestLen < 0) {
        ctx.vDone = .{ false, false, false, false, false, false };
        var j: usize = 0;
        while (j < 6) : (j += 1) {
            const left = allowance - ctx.spent;
            if (left <= 0) break;
            runView(&ctx, j, @divTrunc(left, @as(i64, @intCast(6 - j))), MAX_LENGTH, 22);
            if (ctx.bestLen >= 0) break;
        }
    }
    rollover = @max(@as(i64, 0), allowance - ctx.spent);
    lastSpent = ctx.spent;
    totalNodes += ctx.spent;
    if (ctx.bestLen < 0) {
        lastLen = -1;
        return -1;
    }
    // Safety net: never emit a solution that does not solve the cube.
    var check = cube.*;
    check.apply(ctx.best[0..@intCast(ctx.bestLen)]);
    if (!check.isSolved()) {
        lastLen = -3;
        return -3;
    }
    lastLen = ctx.bestLen;
    for (0..@intCast(ctx.bestLen)) |k| out_buf[k] = @intCast(ctx.best[k]);
    return ctx.bestLen;
}

// ---- WASM exports ----

// Satisfies the linker for build-exe; never called.
export fn _start() void {}

export fn init() void {
    tables.initTables();
    bigtable.initBigTable();
}

/// Big-table build status: 0 = ok (exact FlipUDSlice x Twist table built),
/// else the failing step (see bigtable.initBigTable). The search falls back
/// to the old split tables when this is nonzero.
export fn big_init_status() i32 {
    return bigtable.big_status;
}

/// FNV-1a checksum of the packed big table (native reference:
/// 0xb674aafb09f2f040). Verifies the solver module built the identical table.
export fn big_checksum_lo() i32 {
    return @intCast(bigtable.tableChecksum() & 0xFFFFFFFF);
}

export fn big_checksum_hi() i32 {
    return @intCast(bigtable.tableChecksum() >> 32);
}

export fn input_ptr() usize {
    return @intFromPtr(&in_buf);
}

export fn output_ptr() usize {
    return @intFromPtr(&out_buf);
}

export fn begin_set(total: i64, num_cubes: i64) void {
    basePerCube = @divTrunc(total, num_cubes);
    rollover = 0;
    totalNodes = 0;
}

/// Solve the cube whose 54 facelet bytes are at input_ptr().
/// Returns the move count (moves at output_ptr()), -1 when no solution was
/// found, -2 when the facelets name no cube, -3 when the safety net fails.
export fn solve_cube() i32 {
    const facelets: *const [54]u8 = @ptrCast(&in_buf);
    const cube = Cube.fromFacelets(facelets) orelse return -2;
    return solveOneCube(&cube);
}

/// Replay the last solution on the input cube: 1 when solved, else 0.
export fn check_solved() i32 {
    if (lastLen < 0) return 0;
    const facelets: *const [54]u8 = @ptrCast(&in_buf);
    const cube = Cube.fromFacelets(facelets) orelse return 0;
    var c = cube;
    var moves: [64]i32 = undefined;
    for (0..@intCast(lastLen)) |i| moves[i] = out_buf[i];
    c.apply(moves[0..@intCast(lastLen)]);
    return if (c.isSolved()) 1 else 0;
}

export fn last_spent() i64 {
    return lastSpent;
}

export fn total_nodes() i64 {
    return totalNodes;
}

/// Debug helper: solve a single view (0..5: fwd-ax0, inv-ax0, fwd-ax1,
/// inv-ax1, fwd-ax2, inv-ax2) of the cube at input_ptr() with the given
/// budget/length/d2max. Returns the move count or -1. Diagnostics in
/// view_nodes()/view_complete()/view_p2cuts(); moves at output_ptr().
export fn solve_view(view_idx: i32, nodes: i64, max_len: i32, d2max: i32) i32 {
    const facelets: *const [54]u8 = @ptrCast(&in_buf);
    const cube = Cube.fromFacelets(facelets) orelse return -2;
    var views: [6]View = undefined;
    buildViews(&cube, &views);
    const v = &views[@intCast(view_idx)];
    const r = search.solve(&v.cube, .{ .maxLength = max_len, .nodes = nodes, .d2max = d2max, .p2quota = P2QUOTA });
    viewNodes = r.nodes;
    viewComplete = r.complete;
    viewP2cuts = r.p2cuts;
    if (r.moves_len < 0) return -1;
    var mapped: [64]i32 = undefined;
    rotate_mod.unrotateMoves(r.moves[0..@intCast(r.moves_len)], &v.faceMap, mapped[0..@intCast(r.moves_len)]);
    const len = r.moves_len;
    if (v.inv) {
        var inv: [64]i32 = undefined;
        cube_mod.invertMoves(mapped[0..@intCast(len)], inv[0..@intCast(len)]);
        @memcpy(mapped[0..@intCast(len)], inv[0..@intCast(len)]);
    }
    lastLen = len;
    for (0..@intCast(len)) |k| out_buf[k] = @intCast(mapped[k]);
    return len;
}

export fn view_nodes() i64 {
    return viewNodes;
}

export fn view_complete() i32 {
    return if (viewComplete) 1 else 0;
}

export fn view_p2cuts() i32 {
    return viewP2cuts;
}
