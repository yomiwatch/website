# yomi.watch

The website of Yomi: the home page and the documentation. Built with [Astro](https://astro.build)
as a static site.

The documentation itself lives in [yomiwatch/docs](https://github.com/yomiwatch/docs), like
laravel.com and laravel/docs. At build time `scripts/fetch-docs.mjs` clones every version listed
in `src/versions.json` (one branch per version) into `.docs/`; each page becomes
`/docs/<version>/<page>`, and `documentation.md` becomes the sidebar.

## Development

Requires Node 24.

```sh
npm install
npm run dev                       # docs from GitHub
DOCS_DIR=../docs npm run dev      # docs from a local checkout next to this one
npm run build                     # static site in dist/
npm run check                     # type check
```

## A new docs version

Make the branch in yomiwatch/docs (for example `1.x`), add it to `src/versions.json` and set
`default` to it when it is the current release.
