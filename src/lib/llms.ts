// llms.txt (https://llmstxt.org): what Yomi is and where the documentation of the default
// version is, for AI tools. llms-full.txt has every page in it as well.
import { defaultVersion, describe, markdown, navigation } from "./docs";
import { discord, github, latestRelease, siteDescription } from "./site";

function intro(site: URL): string {
  const abs = (path: string) => new URL(path, site).href;
  return `# Yomi

> ${siteDescription}

Yomi has three parts: Yomi Server runs on a machine at home (or on a VPS) and serves the
movies and series, with an admin screen and a player in the browser; the TV app plays them;
Yomi Connect gives the server a secure address and pairs a TV with a short code.

The latest release is ${latestRelease}. This is the documentation of version ${defaultVersion}.
Each link goes to a page as Markdown; without ".md" it is the web page. All pages in one file:
${abs("/llms-full.txt")}
`;
}

export function llms(site: URL): string {
  const abs = (path: string) => new URL(path, site).href;
  const groups = navigation(defaultVersion).map((g) => {
    const links = g.links.map((l) => {
      const about = describe(markdown(defaultVersion, l.page, site));
      return `- [${l.title}](${abs(`/docs/${defaultVersion}/${l.page}.md`)})${about ? `: ${about}` : ""}`;
    });
    return `## ${g.title}\n\n${links.join("\n")}\n`;
  });
  const optional = `## Optional\n\n- [Source code on GitHub](${github})\n- [Discord](${discord})\n`;
  return [intro(site), ...groups, optional].join("\n");
}

export function llmsFull(site: URL): string {
  const abs = (path: string) => new URL(path, site).href;
  const docs = navigation(defaultVersion).flatMap((g) =>
    g.links.map((l) => `Source: ${abs(`/docs/${defaultVersion}/${l.page}`)}\n\n${markdown(defaultVersion, l.page, site)}`),
  );
  return [intro(site), ...docs].join("\n---\n\n");
}
