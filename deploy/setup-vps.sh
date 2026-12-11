#!/usr/bin/env bash
# Set up a fresh Debian 12/13 VPS that serves the website (yomi.watch). Run
# as root, or from a checkout with deploy/remote-setup.sh:
#
#     bash setup-vps.sh [--config vps.env] [--yes]
#     bash setup-vps.sh --check [--config vps.env]   # validate vps.env only
#
# Idempotent: safe to re-run after changing vps.env.
#
# What it does: admin user (sudo, SSH key), unattended-upgrades, fail2ban,
# ufw, sshd hardening (keys only, no root login) after checking that the
# admin can log in, Caddy (Caddy's repo, TLS, the static site from
# /var/www/yomi.watch/current), yomi-web-activate (installs signed releases
# only) and a restricted `deploy` user for GitHub Actions that can only run
# it. With TV_APP_HOST also the Yomi TV app (the static yomi-tv build from
# /var/www/yomi-tv/current), with its own yomi-tv-activate, signers and
# restricted `deploy-tv` user. At the end it prints the DNS records, the
# GitHub settings and a verification checklist.
#
# Modelled on yomi-connect's deploy/setup-vps.sh (the same admin, firewall,
# SSH and Caddy steps), which served the TV app before; tv-activate.sh comes
# from there.
#
# --yes skips the "test your admin login first" prompt before sshd is hardened.
# YOMI_SETUP_NO_SYSTEMD=1 (container tests only) skips systemctl, ufw and
# reloading sshd.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FILES="$SCRIPT_DIR/files"

CADDY_KEY_URL="https://dl.cloudsmith.io/public/caddy/stable/gpg.key"
CADDY_KEY_FPR="65760C51EDEA2017CEA2CA15155B6D79CA56EA34"

ETC_DIR=/etc/yomi-web
SITE_CONF=$ETC_DIR/site.conf
RELEASE_SIGNERS_FILE=$ETC_DIR/release-signers
SIGNING_NAMESPACE=yomi-web-release
SITE_DIR=/var/www/yomi.watch
ACTIVATE=/usr/local/sbin/yomi-web-activate
SSHD_DROPIN=/etc/ssh/sshd_config.d/10-yomi-hardening.conf
DEPLOY_USER=deploy
DEPLOY_SUDOERS=/etc/sudoers.d/yomi-web-deploy
# The TV app's releases (installed by yomi-tv-activate), served by Caddy at
# TV_APP_HOST. A separate deploy user and signers file: a yomi-tv deploy key
# cannot activate the website and a website key cannot activate the TV app.
TV_APP_ROOT=/var/www/yomi-tv
TV_APP_CONF=$ETC_DIR/tv-app.conf
TV_RELEASE_SIGNERS_FILE=$ETC_DIR/tv-release-signers
TV_SIGNING_NAMESPACE=yomi-tv-release
TV_ACTIVATE=/usr/local/sbin/yomi-tv-activate
TV_DEPLOY_USER=deploy-tv
TV_DEPLOY_SUDOERS=/etc/sudoers.d/yomi-tv-deploy
CADDY_ADMIN_SOCKET=/run/caddy/admin.sock
CADDY_DROPIN=/etc/systemd/system/caddy.service.d/10-yomi-admin-socket.conf

NO_SYSTEMD="${YOMI_SETUP_NO_SYSTEMD:-0}"
ASSUME_YES=0
WROTE=0
SSH_HARDENED=0
SSH_PORTS=22
DEPLOY_KEYS=()
SIGNING_KEYS=()
TV_DEPLOY_KEYS=()
TV_SIGNING_KEYS=()

# ---------------------------------------------------------------------------
# Output helpers

step() { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

svc() {
	if [[ $NO_SYSTEMD == 1 ]]; then
		info "(test mode, skipped) systemctl $*"
		return 0
	fi
	systemctl "$@"
}

# write_file <dest> <mode> <owner:group> < content
# Writes only when the content differs; sets WROTE=1 when it changed the file.
write_file() {
	local dest=$1 mode=$2 owner=$3 tmp
	tmp=$(mktemp)
	cat >"$tmp"
	WROTE=0
	if [[ -f $dest ]] && cmp -s "$tmp" "$dest"; then
		rm -f "$tmp"
		chmod "$mode" "$dest"
		chown "$owner" "$dest"
		return 0
	fi
	install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$dest"
	rm -f "$tmp"
	WROTE=1
	info "wrote $dest"
}

# write_rendered <render function> <dest> <mode> <owner:group>
# Renders first (so a rendering error stops the script), then writes.
# Never pipe into write_file: the pipe runs it in a subshell and WROTE is lost.
write_rendered() {
	local fn=$1 content
	shift
	content=$("$fn")
	write_file "$@" <<<"$content"
}

# render_template <file> <VAR>... : replaces @VAR@ with the value of $VAR.
render_template() {
	local file=$1 content name
	shift
	content=$(<"$file")
	for name in "$@"; do
		content=${content//"@$name@"/"${!name}"}
	done
	if [[ $content =~ @[A-Z][A-Z0-9_]*@ ]]; then
		die "template $file: placeholder ${BASH_REMATCH[0]} has no value"
	fi
	printf '%s\n' "$content"
}

# ---------------------------------------------------------------------------
# Validation

is_ipv4() {
	local ip=$1 part
	[[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
	local IFS=.
	for part in $ip; do
		((10#$part <= 255)) || return 1
	done
}

is_ipv6() {
	[[ $1 =~ ^[0-9A-Fa-f:]+$ && $1 == *:*:* && ${#1} -le 39 ]]
}

is_hostname() {
	local h=$1
	((${#h} <= 253)) || return 1
	[[ $h =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]]
}

is_private_ipv4() {
	[[ $1 =~ ^(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|169\.254\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]
}

EMAIL_RE='^[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,63}$'
SSH_KEY_RE='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/]+={0,3}( [^[:cntrl:]]*)?$'

is_ssh_pubkey() {
	[[ $1 =~ $SSH_KEY_RE ]] || return 1
	if command -v ssh-keygen >/dev/null 2>&1; then
		local tmp rc=0
		tmp=$(mktemp)
		printf '%s\n' "$1" >"$tmp"
		ssh-keygen -l -f "$tmp" >/dev/null 2>&1 || rc=1
		rm -f "$tmp"
		return "$rc"
	fi
}

# key_material "<type> <base64> [comment]" -> "<type> <base64>"
key_material() {
	local type blob rest
	read -r type blob rest <<<"$1"
	printf '%s %s' "$type" "$blob"
}

# key_lines <value>: one key per line, leading/trailing blanks and empty
# lines removed (lists of SSH keys are newline-separated: keys contain spaces).
key_lines() {
	local line
	while IFS= read -r line; do
		line=${line#"${line%%[![:space:]]*}"}
		line=${line%"${line##*[![:space:]]}"}
		[[ -n $line ]] && printf '%s\n' "$line"
	done <<<"$1"
}

# signer_principal <key line> <index>: the key's comment when it is a simple
# name, else signer-<index>.
signer_principal() {
	local type blob comment
	read -r type blob comment <<<"$1"
	if [[ $comment =~ ^[A-Za-z0-9._@+-]{1,64}$ ]]; then
		printf '%s' "$comment"
	else
		printf 'signer-%s' "$2"
	fi
}

apply_defaults() {
	: "${ADMIN_USER:=}" "${ADMIN_SSH_KEY:=}" "${ADMIN_SUDO:=nopasswd}"
	: "${DEPLOY_PUBKEYS:=}" "${RELEASE_SIGNING_PUBKEYS:=}"
	: "${VPS_IPV4:=}" "${VPS_IPV6:=}" "${ACME_EMAIL:=}"
	: "${SITE_HOST:=yomi.watch}" "${TV_APP_HOST:=}"
	: "${TV_DEPLOY_PUBKEYS:=}" "${TV_RELEASE_SIGNING_PUBKEYS:=}"
	[[ -n ${REDIRECT_HOSTS+set} ]] || REDIRECT_HOSTS="www.$SITE_HOST"
	[[ -n ${AUTO_REBOOT_TIME+set} ]] || AUTO_REBOOT_TIME=04:30
	SITE_HOST=${SITE_HOST%.}
	TV_APP_HOST=${TV_APP_HOST%.}
	local k h hosts=""
	for h in $REDIRECT_HOSTS; do hosts+="${hosts:+ }${h%.}"; done
	REDIRECT_HOSTS=$hosts
	DEPLOY_KEYS=()
	while IFS= read -r k; do DEPLOY_KEYS+=("$k"); done < <(key_lines "$DEPLOY_PUBKEYS")
	SIGNING_KEYS=()
	while IFS= read -r k; do SIGNING_KEYS+=("$k"); done < <(key_lines "$RELEASE_SIGNING_PUBKEYS")
	TV_DEPLOY_KEYS=()
	while IFS= read -r k; do TV_DEPLOY_KEYS+=("$k"); done < <(key_lines "$TV_DEPLOY_PUBKEYS")
	TV_SIGNING_KEYS=()
	while IFS= read -r k; do TV_SIGNING_KEYS+=("$k"); done < <(key_lines "$TV_RELEASE_SIGNING_PUBKEYS")
	return 0
}

# Checks every setting and reports all problems at once.
validate_config() {
	local errors=() k h i=0
	apply_defaults

	if [[ ! $ADMIN_USER =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
		errors+=("ADMIN_USER must be a lowercase user name (got '$ADMIN_USER')")
	elif [[ $ADMIN_USER == root || $ADMIN_USER == "$DEPLOY_USER" || $ADMIN_USER == "$TV_DEPLOY_USER" || $ADMIN_USER == caddy ]]; then
		errors+=("ADMIN_USER cannot be '$ADMIN_USER' (reserved)")
	fi
	is_ssh_pubkey "$ADMIN_SSH_KEY" || errors+=("ADMIN_SSH_KEY must be one OpenSSH public key line (e.g. the contents of ~/.ssh/id_ed25519.pub)")
	[[ $ADMIN_SUDO == nopasswd || $ADMIN_SUDO == password ]] || errors+=("ADMIN_SUDO must be 'nopasswd' or 'password'")

	local admin_material="" logins=" " signers=" " principals=" " material principal
	[[ -z $ADMIN_SSH_KEY ]] || admin_material=$(key_material "$ADMIN_SSH_KEY")
	for k in "${DEPLOY_KEYS[@]}"; do
		if ! is_ssh_pubkey "$k"; then
			errors+=("DEPLOY_PUBKEYS: '${k:0:40}...' is not an OpenSSH public key line (one per line, without options)")
			continue
		fi
		material=$(key_material "$k")
		if [[ $material == "$admin_material" ]]; then
			errors+=("DEPLOY_PUBKEYS must be separate keys, not ADMIN_SSH_KEY")
		elif [[ $logins == *" ${material#* } "* ]]; then
			errors+=("DEPLOY_PUBKEYS: the key '${k:0:40}...' is listed twice")
		fi
		logins+="${material#* } "
	done
	if ((${#SIGNING_KEYS[@]} == 0)); then
		errors+=("RELEASE_SIGNING_PUBKEYS is required: the public key(s) allowed to sign releases (one per line); without it every deploy is refused (see vps.env.example)")
	fi
	for k in "${SIGNING_KEYS[@]}"; do
		i=$((i + 1))
		if ! is_ssh_pubkey "$k"; then
			errors+=("RELEASE_SIGNING_PUBKEYS: '${k:0:40}...' is not an OpenSSH public key line (one per line)")
			continue
		fi
		material=$(key_material "$k")
		if [[ $material == "$admin_material" ]]; then
			errors+=("RELEASE_SIGNING_PUBKEYS must not contain ADMIN_SSH_KEY: use a separate signing key")
		elif [[ $logins == *" ${material#* } "* ]]; then
			errors+=("RELEASE_SIGNING_PUBKEYS: '${k:0:40}...' is also a deploy key; signing keys must be separate keys")
		elif [[ $signers == *" ${material#* } "* ]]; then
			errors+=("RELEASE_SIGNING_PUBKEYS: the key '${k:0:40}...' is listed twice")
		fi
		signers+="${material#* } "
		principal=$(signer_principal "$k" "$i")
		if [[ $principals == *" $principal "* ]]; then
			errors+=("RELEASE_SIGNING_PUBKEYS: two keys have the comment '$principal'; give each key its own comment (it names the signer in the logs)")
		fi
		principals+="$principal "
	done

	if ! is_ipv4 "$VPS_IPV4"; then
		errors+=("VPS_IPV4 must be an IPv4 address (got '$VPS_IPV4')")
	elif is_private_ipv4 "$VPS_IPV4"; then
		errors+=("VPS_IPV4 must be the public address of the VPS (got the private address '$VPS_IPV4')")
	fi
	[[ -z $VPS_IPV6 ]] || is_ipv6 "$VPS_IPV6" || errors+=("VPS_IPV6 must be an IPv6 address or empty (got '$VPS_IPV6')")
	is_hostname "$SITE_HOST" || errors+=("SITE_HOST must be a lowercase host name (got '$SITE_HOST')")
	for h in $REDIRECT_HOSTS; do
		if ! is_hostname "$h"; then
			errors+=("REDIRECT_HOSTS: '$h' is not a lowercase host name")
		elif [[ $h == "$SITE_HOST" ]]; then
			errors+=("REDIRECT_HOSTS must not contain SITE_HOST ($SITE_HOST)")
		fi
	done
	if [[ -n $TV_APP_HOST ]]; then
		if ! is_hostname "$TV_APP_HOST"; then
			errors+=("TV_APP_HOST must be a lowercase host name or empty (got '$TV_APP_HOST')")
		elif [[ $TV_APP_HOST == "$SITE_HOST" || " $REDIRECT_HOSTS " == *" $TV_APP_HOST "* ]]; then
			errors+=("TV_APP_HOST must differ from SITE_HOST and REDIRECT_HOSTS")
		fi
		validate_tv_keys
	elif ((${#TV_DEPLOY_KEYS[@]} + ${#TV_SIGNING_KEYS[@]})); then
		warn "TV_DEPLOY_PUBKEYS/TV_RELEASE_SIGNING_PUBKEYS are ignored: TV_APP_HOST is empty"
	fi
	[[ -z $ACME_EMAIL || $ACME_EMAIL =~ $EMAIL_RE ]] || errors+=("ACME_EMAIL must be an email address or empty (got '$ACME_EMAIL')")
	if [[ -n $AUTO_REBOOT_TIME && ! $AUTO_REBOOT_TIME =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
		errors+=("AUTO_REBOOT_TIME must be HH:MM or empty (got '$AUTO_REBOOT_TIME')")
	fi

	if ((${#errors[@]})); then
		printf 'ERROR: %s\n' "${errors[@]}" >&2
		return 1
	fi
}

# The TV app's keys (only with TV_APP_HOST); appends to validate_config's
# errors array and reads its admin_material, logins and signers. TV deploy
# keys are separate from every other key, so a yomi-tv deploy key cannot log
# in as `deploy` and vice versa. A TV signing key may also sign website
# releases (the namespaces differ), but is never a login key.
validate_tv_keys() {
	local tv_logins=" " tv_signers=" " tv_principals=" " material principal k i=0
	if ((${#TV_DEPLOY_KEYS[@]} == 0)); then
		errors+=("TV_DEPLOY_PUBKEYS is required with TV_APP_HOST: the public key(s) that may deploy TV app releases (one per line; see vps.env.example)")
	fi
	for k in "${TV_DEPLOY_KEYS[@]}"; do
		if ! is_ssh_pubkey "$k"; then
			errors+=("TV_DEPLOY_PUBKEYS: '${k:0:40}...' is not an OpenSSH public key line (one per line, without options)")
			continue
		fi
		material=$(key_material "$k")
		if [[ $material == "$admin_material" ]]; then
			errors+=("TV_DEPLOY_PUBKEYS must be separate keys, not ADMIN_SSH_KEY")
		elif [[ $logins == *" ${material#* } "* ]]; then
			errors+=("TV_DEPLOY_PUBKEYS: '${k:0:40}...' is also a website deploy key (DEPLOY_PUBKEYS); use separate keys")
		elif [[ $signers == *" ${material#* } "* ]]; then
			errors+=("TV_DEPLOY_PUBKEYS: '${k:0:40}...' is also a release signing key (RELEASE_SIGNING_PUBKEYS); use separate keys")
		elif [[ $tv_logins == *" ${material#* } "* ]]; then
			errors+=("TV_DEPLOY_PUBKEYS: the key '${k:0:40}...' is listed twice")
		fi
		tv_logins+="${material#* } "
	done
	if ((${#TV_SIGNING_KEYS[@]} == 0)); then
		errors+=("TV_RELEASE_SIGNING_PUBKEYS is required with TV_APP_HOST: the public key(s) allowed to sign TV app releases (one per line); without it every TV deploy is refused (see vps.env.example)")
	fi
	for k in "${TV_SIGNING_KEYS[@]}"; do
		i=$((i + 1))
		if ! is_ssh_pubkey "$k"; then
			errors+=("TV_RELEASE_SIGNING_PUBKEYS: '${k:0:40}...' is not an OpenSSH public key line (one per line)")
			continue
		fi
		material=$(key_material "$k")
		if [[ $material == "$admin_material" ]]; then
			errors+=("TV_RELEASE_SIGNING_PUBKEYS must not contain ADMIN_SSH_KEY: use a separate signing key")
		elif [[ $logins$tv_logins == *" ${material#* } "* ]]; then
			errors+=("TV_RELEASE_SIGNING_PUBKEYS: '${k:0:40}...' is also a deploy key; signing keys must be separate keys")
		elif [[ $tv_signers == *" ${material#* } "* ]]; then
			errors+=("TV_RELEASE_SIGNING_PUBKEYS: the key '${k:0:40}...' is listed twice")
		fi
		tv_signers+="${material#* } "
		principal=$(signer_principal "$k" "$i")
		if [[ $tv_principals == *" $principal "* ]]; then
			errors+=("TV_RELEASE_SIGNING_PUBKEYS: two keys have the comment '$principal'; give each key its own comment (it names the signer in the logs)")
		fi
		tv_principals+="$principal "
	done
}

file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

load_config() {
	local file=$1 mode
	[[ -f $file ]] || die "config file $file not found (copy vps.env.example to vps.env and fill it in)"
	mode=$(file_mode "$file")
	if [[ $mode =~ ^[0-7]+$ ]] && ((8#$mode & 8#077)); then
		warn "$file is readable or writable by group/others (mode $mode); changing it to 600"
		chmod 600 "$file" || warn "could not chmod 600 $file; fix its permissions yourself"
	fi
	# shellcheck disable=SC1090
	source "$file"
	validate_config || exit 1
}

# ---------------------------------------------------------------------------
# Derived values and rendered files

# shellcheck disable=SC2034 # the template placeholders, read by render_template
derive_values() {
	if [[ -n $ACME_EMAIL ]]; then
		CADDY_EMAIL_LINE="email $ACME_EMAIL"
	else
		CADDY_EMAIL_LINE="# no ACME_EMAIL set"
	fi
	if [[ -n $AUTO_REBOOT_TIME ]]; then
		AUTO_REBOOT=true
	else
		AUTO_REBOOT=false
		AUTO_REBOOT_TIME=04:30 # unused while AUTO_REBOOT is false
	fi
	SSH_ALLOW_USERS=$ADMIN_USER
	((${#DEPLOY_KEYS[@]} == 0)) || SSH_ALLOW_USERS+=" $DEPLOY_USER"
	[[ -z $TV_APP_HOST ]] || SSH_ALLOW_USERS+=" $TV_DEPLOY_USER"
}

render_caddyfile() {
	render_template "$FILES/Caddyfile.tmpl" CADDY_EMAIL_LINE CADDY_ADMIN_SOCKET SITE_HOST SITE_DIR
	local h
	for h in $REDIRECT_HOSTS; do
		printf '\n%s {\n\tredir https://%s{uri} permanent\n}\n' "$h" "$SITE_HOST"
	done
	[[ -z $TV_APP_HOST ]] || render_template "$FILES/Caddyfile-tv-app.tmpl" TV_APP_HOST TV_APP_ROOT
}

render_caddy_dropin() {
	cat <<'EOF'
# Managed by the website's setup-vps.sh: /run/caddy for Caddy's admin API socket
# (admin unix//run/caddy/admin.sock in the Caddyfile; no TCP admin port).
[Service]
RuntimeDirectory=caddy
RuntimeDirectoryMode=0750
EOF
}

render_sshd() { render_template "$FILES/sshd-hardening.conf.tmpl" SSH_ALLOW_USERS; }
render_unattended() { render_template "$FILES/unattended-upgrades.conf.tmpl" AUTO_REBOOT AUTO_REBOOT_TIME; }
render_admin_sudoers() { printf "# Managed by the website's setup-vps.sh\n%s ALL=(ALL:ALL) NOPASSWD: ALL\n" "$ADMIN_USER"; }

render_deploy_sudoers() {
	# The trailing "" allows the command only without arguments.
	printf "# Managed by the website's setup-vps.sh\n%s ALL=(root) NOPASSWD: %s \"\"\n" "$DEPLOY_USER" "$ACTIVATE"
}

render_deploy_authorized_keys() {
	local k
	printf "# Managed by the website's setup-vps.sh: these keys can only activate a signed release.\n"
	for k in "${DEPLOY_KEYS[@]}"; do
		printf 'restrict,command="sudo -n %s" %s\n' "$ACTIVATE" "$k"
	done
}

render_release_signers() {
	local k i=0
	printf "# Managed by the website's setup-vps.sh (RELEASE_SIGNING_PUBKEYS): keys that may\n"
	printf '# sign releases (ssh-keygen -Y sign -n %s), checked by yomi-web-activate.\n' "$SIGNING_NAMESPACE"
	for k in "${SIGNING_KEYS[@]}"; do
		i=$((i + 1))
		printf '%s namespaces="%s" %s\n' "$(signer_principal "$k" "$i")" "$SIGNING_NAMESPACE" "$(key_material "$k")"
	done
}

render_tv_deploy_sudoers() {
	# The trailing "" allows the command only without arguments.
	printf "# Managed by the website's setup-vps.sh\n%s ALL=(root) NOPASSWD: %s \"\"\n" "$TV_DEPLOY_USER" "$TV_ACTIVATE"
}

render_tv_deploy_authorized_keys() {
	local k
	printf "# Managed by the website's setup-vps.sh: these keys can only activate a signed TV app release.\n"
	for k in "${TV_DEPLOY_KEYS[@]}"; do
		printf 'restrict,command="sudo -n %s" %s\n' "$TV_ACTIVATE" "$k"
	done
}

render_tv_release_signers() {
	local k i=0
	printf "# Managed by the website's setup-vps.sh (TV_RELEASE_SIGNING_PUBKEYS): keys that may\n"
	printf '# sign TV app releases (ssh-keygen -Y sign -n %s), checked by yomi-tv-activate.\n' "$TV_SIGNING_NAMESPACE"
	for k in "${TV_SIGNING_KEYS[@]}"; do
		i=$((i + 1))
		printf '%s namespaces="%s" %s\n' "$(signer_principal "$k" "$i")" "$TV_SIGNING_NAMESPACE" "$(key_material "$k")"
	done
}

render_tv_app_conf() {
	printf "# Managed by the website's setup-vps.sh: read by yomi-tv-activate.\nTV_APP_HOST=%s\n" "$TV_APP_HOST"
}

render_site_conf() {
	printf "# Managed by the website's setup-vps.sh: read by yomi-web-activate.\nSITE_HOST=%s\n" "$SITE_HOST"
}

# ---------------------------------------------------------------------------
# Steps

preflight() {
	[[ $(id -u) == 0 ]] || die "run as root: the first time 'deploy/remote-setup.sh --user root', after SSH hardening 'deploy/remote-setup.sh'"
	[[ -r /etc/os-release ]] || die "/etc/os-release missing: this is not Debian"
	local id version codename
	# shellcheck source=/dev/null
	read -r id version codename < <(. /etc/os-release && echo "${ID:-none} ${VERSION_ID:-none} ${VERSION_CODENAME:-none}")
	[[ $id == debian ]] || die "this script supports Debian only (found '$id')"
	case "$version" in
	12 | 13) ;;
	*) die "this script supports Debian 12 and 13 (found '$version')" ;;
	esac
	info "Debian $version ($codename), $(dpkg --print-architecture)"
	local addrs
	addrs=$(local_addresses)
	if ! grep -qxF "$VPS_IPV4" <<<"$addrs"; then
		warn "VPS_IPV4 $VPS_IPV4 is not configured on any interface (fine behind 1:1 NAT; otherwise check vps.env)"
	fi
	if [[ -n $VPS_IPV6 ]] && ! grep -qixF "$VPS_IPV6" <<<"$addrs"; then
		warn "VPS_IPV6 $VPS_IPV6 is not configured on any interface; check vps.env or leave it empty"
	fi
}

# One configured address per line (without prefix length).
local_addresses() {
	if command -v ip >/dev/null 2>&1; then
		ip -o addr show | awk '{print $4}' | cut -d/ -f1
	else
		hostname -I | tr ' ' '\n' | grep .
	fi
}

apt_install() {
	DEBIAN_FRONTEND=noninteractive apt-get install -y -q \
		-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

# check_key_listing <fingerprint> < `gpg --show-keys --with-colons` output
# Succeeds only if the listing holds exactly one primary key, with that
# fingerprint (apt trusts every key in a Signed-By file, subkeys included).
check_key_listing() {
	awk -F: -v want="$1" '
		$1 == "pub" { pubs++; expect_fpr = 1; next }
		$1 == "fpr" && expect_fpr { primary = $10; expect_fpr = 0; next }
		$1 != "fpr" { expect_fpr = 0 }
		END { exit !(pubs == 1 && primary == want) }'
}

# fetch_key <url> <fingerprint> <dest.asc>
fetch_key() {
	local url=$1 fpr=$2 dest=$3 tmp
	tmp=$(mktemp)
	curl -fsSL --retry 3 "$url" -o "$tmp" || die "could not download $url"
	if ! gpg --show-keys --with-colons "$tmp" 2>/dev/null | check_key_listing "$fpr"; then
		rm -f "$tmp"
		die "the key file from $url is not exactly the expected key $fpr; the repository may have rotated its key: check its documentation and update setup-vps.sh"
	fi
	write_file "$dest" 0644 root:root <"$tmp"
	rm -f "$tmp"
}

install_packages() {
	step "Installing packages"
	export DEBIAN_FRONTEND=noninteractive
	apt-get update -q
	local base=(ca-certificates curl gnupg sudo openssh-server ufw fail2ban python3-systemd
		unattended-upgrades nftables iptables)
	if ! dpkg-query -W -f '${Status}' chrony ntpsec systemd-timesyncd 2>/dev/null | grep -q 'install ok installed'; then
		base+=(systemd-timesyncd)
	fi
	apt_install "${base[@]}"

	# The manual setup of the earlier deploy/README.md added Caddy's repository
	# as caddy-stable.list with another keyring; two entries for the same
	# repository with different Signed-By make apt refuse to update.
	if [[ -f /etc/apt/sources.list.d/caddy-stable.list ]]; then
		rm -f /etc/apt/sources.list.d/caddy-stable.list
		info "removed the old /etc/apt/sources.list.d/caddy-stable.list (replaced by caddy-stable.sources)"
	fi
	install -d -m 0755 /etc/apt/keyrings
	fetch_key "$CADDY_KEY_URL" "$CADDY_KEY_FPR" /etc/apt/keyrings/caddy-stable.asc
	write_file /etc/apt/sources.list.d/caddy-stable.sources 0644 root:root <<'EOF'
# Managed by the website's setup-vps.sh
Types: deb
URIs: https://dl.cloudsmith.io/public/caddy/stable/deb/debian
Suites: any-version
Components: main
Signed-By: /etc/apt/keyrings/caddy-stable.asc
EOF
	apt-get update -q
	apt_install caddy
	info "caddy $(dpkg-query -W -f '${Version}' caddy)"
	check_upgrade_origins
}

# apt_origin_of <URL part> < `apt-cache policy` output: prints the Origin
# ("o=" field of the release line) of the first source whose URL contains it.
apt_origin_of() {
	awk -v url="$1" '
		index($0, url) && $NF == "Packages" { want = 1; next }
		want && $1 == "release" { n = split($2, f, ","); for (i = 1; i <= n; i++) if (f[i] ~ /^o=/) { print substr(f[i], 3); exit } }
		{ want = 0 }'
}

# unattended-upgrades only updates packages whose repository Origin matches
# 52yomi-unattended-upgrades; warn if Caddy's repository changed its Origin.
check_upgrade_origins() {
	local policy got want=cloudsmith/caddy/stable
	policy=$(apt-cache policy 2>/dev/null) || return 0
	got=$(apt_origin_of dl.cloudsmith.io/public/caddy/stable <<<"$policy")
	if [[ $got != "$want" ]]; then
		warn "unattended-upgrades will NOT update Caddy: its repository's Origin is '${got:-unknown}', the config expects '$want' (update files/unattended-upgrades.conf.tmpl; check with: unattended-upgrade --dry-run -d)"
	fi
}

setup_admin() {
	step "Admin user $ADMIN_USER"
	if ! id "$ADMIN_USER" >/dev/null 2>&1; then
		useradd --create-home --shell /bin/bash --groups sudo "$ADMIN_USER"
		info "created $ADMIN_USER"
	elif ! id -nG "$ADMIN_USER" | tr ' ' '\n' | grep -qx sudo; then
		usermod -aG sudo "$ADMIN_USER"
		info "added $ADMIN_USER to the sudo group"
	fi
	local home group
	home=$(getent passwd "$ADMIN_USER" | cut -d: -f6)
	group=$(id -gn "$ADMIN_USER")
	[[ -d $home ]] || die "home directory $home of $ADMIN_USER does not exist"
	install -d -m 0700 -o "$ADMIN_USER" -g "$group" "$home/.ssh"
	local ak="$home/.ssh/authorized_keys"
	touch "$ak"
	if ! grep -qF "$(key_material "$ADMIN_SSH_KEY")" "$ak"; then
		printf '%s\n' "$ADMIN_SSH_KEY" >>"$ak"
		info "added ADMIN_SSH_KEY to $ak"
	fi
	chown "$ADMIN_USER:$group" "$ak"
	chmod 0600 "$ak"

	local sudoers=/etc/sudoers.d/90-yomi-admin
	if [[ $ADMIN_SUDO == nopasswd ]]; then
		install_sudoers "$sudoers" "$(render_admin_sudoers)"
	else
		rm -f "$sudoers"
		if [[ $(passwd -S "$ADMIN_USER" | awk '{print $2}') != P ]]; then
			if [[ -t 0 ]]; then
				info "ADMIN_SUDO=password: set a password for $ADMIN_USER (used by sudo only, not for SSH)"
				passwd "$ADMIN_USER"
			else
				die "ADMIN_SUDO=password but $ADMIN_USER has no password; run interactively (ssh -t) or set one with passwd"
			fi
		fi
	fi
}

# install_sudoers <file> <content>: validated with visudo before installing.
install_sudoers() {
	local file=$1 content=$2 tmp
	tmp=$(mktemp)
	printf '%s\n' "$content" >"$tmp"
	visudo -cqf "$tmp" || {
		rm -f "$tmp"
		die "generated sudoers file for $file is invalid"
	}
	write_file "$file" 0440 root:root <"$tmp"
	rm -f "$tmp"
}

setup_unattended_upgrades() {
	step "Unattended upgrades"
	write_rendered render_unattended /etc/apt/apt.conf.d/52yomi-unattended-upgrades 0644 root:root
	if [[ $AUTO_REBOOT == true ]]; then
		info "updates install daily; automatic reboot when needed at $AUTO_REBOOT_TIME"
	else
		info "updates install daily; no automatic reboots (check /var/run/reboot-required)"
	fi
}

setup_fail2ban() {
	step "fail2ban (SSH)"
	write_file /etc/fail2ban/jail.d/yomi.local 0644 root:root <"$FILES/fail2ban-yomi.local"
	local changed=$WROTE
	fail2ban-client --test >/dev/null || die "fail2ban configuration test failed (fail2ban-client --test)"
	svc enable fail2ban
	if ((changed)); then svc restart fail2ban; else svc start fail2ban; fi
}

# Server port of the SSH session this script runs in, or nothing. sudo's
# env_reset drops SSH_CONNECTION (re-runs go through `sudo` as the admin),
# so look for it in the environment of the ancestor processes too.
session_ssh_port() {
	local conn=${SSH_CONNECTION:-} pid=$$ i
	for ((i = 0; i < 20; i++)); do
		[[ -z $conn ]] || break
		pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ') || break
		if [[ ! $pid =~ ^[0-9]+$ ]] || ((pid <= 1)); then break; fi
		conn=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^SSH_CONNECTION=//p' | head -n 1) || conn=""
	done
	awk '{print $4}' <<<"$conn"
}

# The command to check the admin login before sshd is hardened.
admin_check_command() {
	if [[ $ADMIN_SUDO == password ]]; then
		printf "ssh -t %s@%s 'sudo -v && echo OK'\n" "$ADMIN_USER" "$VPS_IPV4"
	else
		printf 'ssh %s@%s sudo -n true && echo OK\n' "$ADMIN_USER" "$VPS_IPV4"
	fi
}

# Ports sshd listens on, plus the port of the current SSH session, so the
# firewall can never cut off the connection this script runs in.
detect_ssh_ports() {
	local ports session_port
	ports=$(sshd -T 2>/dev/null | awk '$1 == "port" {print $2}') || true
	session_port=$(session_ssh_port)
	# shellcheck disable=SC2086 # split into one port per line
	ports=$(printf '%s\n' $ports $session_port | grep -E '^[0-9]+$' | sort -un | tr '\n' ' ') || true
	SSH_PORTS=${ports:-22}
	SSH_PORTS=${SSH_PORTS% }
}

# The ports opened besides SSH, one "<port[/proto]> <comment>" per line.
firewall_rules() {
	printf '%s\n' '80/tcp HTTP (Caddy, ACME)' '443/tcp HTTPS (Caddy)' '443/udp HTTP/3 (Caddy)'
}

setup_firewall() {
	step "Firewall (ufw)"
	detect_ssh_ports
	local rules
	rules=$(firewall_rules | awk '{print $1}' | paste -sd ' ' -)
	if [[ $NO_SYSTEMD == 1 ]]; then
		info "(test mode, skipped) ufw: allow ${SSH_PORTS// /,}/tcp $rules"
		return 0
	fi
	local p comment
	# SSH first, so enabling the firewall can never cut off this session.
	for p in $SSH_PORTS; do
		ufw allow "$p/tcp" comment 'SSH' >/dev/null
	done
	while read -r p comment; do
		ufw allow "$p" comment "$comment" >/dev/null
	done < <(firewall_rules)
	ufw default deny incoming >/dev/null
	ufw default allow outgoing >/dev/null
	if [[ -n $VPS_IPV6 ]] && grep -q '^IPV6=no' /etc/default/ufw; then
		warn "IPV6=no in /etc/default/ufw: IPv6 traffic is not filtered by ufw"
	fi
	if ufw status | grep -q '^Status: active'; then
		ufw reload >/dev/null
	else
		ufw --force enable >/dev/null
	fi
	info "allowed: SSH (${SSH_PORTS// /, }/tcp), ${rules// /, }; everything else incoming is denied"
}

# Makes sure the admin can log in with the key before password and root
# login are switched off. The current session stays open either way.
harden_ssh() {
	step "SSH hardening"
	local home ak
	home=$(getent passwd "$ADMIN_USER" | cut -d: -f6)
	ak="$home/.ssh/authorized_keys"
	grep -qF "$(key_material "$ADMIN_SSH_KEY")" "$ak" || die "ADMIN_SSH_KEY is not in $ak; not touching sshd"
	sudo -l -U "$ADMIN_USER" 2>/dev/null | grep -q '(ALL' || die "$ADMIN_USER cannot use sudo; not touching sshd"
	grep -Eiq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config ||
		die "/etc/ssh/sshd_config does not include /etc/ssh/sshd_config.d/*.conf; add that line at the top and re-run"

	local rendered
	rendered=$(render_sshd)
	if [[ -f $SSHD_DROPIN ]] && cmp -s <(printf '%s\n' "$rendered") "$SSHD_DROPIN"; then
		info "already hardened ($SSHD_DROPIN)"
		SSH_HARDENED=1
		return 0
	fi

	if ((!ASSUME_YES)); then
		if [[ -t 0 ]]; then
			cat <<EOF

    Next: password and root login over SSH are switched off, and only
    $SSH_ALLOW_USERS may log in (AllowUsers). Before that, open a NEW
    terminal and check that this works (keep this one open):

        $(admin_check_command)

EOF
			local answer
			read -r -p "    Did it print OK? Type 'yes' to harden sshd, anything else to skip: " answer
			if [[ $answer != yes ]]; then
				warn "sshd NOT hardened; re-run setup-vps.sh once the admin login works"
				return 0
			fi
		else
			warn "sshd NOT hardened: no terminal to confirm the admin login. Re-run with ssh -t, or with --yes once '$(admin_check_command)' works"
			return 0
		fi
	fi

	local backup=""
	if [[ -f $SSHD_DROPIN ]]; then
		backup=$(mktemp)
		cp -p "$SSHD_DROPIN" "$backup"
	fi
	write_file "$SSHD_DROPIN" 0644 root:root <<<"$rendered"
	if ! sshd -t; then
		if [[ -n $backup ]]; then mv -f "$backup" "$SSHD_DROPIN"; else rm -f "$SSHD_DROPIN"; fi
		die "sshd -t rejected the hardened configuration; restored the previous state, sshd was not reloaded"
	fi
	[[ -z $backup ]] || rm -f "$backup"

	local effective
	effective=$(sshd -T -C "user=$ADMIN_USER,host=localhost,addr=127.0.0.1")
	grep -qx 'pubkeyauthentication yes' <<<"$effective" || die "sshd would not accept public keys for $ADMIN_USER; check /etc/ssh/sshd_config.d (sshd not reloaded)"
	grep -qx 'permitrootlogin no' <<<"$effective" || warn "another sshd setting overrides PermitRootLogin (check /etc/ssh/sshd_config.d for files sorting before 10-)"
	grep -qx 'passwordauthentication no' <<<"$effective" || warn "another sshd setting overrides PasswordAuthentication (check /etc/ssh/sshd_config.d)"

	if [[ $NO_SYSTEMD == 1 ]]; then
		info "(test mode, skipped) reloading sshd"
	elif systemctl is-active --quiet ssh.service; then
		systemctl reload ssh.service
		info "sshd reloaded (existing sessions stay open)"
	else
		info "ssh.service is not running as a daemon (socket activation?); new connections use the new settings"
	fi
	SSH_HARDENED=1
}

# The site directory, root-owned: only yomi-web-activate (as root) installs
# releases. A directory of the earlier rsync deploys (owned by `deploy`)
# keeps its releases and `current`, but is handed to root.
setup_site_dir() {
	step "Site directory $SITE_DIR"
	install -d -m 0755 -o root -g root "$SITE_DIR" "$SITE_DIR/releases"
	if [[ -n $(find "$SITE_DIR" -mindepth 1 -maxdepth 2 ! -user root -print -quit) ]]; then
		chown -R root:root "$SITE_DIR"
		info "handed the earlier releases in $SITE_DIR to root"
	fi
	if [[ -L $SITE_DIR/current ]]; then
		info "current release: $(basename "$(readlink "$SITE_DIR/current")")"
	else
		info "no release yet: the site answers 404 until the first deploy"
	fi
	if [[ -n $TV_APP_HOST ]]; then
		# yomi-tv-activate installs releases here; until the first one there
		# is no `current` and the TV app answers 404.
		install -d -m 0755 -o root -g root "$TV_APP_ROOT" "$TV_APP_ROOT/releases"
		info "TV app: $TV_APP_ROOT/releases (releases via yomi-tv-activate)"
	fi
}

setup_caddy() {
	step "Caddy ($SITE_HOST${REDIRECT_HOSTS:+, redirects from ${REDIRECT_HOSTS// /, }}${TV_APP_HOST:+, TV app $TV_APP_HOST})"
	local tmp
	tmp=$(mktemp)
	render_caddyfile >"$tmp"
	caddy adapt --adapter caddyfile --config "$tmp" >/dev/null 2>&1 || {
		caddy adapt --adapter caddyfile --config "$tmp" || true
		rm -f "$tmp"
		die "generated Caddyfile is invalid"
	}
	write_file /etc/caddy/Caddyfile 0644 root:root <"$tmp"
	local caddyfile_changed=$WROTE
	rm -f "$tmp"
	write_rendered render_caddy_dropin "$CADDY_DROPIN" 0644 root:root
	local dropin_changed=$WROTE
	((dropin_changed)) && svc daemon-reload
	svc enable caddy
	if ((dropin_changed)); then
		# The admin API moves to a socket in /run/caddy, which only exists after
		# a restart; a reload would look for the new socket and fail.
		svc restart caddy
	elif ((caddyfile_changed)); then
		# ExecReload runs `caddy reload`, which reads the admin address
		# (the socket) from the new Caddyfile.
		svc reload caddy || svc restart caddy
	else
		svc start caddy
	fi
	info "Caddy admin API: unix socket $CADDY_ADMIN_SOCKET (no TCP port)"
}

# yomi-web-activate, its signers and config, and the deploy user. Without
# deploy keys a deploy user of an earlier run loses its keys and sudo rule.
setup_deploy() {
	step "Releases (yomi-web-activate, user $DEPLOY_USER)"
	install -d -m 0755 -o root -g root "$ETC_DIR"
	write_rendered render_site_conf "$SITE_CONF" 0644 root:root
	write_rendered render_release_signers "$RELEASE_SIGNERS_FILE" 0644 root:root
	info "release signers: ${#SIGNING_KEYS[@]} key(s) in $RELEASE_SIGNERS_FILE"
	write_file "$ACTIVATE" 0755 root:root <"$SCRIPT_DIR/activate.sh"

	if ((${#DEPLOY_KEYS[@]} == 0)); then
		if [[ -f $DEPLOY_SUDOERS ]] || id "$DEPLOY_USER" >/dev/null 2>&1; then
			rm -f "$DEPLOY_SUDOERS"
			local old_home
			old_home=$(getent passwd "$DEPLOY_USER" | cut -d: -f6 || true)
			[[ -z $old_home ]] || rm -f "$old_home/.ssh/authorized_keys"
			info "DEPLOY_PUBKEYS is empty: removed the sudo rule and keys of $DEPLOY_USER"
		else
			info "no deploy user: DEPLOY_PUBKEYS is empty"
		fi
		return 0
	fi
	local home
	home=$(restricted_user_home "$DEPLOY_USER")
	write_rendered render_deploy_authorized_keys "$home/.ssh/authorized_keys" 0644 root:root
	install_sudoers "$DEPLOY_SUDOERS" "$(render_deploy_sudoers)"
	info "${#DEPLOY_KEYS[@]} deploy key(s); they can only run: sudo $ACTIVATE (signed releases only)"
}

# The TV app's releases: yomi-tv-activate, its signers and config, and the
# deploy-tv user. Without TV_APP_HOST a deploy-tv user of an earlier run
# loses its keys and sudo rule (installed releases stay).
setup_tv_deploy() {
	step "TV app releases (yomi-tv-activate, user $TV_DEPLOY_USER)"
	if [[ -z $TV_APP_HOST ]]; then
		if [[ -f $TV_DEPLOY_SUDOERS ]] || id "$TV_DEPLOY_USER" >/dev/null 2>&1; then
			rm -f "$TV_DEPLOY_SUDOERS"
			local old_home
			old_home=$(getent passwd "$TV_DEPLOY_USER" | cut -d: -f6 || true)
			[[ -z $old_home ]] || rm -f "$old_home/.ssh/authorized_keys"
			info "TV_APP_HOST is empty: removed the sudo rule and keys of $TV_DEPLOY_USER"
		else
			info "skipped: TV_APP_HOST is empty"
		fi
		return 0
	fi
	install -d -m 0755 -o root -g root "$ETC_DIR"
	write_rendered render_tv_app_conf "$TV_APP_CONF" 0644 root:root
	write_rendered render_tv_release_signers "$TV_RELEASE_SIGNERS_FILE" 0644 root:root
	info "TV release signers: ${#TV_SIGNING_KEYS[@]} key(s) in $TV_RELEASE_SIGNERS_FILE"
	write_file "$TV_ACTIVATE" 0755 root:root <"$SCRIPT_DIR/tv-activate.sh"
	local home
	home=$(restricted_user_home "$TV_DEPLOY_USER")
	write_rendered render_tv_deploy_authorized_keys "$home/.ssh/authorized_keys" 0644 root:root
	install_sudoers "$TV_DEPLOY_SUDOERS" "$(render_tv_deploy_sudoers)"
	info "${#TV_DEPLOY_KEYS[@]} TV deploy key(s); they can only run: sudo $TV_ACTIVATE (signed TV releases only)"
}

# restricted_user_home <user>: creates the user (no password, not in a
# privileged group) and a root-owned ~/.ssh, so the user cannot change its
# own key options; prints the home directory.
restricted_user_home() {
	local user=$1 home
	if ! id "$user" >/dev/null 2>&1; then
		useradd --create-home --shell /bin/sh "$user"
		info "created $user (no password, key login only)" >&2
	fi
	if id -nG "$user" | tr ' ' '\n' | grep -qxE 'sudo|adm|root'; then
		die "$user is in a privileged group; remove it (gpasswd -d $user <group>) and re-run"
	fi
	home=$(getent passwd "$user" | cut -d: -f6)
	install -d -m 0755 -o root -g root "$home/.ssh"
	printf '%s\n' "$home"
}

known_hosts_lines() {
	local host=$VPS_IPV4 f p
	for p in $SSH_PORTS; do
		[[ $p == 22 ]] || host="[$VPS_IPV4]:$p"
		break
	done
	for f in /etc/ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ecdsa_key.pub /etc/ssh/ssh_host_rsa_key.pub; do
		[[ -f $f ]] && printf '%s %s\n' "$host" "$(cut -d' ' -f1,2 "$f")"
	done
}

record() { printf '    %-28s %-5s %s\n' "$1" "$2" "$3"; }

print_summary() {
	local port h
	port=${SSH_PORTS%% *}
	cat <<EOF

==============================================================================
 Setup finished.
==============================================================================

1. DNS (the zone of $SITE_HOST):

EOF
	for h in "$SITE_HOST" $REDIRECT_HOSTS $TV_APP_HOST; do
		record "$h." A "$VPS_IPV4"
		[[ -z $VPS_IPV6 ]] || record "$h." AAAA "$VPS_IPV6"
	done
	cat <<EOF

2. GitHub (yomiwatch/website -> Settings). Restrict both environments to the
   branch main (Deployment branches and tags):
    Environment "production":
      VPS_SSH_KEY         contents of the PRIVATE CI deploy key (~/.ssh/yomi-web-deploy;
                          its .pub is in DEPLOY_PUBKEYS; it logs in as $DEPLOY_USER)
      VPS_KNOWN_HOSTS     these lines:
EOF
	known_hosts_lines | sed 's/^/                            /'
	cat <<EOF
    Environment "release-signing" (a different environment, so a leaked
    deploy key alone cannot get anything onto the site):
      RELEASE_SIGNING_KEY contents of the PRIVATE CI signing key
                          (~/.ssh/yomi-web-release-ci; its .pub is in RELEASE_SIGNING_PUBKEYS)
    Variables (Actions -> Variables):
      VPS_HOST            $VPS_IPV4
EOF
	[[ $port == 22 ]] || printf '      VPS_SSH_PORT        %s\n' "$port"
	((${#DEPLOY_KEYS[@]})) || printf '    NOTE: DEPLOY_PUBKEYS is empty, so deploys are not possible yet.\n'
	cat <<EOF
   Required reviewers on these environments also hold up the deploy that
   server-released.yml starts after a yomi-server release.
EOF
	if [[ -n $TV_APP_HOST ]]; then
		cat <<EOF

   TV app ($TV_APP_HOST): in the yomi-tv repository's settings, the same two
   environments (restricted to tags v*):
    Environment "production":
      VPS_SSH_KEY         contents of the PRIVATE TV CI deploy key (~/.ssh/yomi-tv-deploy;
                          its .pub is in TV_DEPLOY_PUBKEYS; it logs in as $TV_DEPLOY_USER)
      VPS_KNOWN_HOSTS     the same lines as above
    Environment "release-signing":
      RELEASE_SIGNING_KEY contents of the PRIVATE TV CI signing key
                          (~/.ssh/yomi-tv-release-ci; its .pub is in TV_RELEASE_SIGNING_PUBKEYS)
    Variables (Actions -> Variables):
      VPS_HOST            $VPS_IPV4
EOF
		[[ $port == 22 ]] || printf '      VPS_SSH_PORT        %s\n' "$port"
		cat <<EOF
   Publish a yomi-tv release (tag like v0.1.0) to build, sign and deploy it.
   Manual TV deploy from a yomi-tv checkout:
     scripts/deploy-tv.sh --host $VPS_IPV4 --build
   TV releases and rollback:
     scripts/deploy-tv.sh --host $VPS_IPV4 --list
     scripts/deploy-tv.sh --host $VPS_IPV4 --switch <version>
EOF
	fi
	cat <<EOF

3. Deploy: Actions -> deploy -> Run workflow (branch main).
   Releases and rollback (as $ADMIN_USER):
     sudo yomi-web-activate --list
     sudo yomi-web-activate --switch <version>

4. Verify:
    curl -sS -o /dev/null -w '%{http_code}\\n' https://$SITE_HOST/   # 404 until the first deploy, then 200
EOF
	for h in $REDIRECT_HOSTS; do
		printf "    curl -sS -o /dev/null -w '%%{redirect_url}\\\\n' https://%s/   # https://%s/\n" "$h" "$SITE_HOST"
	done
	[[ -z $TV_APP_HOST ]] || printf "    curl -sS -o /dev/null -w '%%{http_code}\\\\n' https://%s/   # TV app: 404 until the first TV release, then 200\n" "$TV_APP_HOST"
	cat <<EOF
    sudo systemctl status caddy
    sudo ufw status verbose && sudo fail2ban-client status sshd
EOF
	if ((SSH_HARDENED)); then
		printf '\nSSH: root and password logins are off; log in as %s with your key.\n' "$ADMIN_USER"
		printf 'Re-run later from your checkout: deploy/remote-setup.sh\n'
	else
		printf '\nSSH: NOT hardened yet (see the warning above); re-run this script.\n'
	fi
}

usage() {
	cat <<'EOF'
usage: setup-vps.sh [--config FILE] [--yes]
       setup-vps.sh --check [--config FILE]
  --config FILE  configuration (default: vps.env next to this script)
  --yes          do not ask to confirm the admin login before hardening sshd
  --check        only validate the configuration
EOF
}

main() {
	local config="$SCRIPT_DIR/vps.env" check=0
	while (($#)); do
		case "$1" in
		--config)
			[[ $# -ge 2 ]] || { usage >&2; exit 2; }
			config=$2
			shift 2
			;;
		--yes) ASSUME_YES=1; shift ;;
		--check) check=1; shift ;;
		-h | --help) usage; exit 0 ;;
		*) usage >&2; exit 2 ;;
		esac
	done

	load_config "$config"
	if ((check)); then
		echo "configuration OK: $config"
		exit 0
	fi
	preflight
	umask 022
	install_packages
	derive_values
	setup_admin
	setup_unattended_upgrades
	setup_fail2ban
	setup_firewall
	harden_ssh
	setup_site_dir
	setup_caddy
	setup_deploy
	setup_tv_deploy
	print_summary
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
	main "$@"
fi
