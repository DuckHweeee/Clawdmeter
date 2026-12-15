#!/usr/bin/env node
/**
 * Renders Clawd animation frames for the macOS widget, straight out of
 * firmware/src/splash_animations.h — the same official art the device plays,
 * no new artwork and no ImageMagick.
 *
 * A widget cannot run an animation loop: WidgetKit renders a timeline of static
 * entries. So each frame becomes its own PNG and the widget steps through them
 * one timeline entry at a time. Frames of one animation share a bounding box
 * (w/h are per animation in the header), so stepping them never makes Clawd
 * jump around.
 *
 * Usage:
 *   node make_widget_frames.js <out dir> [cell px]
 *
 * Writes <anim>_NN.png plus clawd_anims.json (the manifest the widget reads:
 * frame lists, loop region, and which animation each usage group uses).
 */
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const OUT = process.argv[2] || 'widget-frames';
const CELL = parseInt(process.argv[3] || '8', 10);

// One animation per usage group, escalating in energy — the widget's analogue
// of the firmware's GROUP_NAMES table (splash.cpp), trimmed to core poses that
// stay readable at widget size.
const GROUPS = ['walking', 'waving', 'dancing', 'jumping happy'];

const src = fs.readFileSync(
  path.join(__dirname, '..', 'firmware', 'src', 'splash_animations.h'), 'utf8');

const rgb565 = c => [((c >> 11) & 0x1f) * 255 / 31, ((c >> 5) & 0x3f) * 255 / 63, (c & 0x1f) * 255 / 31]
  .map(Math.round);

// PNG writer (same approach as make_app_icon.js).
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

function readAnim(name) {
  const ident = name.replace(/[^A-Za-z0-9]+/g, '_');
  const grab = (re, what) => {
    const m = src.match(re);
    if (!m) throw new Error(`could not find ${what} for "${name}"`);
    return m[1];
  };
  const def = grab(new RegExp(`\\{"${name}", "[a-z]+", ([^,]+, [^,]+, [^,]+, [^,]+, [^,]+, [^,]+, [^,]+)`), 'definition')
    .split(',').map(v => parseInt(v.trim(), 10));
  const [w, h, , , frameCount, loopStart, loopEnd] = def;
  const palette = grab(new RegExp(`splash_${ident}_palette\\[\\d+\\] = \\{([^}]*)\\}`), 'palette')
    .split(',').map(v => parseInt(v.trim(), 16));
  const cells = grab(new RegExp(`splash_${ident}_frames\\[\\d+\\] = \\{([\\s\\S]*?)\\n\\};`), 'frames')
    .split(',').map(v => parseInt(v.trim(), 10)).filter(v => !Number.isNaN(v));
  return { name, ident, w, h, frameCount, loopStart, loopEnd, palette, cells };
}

// Transparent background: the widget paints its own, and Clawd has to sit on it
// cleanly at any size.
function renderFrame(a, frame) {
  const W = a.w * CELL, H = a.h * CELL;
  const buf = Buffer.alloc(W * H * 4);       // zeroed == fully transparent
  const base = frame * a.w * a.h;
  for (let gy = 0; gy < a.h; gy++)
    for (let gx = 0; gx < a.w; gx++) {
      const code = a.cells[base + gy * a.w + gx];
      if (!code) continue;
      const [r, g, b] = rgb565(a.palette[code]);
      for (let dy = 0; dy < CELL; dy++)
        for (let dx = 0; dx < CELL; dx++) {
          const o = ((gy * CELL + dy) * W + gx * CELL + dx) * 4;
          buf[o] = r; buf[o + 1] = g; buf[o + 2] = b; buf[o + 3] = 255;
        }
    }
  return { W, H, buf };
}

fs.mkdirSync(OUT, { recursive: true });
const manifest = { groups: GROUPS, anims: {} };
let total = 0;
for (const name of GROUPS) {
  const a = readAnim(name);
  const files = [];
  for (let f = 0; f < a.frameCount; f++) {
    const { W, H, buf } = renderFrame(a, f);
    const file = `${a.ident}_${String(f).padStart(2, '0')}.png`;
    writePng(path.join(OUT, file), W, H, buf);
    files.push(file);
    total++;
  }
  manifest.anims[name] = {
    w: a.w, h: a.h, loopStart: a.loopStart, loopEnd: a.loopEnd, frames: files,
  };
  console.log(`${name}: ${a.frameCount} frames (${a.w}x${a.h} cells, loop ${a.loopStart}-${a.loopEnd})`);
}
fs.writeFileSync(path.join(OUT, 'clawd_anims.json'), JSON.stringify(manifest, null, 1));
console.log(`-> ${OUT} (${total} PNGs + clawd_anims.json, ${CELL}px cells)`);
