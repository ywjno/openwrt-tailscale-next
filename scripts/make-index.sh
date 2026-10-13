#!/bin/sh
# Build the signed APK v3 repository index (packages.adb) from the signed
# release packages. Runs inside an alpine (apk-tools 3) container, no network.
# Usage: sh scripts/make-index.sh PRIVATE_KEY PUBLIC_KEY OUTPUT.adb PACKAGE.apk [...]
set -eu

[ "$#" -ge 4 ] || { echo "Usage: $0 PRIVATE_KEY PUBLIC_KEY OUTPUT.adb PACKAGE.apk [...]" >&2; exit 1; }
private_key=$1
public_key=$2
output=$3
shift 3
[ -s "$private_key" ] && [ -s "$public_key" ] || { echo "signing key is missing" >&2; exit 1; }

umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir "$work/keys"
cp "$public_key" "$work/keys/pub.pem"

for package in "$@"; do
	[ -s "$package" ] || { echo "APK file is missing: $package" >&2; exit 1; }
	case "$package" in *.apk) ;; *) echo "Expected an .apk file: $package" >&2; exit 1 ;; esac
done

# --keys-dir makes mkndx verify every input package against our public key
apk --keys-dir "$work/keys" mkndx -c none --description "openwrt-tailscale-next" \
	--sign-key "$private_key" --output "$work/packages.adb" "$@"
apk --keys-dir "$work/keys" --repositories-file /dev/null --no-network verify "$work/packages.adb"
apk adbdump "$work/packages.adb" | grep -q '^packages:' \
	|| { echo "ERROR: generated index contains no packages" >&2; exit 1; }
cat "$work/packages.adb" > "$output"
# the container runs as root under umask 077; make the host artifact readable
chmod 0644 "$output"
echo "indexed+verified: $output"
