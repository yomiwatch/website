// sitemap.xml: the home page and every page of the listed docs versions (no redirects).
import type { APIRoute } from "astro";
import { pages, versions } from "../lib/docs";

export const GET: APIRoute = ({ site }) => {
  const paths = ["/", ...versions.flatMap((v) => pages(v.name).map((p) => `/docs/${v.name}/${p}`))];
  const urls = paths.map((p) => `  <url><loc>${new URL(p, site).href}</loc></url>`).join("\n");
  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls}\n</urlset>\n`;
  return new Response(xml, { headers: { "Content-Type": "application/xml" } });
};
