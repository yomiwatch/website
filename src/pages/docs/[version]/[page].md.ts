// Every docs page also as Markdown (/docs/0.x/installation.md), for AI tools: shorter and
// cleaner to read than the HTML. The HTML page links to it (<link rel="alternate">).
import type { APIRoute, GetStaticPaths } from "astro";
import { markdown, pages, versions } from "../../../lib/docs";

export const getStaticPaths: GetStaticPaths = () =>
  versions.flatMap((v) => pages(v.name).map((page) => ({ params: { version: v.name, page } })));

export const GET: APIRoute = ({ params, site }) =>
  new Response(markdown(params.version!, params.page!, site!), {
    headers: { "Content-Type": "text/markdown; charset=utf-8" },
  });
