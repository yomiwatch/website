// Fetches the documentation (github.com/yomiwatch/docs) into .docs/<version>/,
// one folder per version in src/versions.json, like laravel.com does with
// laravel/docs.
//
//   DOCS_DIR=../docs   use a local checkout for every version instead (writing docs)
//   DOCS_REPO=<url>    clone from another URL (default: the GitHub repository)
import { execFileSync } from "node:child_process";
import { cpSync, existsSync, readFileSync, rmSync, mkdirSync } from "node:fs";
import { resolve } from "node:path";

const root = resolve(import.meta.dirname, "..");
const { versions } = JSON.parse(readFileSync(resolve(root, "src/versions.json"), "utf8"));
const repo = process.env.DOCS_REPO ?? "https://github.com/yomiwatch/docs.git";
const local = process.env.DOCS_DIR ? resolve(process.env.DOCS_DIR) : null;
const out = resolve(root, ".docs");

rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });

for (const v of versions) {
  const dest = resolve(out, v.name);
  if (local) {
    cpSync(local, dest, { recursive: true, filter: (p) => !p.includes("/.git") });
  } else {
    execFileSync("git", ["clone", "--quiet", "--depth", "1", "--branch", v.branch, repo, dest], {
      stdio: "inherit",
    });
    rmSync(resolve(dest, ".git"), { recursive: true, force: true });
  }
  if (!existsSync(resolve(dest, "documentation.md"))) {
    throw new Error(`docs for ${v.name} have no documentation.md`);
  }
  console.log(`docs ${v.name} ← ${local ?? `${repo}#${v.branch}`}`);
}
