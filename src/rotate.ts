// Whole-cube rotations, so the two-phase search can try each of the three
// choices of phase-1 axis (U/D, F/B, R/L): the same cube viewed from another
// side often solves shorter. A rotation relabels colours so the result still
// parses as a canonical facelet string; moves found on the rotated cube map
// back through faceMap[newFace] = oldFace.
// Written from scratch for this entry.

import { Cube } from './cube.ts';

const FACES = 'URFDLB';
const NORMALS = [[0, 1, 0], [1, 0, 0], [0, 0, 1], [0, -1, 0], [-1, 0, 0], [0, 0, -1]];

/** Cubie position of a facelet (its sticker's corner/edge slot). */
function pos(idx: number): number[] {
  const f = (idx / 9) | 0;
  const r = ((idx % 9) / 3) | 0;
  const c = idx % 3;
  switch (f) {
    case 0: return [c - 1, 1, r - 1]; // U
    case 1: return [1, 1 - r, 1 - c]; // R
    case 2: return [c - 1, 1 - r, 1]; // F
    case 3: return [c - 1, -1, 1 - r]; // D
    case 4: return [-1, 1 - r, c - 1]; // L
    default: return [1 - c, 1 - r, -1]; // B
  }
}

const keyOf = new Map<string, number>();
for (let i = 0; i < 54; i++) keyOf.set(pos(i).join(',') + '|' + NORMALS[(i / 9) | 0].join(','), i);
const FACE_OF_NORMAL = new Map(NORMALS.map((n, i) => [n.join(','), i]));

type Vec = (v: number[]) => number[];
type Rotation = { R: Vec; Rinv: Vec };
const ID: Vec = (v) => v;
const RX: Vec = ([x, y, z]) => [x, -z, y];
const RX_INV: Vec = ([x, y, z]) => [x, z, -y];
const RZ: Vec = ([x, y, z]) => [-y, x, z];
const RZ_INV: Vec = ([x, y, z]) => [y, -x, z];

/** The three rotations that put a different axis on top. */
export const ROTATIONS: Rotation[] = [
  { R: ID, Rinv: ID },
  { R: RX, Rinv: RX_INV },
  { R: RZ, Rinv: RZ_INV },
];

/** Rotate a cube string by `rot`; returns the rotated cube + move face map. */
export function rotateCube(cube: Cube, rot: Rotation): { cube: Cube; faceMap: number[] } {
  const str = cube.toFacelets();
  const colorMap = NORMALS.map((n) => FACE_OF_NORMAL.get(rot.R(n).join(',')) as number);
  let out = '';
  for (let i = 0; i < 54; i++) {
    const p = rot.Rinv(pos(i));
    const n = rot.Rinv(NORMALS[(i / 9) | 0]);
    const oldColor = str[keyOf.get(p.join(',') + '|' + n.join(',')) as number];
    out += FACES[colorMap[FACES.indexOf(oldColor)]];
  }
  const faceMap = NORMALS.map((n) => FACE_OF_NORMAL.get(rot.Rinv(n).join(',')) as number);
  const rotated = Cube.fromFacelets(out);
  if (rotated === null) throw new Error('rotation produced no cube');
  return { cube: rotated, faceMap };
}

/** Map moves found on a rotated cube back to the original cube's faces. */
export function unrotateMoves(moves: number[], faceMap: number[]): number[] {
  return moves.map((m) => faceMap[(m / 3) | 0] * 3 + (m % 3));
}
