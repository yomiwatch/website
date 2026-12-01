# Deploying yomi.watch

The site is static: Caddy serves `/var/www/yomi.watch/current`, and the GitHub Action
(`.github/workflows/deploy.yml`) uploads every build as a new release and switches the link.

## Setting up the VPS (once)

As root, on Debian or Ubuntu:

```sh
# Caddy (https certificates for yomi.watch come automatically)
apt-get install -y debian-keyring debian-archive-keyring apt-transport-https curl rsync
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
apt-get update && apt-get install -y caddy

# The user the Action logs in as; it may only write the site.
useradd --create-home --shell /bin/bash deploy
install -d -o deploy -g deploy /var/www/yomi.watch /var/www/yomi.watch/releases
install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
ssh-keygen -t ed25519 -N '' -C 'github-actions yomi.watch' -f /root/deploy_key
install -m 600 -o deploy -g deploy /root/deploy_key.pub /home/deploy/.ssh/authorized_keys

# The Caddy configuration from this repository
cp Caddyfile /etc/caddy/Caddyfile && systemctl reload caddy
```

Then, in GitHub (yomiwatch/website → Settings → Secrets and variables → Actions):

| Secret | Value |
|---|---|
| `DEPLOY_HOST` | the VPS IP or name |
| `DEPLOY_USER` | `deploy` |
| `DEPLOY_SSH_KEY` | the contents of `/root/deploy_key` (then delete that file) |
| `DEPLOY_KNOWN_HOSTS` | the output of `ssh-keyscan <vps>` |

Point the DNS of `yomi.watch` and `www.yomi.watch` (A record) at the VPS, open ports 80 and
443, and run the Action once by hand (*Actions → deploy → Run workflow*).

## Docs changes

`yomiwatch/docs` has a workflow that sends a `docs-updated` event to this repository on every
push, so the site is rebuilt. It needs a secret `WEBSITE_DISPATCH_TOKEN` there: a fine-grained
token with *Contents: read and write* on `yomiwatch/website` only.
