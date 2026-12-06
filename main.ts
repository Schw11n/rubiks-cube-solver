// Driver: reads /input/<id>/cube.txt for every instance, solves each cube
// with the two-phase search under a fixed node budget, and writes
// /output/<id>/solution.txt. Each cube is solved from all three phase-1
// axes (whole-cube rotations) and the shortest solution wins. Deterministic:
// the search budget counts nodes, never the clock.
// MAKEFUN_INPUT_DIR / MAKEFUN_OUTPUT_DIR override the dirs.

import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { Cube, moveName } from './src/cube.ts';
import { initTables } from './src/tables.ts';
import { solve } from './src/search.ts';
import { ROTATIONS, rotateCube, unrotateMoves } from './src/rotate.ts';

/** Search nodes spent per cube per axis (tuned: whole set well inside 60 s). */
const NODES_PER_AXIS = 10000000;
/** Never return a solution longer than this. */
const MAX_LENGTH = 22;

const I = process.env.MAKEFUN_INPUT_DIR ?? '/input';
const O = process.env.MAKEFUN_OUTPUT_DIR ?? '/output';

initTables();
for (const id of readdirSync(I).sort()) {
  const cube = Cube.fromFacelets(readFileSync(join(I, id, 'cube.txt'), 'utf8').trim());
  if (cube === null) throw new Error(`${id}/cube.txt names no cube`);
  let best: number[] | null = null;
  for (const rot of ROTATIONS) {
    const { cube: rc, faceMap } = rotateCube(cube, rot);
    const { moves } = solve(rc, { maxLength: MAX_LENGTH, nodes: NODES_PER_AXIS });
    if (moves === null) continue;
    const mapped = unrotateMoves(moves, faceMap);
    if (best === null || mapped.length < best.length) best = mapped;
    if (best.length <= 18) break; // further axes are unlikely to beat this
  }
  if (best === null) throw new Error(`no solution found for ${id}`);
  // Safety net: never emit a solution that does not solve the cube.
  if (!cube.clone().apply(best).isSolved()) throw new Error(`solution does not solve ${id}`);
  mkdirSync(join(O, id), { recursive: true });
  writeFileSync(join(O, id, 'solution.txt'), best.map(moveName).join(' ') + '\n');
}
