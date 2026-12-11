# Deploying yomi.watch

The site is static: Caddy serves `/var/www/yomi.watch/current`, a link to the newest release.
A deploy is started by hand (*Actions → deploy → Run workflow*), by `server-released.yml`
after a yomi-server release changed `public/versions.json`, and by a push to yomiwatch/docs on a
branch listed in `src/versions.json` (a `docs-updated` dispatch). A push to `main` alone does not
deploy.

The workflow (`.github/workflows/deploy.yml`) builds the site, packs `dist/` into a
deterministic `tar.gz`, signs it in the `release-signing` environment and sends it in the
`production` environment over SSH to the VPS. There the `deploy` user can only run
`yomi-web-activate` (`deploy/activate.sh`). It:

- checks the checksum and the signature
- unpacks only plain files and directories
- installs the release as `releases/<UTC time>-<commit>` and switches `current`
- checks that Caddy serves the new `index.html`, and switches back if it does not

It keeps the 5 newest releases. A stolen deploy key alone cannot put anything on the site:
without a signature from a key in `RELEASE_SIGNING_PUBKEYS` every archive is refused.

The setup follows yomi-connect's `deploy/setup-vps.sh`. With `TV_APP_HOST` the VPS also
serves the TV app, see [The TV app](#the-tv-app-tv-appyomiwatch).

## Setting up the VPS

A fresh Debian 12 or 13 VPS, with root login over SSH for the first run.

1. Make the two keys for GitHub Actions on your Mac:

   ```sh
   ssh-keygen -t ed25519 -N '' -C yomi-web-deploy -f ~/.ssh/yomi-web-deploy
   ssh-keygen -t ed25519 -N '' -C yomi-web-release-ci -f ~/.ssh/yomi-web-release-ci
   ```

2. Copy `deploy/vps.env.example` to `deploy/vps.env` and fill it in: your admin user and key,
   the `.pub` halves of the two keys above, the VPS address and the host names. `vps.env` stays
   out of git.

3. Run the setup from this checkout:

   ```sh
   deploy/remote-setup.sh --user root    # the first time
   deploy/remote-setup.sh                # later, as ADMIN_USER (after a change to vps.env)
   ```

   It checks `vps.env`, copies `deploy/` to `~/yomi-web-deploy` on the VPS and runs
   `setup-vps.sh` there. That script:

   - sets up your admin user (SSH key, sudo), unattended-upgrades, fail2ban and ufw (SSH, 80,
     443)
   - asks you to test the admin login in a second terminal before it switches off root and
     password logins
   - installs Caddy from its own repository, with the admin API on a socket
   - installs `yomi-web-activate` and the restricted `deploy` user

   At the end it prints the DNS records, the GitHub settings with the host key lines, and a
   checklist. It is safe to run again.

4. DNS: an A record (and AAAA with an IPv6 address) for `yomi.watch` and `www.yomi.watch` to the
   VPS. Caddy gets the certificates itself.

5. GitHub (*yomiwatch/website → Settings*), as the setup prints them:

   | Where | Name | Value |
   |---|---|---|
   | Environment `production` | secret `VPS_SSH_KEY` | contents of `~/.ssh/yomi-web-deploy` (private) |
   | Environment `production` | secret `VPS_KNOWN_HOSTS` | the host key lines from the setup |
   | Environment `release-signing` | secret `RELEASE_SIGNING_KEY` | contents of `~/.ssh/yomi-web-release-ci` (private) |
   | Actions variables | `VPS_HOST` | the VPS address |
   | Actions variables | `VPS_SSH_PORT` | only when SSH is not on port 22 |

   Restrict both environments to the branch `main`. Required reviewers also hold up the deploy
   that `server-released.yml` starts after a server release.

6. Deploy: *Actions → deploy → Run workflow*.

The old secrets `DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY` and `DEPLOY_KNOWN_HOSTS` are no
longer used and can be deleted.

### A VPS set up with the earlier manual steps

`setup-vps.sh` also works on a VPS set up with the earlier version of this README:

- The releases in `/var/www/yomi.watch` stay and are handed to root.
- The `deploy` user's keys are replaced by the restricted `DEPLOY_PUBKEYS`.
- The old `caddy-stable.list` source makes way for the new one.
- `/etc/caddy/Caddyfile` is overwritten with `files/Caddyfile.tmpl`.

## The TV app (tv-app.yomi.watch)

The same VPS can serve the Yomi TV app, the static build of
[yomiwatch/yomi-tv](https://github.com/yomiwatch/yomi-tv), at `TV_APP_HOST`. It has its own
everything, so neither site can deploy the other:

- releases in `/var/www/yomi-tv`, installed by `yomi-tv-activate` (`deploy/tv-activate.sh`,
  taken over from yomi-connect, where the TV app was served before)
- the `deploy-tv` user, whose keys (`TV_DEPLOY_PUBKEYS`) can only run `yomi-tv-activate`
- the signers in `/etc/yomi-web/tv-release-signers` (`TV_RELEASE_SIGNING_PUBKEYS`, namespace
  `yomi-tv-release`)

Releases come from yomi-tv's release workflow (a published release) or its
`scripts/deploy-tv.sh`. To switch it on, fill in `TV_APP_HOST` and the two `TV_*` key lists in
`vps.env` and re-run `deploy/remote-setup.sh`; the setup prints the DNS record and the settings
of the yomi-tv repository. Leave `TV_APP_HOST` empty to switch it off again: the `deploy-tv` user
loses its keys and sudo rule.

Moving the TV app here from the Connect VPS (the domain stays, so no TV has to pair again):

1. Run the setup with `TV_APP_HOST=tv-app.yomi.watch` and the keys of the Connect VPS's
   `vps.env`.
2. In yomi-tv (*Settings → Environments → production*), set `VPS_HOST` (variable) and
   `VPS_KNOWN_HOSTS` (secret) to this VPS. `VPS_SSH_KEY` and `RELEASE_SIGNING_KEY` stay.
3. Point the A/AAAA records of `tv-app.yomi.watch` at this VPS (lower the TTL a day before).
   Caddy gets the certificate once the records point here.
4. Deploy the current version: re-run the release workflow of the latest yomi-tv release, or
   `scripts/deploy-tv.sh --host <this VPS> --build --version <tag>` from a checkout of that tag.
   `yomi-tv-activate` checks the new release through Caddy, so this works only after step 3;
   until then the TV app answers 404 here.
5. On the Connect VPS, empty `TV_APP_HOST` in its `vps.env` and re-run its setup.

Rollback of a TV release: `scripts/deploy-tv.sh --host <this VPS> --list` and `--switch`, or as
the admin `sudo yomi-tv-activate --list` / `--switch <version>`. Releases from before the move
stay on the Connect VPS.

## Releases and rollback

As the admin on the VPS:

```sh
sudo yomi-web-activate --list              # * marks the live release
sudo yomi-web-activate --switch <version>  # back to an earlier release
```

## Tests

```sh
deploy/test/run.sh    # shellcheck and the tests (in a debian:12 container on macOS)
```
