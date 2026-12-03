// After the build: writes a .br, .zst and .gz next to every text file in dist/, for Caddy's
// `file_server { precompressed }`. Caddy then sends them as they are, compressed once at the
// highest level instead of on every request. Only kept when smaller than the file itself.
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { extname, join } from "node:path";
import { brotliCompressSync, constants, gzipSync, zstdCompressSync } from "node:zlib";

const dir = process.argv[2] ?? "dist";
const text = new Set([".html", ".css", ".js", ".mjs", ".json", ".svg", ".xml", ".txt", ".md"]);

const encoders = {
  br: (b) =>
    brotliCompressSync(b, {
      params: {
        [constants.BROTLI_PARAM_QUALITY]: constants.BROTLI_MAX_QUALITY,
        [constants.BROTLI_PARAM_SIZE_HINT]: b.length,
      },
    }),
  zst: (b) => zstdCompressSync(b, { params: { [constants.ZSTD_c_compressionLevel]: 19 } }),
  gz: (b) => gzipSync(b, { level: 9 }),
};

let files = 0;
let before = 0;
let after = 0;
for (const entry of readdirSync(dir, { recursive: true, withFileTypes: true })) {
  if (!entry.isFile() || !text.has(extname(entry.name))) continue;
  const path = join(entry.parentPath, entry.name);
  const raw = readFileSync(path);
  files++;
  before += raw.length;
  let best = raw.length;
  for (const [ext, encode] of Object.entries(encoders)) {
    const out = encode(raw);
    if (out.length >= raw.length) continue;
    writeFileSync(`${path}.${ext}`, out);
    best = Math.min(best, out.length);
  }
  after += best;
}
console.log(`compress: ${files} files, ${(before / 1024).toFixed(0)} KB -> ${(after / 1024).toFixed(0)} KB (smallest per file)`);
