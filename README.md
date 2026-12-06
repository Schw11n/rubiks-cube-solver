# Rubik's Cube Solver

A Kociemba two-phase solver for the 3x3x3 cube, ported to WASM (Zig) with
an exact Phase-1 pruning table. The submitted program is the single file
`main.ts`: the Zig-compiled solver ships inside it as a Brotli-compressed
base64 WASM blob — no sibling `.wasm` file needed. Node 22
type-stripping compatible (erasable TypeScript only, Node built-ins only).

## How it works

- `src/cube.zig` — cubie model (corner/edge permutation + orientation),
  the 18 moves, and facelet-string parsing in Kociemba order (U, R, F, D, L, B).
  Also `inverse()` (the inverse cube, with corner orientation negated) and
  `invertMoves()`.
- `src/tables.zig` — coordinates (twist, flip, slice, corner/edge partial
  permutations), move tables and pruning tables, all generated at runtime
  by BFS. Nothing is shipped precomputed.
- `src/bigtable.zig` — the Increment 1 table: the (flip × slice) pair
  reduced under the 16 D4h symmetries (64,430 classes) crossed with twist
  (2,187), giving a depth-9-truncated exact Phase-1 distance table
  (140,908,410 entries, 4-bit packed, ~70.5 MB), built at runtime by BFS.
  The symmetry mapping was verified against an independent geometric
  facelet check (0 mismatches / 47,520 cases) and the table against
  independent IDDFS (27/27 exact); checksum `0xb674aafb09f2f040`.
- `src/search.zig` — two-phase IDA* search: phase 1 reaches the subgroup
  `<U, D, R2, F2, L2, B2>`, phase 2 solves inside it. Unlike a
  first-solution search, it keeps looking for shorter solutions until its
  node budget is spent. The Phase-1 distance is the exact
  FlipUDSlice×Twist value (unmarked entries mean distance ≥ 10, so the
  bound falls back to `max(10, sliceFlip, sliceTwist)` — still admissible).
  The lookup is lazy: cheap cache-resident split tables are consulted
  first and the 70.5 MB table only when they cannot decide (same search
  tree, ~29% faster).
- `src/rotate.zig` — whole-cube rotations, so each cube is solved from six
  views: three phase-1 axes (U/D, F/B, R/L), each on the cube and on its
  inverse (a solution of the inverse cube inverts to a solution of the
  original). The shortest solution wins.
- `main.ts` — driver: reads `/input/<id>/cube.txt`, writes
  `/output/<id>/solution.txt`. One node pool is shared by the whole set:
  each cube gets a base quota and unspent nodes roll over to later cubes.
  Each view is searched once with an equal share; the bound passed to each
  view is one less than the best solution found so far, and a view stops
  early at 14 moves (full marks on every instance, par is 14–16).
  `MAKEFUN_INPUT_DIR` / `MAKEFUN_OUTPUT_DIR` override the directories.

## Determinism and budget

The search budget counts nodes, never the clock: 300,000,000 nodes shared
by the whole set (30M per cube, unspent nodes roll over). Phase 2 is not
capped by depth — measured: capping it at 10 blocks the cheap short
solutions that live at shallow d1 + deep d2 (e.g. i003's 19 needs ~80M
nodes via deep d1 but 10M via deep d2); a per-call node quota guards
against runaway phase-2 calls instead. Two runs on the same set write
byte-identical outputs. The whole practice set (10 cubes) runs in about
28–30 seconds on one CPU here (~34–36 s estimated in the official
single-CPU sandbox), inside the 60-second limit. The 70.5 MB table costs
throughput (~13M nodes/s vs ~45M/s for the cache-resident split tables),
which is why the node budget is 300M rather than larger.

## Practice score

738,262 on the kit's practice set (house baseline two-phase 1.0.0:
585,405). Solution lengths: 19, 19, 18, 19, 18, 19, 19, 18, 19, 16
(avg 18.5). (Previous version: 716,323 at 1.2B nodes with the split
tables only; the exact Phase-1 table gains +21,939 at a quarter of the
nodes.)

## Run

```
MAKEFUN_INPUT_DIR=<kit>/practice/input MAKEFUN_OUTPUT_DIR=/tmp/out node main.ts
```

## License

MIT — see `LICENSE`.
