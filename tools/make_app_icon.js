#!/usr/bin/env node
/**
 * Renders the app icon from the official Clawd pixel art already in the repo —
 * no new artwork, and no ImageMagick. Pulls one frame out of
 * splash_animations.h (default: the idle pose that every animation shares) and
 * scales it with nearest-neighbour, which is lossless for pixel art.
 *
 * Emits the PNG set macOS's iconutil expects.
 *
 * Usage:
 *   node make_app_icon.js <out.iconset> [anim name] [frame]
 *   node make_app_icon.js --menubar <out.png> <size> [anim name] [frame]
 *
 * --menubar renders a single transparent-background PNG for an NSStatusItem
 * (the menu bar supplies its own background, so the icon must not carry one).
 */
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const MENUBAR = process.argv[2] === '--menubar';
const OUT = (MENUBAR ? process.argv[3] : process.argv[2]) || 'Clawdmeter.iconset';
const MENUBAR_SIZE = MENUBAR ? parseInt(process.argv[4] || '36', 10) : 0;
const WANT = (MENUBAR ? process.argv[5] : process.argv[3]) || 'waving';
const FRAME = parseInt((MENUBAR ? process.argv[6] : process.argv[4]) || '0', 10);

const src = fs.readFileSync(
  path.join(__dirname, '..', 'firmware', 'src', 'splash_animations.h'), 'utf8');

const ident = WANT.replace(/[^A-Za-z0-9]+/g, '_');
const grab = (re, what) => {
  const m = src.match(re);
  if (!m) throw new Error(`could not find ${what} for "${WANT}"`);
  return m[1];
};
const palette = grab(new RegExp(`splash_${ident}_palette\\[\\d+\\] = \\{([^}]*)\\}`), 'palette')
  .split(',').map(v => parseInt(v.trim(), 16));
const cells = grab(new RegExp(`splash_${ident}_frames\\[\\d+\\] = \\{([\\s\\S]*?)\\n\\};`), 'frames')
  .split(',').map(v => parseInt(v.trim(), 10)).filter(v => !Number.isNaN(v));
const def = grab(new RegExp(`\\{"${WANT}", "[a-z]+", (\\d+, \\d+)`), 'dimensions').split(',');
const w = +def[0], h = +def[1];

const rgb565 = c => [((c >> 11) & 0x1f) * 255 / 31, ((c >> 5) & 0x3f) * 255 / 63, (c & 0x1f) * 255 / 31]
  .map(Math.round);

// PNG writer (same approach as convert_mascot_pack.js).
let T = null;
const crc = u => {
  if (!T) { T = new Int32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; T[n] = c; } }
  let c = -1; for (const v of u) c = T[(c ^ v) & 255] ^ (c >>> 8); return (c ^ -1) >>> 0;
};
const chunk = (t, d) => {
  const l = Buffer.alloc(4); l.writeUInt32BE(d.length);
  const td = Buffer.concat([Buffer.from(t), d]);
  const c = Buffer.alloc(4); c.writeUInt32BE(crc(td));
  return Buffer.concat([l, td, c]);
};
function writePng(file, W, H, rgba) {
  const raw = Buffer.alloc((W * 4 + 1) * H);
  for (let y = 0; y < H; y++) {
    raw[y * (W * 4 + 1)] = 0;
    rgba.copy(raw, y * (W * 4 + 1) + 1, y * W * 4, (y + 1) * W * 4);
  }
  const ih = Buffer.alloc(13);
  ih.writeUInt32BE(W, 0); ih.writeUInt32BE(H, 4); ih[8] = 8; ih[9] = 6;
  fs.writeFileSync(file, Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk('IHDR', ih), chunk('IDAT', zlib.deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0)),
  ]));
}

// Square canvas, art centred with a margin. Opaque Clawdmeter black for the app
// icon; transparent for the menu bar, which paints its own background.
function render(size, transparent = false) {
  const BG = [10, 10, 10];
  const margin = transparent ? 0 : Math.round(size * 0.16);
  const inner = size - margin * 2;
  const cell = Math.max(1, Math.floor(inner / Math.max(w, h)));
  const artW = w * cell, artH = h * cell;
  const ox = Math.round((size - artW) / 2), oy = Math.round((size - artH) / 2);
  const buf = Buffer.alloc(size * size * 4);   // zeroed == fully transparent
  if (!transparent) {
    for (let i = 0; i < size * size; i++) {
      buf[i * 4] = BG[0]; buf[i * 4 + 1] = BG[1]; buf[i * 4 + 2] = BG[2]; buf[i * 4 + 3] = 255;
    }
  }
  const base = FRAME * w * h;
  for (let gy = 0; gy < h; gy++)
    for (let gx = 0; gx < w; gx++) {
      const code = cells[base + gy * w + gx];
      if (!code) continue;                       // background stays the canvas
      const [r, g, b] = rgb565(palette[code]);
      for (let dy = 0; dy < cell; dy++)
        for (let dx = 0; dx < cell; dx++) {
          const x = ox + gx * cell + dx, y = oy + gy * cell + dy;
          if (x < 0 || y < 0 || x >= size || y >= size) continue;
          const o = (y * size + x) * 4;
          buf[o] = r; buf[o + 1] = g; buf[o + 2] = b; buf[o + 3] = 255;
        }
    }
  return buf;
}

if (MENUBAR) {
  fs.mkdirSync(path.dirname(path.resolve(OUT)), { recursive: true });
  writePng(OUT, MENUBAR_SIZE, MENUBAR_SIZE, render(MENUBAR_SIZE, true));
  console.log(`${WANT} frame ${FRAME} -> ${OUT} (${MENUBAR_SIZE}x${MENUBAR_SIZE}, transparent)`);
  process.exit(0);
}

fs.mkdirSync(OUT, { recursive: true });
const sizes = [16, 32, 128, 256, 512];
for (const s of sizes) {
  writePng(path.join(OUT, `icon_${s}x${s}.png`), s, s, render(s));
  writePng(path.join(OUT, `icon_${s}x${s}@2x.png`), s * 2, s * 2, render(s * 2));
}
console.log(`${WANT} frame ${FRAME} (${w}x${h} cells) -> ${OUT} (${sizes.length * 2} PNGs)`);
