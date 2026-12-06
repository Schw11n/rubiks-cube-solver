# Rubik's Cube Solver

A Kociemba two-phase solver for the 3x3x3 cube, written from scratch in
TypeScript for Node 22 (no dependencies, Node built-ins only).

## How it works

- `src/cube.ts` — cubie model (corner/edge permutation + orientation),
  the 18 moves, and facelet-string parsing in Kociemba order (U, R, F, D, L, B).
- `src/tables.ts` — coordinates (twist, flip, slice, corner/edge partial
  permutations), move tables and pruning tables, all generated at runtime
  by BFS. Nothing is shipped precomputed.
- `src/search.ts` — two-phase IDA* search: phase 1 reaches the subgroup
  `<U, D, R2, F2, L2, B2>`, phase 2 solves inside it. Unlike a
  first-solution search, it keeps looking for shorter solutions until its
  node budget is spent.
- `src/rotate.ts` — whole-cube rotations, so each cube is solved from all
  three phase-1 axes (U/D, F/B, R/L) and the shortest solution wins.
- `main.ts` — driver: reads `/input/<id>/cube.txt`, writes
  `/output/<id>/solution.txt`. `MAKEFUN_INPUT_DIR` / `MAKEFUN_OUTPUT_DIR`
  override the directories.

## Determinism and budget

The search budget counts nodes, never the clock: 10,000,000 nodes per
cube per axis. Two runs on the same set write byte-identical outputs.
The whole practice set (10 cubes) runs in about 16 seconds on one CPU,
well inside the 60-second limit.

## Practice score

692,470 on the kit's practice set (house baseline two-phase 1.0.0:
585,405). Solution lengths: 19, 20, 19, 20, 19, 19, 20, 18, 20, 18.

## Run

```
MAKEFUN_INPUT_DIR=<kit>/practice/input MAKEFUN_OUTPUT_DIR=/tmp/out node main.ts
```

## License

MIT — see `LICENSE`.
