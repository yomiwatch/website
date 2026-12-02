#!/usr/bin/env bash
# Tests for deploy/activate.sh against a temporary root with fake curl and
# logger. The fake curl "is Caddy": it serves current/index.html of the
# temporary root, unless $ROOT/caddy-broken exists. Releases are packed like
# the deploy workflow does and signed with throwaway keys listed in the
# root's etc/yomi-web/release-signers. Runs as root (the container of
# deploy/test/run.sh) or not (the chown to root is then skipped).
# shellcheck source=deploy/test/lib.sh
source "$(dirname "$0")/lib.sh"

ACTIVATE="$DEPLOY_DIR/activate.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

FAKEBIN="$WORK/fakebin"
mkdir -p "$FAKEBIN"
cat >"$FAKEBIN/curl" <<'EOF'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >>"$YOMI_WEB_ACTIVATE_ROOT/calls"
out=""
while (($#)); do
	case $1 in -o) out=$2; shift 2 ;; *) shift ;; esac
done
index="$YOMI_WEB_ACTIVATE_ROOT/var/www/yomi.watch/current/index.html"
if [[ -e $YOMI_WEB_ACTIVATE_ROOT/caddy-broken || ! -f $index ]]; then
	echo "curl: (22) The requested URL returned error: 404" >&2
	exit 22
fi
cp "$index" "$out"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$FAKEBIN/logger"
chmod +x "$FAKEBIN"/*

NAMESPACE=yomi-web-release
ssh-keygen -q -t ed25519 -N '' -C yomi-web-release-ci -f "$WORK/signer"
ssh-keygen -q -t ed25519 -N '' -C release-owner -f "$WORK/signer2"
ssh-keygen -q -t ed25519 -N '' -C stranger -f "$WORK/stranger"

signers_line() { printf '%s namespaces="%s" %s\n' "$1" "$NAMESPACE" "$(cut -d' ' -f1,2 "$2")"; }
SIGNERS() { printf '%s' "$ROOT/etc/yomi-web/release-signers"; }

new_root() {
	ROOT="$WORK/root.$RANDOM$RANDOM"
	mkdir -p "$ROOT/var/www/yomi.watch/releases" "$ROOT/run" "$ROOT/etc/yomi-web"
	signers_line yomi-web-release-ci "$WORK/signer.pub" >"$(SIGNERS)"
	signers_line release-owner "$WORK/signer2.pub" >>"$(SIGNERS)"
	chmod 0644 "$(SIGNERS)"
	printf '# test\nSITE_HOST=yomi.watch\n' >"$ROOT/etc/yomi-web/site.conf"
}
REL() { printf '%s' "$ROOT/var/www/yomi.watch/releases"; }

# ver <n>: a release name like the workflow's (<UTC time>-<commit>).
ver() { printf '20261201%06d-abcdef%d' "$1" "$(($1 % 10))"; }

# make_dist <dir> <marker>: a build like Astro's, with modes that must not survive.
make_dist() {
	rm -rf "$1"
	mkdir -p "$1/_astro" "$1/docs/main"
	printf '<!doctype html><title>%s</title><link rel="stylesheet" href="/_astro/index.abc.css">\n' "$2" >"$1/index.html"
	printf 'body{color:red} /* %s */\n' "$2" >"$1/_astro/index.abc.css"
	printf '<!doctype html><title>linux</title>\n' >"$1/docs/main/linux.html"
	chmod 0600 "$1/index.html"
	chmod 0700 "$1/_astro"
}

# pack <dist> <out.tar.gz>: the same as the deploy workflow's Pack step.
pack() {
	tar --sort=name --mtime='1980-01-01 00:00:00Z' --owner=0 --group=0 --numeric-owner \
		--mode='u=rwX,go=rX' --format=ustar -C "$1" -cf - . | gzip -n -9 >"$2"
}

# sign <file> [key] [namespace]: prints the header's signature field.
sign() {
	local f=$1 key=${2:-$WORK/signer} ns=${3:-$NAMESPACE}
	rm -f "$f.sig"
	ssh-keygen -q -Y sign -f "$key" -n "$ns" "$f" >/dev/null 2>&1 || { echo "signing failed" >&2; return 1; }
	base64 -w0 <"$f.sig"
}

# header <version> <tar.gz> [key] [namespace]
header() { printf '%s %s %s' "$1" "$(sha256sum "$2" | cut -d' ' -f1)" "$(sign "$2" "${3:-}" "${4:-}")"; }

# run_activate <header> <file> [args...]; sets OUT and RC.
run_activate() {
	local h=$1 f=$2
	shift 2
	RC=0
	OUT=$({ printf '%s\n' "$h"; cat "$f"; } |
		PATH="$FAKEBIN:$PATH" YOMI_WEB_ACTIVATE_ROOT="$ROOT" YOMI_WEB_ACTIVATE_CHECK_TIMEOUT=1 \
			bash "$ACTIVATE" "$@" 2>&1) || RC=$?
}

# deploy <version> [marker]: packs, signs and deploys a fresh dist.
deploy() {
	local tgz="$WORK/rel.$RANDOM.tar.gz"
	make_dist "$WORK/dist" "${2:-$1}"
	pack "$WORK/dist" "$tgz"
	run_activate "$(header "$1" "$tgz")" "$tgz"
}

admin() {
	RC=0
	OUT=$(PATH="$FAKEBIN:$PATH" YOMI_WEB_ACTIVATE_ROOT="$ROOT" YOMI_WEB_ACTIVATE_CHECK_TIMEOUT=1 \
		bash "$ACTIVATE" "$@" </dev/null 2>&1) || RC=$?
}

current() { basename "$(readlink "$ROOT/var/www/yomi.watch/current" 2>/dev/null)" 2>/dev/null || true; }
releases() { (cd "$(REL)" && echo *); }

no_leftovers() {
	local left
	left=$(find "$(REL)" -maxdepth 1 -name '.*')
	[[ -z $left ]] || fail_test "temporary files left behind: $left"
}

# refused <header> <file> <message part>: exit 2, nothing new installed, current unchanged.
refused() {
	local before_current before_releases
	before_current=$(current)
	before_releases=$(releases)
	run_activate "$1" "$2"
	assert_eq 2 "$RC" "exit code"$'\n'"$OUT"
	assert_contains "$OUT" "$3"
	assert_eq "$before_current" "$(current)" "current"
	assert_eq "$before_releases" "$(releases)" "releases"
	no_leftovers
}

V1=$(ver 1) V2=$(ver 2) V3=$(ver 3) V9=$(ver 9)

test_case "the workflow's pack is deterministic, files and directories only"
make_dist "$WORK/dist" same
pack "$WORK/dist" "$WORK/a.tar.gz"
touch "$WORK/dist/index.html"
sleep 1
pack "$WORK/dist" "$WORK/b.tar.gz"
assert_eq "$(sha256sum <"$WORK/a.tar.gz")" "$(sha256sum <"$WORK/b.tar.gz")" "sha256 of two packs"
listing=$(tar -tvzf "$WORK/a.tar.gz")
assert_contains "$listing" "./index.html"
assert_contains "$listing" "./_astro/index.abc.css"
assert_contains "$listing" "-rw-r--r-- 0/0"
assert_contains "$listing" "1980-01-01"

test_case "first deploy installs, switches and checks that Caddy serves it"
new_root
deploy "$V1"
assert_eq 0 "$RC" "exit code"$'\n'"$OUT"
assert_eq "$V1" "$(current)" "current"
assert_eq "releases/$V1" "$(readlink "$ROOT/var/www/yomi.watch/current")" "current symlink (relative)"
assert_contains "$OUT" "signature of $V1 verified (signer: yomi-web-release-ci)"
assert_contains "$OUT" "deployed $V1"
assert_contains "$(cat "$ROOT/calls")" "--resolve yomi.watch:443:127.0.0.1"
assert_contains "$(cat "$ROOT/calls")" "https://yomi.watch/"
assert_eq "644" "$(stat -c '%a' "$(REL)/$V1/index.html")" "index.html mode"
assert_eq "755" "$(stat -c '%a' "$(REL)/$V1/_astro")" "_astro/ mode"
assert_eq "755" "$(stat -c '%a' "$(REL)/$V1")" "release directory mode"
assert_file_exists "$(REL)/$V1/docs/main/linux.html"
if ((EUID == 0)); then
	assert_eq "root:root" "$(stat -c '%U:%G' "$(REL)/$V1/_astro/index.abc.css")" "owner"
fi
# --touch: install time, not the archive's fixed 1980 time (Caddy's ETag).
(($(stat -c %Y "$(REL)/$V1/index.html") > 1000000000)) || fail_test "index.html kept the archive's time"
no_leftovers

test_case "second deploy switches to the new version and keeps the first"
deploy "$V2"
assert_eq 0 "$RC" "exit code"$'\n'"$OUT"
assert_eq "$V2" "$(current)" "current"
assert_eq "$V1 $V2" "$(releases)" "releases"
assert_contains "$OUT" "previous: $V1"

test_case "an existing version is refused"
make_dist "$WORK/d2" x && pack "$WORK/d2" "$WORK/x.tgz"
refused "$(header "$V1" "$WORK/x.tgz")" "$WORK/x.tgz" "already installed"

test_case "a signature in another namespace is refused"
make_dist "$WORK/d3" ns && pack "$WORK/d3" "$WORK/ns.tgz"
refused "$(header "$V3" "$WORK/ns.tgz" "$WORK/signer" yomi-tv-release)" "$WORK/ns.tgz" "signature check failed"

test_case "a key that is not in the signers file is refused"
refused "$(header "$V3" "$WORK/ns.tgz" "$WORK/stranger")" "$WORK/ns.tgz" "signature check failed"

test_case "a signers entry restricted to another namespace does not count"
cp "$(SIGNERS)" "$WORK/signers.bak"
sed 's/namespaces="yomi-web-release"/namespaces="yomi-tv-release"/' "$WORK/signers.bak" >"$(SIGNERS)"
refused "$(header "$V3" "$WORK/ns.tgz")" "$WORK/ns.tgz" "signature check failed"
cp "$WORK/signers.bak" "$(SIGNERS)"

test_case "a checksum mismatch is refused"
h=$(header "$V3" "$WORK/ns.tgz")
refused "$V3 $(printf '0%.0s' {1..64}) ${h##* }" "$WORK/ns.tgz" "checksum mismatch"

test_case "a tampered archive (checksum fits, signature does not) is refused"
sig=$(sign "$WORK/ns.tgz")
cp "$WORK/ns.tgz" "$WORK/tampered.tgz"
printf 'x' >>"$WORK/tampered.tgz"
refused "$V3 $(sha256sum "$WORK/tampered.tgz" | cut -d' ' -f1) $sig" "$WORK/tampered.tgz" "signature check failed"

test_case "unsigned and malformed headers are refused"
sha=$(sha256sum "$WORK/ns.tgz" | cut -d' ' -f1)
refused "$V3 $sha" "$WORK/ns.tgz" "unsigned releases are refused"
refused "$V3" "$WORK/ns.tgz" "malformed header"
refused "$V3 $sha abc extra" "$WORK/ns.tgz" "malformed header"
refused "$V3 $sha not*base64" "$WORK/ns.tgz" "invalid signature"
refused "$V3 $sha $(printf 'hello' | base64)" "$WORK/ns.tgz" "not an armored SSH signature"

test_case "versions must look like the workflow's (<time>-<commit>)"
for v in v1.0.0 latest 2026120100000-abcdef0 20261201000003-ABCDEF0 20261201000003-abc ../$V3 "$V3/x"; do
	refused "$(header "$v" "$WORK/ns.tgz")" "$WORK/ns.tgz" "invalid version"
done

test_case "a missing, empty or writable signers file refuses every deploy"
mv "$(SIGNERS)" "$WORK/signers.keep"
refused "$(header "$V3" "$WORK/ns.tgz")" "$WORK/ns.tgz" "RELEASE_SIGNING_PUBKEYS"
: >"$(SIGNERS)"
refused "$(header "$V3" "$WORK/ns.tgz")" "$WORK/ns.tgz" "missing or empty"
cp "$WORK/signers.keep" "$(SIGNERS)"
chmod 0666 "$(SIGNERS)"
refused "$(header "$V3" "$WORK/ns.tgz")" "$WORK/ns.tgz" "writable by group or others"
chmod 0644 "$(SIGNERS)"

test_case "without the site config every deploy is refused"
mv "$ROOT/etc/yomi-web/site.conf" "$WORK/site.conf"
refused "$(header "$V3" "$WORK/ns.tgz")" "$WORK/ns.tgz" "site.conf is missing"
mv "$WORK/site.conf" "$ROOT/etc/yomi-web/site.conf"

# bad_archive <tar.gz> <message part>: correctly signed, still refused.
bad_archive() { refused "$(header "$V9" "$1")" "$1" "$2"; }

test_case "unsafe archives are refused even when signed"
make_dist "$WORK/src" bad
tar -czPf "$WORK/absolute.tgz" "$WORK/src/index.html"
bad_archive "$WORK/absolute.tgz" "absolute path"
tar -czf "$WORK/dotdot.tgz" -C "$WORK/src" --transform 's,^,../,' index.html
bad_archive "$WORK/dotdot.tgz" "'..'"
tar -czf "$WORK/dotdot2.tgz" -C "$WORK/src" --transform 's,^,_astro/../../,' index.html
bad_archive "$WORK/dotdot2.tgz" "'..'"
cp -a "$WORK/src" "$WORK/sym" && ln -s /etc/shadow "$WORK/sym/_astro/x.css"
tar -czf "$WORK/symlink.tgz" -C "$WORK/sym" .
bad_archive "$WORK/symlink.tgz" "no symlinks"
cp -a "$WORK/src" "$WORK/hard" && ln "$WORK/hard/index.html" "$WORK/hard/_astro/copy.html"
tar -czf "$WORK/hardlink.tgz" -C "$WORK/hard" .
bad_archive "$WORK/hardlink.tgz" "hard links"
tar -czf "$WORK/noindex.tgz" -C "$WORK/src" _astro
bad_archive "$WORK/noindex.tgz" "no index.html"
mkdir -p "$WORK/nested/sub" && cp "$WORK/src/index.html" "$WORK/nested/sub/"
tar -czf "$WORK/nested.tgz" -C "$WORK/nested" .
bad_archive "$WORK/nested.tgz" "no index.html at its top level"
printf 'not a tar\n' >"$WORK/plain.tgz"
bad_archive "$WORK/plain.tgz" "not gzip"
mkdir -p "$WORK/nl" && cp "$WORK/src/index.html" "$WORK/nl/" && printf 'x' >"$WORK/nl/a"$'\n'"b"
tar -czf "$WORK/newline.tgz" -C "$WORK/nl" .
bad_archive "$WORK/newline.tgz" "unexpected characters"

test_case "when Caddy does not serve the new release, current goes back"
assert_eq "$V2" "$(current)" "current before"
touch "$ROOT/caddy-broken"
deploy "$V3"
assert_eq 1 "$RC" "exit code"$'\n'"$OUT"
assert_contains "$OUT" "does not serve the index.html of $V3"
assert_contains "$OUT" "switching back to $V2"
assert_eq "$V2" "$(current)" "current after the failed deploy"
assert_file_missing "$(REL)/$V3"
rm -f "$ROOT/caddy-broken"
deploy "$V3"
assert_eq 0 "$RC" "the same version deploys once Caddy works"$'\n'"$OUT"

test_case "a failed first deploy leaves no current"
new_root
touch "$ROOT/caddy-broken"
deploy "$V1"
assert_eq 1 "$RC" "exit code"
assert_contains "$OUT" "removing current"
assert_file_missing "$ROOT/var/www/yomi.watch/current"
assert_file_missing "$(REL)/$V1"
rm -f "$ROOT/caddy-broken"

test_case "the 5 newest releases are kept, plus the one that was live before"
new_root
for n in 1 2 3 4 5 6 7; do
	deploy "$(ver "$n")"
	assert_eq 0 "$RC" "deploy $(ver "$n")"
	touch -d "@$((1700000000 + n * 60))" "$(REL)/$(ver "$n")"
done
assert_eq "$(ver 3) $(ver 4) $(ver 5) $(ver 6) $(ver 7)" "$(releases)" "releases after 7 deploys"
admin --switch "$(ver 3)"
assert_eq 0 "$RC" "switch back"$'\n'"$OUT"
touch -d "@1700000000" "$(REL)/$(ver 3)"
deploy "$(ver 8)"
assert_eq 0 "$RC" "deploy $(ver 8)"
# ver 3 is older than the 5 newest but was live until now: kept for a rollback.
assert_eq "$(ver 3) $(ver 4) $(ver 5) $(ver 6) $(ver 7) $(ver 8)" "$(releases)" "releases after a rollback and a deploy"

test_case "--list and --switch also handle releases of the earlier rsync deploys"
new_root
mkdir -p "$(REL)/20261201120000-395ab70" "$(REL)/.incoming.x"
printf '<!doctype html>old\n' >"$(REL)/20261201120000-395ab70/index.html"
ln -s releases/20261201120000-395ab70 "$ROOT/var/www/yomi.watch/current"
admin --list
assert_eq 0 "$RC" "exit code"
assert_contains "$OUT" "* 20261201120000-395ab70"
assert_not_contains "$OUT" ".incoming"
rmdir "$(REL)/.incoming.x"
deploy "$V1" new
assert_eq 0 "$RC" "deploy after the old releases"$'\n'"$OUT"
assert_contains "$OUT" "previous: 20261201120000-395ab70"
admin --switch 20261201120000-395ab70
assert_eq 0 "$RC" "switch to the old release"$'\n'"$OUT"
assert_eq 20261201120000-395ab70 "$(current)" "current"
admin --switch "$V9"
assert_eq 2 "$RC" "switch to a missing release"
assert_contains "$OUT" "not installed"
admin --switch ../etc
assert_eq 2 "$RC" "switch to ../etc"
touch "$ROOT/caddy-broken"
admin --switch "$V1"
assert_eq 1 "$RC" "switch while Caddy is broken"
assert_eq 20261201120000-395ab70 "$(current)" "current after a failed switch"
rm -f "$ROOT/caddy-broken"

test_case "usage"
admin --bogus
assert_eq 2 "$RC" "unknown option"
admin --switch
assert_eq 2 "$RC" "--switch without a version"
admin --list extra
assert_eq 2 "$RC" "--list with an argument"

test_case "a running activation blocks a second one"
new_root
exec 8>"$ROOT/run/yomi-web-activate.lock"
flock 8
deploy "$V1"
assert_eq 1 "$RC" "exit code while locked"
assert_contains "$OUT" "another website activation is running"
exec 8>&-
deploy "$V1"
assert_eq 0 "$RC" "after the lock is released"

finish
