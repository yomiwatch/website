// What the site says about Yomi in more than one place: the meta description, llms.txt and
// the structured data (schema.org) on the home page.
import versions from "../../public/versions.json";

export const siteDescription =
  "Yomi turns the movies and series on a computer at home into your own streaming service, for your TV and your browser.";

export const github = "https://github.com/yomiwatch";
export const discord = "https://discord.gg/2hqnFdpBCF";

/** schema.org ids, so the docs pages can point at the software and the site. */
export const ids = (site: URL) => ({
  website: new URL("/#website", site).href,
  software: new URL("/#software", site).href,
});

export const latestRelease: string = versions.stable.version;
