// Kociemba coordinates, move tables and pruning tables for the two-phase
// solver. All tables are generated at runtime by BFS; nothing is shipped.
// Written from scratch for this entry.

import { BASIC, Cube } from './cube.ts';

export const N_TWIST = 2187;
export const N_FLIP = 2048;
export const N_FRtoBR = 11880;
export const N_SLICE = 495;
export const N_SLICE2 = 24;
export const N_URFtoDLF = 20160;
export const N_URtoDF = 20160;
export const N_URtoUL = 1320;
export const N_UBtoDF = 1320;

/** Phase 2 moves: U U2 U' R2 F2 D D2 D' L2 B2. */
export const MOVES2 = [0, 1, 2, 4, 7, 9, 10, 11, 13, 16];
export const IN_MOVES2 = new Uint8Array(18);
for (const m of MOVES2) IN_MOVES2[m] = 1;

/** Parity change of the corner permutation under each of the 18 moves. */
export const PARITY_MOVE = [
  [1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1],
  [0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0],
];

/** Moves allowed after a move of face `last` (6 = none): no face twice in a
 *  row, opposite faces only in the fixed order U-D, R-L, F-B. */
function nextMoves(last: number, moves: number[]): Int8Array {
  const out: number[] = [];
  for (const m of moves) {
    const f = (m / 3) | 0;
    if (last === 6 || (f !== last && f !== last - 3)) out.push(m);
  }
  return Int8Array.from(out);
}
export const NEXT1: Int8Array[] = [];
export const NEXT2: Int8Array[] = [];
for (let last = 0; last < 7; last++) {
  NEXT1.push(nextMoves(last, Array.from({ length: 18 }, (_, m) => m)));
  NEXT2.push(nextMoves(last, MOVES2));
}

const Cnk = (n: number, k: number): number => {
  if (n < k) return 0;
  if (k > n / 2) k = n - k;
  let s = 1;
  for (let i = n, j = 1; i !== n - k; i--, j++) { s *= i; s /= j; }
  return s;
};
const factorial = (n: number): number => {
  let r = 1;
  for (let i = 2; i <= n; i++) r *= i;
  return r;
};
const rotateLeft = (a: number[], l: number, r: number): void => {
  const t = a[l];
  for (let i = l; i < r; i++) a[i] = a[i + 1];
  a[r] = t;
};
const rotateRight = (a: number[], l: number, r: number): void => {
  const t = a[r];
  for (let i = r; i > l; i--) a[i] = a[i - 1];
  a[l] = t;
};

/** Coordinate for a partial permutation: the positions a set of cubies
 *  occupies (combination) times their order inside (permutation). */
function permCoord(corners: boolean, start: number, end: number, fromEnd = false) {
  const maxOur = end - start;
  const maxB = factorial(maxOur + 1);
  const maxAll = corners ? 7 : 11;
  const name = corners ? 'cp' : 'ep';
  const our = new Array(maxOur + 1).fill(0);
  return {
    set(cube: Cube, index: number): Cube {
      for (let i = 0; i <= maxOur; i++) our[i] = i + start;
      let b = index % maxB;
      let a = (index / maxB) | 0;
      const perm = (cube as unknown as Record<string, number[]>)[name];
      for (let i = 0; i <= maxAll; i++) perm[i] = -1;
      for (let j = 1; j <= maxOur; j++) {
        let k = b % (j + 1);
        b = (b / (j + 1)) | 0;
        while (k > 0) { rotateRight(our, 0, j); k--; }
      }
      let x = maxOur;
      if (fromEnd) {
        for (let j = 0; j <= maxAll; j++) {
          const c = Cnk(maxAll - j, x + 1);
          if (a - c >= 0) { perm[j] = our[maxOur - x]; a -= c; x--; }
        }
      } else {
        for (let j = maxAll; j >= 0; j--) {
          const c = Cnk(j, x + 1);
          if (a - c >= 0) { perm[j] = our[x]; a -= c; x--; }
        }
      }
      return cube;
    },
    get(cube: Cube): number {
      const perm = (cube as unknown as Record<string, number[]>)[name];
      for (let i = 0; i <= maxOur; i++) our[i] = -1;
      let a = 0;
      let b = 0;
      let x = 0;
      if (fromEnd) {
        for (let j = maxAll; j >= 0; j--) {
          if (start <= perm[j] && perm[j] <= end) {
            a += Cnk(maxAll - j, x + 1);
            our[maxOur - x] = perm[j];
            x++;
          }
        }
      } else {
        for (let j = 0; j <= maxAll; j++) {
          if (start <= perm[j] && perm[j] <= end) {
            a += Cnk(j, x + 1);
            our[x] = perm[j];
            x++;
          }
        }
      }
      for (let j = maxOur; j >= 0; j--) {
        let k = 0;
        while (our[j] !== start + j) { rotateLeft(our, 0, j); k++; }
        b = (j + 1) * b + k;
      }
      return a * maxB + b;
    },
  };
}

const twistCoord = {
  set(cube: Cube, v: number): Cube {
    let parity = 0;
    for (let i = 6; i >= 0; i--) {
      const o = v % 3; v = (v / 3) | 0;
      cube.co[i] = o; parity += o;
    }
    cube.co[7] = (3 - (parity % 3)) % 3;
    return cube;
  },
  get(cube: Cube): number {
    let v = 0;
    for (let i = 0; i <= 6; i++) v = 3 * v + cube.co[i];
    return v;
  },
};
const flipCoord = {
  set(cube: Cube, v: number): Cube {
    let parity = 0;
    for (let i = 10; i >= 0; i--) {
      const o = v % 2; v = (v / 2) | 0;
      cube.eo[i] = o; parity += o;
    }
    cube.eo[11] = (2 - (parity % 2)) % 2;
    return cube;
  },
  get(cube: Cube): number {
    let v = 0;
    for (let i = 0; i <= 10; i++) v = 2 * v + cube.eo[i];
    return v;
  },
};

export const COORD = {
  twist: twistCoord,
  flip: flipCoord,
  URFtoDLF: permCoord(true, 0, 5),
  URtoUL: permCoord(false, 0, 2),
  UBtoDF: permCoord(false, 3, 5),
  URtoDF: permCoord(false, 0, 5),
  FRtoBR: permCoord(false, 8, 11, true),
};

export const cornerParity = (cube: Cube): number => {
  let s = 0;
  for (let i = 7; i >= 1; i--) for (let j = i - 1; j >= 0; j--) if (cube.cp[j] > cube.cp[i]) s++;
  return s % 2;
};

export interface Tables {
  twist: Int32Array; flip: Int32Array; FRtoBR: Int32Array;
  URFtoDLF: Int32Array; URtoDF: Int32Array; URtoUL: Int32Array; UBtoDF: Int32Array;
  merge: Int32Array;
  sliceTwist: Uint8Array; sliceFlip: Uint8Array;
  sliceURFtoDLFParity: Uint8Array; sliceURtoDFParity: Uint8Array;
}

/** Move table for one coordinate: entry [i*18+m] = coordinate after move m. */
function moveTable(corners: boolean, coord: { set(c: Cube, i: number): Cube; get(c: Cube): number }, size: number): Int32Array {
  const table = new Int32Array(size * 18);
  const cube = new Cube();
  const apply = corners ? 'cornerMultiply' : 'edgeMultiply';
  for (let i = 0; i < size; i++) {
    coord.set(cube, i);
    for (let j = 0; j < 6; j++) {
      for (let k = 0; k < 3; k++) {
        (cube as unknown as Record<string, (m: unknown) => Cube>)[apply](BASIC[j]);
        table[i * 18 + j * 3 + k] = coord.get(cube);
      }
      (cube as unknown as Record<string, (m: unknown) => Cube>)[apply](BASIC[j]);
    }
  }
  return table;
}

/** BFS pruning table: entry [i] = min moves to reach 0 with `moves`. */
function pruningTable(size: number, moves: number[], next: (i: number, m: number) => number): Uint8Array {
  const table = new Uint8Array(size).fill(255);
  table[0] = 0;
  let frontier = [0];
  let done = 1;
  let depth = 0;
  while (done < size) {
    depth++;
    const nextFrontier: number[] = [];
    for (const i of frontier) {
      for (const m of moves) {
        const j = next(i, m);
        if (table[j] === 255) {
          table[j] = depth;
          done++;
          nextFrontier.push(j);
        }
      }
    }
    frontier = nextFrontier;
  }
  return table;
}

let T: Tables | null = null;

export function initTables(): Tables {
  if (T) return T;
  const twist = moveTable(true, COORD.twist, N_TWIST);
  const flip = moveTable(false, COORD.flip, N_FLIP);
  const FRtoBR = moveTable(false, COORD.FRtoBR, N_FRtoBR);
  const URFtoDLF = moveTable(true, COORD.URFtoDLF, N_URFtoDLF);
  const URtoDF = moveTable(false, COORD.URtoDF, N_URtoDF);
  const URtoUL = moveTable(false, COORD.URtoUL, N_URtoUL);
  const UBtoDF = moveTable(false, COORD.UBtoDF, N_UBtoDF);
  // merge[x][y]: URtoDF index from URtoUL x and UBtoDF y (valid in phase 2,
  // where edges UR..DF all sit in positions 0..7, so x,y < 336).
  const merge = new Int32Array(336 * 336);
  const a = new Cube();
  const b = new Cube();
  for (let x = 0; x < 336; x++) {
    for (let y = 0; y < 336; y++) {
      COORD.URtoUL.set(a, x);
      COORD.UBtoDF.set(b, y);
      let bad = false;
      for (let i = 0; i < 8; i++) {
        if (a.ep[i] !== -1) {
          if (b.ep[i] !== -1) { bad = true; break; }
          b.ep[i] = a.ep[i];
        }
      }
      merge[x * 336 + y] = bad ? -1 : COORD.URtoDF.get(b);
    }
  }
  const all = Array.from({ length: 18 }, (_, m) => m);
  const sliceTwist = pruningTable(N_SLICE * N_TWIST, all, (i, m) =>
    twist[((i / N_SLICE) | 0) * 18 + m] * N_SLICE + ((FRtoBR[(i % N_SLICE) * 24 * 18 + m] / 24) | 0));
  const sliceFlip = pruningTable(N_SLICE * N_FLIP, all, (i, m) =>
    flip[((i / N_SLICE) | 0) * 18 + m] * N_SLICE + ((FRtoBR[(i % N_SLICE) * 24 * 18 + m] / 24) | 0));
  const sliceURFtoDLFParity = pruningTable(N_SLICE2 * N_URFtoDLF * 2, MOVES2, (i, m) => {
    const parity = i % 2;
    const slice = ((i / 2) | 0) % N_SLICE2;
    const c = (i / 2 / N_SLICE2) | 0;
    return (URFtoDLF[c * 18 + m] * N_SLICE2 + FRtoBR[slice * 18 + m]) * 2 + PARITY_MOVE[parity][m];
  });
  const sliceURtoDFParity = pruningTable(N_SLICE2 * N_URtoDF * 2, MOVES2, (i, m) => {
    const parity = i % 2;
    const slice = ((i / 2) | 0) % N_SLICE2;
    const c = (i / 2 / N_SLICE2) | 0;
    return (URtoDF[c * 18 + m] * N_SLICE2 + FRtoBR[slice * 18 + m]) * 2 + PARITY_MOVE[parity][m];
  });
  T = { twist, flip, FRtoBR, URFtoDLF, URtoDF, URtoUL, UBtoDF, merge,
    sliceTwist, sliceFlip, sliceURFtoDLFParity, sliceURtoDFParity };
  return T;
}
