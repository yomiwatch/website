// Reads the documentation fetched by scripts/fetch-docs.mjs (.docs/<version>/).
// documentation.md is the navigation; every other .md file is a page.
import { readdirSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { createMarkdownProcessor } from "@astrojs/markdown-remark";
import config from "../versions.json";

export type Version = { name: string; branch: string; label: string };
export type NavLink = { title: string; page: string };
export type NavGroup = { title: string; links: NavLink[] };

export const versions: Version[] = config.versions;
export const defaultVersion: string = config.default;
// Versions that were on the site once and are not listed any more: their links go to the
// default version (main was the only version before 0.x).
export const retiredVersions: string[] = ["main"].filter((n) => !versions.some((v) => v.name === n));

const docsRoot = resolve(process.cwd(), ".docs");
// Not pages: the navigation and the repository's own readme/license.
const notPages = new Set(["documentation", "readme", "license"]);

function source(version: string, file: string): string {
  return readFileSync(resolve(docsRoot, version, file), "utf8").replaceAll("{{version}}", version);
}

export function pages(version: string): string[] {
  return readdirSync(resolve(docsRoot, version))
    .filter((f) => f.endsWith(".md"))
    .map((f) => f.slice(0, -3))
    .filter((p) => !notPages.has(p.toLowerCase()));
}

/** Parses documentation.md: "- ## Group" lines with "    - [Title](/docs/v/page)" below. */
export function navigation(version: string): NavGroup[] {
  const groups: NavGroup[] = [];
  for (const line of source(version, "documentation.md").split("\n")) {
    const group = line.match(/^- ## (.+)$/);
    if (group) {
      groups.push({ title: group[1].trim(), links: [] });
      continue;
    }
    const link = line.match(/^\s+- \[(.+?)\]\(\/docs\/[^/]+\/([\w-]+)\)/);
    if (link && groups.length) groups.at(-1)!.links.push({ title: link[1], page: link[2] });
  }
  return groups;
}

/** The page's Markdown for readers that are not browsers (AI tools, llms.txt): links to other
 * pages are absolute, and the "<a name>" anchors above the headings are left out. */
export function markdown(version: string, page: string, site: URL): string {
  return source(version, `${page}.md`)
    .replace(/^<a name="[^"]+"><\/a>\n/gm, "")
    .replace(/\]\(\//g, `](${new URL("/", site).href}`)
    .trimEnd() + "\n";
}

/** The first paragraph of plain text (not the list of sections, a heading or code), as one
 * line without Markdown: the page's description for search engines and llms.txt. */
export function describe(md: string): string {
  const plain = (s: string) =>
    s
      .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1")
      .replace(/[*`]/g, "")
      .replace(/\s+/g, " ")
      .trim();
  const blocks = md.split(/\n\s*\n/);
  for (const [i, block] of blocks.entries()) {
    const t = block.trim();
    if (!t || /^(#|- |\* |<|```|\d+\.|>|\|)/.test(t)) continue;
    let text = plain(t);
    // "Pick the guide that matches yours:" and a list: name the items (up to their own colon).
    if (text.endsWith(":") && blocks[i + 1]?.trim().startsWith("- ")) {
      const items = blocks[i + 1].split(/\n(?=- )/).map((item) => plain(item.replace(/^- /, "")).split(":")[0]);
      text += ` ${items.join(", ")}.`;
    }
    if (text.length <= 200) return text;
    // Long: whole sentences up to 200 characters, or else cut at a word.
    const cut = text.slice(0, 200);
    const end = cut.lastIndexOf(". ");
    return end > 60 ? cut.slice(0, end + 1) : cut.slice(0, cut.lastIndexOf(" ")) + "…";
  }
  return "";
}

let processor: Awaited<ReturnType<typeof createMarkdownProcessor>> | undefined;

export async function renderPage(version: string, page: string) {
  processor ??= await createMarkdownProcessor({
    shikiConfig: { theme: "github-dark-default" },
  });
  const md = source(version, `${page}.md`);
  const title = md.match(/^# (.+)$/m)?.[1].trim() ?? page;
  const description = describe(md);
  // The h1 goes into the layout; the rest is the page body.
  const rendered = await processor.render(md.replace(/^# .+\n/m, ""));
  // Markdown wraps each "<a name>" anchor in an empty paragraph; drop the paragraph.
  const code = rendered.code.replace(/<p>(<a name="[^"]+"><\/a>)<\/p>/g, "$1");
  // The list of sections that starts every page becomes the "On this page" column.
  // It runs up to the first section anchor (it may hold nested lists).
  const first = code.indexOf("<a name=");
  const head = first > 0 ? code.slice(0, first).trim() : "";
  return head.startsWith("<ul>") && head.endsWith("</ul>")
    ? { title, description, toc: head, html: code.slice(first) }
    : { title, description, toc: "", html: code };
}
