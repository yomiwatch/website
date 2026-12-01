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

## versions.json

`public/versions.json` is served at `https://yomi.watch/versions.json` and read by servers (the
update check), the TV app and Connect. It holds the newest `stable` and `prerelease` server
release (`version`, `date`, `notes`, `highlights`; either may be `null`) and the minimum server
API level that the TV app and Connect need (`tv`, `connect`). Caddy serves it with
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

When the date comes, raise `minServerApiLevel` and set `planned` back to `null`. The release
script never touches `tv` or `connect`.
