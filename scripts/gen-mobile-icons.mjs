#!/usr/bin/env node
// Copyright 2026, AgentMux Corp.
// SPDX-License-Identifier: Apache-2.0
//
// Every raster and layer of the mobile app icon, drawn from one source, assets/icon/agentmux-mark.svg (four flat
// blocks on a 448 unit grid), so the platforms cannot drift:
//
//   node scripts/gen-mobile-icons.mjs           write every file
//   node scripts/gen-mobile-icons.mjs --check   fail if a committed file isn't what this would write
//
// Style 8: navy blocks (#2b3a8a) on pale lavender (#c9d2f5), contrast 6.76:1. Written:
//   iOS      ios/Runner/Assets.xcassets/AppIcon.appiconset: three 1024 px pictures, light, dark (lavender blocks on the dark
//            tile #111016) and tinted (grey: the system tints it), all square and opaque (no alpha channel: the App Store
//            refuses one; iOS rounds the corners itself), in the asset catalog's appearance slots (iOS 18). Contents.json.
//   Android  an adaptive icon (res/mipmap-anydpi-v26/ic_launcher.xml): a lavender background colour, a navy foreground
//            layer and a one-colour monochrome layer for themed icons (vector drawables, 108 dp), the square mark inside
//            the 66 dp safe circle (side 66 / sqrt 2 = 46.7 dp); and the legacy mipmap PNGs for Android before 8.
//   App      assets/icon/icon.png (1024 px, opaque): the mark the welcome screen draws as the app icon.
//   Launch   ios/Runner/Assets.xcassets/LaunchImage.imageset: the mark alone, transparent around it, at 1x, 2x and 3x.

import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { deflateSync } from "node:zlib";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const GRID = 448;

export const LAVENDER = [0xc9, 0xd2, 0xf5];
export const NAVY = [0x2b, 0x3a, 0x8a];
export const DARK_TILE = [0x11, 0x10, 0x16];
export const TINT_TILE = [28, 28, 30]; // the tinted picture is grey: the system colours it
export const TINT_MARK = [232, 232, 232];

/** Share of an iOS icon's side the mark takes. */
export const IOS_MARK = 0.62;
/** Android adaptive layers are 108 dp; the safe zone is a circle of 66 dp, so the square mark is at most 66 / sqrt 2. */
export const LAYER_DP = 108;
export const MARK_DP = 66 / Math.SQRT2;
/** The iOS launch picture: 160 pt square, the mark 112 pt in the desktop's blue (the launch background colour is the catalog's). */
export const LAUNCH_PT = 160;
export const LAUNCH_MARK_PT = 112;
export const LAUNCH_MARK = [0x6b, 0x82, 0xde];

/** The `<rect>`s of the mark SVG, on the 448 grid: `{ x, y, w, h }`. */
export function readRects(svgText) {
    const rects = [];
    for (const m of svgText.matchAll(/<rect\b([^>]*)\/>/g)) {
        const attr = (name) => Number((m[1].match(new RegExp(`\\b${name}="([^"]*)"`)) ?? [])[1] ?? 0);
        rects.push({ x: attr("x"), y: attr("y"), w: attr("width"), h: attr("height") });
    }
    if (rects.length === 0) throw new Error("gen-mobile-icons: no <rect> in the mark SVG");
    return rects;
}

// ---- drawing: a premultiplied RGBA float canvas, exact area coverage ------------------------------

function canvas(w, h) {
    return { w, h, px: new Float64Array(w * h * 4) };
}

function over(c, x, y, rgb, cov) {
    if (cov <= 0 || x < 0 || y < 0 || x >= c.w || y >= c.h) return;
    const i = (y * c.w + x) * 4;
    const inv = 1 - cov;
    for (let k = 0; k < 3; k++) c.px[i + k] = (rgb[k] / 255) * cov + c.px[i + k] * inv;
    c.px[i + 3] = cov + c.px[i + 3] * inv;
}

function fillRect(c, x, y, w, h, rgb) {
    for (let py = Math.floor(y); py < Math.ceil(y + h); py++) {
        const cy = Math.min(py + 1, y + h) - Math.max(py, y);
        for (let px = Math.floor(x); px < Math.ceil(x + w); px++) over(c, px, py, rgb, (Math.min(px + 1, x + w) - Math.max(px, x)) * cy);
    }
}

/** A rounded rectangle (corner radius r px), 8 x 8 samples a pixel on the corners, exact elsewhere. */
function fillRoundRect(c, x, y, w, h, r, rgb) {
    const N = 8;
    const inside = (sx, sy) => {
        if (sx < x || sy < y || sx > x + w || sy > y + h) return false;
        const dx = Math.max(x + r - sx, 0, sx - (x + w - r));
        const dy = Math.max(y + r - sy, 0, sy - (y + h - r));
        return dx * dx + dy * dy <= r * r;
    };
    for (let py = Math.floor(y); py < Math.ceil(y + h); py++) {
        for (let px = Math.floor(x); px < Math.ceil(x + w); px++) {
            const corner = (px < x + r || px + 1 > x + w - r) && (py < y + r || py + 1 > y + h - r);
            let cov;
            if (corner) {
                let n = 0;
                for (let j = 0; j < N; j++) for (let i = 0; i < N; i++) n += inside(px + (i + 0.5) / N, py + (j + 0.5) / N) ? 1 : 0;
                cov = n / (N * N);
            } else {
                cov = (Math.min(px + 1, x + w) - Math.max(px, x)) * (Math.min(py + 1, y + h) - Math.max(py, y));
            }
            over(c, px, py, rgb, cov);
        }
    }
}

/** The mark, `side` px square with its top left at (ox, oy), in `rgb`. */
function drawMark(c, rects, ox, oy, side, rgb) {
    const k = side / GRID;
    for (const r of rects) fillRect(c, ox + r.x * k, oy + r.y * k, r.w * k, r.h * k, rgb);
}

/** A square icon of `size` px: the plate `bg` edge to edge, the mark in `fg` centred at `share` of the side. `round`: a corner radius share, 0 for none. */
export function drawIcon(rects, size, bg, fg, share = IOS_MARK, round = 0) {
    const c = canvas(size, size);
    if (round > 0) fillRoundRect(c, 0, 0, size, size, round * size, bg);
    else fillRect(c, 0, 0, size, size, bg);
    const side = size * share;
    drawMark(c, rects, (size - side) / 2, (size - side) / 2, side, fg);
    return c;
}

// ---- encoding -------------------------------------------------------------------------------------

const CRC = (() => {
    const t = new Uint32Array(256);
    for (let n = 0; n < 256; n++) {
        let v = n;
        for (let k = 0; k < 8; k++) v = v & 1 ? 0xedb88320 ^ (v >>> 1) : v >>> 1;
        t[n] = v >>> 0;
    }
    return t;
})();
const crc32 = (buf) => {
    let v = 0xffffffff;
    for (const b of buf) v = CRC[(v ^ b) & 0xff] ^ (v >>> 8);
    return (v ^ 0xffffffff) >>> 0;
};

/** An 8-bit PNG of canvas `c`: RGB with no alpha channel when `alpha` is false (the canvas must be opaque), else RGBA. */
export function encodePng(c, alpha) {
    const ch = alpha ? 4 : 3;
    const raw = Buffer.alloc((c.w * ch + 1) * c.h);
    for (let y = 0; y < c.h; y++) {
        raw[y * (c.w * ch + 1)] = 0;
        for (let x = 0; x < c.w; x++) {
            const i = (y * c.w + x) * 4;
            const a = c.px[i + 3];
            if (!alpha && a < 0.999999) throw new Error(`gen-mobile-icons: pixel ${x},${y} is not opaque (${a.toFixed(4)}) in a picture without alpha`);
            const o = y * (c.w * ch + 1) + 1 + x * ch;
            for (let k = 0; k < 3; k++) raw[o + k] = a > 0 ? Math.round(Math.min(1, c.px[i + k] / a) * 255) : 0;
            if (alpha) raw[o + 3] = Math.round(a * 255);
        }
    }
    const chunk = (type, data) => {
        const len = Buffer.alloc(4);
        len.writeUInt32BE(data.length);
        const body = Buffer.concat([Buffer.from(type, "ascii"), data]);
        const crc = Buffer.alloc(4);
        crc.writeUInt32BE(crc32(body));
        return Buffer.concat([len, body, crc]);
    };
    const ihdr = Buffer.alloc(13);
    ihdr.writeUInt32BE(c.w, 0);
    ihdr.writeUInt32BE(c.h, 4);
    ihdr.set([8, alpha ? 6 : 2, 0, 0, 0], 8); // 8 bit, RGBA or RGB, deflate, no filter, no interlace
    return Buffer.concat([
        Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
        chunk("IHDR", ihdr),
        chunk("IDAT", deflateSync(raw, { level: 9 })),
        chunk("IEND", Buffer.alloc(0)),
    ]);
}

// ---- Android vector layers ------------------------------------------------------------------------

const hex = (rgb) => `#${rgb.map((v) => v.toString(16).padStart(2, "0")).join("").toUpperCase()}`;
const num = (v) => String(Math.round(v * 1000) / 1000);

/** A 108 dp vector drawable of the mark, centred, `MARK_DP` a side, filled with `color` (an Android #AARRGGBB or #RRGGBB). */
export function layerXml(rects, color, note) {
    const k = MARK_DP / GRID;
    const off = (LAYER_DP - MARK_DP) / 2;
    const paths = rects
        .map((r) => `    <path android:fillColor="${color}" android:pathData="M${num(off + r.x * k)},${num(off + r.y * k)}h${num(r.w * k)}v${num(r.h * k)}h${num(-r.w * k)}z" />`)
        .join("\n");
    return `<?xml version="1.0" encoding="utf-8"?>
<!-- ${note} Written by scripts/gen-mobile-icons.mjs from assets/icon/agentmux-mark.svg; do not edit by hand. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="${LAYER_DP}dp"
    android:height="${LAYER_DP}dp"
    android:viewportWidth="${LAYER_DP}"
    android:viewportHeight="${LAYER_DP}">
${paths}
</vector>
`;
}

/**
 * The status-bar icon of a notification: 24 dp, the mark alone in one colour (the system draws only its shape, so no
 * plate), `STATUS_MARK_DP` a side with the rest as margin. The launcher mipmap is a coloured plate and shows as a blank
 * square there.
 */
export const STATUS_DP = 24;
export const STATUS_MARK_DP = 20;
export function statusBarXml(rects) {
    const k = STATUS_MARK_DP / GRID;
    const off = (STATUS_DP - STATUS_MARK_DP) / 2;
    const paths = rects
        .map((r) => `    <path android:fillColor="#FFFFFFFF" android:pathData="M${num(off + r.x * k)},${num(off + r.y * k)}h${num(r.w * k)}v${num(r.h * k)}h${num(-r.w * k)}z" />`)
        .join("\n");
    return `<?xml version="1.0" encoding="utf-8"?>
<!-- The status-bar icon of a notification: the mark in one colour on nothing, which the system draws as a shape. Written by scripts/gen-mobile-icons.mjs from assets/icon/agentmux-mark.svg; do not edit by hand. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="${STATUS_DP}dp"
    android:height="${STATUS_DP}dp"
    android:viewportWidth="${STATUS_DP}"
    android:viewportHeight="${STATUS_DP}">
${paths}
</vector>
`;
}

const ADAPTIVE_XML = `<?xml version="1.0" encoding="utf-8"?>
<!-- The adaptive launcher icon: lavender background, navy mark, and a one-colour layer the system tints for themed icons.
     Written by scripts/gen-mobile-icons.mjs; do not edit by hand. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />
</adaptive-icon>
`;

const BACKGROUND_XML = `<?xml version="1.0" encoding="utf-8"?>
<!-- Written by scripts/gen-mobile-icons.mjs; do not edit by hand. -->
<resources>
    <color name="ic_launcher_background">${hex(LAVENDER)}</color>
</resources>
`;

const IOS_CONTENTS = `${JSON.stringify(
    {
        images: [
            { filename: "Icon-App-1024x1024@1x.png", idiom: "universal", platform: "ios", size: "1024x1024" },
            {
                appearances: [{ appearance: "luminosity", value: "dark" }],
                filename: "Icon-App-1024x1024-dark@1x.png",
                idiom: "universal",
                platform: "ios",
                size: "1024x1024",
            },
            {
                appearances: [{ appearance: "luminosity", value: "tinted" }],
                filename: "Icon-App-1024x1024-tinted@1x.png",
                idiom: "universal",
                platform: "ios",
                size: "1024x1024",
            },
        ],
        info: { author: "xcode", version: 1 },
    },
    null,
    2,
)}\n`;

/** The legacy per-size iOS pictures this replaced: removed by a write, flagged by a check. */
export const OLD_IOS_PICTURES = [
    "20x20@1x", "20x20@2x", "20x20@3x", "29x29@1x", "29x29@2x", "29x29@3x", "40x40@1x", "40x40@2x", "40x40@3x", "50x50@1x", "50x50@2x",
    "57x57@1x", "57x57@2x", "60x60@2x", "60x60@3x", "72x72@1x", "72x72@2x", "76x76@1x", "76x76@2x", "83.5x83.5@2x",
].map((s) => `ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-${s}.png`);

const ANDROID_LEGACY = { mdpi: 48, hdpi: 72, xhdpi: 96, xxhdpi: 144, xxxhdpi: 192 };

/** Every output: `{ path (from the repo root), bytes }`. */
export function outputs(root = ROOT) {
    const rects = readRects(readFileSync(join(root, "assets/icon/agentmux-mark.svg"), "utf8"));
    const out = [];
    const png = (path, c, alpha) => out.push({ path, bytes: encodePng(c, alpha) });
    const set = "ios/Runner/Assets.xcassets/AppIcon.appiconset";

    png(`${set}/Icon-App-1024x1024@1x.png`, drawIcon(rects, 1024, LAVENDER, NAVY), false);
    png(`${set}/Icon-App-1024x1024-dark@1x.png`, drawIcon(rects, 1024, DARK_TILE, LAVENDER), false);
    png(`${set}/Icon-App-1024x1024-tinted@1x.png`, drawIcon(rects, 1024, TINT_TILE, TINT_MARK), false);
    out.push({ path: `${set}/Contents.json`, bytes: Buffer.from(IOS_CONTENTS) });

    const res = "android/app/src/main/res";
    out.push({ path: `${res}/mipmap-anydpi-v26/ic_launcher.xml`, bytes: Buffer.from(ADAPTIVE_XML) });
    out.push({ path: `${res}/values/ic_launcher_background.xml`, bytes: Buffer.from(BACKGROUND_XML) });
    out.push({
        path: `${res}/drawable/ic_launcher_foreground.xml`,
        bytes: Buffer.from(layerXml(rects, hex(NAVY), "The adaptive icon's foreground: the mark in navy, inside the 66 dp safe circle.")),
    });
    out.push({
        path: `${res}/drawable/ic_launcher_monochrome.xml`,
        bytes: Buffer.from(layerXml(rects, "#FF000000", "The adaptive icon's themed layer: the mark in one colour, which the system tints.")),
    });
    out.push({ path: `${res}/drawable/ic_stat_agentmux.xml`, bytes: Buffer.from(statusBarXml(rects)) });
    for (const [density, size] of Object.entries(ANDROID_LEGACY)) png(`${res}/mipmap-${density}/ic_launcher.png`, drawIcon(rects, size, LAVENDER, NAVY, IOS_MARK, 0.2237), true);

    png("assets/icon/icon.png", drawIcon(rects, 1024, LAVENDER, NAVY), false);

    // The iOS launch screen's picture: the mark alone (transparent around it) over the launch background colour, in the
    // desktop's blue. 160 pt square at 1x, 2x and 3x, the mark 112 pt: 8 px a 32 unit step at 1x, so every edge is a whole pixel.
    const launch = "ios/Runner/Assets.xcassets/LaunchImage.imageset";
    for (const [scale, suffix] of [[1, ""], [2, "@2x"], [3, "@3x"]]) {
        const c = canvas(LAUNCH_PT * scale, LAUNCH_PT * scale);
        const side = LAUNCH_MARK_PT * scale;
        drawMark(c, rects, (c.w - side) / 2, (c.h - side) / 2, side, LAUNCH_MARK);
        png(`${launch}/LaunchImage${suffix}.png`, c, true);
    }
    return out;
}

const sha = (b) => createHash("sha256").update(b).digest("hex");

function main(argv) {
    const check = argv.includes("--check");
    const stale = [];
    for (const { path, bytes } of outputs()) {
        const file = join(ROOT, path);
        if (existsSync(file) && sha(readFileSync(file)) === sha(bytes)) continue;
        if (check) stale.push(path);
        else {
            mkdirSync(dirname(file), { recursive: true });
            writeFileSync(file, bytes);
            console.log(`  wrote ${path}`);
        }
    }
    for (const path of OLD_IOS_PICTURES) {
        const file = join(ROOT, path);
        if (!existsSync(file)) continue;
        if (check) stale.push(`${path} (no longer used)`);
        else {
            rmSync(file);
            console.log(`  removed ${path}`);
        }
    }
    if (check && stale.length) {
        console.error(`gen-mobile-icons: ${stale.length} file(s) are not what assets/icon/agentmux-mark.svg draws:\n${stale.map((p) => `  - ${p}`).join("\n")}\nRun: node scripts/gen-mobile-icons.mjs`);
        process.exit(1);
    }
    if (check) console.log("gen-mobile-icons: ok (every icon is current)");
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main(process.argv.slice(2));
