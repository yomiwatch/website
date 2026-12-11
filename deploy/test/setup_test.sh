#!/usr/bin/env bash
# Tests for deploy/setup-vps.sh: the config check (--check) and the files it
# renders. The steps that change a system run only on a real VPS.
# shellcheck source=deploy/test/lib.sh
source "$(dirname "$0")/lib.sh"

SETUP="$DEPLOY_DIR/setup-vps.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

key() { ssh-keygen -q -t ed25519 -N '' -C "$1" -f "$WORK/$1" && cut -d' ' -f1-3 "$WORK/$1.pub"; }
ADMIN_KEY=$(key admin)
DEPLOY_KEY=$(key yomi-web-deploy)
SIGN_KEY=$(key yomi-web-release-ci)
SIGN_KEY2=$(key release-owner)
TV_DEPLOY_KEY=$(key yomi-tv-deploy)
TV_SIGN_KEY=$(key yomi-tv-release-ci)
# The TV app's settings, for write_config.
TV=(TV_APP_HOST=tv-app.yomi.watch "TV_DEPLOY_PUBKEYS=\"$TV_DEPLOY_KEY\"" "TV_RELEASE_SIGNING_PUBKEYS=\"$TV_SIGN_KEY"$'\n'"$SIGN_KEY2\"")

# write_config <extra lines...>: a valid vps.env, with the extra lines after it.
write_config() {
	CONFIG="$WORK/vps.env.$RANDOM"
	{
		printf 'ADMIN_USER=jesse\n'
		printf 'ADMIN_SSH_KEY="%s"\n' "$ADMIN_KEY"
		printf 'DEPLOY_PUBKEYS="%s"\n' "$DEPLOY_KEY"
		printf 'RELEASE_SIGNING_PUBKEYS="%s\n%s"\n' "$SIGN_KEY" "$SIGN_KEY2"
		printf 'VPS_IPV4=203.0.113.20\n'
		printf '%s\n' "$@"
	} >"$CONFIG"
	chmod 600 "$CONFIG"
}

check() {
	RC=0
	OUT=$(bash "$SETUP" --check --config "$CONFIG" 2>&1) || RC=$?
}

# rejected <message part> <extra config lines...>
rejected() {
	local want=$1
	shift
	write_config "$@"
	check
	assert_eq 1 "$RC" "exit code for: $*"$'\n'"$OUT"
	assert_contains "$OUT" "$want"
}

test_case "the example config is only rejected for its placeholder keys"
cp "$DEPLOY_DIR/vps.env.example" "$WORK/example.env"
CONFIG="$WORK/example.env"
check
assert_eq 1 "$RC" "exit code"
assert_contains "$OUT" "ADMIN_SSH_KEY must be one OpenSSH public key line"
assert_not_contains "$OUT" "SITE_HOST"
assert_not_contains "$OUT" "VPS_IPV4"
assert_not_contains "$OUT" "AUTO_REBOOT_TIME"

test_case "a valid config passes"
write_config
check
assert_eq 0 "$RC" "exit code"$'\n'"$OUT"
assert_contains "$OUT" "configuration OK"

test_case "a group-readable config is made private"
write_config
chmod 644 "$CONFIG"
check
assert_eq 0 "$RC" "exit code"
assert_contains "$OUT" "changing it to 600"
assert_eq 600 "$(stat -c %a "$CONFIG")" "mode"

test_case "invalid settings are all reported"
rejected "ADMIN_USER must be a lowercase user name" 'ADMIN_USER=Jesse'
rejected "ADMIN_USER cannot be 'deploy'" 'ADMIN_USER=deploy'
rejected "ADMIN_SUDO must be" 'ADMIN_SUDO=sometimes'
rejected "VPS_IPV4 must be an IPv4 address" 'VPS_IPV4=example.org'
rejected "private address" 'VPS_IPV4=192.168.1.10'
rejected "VPS_IPV6 must be an IPv6 address" 'VPS_IPV6=1.2.3.4'
rejected "SITE_HOST must be a lowercase host name" 'SITE_HOST=Yomi.Watch'
rejected "REDIRECT_HOSTS: 'www_yomi.watch'" 'REDIRECT_HOSTS=www_yomi.watch'
rejected "REDIRECT_HOSTS must not contain SITE_HOST" 'REDIRECT_HOSTS="www.yomi.watch yomi.watch"'
rejected "ACME_EMAIL must be an email address" 'ACME_EMAIL=nobody'
rejected "AUTO_REBOOT_TIME must be HH:MM" 'AUTO_REBOOT_TIME=4:30'
write_config 'ADMIN_USER=Jesse' 'VPS_IPV4=x'
check
assert_contains "$OUT" "ADMIN_USER must be"
assert_contains "$OUT" "VPS_IPV4 must be"

test_case "keys: signing is required and every key has one role"
rejected "RELEASE_SIGNING_PUBKEYS is required" 'RELEASE_SIGNING_PUBKEYS='
rejected "DEPLOY_PUBKEYS must be separate keys, not ADMIN_SSH_KEY" "DEPLOY_PUBKEYS=\"$ADMIN_KEY\""
rejected "is also a deploy key" "RELEASE_SIGNING_PUBKEYS=\"$DEPLOY_KEY\""
rejected "must not contain ADMIN_SSH_KEY" "RELEASE_SIGNING_PUBKEYS=\"$ADMIN_KEY\""
rejected "is listed twice" "DEPLOY_PUBKEYS=\"$DEPLOY_KEY"$'\n'"$DEPLOY_KEY\""
rejected "two keys have the comment" "RELEASE_SIGNING_PUBKEYS=\"$SIGN_KEY"$'\n'"$(key x | sed 's/ x$/ yomi-web-release-ci/')\""
rejected "is not an OpenSSH public key line" 'DEPLOY_PUBKEYS="ssh-ed25519 AAAA... yomi-web-deploy"'
write_config 'DEPLOY_PUBKEYS='
check
assert_eq 0 "$RC" "no deploy keys is allowed (no deploy user)"$'\n'"$OUT"

test_case "TV app: a valid config passes; the host and its keys are checked"
write_config "${TV[@]}"
check
assert_eq 0 "$RC" "exit code"$'\n'"$OUT"
rejected "ADMIN_USER cannot be 'deploy-tv'" "${TV[@]}" 'ADMIN_USER=deploy-tv'
rejected "TV_APP_HOST must be a lowercase host name" "${TV[@]}" 'TV_APP_HOST=TV.yomi.watch'
rejected "TV_APP_HOST must differ from SITE_HOST" "${TV[@]}" 'TV_APP_HOST=yomi.watch'
rejected "TV_APP_HOST must differ from SITE_HOST and REDIRECT_HOSTS" "${TV[@]}" 'TV_APP_HOST=www.yomi.watch'
rejected "TV_DEPLOY_PUBKEYS is required" "${TV[@]}" 'TV_DEPLOY_PUBKEYS='
rejected "TV_RELEASE_SIGNING_PUBKEYS is required" "${TV[@]}" 'TV_RELEASE_SIGNING_PUBKEYS='
rejected "TV_DEPLOY_PUBKEYS must be separate keys, not ADMIN_SSH_KEY" "${TV[@]}" "TV_DEPLOY_PUBKEYS=\"$ADMIN_KEY\""
rejected "is also a website deploy key" "${TV[@]}" "TV_DEPLOY_PUBKEYS=\"$DEPLOY_KEY\""
rejected "is also a release signing key" "${TV[@]}" "TV_DEPLOY_PUBKEYS=\"$SIGN_KEY\""
rejected "TV_DEPLOY_PUBKEYS: the key" "${TV[@]}" "TV_DEPLOY_PUBKEYS=\"$TV_DEPLOY_KEY"$'\n'"$TV_DEPLOY_KEY\""
rejected "TV_RELEASE_SIGNING_PUBKEYS must not contain ADMIN_SSH_KEY" "${TV[@]}" "TV_RELEASE_SIGNING_PUBKEYS=\"$ADMIN_KEY\""
rejected "TV_RELEASE_SIGNING_PUBKEYS: '" "${TV[@]}" "TV_RELEASE_SIGNING_PUBKEYS=\"$TV_DEPLOY_KEY\""
rejected "TV_RELEASE_SIGNING_PUBKEYS: '" "${TV[@]}" "TV_RELEASE_SIGNING_PUBKEYS=\"$DEPLOY_KEY\""
rejected "TV_RELEASE_SIGNING_PUBKEYS: two keys have the comment" "${TV[@]}" "TV_RELEASE_SIGNING_PUBKEYS=\"$TV_SIGN_KEY"$'\n'"$(key y | sed 's/ y$/ yomi-tv-release-ci/')\""
write_config "TV_DEPLOY_PUBKEYS=\"$TV_DEPLOY_KEY\""
check
assert_eq 0 "$RC" "TV keys without TV_APP_HOST"$'\n'"$OUT"
assert_contains "$OUT" "are ignored: TV_APP_HOST is empty"

test_case "remote-setup.sh copies every script setup-vps.sh installs"
# "$SCRIPT_DIR/<name>.sh" in setup-vps.sh, as "$here/<name>.sh" in remote-setup.sh's cp lines.
# shellcheck disable=SC2016 # literal $SCRIPT_DIR and $here
installed=$(grep -o '"\$SCRIPT_DIR/[a-z-]*\.sh"' "$SETUP" | sed 's#^"\$SCRIPT_DIR/##; s#"$##' | sort -u)
assert_contains "$installed" "tv-activate.sh" "scripts setup-vps.sh installs"
copied=$(grep '^cp ' "$DEPLOY_DIR/remote-setup.sh")
while IFS= read -r f; do
	assert_contains "$copied" "\$here/$f" "remote-setup.sh's cp lines"
done <<<"$installed"

# Sources the script (main does not run) with a config, for the render functions.
load() {
	write_config "$@"
	# shellcheck source=deploy/setup-vps.sh
	source "$SETUP"
	load_config "$CONFIG"
	derive_values
}

test_case "Caddyfile: the site, the redirects, the admin socket"
(
	TESTS_FAILED=0
	load 'ACME_EMAIL=ops@yomi.watch'
	out=$(render_caddyfile)
	assert_contains "$out" "email ops@yomi.watch"
	assert_contains "$out" "admin unix//run/caddy/admin.sock"
	assert_contains "$out" "yomi.watch {"$'\n'"	root * /var/www/yomi.watch/current"
	assert_contains "$out" "www.yomi.watch {"$'\n'"	redir https://yomi.watch{uri} permanent"
	assert_contains "$out" "redir /install.sh https://raw.githubusercontent.com/yomiwatch/yomi-server/main/deploy/install.sh 302"
	[[ ! $out =~ @[A-Z][A-Z0-9_]*@ ]] || fail_test "placeholder left: ${BASH_REMATCH[0]}"
	finish >/dev/null
) || fail_test "see above"
(
	TESTS_FAILED=0
	load 'SITE_HOST=example.org' 'REDIRECT_HOSTS='
	out=$(render_caddyfile)
	assert_contains "$out" "example.org {"
	assert_not_contains "$out" "redir https://"
	finish >/dev/null
) || fail_test "see above"

test_case "the deploy key can only run yomi-web-activate, without arguments"
(
	TESTS_FAILED=0
	load
	ak=$(render_deploy_authorized_keys)
	assert_contains "$ak" "restrict,command=\"sudo -n /usr/local/sbin/yomi-web-activate\" $DEPLOY_KEY"
	sudoers=$(render_deploy_sudoers)
	assert_contains "$sudoers" 'deploy ALL=(root) NOPASSWD: /usr/local/sbin/yomi-web-activate ""'
	if command -v visudo >/dev/null 2>&1; then
		printf '%s\n' "$sudoers" >"$WORK/sudoers"
		visudo -cqf "$WORK/sudoers" || fail_test "visudo rejects the deploy sudoers"
	fi
	assert_eq "jesse deploy" "$SSH_ALLOW_USERS" "AllowUsers"
	finish >/dev/null
) || fail_test "see above"

test_case "release signers: one line per key, restricted to the website's namespace"
(
	TESTS_FAILED=0
	load
	signers=$(render_release_signers)
	assert_contains "$signers" "yomi-web-release-ci namespaces=\"yomi-web-release\" ${SIGN_KEY% *}"
	assert_contains "$signers" "release-owner namespaces=\"yomi-web-release\" ${SIGN_KEY2% *}"
	assert_eq 2 "$(grep -c 'namespaces=' <<<"$signers")" "number of signer lines"
	assert_eq "SITE_HOST=yomi.watch" "$(render_site_conf | grep -v '^#')" "site.conf"
	finish >/dev/null
) || fail_test "see above"

test_case "TV app: its own site block, deploy user and signers"
(
	TESTS_FAILED=0
	load "${TV[@]}"
	out=$(render_caddyfile)
	assert_contains "$out" "yomi.watch {"$'\n'"	root * /var/www/yomi.watch/current"
	assert_contains "$out" "tv-app.yomi.watch {"
	assert_contains "$out" "root * /var/www/yomi-tv/current"
	csp=$(grep -o 'Content-Security-Policy "[^"]*"' <<<"${out#*tv-app.yomi.watch \{}")
	for d in "default-src 'self'" "script-src 'self';" "media-src 'self' https: blob:" "connect-src 'self' https:;" "worker-src 'self' blob:" "object-src 'none'" "base-uri 'none'"; do
		assert_contains "$csp" "$d" "the TV app's Content-Security-Policy"
	done
	assert_not_contains "$csp" "frame-ancestors" "the TV app's Content-Security-Policy"
	[[ ! $out =~ @[A-Z][A-Z0-9_]*@ ]] || fail_test "placeholder left: ${BASH_REMATCH[0]}"
	ak=$(render_tv_deploy_authorized_keys)
	assert_contains "$ak" "restrict,command=\"sudo -n /usr/local/sbin/yomi-tv-activate\" $TV_DEPLOY_KEY"
	assert_eq 1 "$(grep -c '^restrict' <<<"$ak")" "number of TV deploy keys"
	sudoers=$(render_tv_deploy_sudoers)
	assert_contains "$sudoers" 'deploy-tv ALL=(root) NOPASSWD: /usr/local/sbin/yomi-tv-activate ""'
	if command -v visudo >/dev/null 2>&1; then
		printf '%s\n' "$sudoers" >"$WORK/tv-sudoers"
		visudo -cqf "$WORK/tv-sudoers" || fail_test "visudo rejects the TV deploy sudoers"
	fi
	signers=$(render_tv_release_signers)
	assert_contains "$signers" "yomi-tv-release-ci namespaces=\"yomi-tv-release\" ${TV_SIGN_KEY% *}"
	assert_contains "$signers" "release-owner namespaces=\"yomi-tv-release\" ${SIGN_KEY2% *}"
	assert_not_contains "$signers" "yomi-web-release"
	assert_not_contains "$(render_release_signers)" "yomi-tv-release"
	assert_eq "TV_APP_HOST=tv-app.yomi.watch" "$(render_tv_app_conf | grep -v '^#')" "tv-app.conf"
	assert_eq "jesse deploy deploy-tv" "$SSH_ALLOW_USERS" "AllowUsers"
	finish >/dev/null
) || fail_test "see above"
(
	TESTS_FAILED=0
	load
	assert_not_contains "$(render_caddyfile)" "yomi-tv"
	finish >/dev/null
) || fail_test "see above"

test_case "unattended upgrades: reboots at AUTO_REBOOT_TIME, or never"
(
	TESTS_FAILED=0
	load
	out=$(render_unattended)
	assert_contains "$out" 'Automatic-Reboot "true"'
	assert_contains "$out" 'Automatic-Reboot-Time "04:30"'
	assert_contains "$out" '"origin=cloudsmith/caddy/stable";'
	finish >/dev/null
) || fail_test "see above"
(
	TESTS_FAILED=0
	load 'AUTO_REBOOT_TIME='
	assert_contains "$(render_unattended)" 'Automatic-Reboot "false"'
	finish >/dev/null
) || fail_test "see above"

test_case "without deploy keys only the admin may log in over SSH"
(
	TESTS_FAILED=0
	load 'DEPLOY_PUBKEYS='
	assert_eq "jesse" "$SSH_ALLOW_USERS" "AllowUsers"
	assert_contains "$(render_sshd)" "AllowUsers jesse"
	finish >/dev/null
) || fail_test "see above"

finish
