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

`npm run build` does three things after Astro: `pagefind --site dist` makes the docs search
index (only pages of the default version, marked `data-pagefind-body`), and
`scripts/compress.mjs` writes a `.br`, `.zst` and `.gz` next to every text file, which Caddy
serves as they are (`precompressed`). Under `npm run dev` there is no search.

Pictures go in `src/assets/` and on the page through `<Picture>` from `astro:assets`: Astro
makes AVIF, WebP and JPEG in the widths given, with a hash in the name, so Caddy caches them for a
year. `public/` is for files that need a fixed URL (favicons, `versions.json`, `robots.txt`).

There is no inline JavaScript: the CSP allows scripts only from the site itself
(`deploy/files/Caddyfile.tmpl`). Scripts go in a file (`public/docs.js`, `public/redirect.js`).
The JSON-LD blocks (`<script type="application/ld+json">`) are data, not scripts: the CSP does
not apply to them.

For AI tools and search engines, all made from the docs at build time:

- every docs page also as Markdown (`/docs/0.x/installation.md`), linked from the page with
  `<link rel="alternate" type="text/markdown">`;
- `/llms.txt` (what Yomi is, and every page of the default version with its description) and
  `/llms-full.txt` (all those pages in one file), see `src/lib/llms.ts`;
- a description per docs page, from its first paragraph (`describe` in `src/lib/docs.ts`);
- structured data (schema.org): the software on the home page, an article with breadcrumbs on
  every docs page. The facts about Yomi are in `src/lib/site.ts`.

## Deploying

By hand: *Actions → deploy → Run workflow*. It also runs by itself after a yomi-server release
(see [versions.json](#versionsjson)) and after a push to yomiwatch/docs on a branch listed in
`src/versions.json` (its `rebuild-website.yml` sends a `docs-updated` dispatch; pushes to other
docs branches are skipped). A push to `main` of this repository alone does not deploy. The VPS
setup, the signed releases and rollback are in [deploy/README.md](deploy/README.md).

## A new docs version

The site shows the versions in `src/versions.json` (now only `0.x`, the default; the docs'
`main` branch, the next release, is not shown). For a new version, make the branch in
yomiwatch/docs (for example `1.x`), add it to `src/versions.json` and set `default` to it when it
is the current release. With more than one version the docs get a version menu.

Links from outside use no version: `https://yomi.watch/docs/<page>` (servers, READMEs). The site
sends them to the same page of the default version, keeping the `#anchor`, so they keep working
when the default changes. A version that is taken out of the list goes in `retiredVersions` in
`src/lib/docs.ts` (now `main`, the only version before `0.x`); its links go to the default too.

## versions.json

`public/versions.json` is served at `https://yomi.watch/versions.json` and read only by servers
(the update check); the TV app and Connect do not read it, they have their own minimum built in.
It holds the newest `stable` and `prerelease` server
release (`version`, `date`, `notes`, `highlights`; either may be `null`) and the minimum server
API level that the TV app and Connect need (`tv`, `connect`), so a server can warn its owner. Caddy serves it with
`Cache-Control: public, max-age=3600`.

On every server release, yomi-server's release workflow sends a `server-released` dispatch with
the tag. `.github/workflows/server-released.yml` runs `node scripts/release-to-versions.mjs <tag>`
(it reads the release with `gh`; the highlights are the first 5 bullets under `## Highlights` in
the release notes), commits `public/versions.json`, pushes to main and starts `deploy.yml` with `gh workflow run` (a push
made with `GITHUB_TOKEN` does not trigger it by itself). Nothing is pushed or deployed when the file did not change. A
stable release also clears an older prerelease. Run the workflow by hand with a `tag` input to
redo one. Test the script with `node --test scripts/release-to-versions.test.mjs`.

### Announcing a planned minimum

To warn in advance that the TV app or Connect will need a newer server, edit `tv.planned` or
`connect.planned` by hand, commit and push:

```json
"tv": { "minServerApiLevel": 1, "planned": { "minServerApiLevel": 2, "from": "2028-03-01" } }
```

Announce at least 3 months ahead, and only raise to a level L when the newest server release
below L is at least 12 months old. When the date comes, ship the raised constant in the TV app or
Connect, raise `minServerApiLevel` here and set `planned` back to `null`. The release
script never touches `tv` or `connect`. A push does not deploy: run the deploy workflow after it.

## License

The code of this site is licensed under the [MIT License](LICENSE). The Yomi name and logo are
not covered by it. The films and images in the screenshots (Sintel, Big Buck Bunny, Sprite
Fright and the other Blender Studio open movies) are © Blender Foundation,
[studio.blender.org](https://studio.blender.org/films/), under CC BY. The documentation comes
from [yomiwatch/docs](https://github.com/yomiwatch/docs), under CC BY 4.0.
