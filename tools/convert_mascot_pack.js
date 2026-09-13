#!/usr/bin/env node
/**
 * Converts the Claude mascot pixel-art pack (assets/Claude-Mascot-Pack-SVG/)
 * to firmware/src/mascot_scenes.h.
 *
 * The pack's SVGs are not general vector art: every file is a grid of uniform
 * axis-aligned <rect>s with shape-rendering="crispEdges" on a 2000x2000
 * viewBox — i.e. pixel art that happens to be stored as SVG. So there is
 * nothing to rasterize. We recover the integer cell grid exactly (fit the
 * pitch per file, snap each rect to a cell) and emit the same palette-indexed
 * cell format the splash engine already renders: one byte per cell indexing a
 * <=16-entry RGB565 palette, index 0 = background. Rasterizing to RGB565A8
 * bitmaps instead would be both lossy and ~20x larger.
 *
 * Scenes are single-frame, so they reuse splash_anim_def_t with frame_count 1
 * and render through the same code path as the animations.
 *
 * Two authoring quirks the parser handles:
 *   - some files wrap each rect in transform="translate(tx,ty) rotate(-180)",
 *     which round-trips to the rect's own position (a no-op on the grid);
 *   - the grid phase differs per file, and a couple of files have slightly
 *     irregular steps, so the pitch is least-squares fitted per file rather
 *     than assumed.
 *
 * No external dependencies (PNG previews are written with zlib directly).
 *
 * Usage: node convert_mascot_pack.js [--in DIR] [--out FILE] [--verify DIR]
 *   --verify DIR  additionally writes a PNG per scene for eyeballing against
 *                 the source SVGs.
 */

const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const args = process.argv.slice(2);
const opt = (k, def) => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : def; };

const IN_DIR = path.resolve(opt('--in',
  path.join(__dirname, '..', 'assets', 'Claude-Mascot-Pack-SVG')));
const OUT_FILE = path.resolve(opt('--out',
  path.join(__dirname, '..', 'firmware', 'src', 'mascot_scenes.h')));
const VERIFY_DIR = opt('--verify', null);

const PALETTE_SIZE = 16;        // must match SPLASH_PALETTE_SIZE
const SCENE_HOLD_MS = 4000;     // single frame; hold is what the engine waits

// The splash engine places art by its offset on a shared 55x37 stage, and every
// official animation is horizontally centered and bottom-anchored there
// (oy + h == 37 for all 17). Scenes get the same treatment, so they land on the
// same ground line as the animations and need no engine changes to compose.
// Keep clear of ox == 0 and ox + w == STAGE_W: compose_stage() reads those as
// "designed to hang off the screen edge" and snaps the art to the panel edge.
const STAGE_W = 55, STAGE_H = 37;

// ── SVG parsing ──────────────────────────────────────────────────────────────

function attrs(tag) {
  const a = {};
  for (const m of tag.matchAll(/([a-zA-Z-]+)\s*=\s*"([^"]*)"/g)) a[m[1]] = m[2];
  return a;
}

// #rgb / #rrggbb -> [r,g,b]
function parseColor(s) {
  let h = s.trim().replace(/^#/, '');
  if (h.length === 3) h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
  if (h.length !== 6) throw new Error(`unsupported fill "${s}"`);
  return [parseInt(h.slice(0, 2), 16), parseInt(h.slice(2, 4), 16), parseInt(h.slice(4, 6), 16)];
}

// Only the translate(tx,ty) rotate(-180) form appears in the pack. Under it a
// rect at (x,y,w,h) maps to (tx-x-w, ty-y-h, w, h).
function applyTransform(t, r) {
  if (!t) return r;
  const m = t.match(/translate\(\s*([\d.\-]+)[ ,]+([\d.\-]+)\s*\)\s*rotate\(\s*-?180\s*\)/);
  if (!m) throw new Error(`unsupported transform "${t}"`);
  return { ...r, x: +m[1] - r.x - r.w, y: +m[2] - r.y - r.h };
}

function readRects(file, report) {
  const src = fs.readFileSync(file, 'utf8');
  const rects = [];

  for (const m of src.matchAll(/<rect\b([^>]*)>/g)) {
    const a = attrs(m[1]);
    if (a.fill === undefined || a.fill === 'none') continue;
    const r = { x: +a.x, y: +a.y, w: +a.width, h: +a.height, c: parseColor(a.fill) };
    if ([r.x, r.y, r.w, r.h].some(Number.isNaN)) continue;
    rects.push(applyTransform(a.transform, r));
  }

  // A couple of files draw a cell as an axis-aligned <polygon> instead. Accept
  // those as their bounding box; reject a polygon that is not axis-aligned,
  // since that would be art this converter cannot represent.
  for (const m of src.matchAll(/<polygon\b([^>]*)>/g)) {
    const a = attrs(m[1]);
    if (a.fill === undefined || a.fill === 'none') continue;
    const n = a.points.trim().split(/[\s,]+/).map(Number);
    const xs = n.filter((_, i) => i % 2 === 0), ys = n.filter((_, i) => i % 2 === 1);
    const ux = new Set(xs), uy = new Set(ys);
    if (ux.size !== 2 || uy.size !== 2)
      throw new Error(`${path.basename(file)}: non-rectangular <polygon>`);
    const x = Math.min(...xs), y = Math.min(...ys);
    rects.push(applyTransform(a.transform,
      { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y, c: parseColor(a.fill) }));
  }

  const stray = [...src.matchAll(/<([a-zA-Z][\w:-]*)/g)].map(m => m[1])
    .filter(t => !['svg', 'rect', 'polygon', 'title', 'desc', 'metadata', 'g'].includes(t));
  if (stray.length)
    throw new Error(`${path.basename(file)}: unsupported elements ${[...new Set(stray)].join(',')}`);

  // The art is built from uniform cell-sized shapes. A shape much smaller than
  // the modal size is export cruft parked outside the artwork (the padlock has
  // a 5.4-unit square in the artboard corner); keeping it would balloon the
  // bounding box by several empty cells. Drop it, but say so.
  const sizes = rects.map(r => r.w).sort((a, b) => a - b);
  const modal = sizes[Math.floor(sizes.length / 2)];
  const keep = rects.filter(r => r.w >= modal * 0.5 && r.h >= modal * 0.5);
  if (keep.length !== rects.length)
    report.push(`${path.basename(file)}: dropped ${rects.length - keep.length} sub-cell shape(s)`);
  return keep;
}

// ── Grid recovery ────────────────────────────────────────────────────────────

// Least-squares fit of a uniform pitch to a set of 1-D coordinates that are
// known to lie on a grid (with gaps).
//
// Seeded from the *modal* single-step gap, not the smallest: a few files carry
// stray rects nudged a few units off their slot (confusion-spiral-pixel has two
// 4-unit gaps), and seeding from the minimum gap would fit a 4-unit "pitch" and
// shear the whole scene. The refit then ignores coordinates that do not already
// sit near a slot, so those strays cannot drag the pitch either — they simply
// snap to their nearest cell.
function fitPitch(coords) {
  const u = [...new Set(coords)].sort((a, b) => a - b);
  if (u.length < 2) return null;
  const diffs = [];
  for (let i = 1; i < u.length; i++) diffs.push(u[i] - u[i - 1]);

  // Modal gap, clustering gaps within 1.5 units of each other.
  const sorted = [...diffs].sort((a, b) => a - b);
  let best = null, i = 0;
  while (i < sorted.length) {
    let j = i;
    while (j < sorted.length && sorted[j] - sorted[i] <= 1.5) j++;
    if (!best || j - i > best.n) best = { n: j - i, mean: sorted.slice(i, j).reduce((a, b) => a + b, 0) / (j - i) };
    i = j;
  }
  let p = best.mean;

  const base = u[0];
  for (let iter = 0; iter < 4; iter++) {
    let num = 0, den = 0;
    for (const c of u) {
      const k = (c - base) / p;
      if (Math.abs(k - Math.round(k)) > 0.25) continue;   // off-slot stray
      num += (c - base) * Math.round(k); den += Math.round(k) ** 2;
    }
    if (den === 0) break;
    p = num / den;
  }
  return { pitch: p, base };
}

function buildScene(name, rects) {
  const gx = fitPitch(rects.map(r => r.x));
  const gy = fitPitch(rects.map(r => r.y));
  if (!gx || !gy) throw new Error(`${name}: not enough rects to fit a grid`);

  let maxErr = 0;
  const cells = rects.map(r => {
    const cx = (r.x - gx.base) / gx.pitch, cy = (r.y - gy.base) / gy.pitch;
    maxErr = Math.max(maxErr, Math.abs(cx - Math.round(cx)), Math.abs(cy - Math.round(cy)));
    return { cx: Math.round(cx), cy: Math.round(cy), c: r.c };
  });
  // A rect landing more than a third of a cell off its slot means the grid fit
  // is wrong and the art would shear — fail loudly rather than emit garbage.
  if (maxErr > 0.34) throw new Error(`${name}: grid fit off by ${maxErr.toFixed(2)} cells`);

  const x0 = Math.min(...cells.map(c => c.cx)), x1 = Math.max(...cells.map(c => c.cx));
  const y0 = Math.min(...cells.map(c => c.cy)), y1 = Math.max(...cells.map(c => c.cy));
  const w = x1 - x0 + 1, h = y1 - y0 + 1;

  // Palette ordered by cell count so the most common colors sit at low indices
  // (purely cosmetic, but makes the generated tables easier to read).
  const counts = new Map();
  for (const c of cells) {
    const k = c.c.join(',');
    counts.set(k, (counts.get(k) || 0) + 1);
  }
  const order = [...counts.entries()].sort((a, b) => b[1] - a[1]).map(e => e[0]);
  const palette = [[0, 0, 0], ...order.map(k => k.split(',').map(Number))];
  if (palette.length > PALETTE_SIZE)
    throw new Error(`${name}: ${palette.length} palette entries exceed ${PALETTE_SIZE}`);
  const index = new Map(order.map((k, i) => [k, i + 1]));

  const grid = new Uint8Array(w * h);          // 0 = background
  for (const c of cells) grid[(c.cy - y0) * w + (c.cx - x0)] = index.get(c.c.join(','));

  if (w > STAGE_W || h > STAGE_H)
    throw new Error(`${name}: ${w}x${h} does not fit the ${STAGE_W}x${STAGE_H} stage`);
  const ox = Math.floor((STAGE_W - w) / 2), oy = STAGE_H - h;
  if (ox === 0 || ox + w === STAGE_W)
    throw new Error(`${name}: stage offset ${ox} would trigger compose_stage() edge snap`);

  return { name, w, h, ox, oy, grid, palette, maxErr };
}

// ── PNG preview (no external tools) ──────────────────────────────────────────

function writePng(file, W, H, rgb) {
  const raw = Buffer.alloc((W * 3 + 1) * H);
  for (let y = 0; y < H; y++) {
    raw[y * (W * 3 + 1)] = 0;                  // filter: none
    rgb.copy(raw, y * (W * 3 + 1) + 1, y * W * 3, (y + 1) * W * 3);
  }
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
    const crc = Buffer.alloc(4); crc.writeUInt32BE(zlib.crc32 ? zlib.crc32(td) : crc32(td));
    return Buffer.concat([len, td, crc]);
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(W, 0); ihdr.writeUInt32BE(H, 4);
  ihdr[8] = 8; ihdr[9] = 2; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  fs.writeFileSync(file, Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', zlib.deflateSync(raw, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]));
}

let CRC_TABLE = null;
function crc32(buf) {
  if (!CRC_TABLE) {
    CRC_TABLE = new Int32Array(256);
    for (let n = 0; n < 256; n++) {
      let c = n;
      for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      CRC_TABLE[n] = c;
    }
  }
  let c = -1;
  for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ -1) >>> 0;
}

// All scenes tiled into one sheet, so a conversion run can be eyeballed in a
// single image rather than 75.
function writeContactSheet(scenes, dir) {
  const scale = 3, pad = 3, cols = 10;
  const cw = Math.max(...scenes.map(s => s.w)) * scale + pad * 2;
  const ch = Math.max(...scenes.map(s => s.h)) * scale + pad * 2;
  const rows = Math.ceil(scenes.length / cols);
  const W = cw * cols, H = ch * rows;
  const buf = Buffer.alloc(W * H * 3, 0x10);
  scenes.forEach((s, i) => {
    const ox = (i % cols) * cw + pad + Math.floor((cw - pad * 2 - s.w * scale) / 2);
    const oy = Math.floor(i / cols) * ch + pad + (ch - pad * 2 - s.h * scale);
    for (let y = 0; y < s.h * scale; y++)
      for (let x = 0; x < s.w * scale; x++) {
        const c = s.palette[s.grid[Math.floor(y / scale) * s.w + Math.floor(x / scale)]];
        const o = ((oy + y) * W + ox + x) * 3;
        buf[o] = c[0]; buf[o + 1] = c[1]; buf[o + 2] = c[2];
      }
  });
  writePng(path.join(dir, '_contact_sheet.png'), W, H, buf);
}

function writeVerifyPng(scene, ident, dir) {
  const scale = 6;
  const { w, h, grid, palette } = scene;
  const W = w * scale, H = h * scale;
  const buf = Buffer.alloc(W * H * 3);
  for (let y = 0; y < H; y++)
    for (let x = 0; x < W; x++) {
      const c = palette[grid[Math.floor(y / scale) * w + Math.floor(x / scale)]];
      const o = (y * W + x) * 3;
      buf[o] = c[0]; buf[o + 1] = c[1]; buf[o + 2] = c[2];
    }
  writePng(path.join(dir, `${ident}.png`), W, H, buf);
}

// ── Emit ─────────────────────────────────────────────────────────────────────

const safeIdent = s => s.replace(/[^A-Za-z0-9]+/g, '_').replace(/^_|_$/g, '');
const rgb565 = ([r, g, b]) =>
  ((r & 0xf8) << 8) | ((g & 0xfc) << 3) | (b >> 3);

function main() {
  if (VERIFY_DIR) fs.mkdirSync(VERIFY_DIR, { recursive: true });

  const files = fs.readdirSync(IN_DIR).filter(f => f.endsWith('.svg')).sort();
  if (!files.length) throw new Error(`no SVGs in ${IN_DIR}`);

  const report = [];
  const scenes = files.map(f => {
    const name = f.replace(/\.svg$/, '');
    return buildScene(name, readRects(path.join(IN_DIR, f), report));
  });

  let out = '';
  out += '// ============================================================\n';
  out += '// Mascot scenes — generated by tools/convert_mascot_pack.js.\n';
  out += '// Source: assets/Claude-Mascot-Pack-SVG/ (pixel art authored as SVG\n';
  out += '// rect grids). One frame per scene, same palette-indexed cell format\n';
  out += '// as splash_animations.h, rendered by the same engine.\n';
  out += '// Do not edit by hand — re-run the converter to refresh.\n';
  out += '// ============================================================\n';
  out += '#pragma once\n#include <stdint.h>\n#include "splash_animations.h"\n\n';

  let bytes = 0;
  for (const s of scenes) {
    const ident = safeIdent(s.name);
    const pal = new Array(PALETTE_SIZE).fill(0);
    s.palette.forEach((c, i) => { pal[i] = rgb565(c); });
    out += `static const uint16_t mascot_${ident}_palette[${PALETTE_SIZE}] = {` +
      pal.map(v => '0x' + v.toString(16).toUpperCase().padStart(4, '0')).join(',') + '};\n';
    out += `static const uint8_t mascot_${ident}_cells[${s.w * s.h}] = {\n`;
    for (let y = 0; y < s.h; y++)
      out += '    ' + Array.from(s.grid.slice(y * s.w, (y + 1) * s.w)).join(',') + ',\n';
    out += '};\n';
    out += `static const uint16_t mascot_${ident}_holds[1] = {${SCENE_HOLD_MS}};\n\n`;
    bytes += s.w * s.h + PALETTE_SIZE * 2 + 2;
  }

  out += `#define MASCOT_SCENE_COUNT ${scenes.length}\n`;
  out += 'static const splash_anim_def_t mascot_scenes[MASCOT_SCENE_COUNT] = {\n';
  for (const s of scenes) {
    const ident = safeIdent(s.name);
    out += `    {"${s.name}", "scene", ${s.w}, ${s.h}, ${s.ox}, ${s.oy}, 1, 0, 0, ` +
      `${s.palette.length}, mascot_${ident}_palette, mascot_${ident}_cells, ` +
      `mascot_${ident}_holds},\n`;
  }
  out += '};\n';

  fs.writeFileSync(OUT_FILE, out);

  for (const s of scenes) {
    console.log(`${s.name.padEnd(38)} ${String(s.w).padStart(3)}x${String(s.h).padStart(3)} cells, ` +
      `${String(s.palette.length).padStart(2)} colors, fit err ${s.maxErr.toFixed(3)}`);
    if (VERIFY_DIR) writeVerifyPng(s, safeIdent(s.name), VERIFY_DIR);
  }
  if (VERIFY_DIR) writeContactSheet(scenes, VERIFY_DIR);
  for (const line of report) console.log(`note: ${line}`);
  console.log(`\n${scenes.length} scenes, ${(bytes / 1024).toFixed(1)} KB of cell+palette data -> ${OUT_FILE}`);
  if (VERIFY_DIR) console.log(`previews -> ${path.resolve(VERIFY_DIR)}`);
}

main();
