#!/bin/sh
# Build and sign an opkg repository index (Packages, Packages.gz, Packages.sig).
# Usage: sh scripts/make-ipk-index.sh PRIVATE_KEY PUBLIC_KEY OUTPUT_DIR PACKAGE.ipk [...]
set -eu

[ "$#" -ge 4 ] || { echo "Usage: $0 PRIVATE_KEY PUBLIC_KEY OUTPUT_DIR PACKAGE.ipk [...]" >&2; exit 1; }
private_key=$1
public_key=$2
output_dir=$3
shift 3

[ -s "$private_key" ] && [ -s "$public_key" ] || { echo "Signing key is missing" >&2; exit 1; }
[ -d "$output_dir" ] || { echo "Output directory is missing: $output_dir" >&2; exit 1; }
head -n 1 "$private_key" | grep -q '^untrusted comment:' \
	|| { echo "Private key is not a usign secret key: $private_key" >&2; exit 1; }

usign=${USIGN:-}
if [ -z "$usign" ]; then
	if [ -x /builder/staging_dir/host/bin/usign ]; then
		usign=/builder/staging_dir/host/bin/usign
	else
		usign=$(command -v usign) || { echo "usign not found" >&2; exit 1; }
	fi
fi
sha256_cmd=$(command -v sha256sum) || { echo "sha256sum not found" >&2; exit 1; }

for package in "$@"; do
	case "$package" in
		*.ipk) ;;
		*) echo "Expected an .ipk file: $package" >&2; exit 1 ;;
	esac
	[ -s "$package" ] || { echo "IPK file is missing: $package" >&2; exit 1; }
done

umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM

: > "$work/Packages"
for package in "$@"; do
	base=${package##*/}
	size=$(stat -L -c%s "$package")
	hash=$($sha256_cmd "$package" | awk '{print $1}')
	control=$(tar -xzOf "$package" ./control.tar.gz | tar -xzOf - ./control) \
		|| { echo "Cannot read control file from $package" >&2; exit 1; }
	printf '%s\n' "$control" \
		| sed -e "s/^Description:/Filename: $base\\
Size: $size\\
SHA256sum: $hash\\
Description:/" >> "$work/Packages"
	printf '\n' >> "$work/Packages"
done

grep -vE '^(Maintainer|LicenseFiles|Source|SourceName|Require|SourceDateEpoch)' \
	"$work/Packages" > "$work/Packages.clean" \
	|| { echo "Cannot filter package metadata" >&2; exit 1; }
mv "$work/Packages.clean" "$work/Packages"

# two blank lines when the index length falls on usign's SHA-512 boundary
size=$(wc -c < "$work/Packages")
case $(((64 + size) % 128)) in
	110|111) printf '\n\n' >> "$work/Packages" ;;
esac

gzip -9nc "$work/Packages" > "$work/Packages.gz"
(cd "$work" && "$usign" -S -m Packages -s "$private_key")
[ -s "$work/Packages.sig" ] || { echo "Signing failed: no Packages.sig" >&2; exit 1; }

"$usign" -V -q -m "$work/Packages" -p "$public_key"
if [ "$("$usign" -F -p "$public_key")" != "$("$usign" -F -x "$work/Packages.sig")" ]; then
	echo "Signature does not match the public key" >&2
	exit 1
fi
gzip -dc "$work/Packages.gz" | cmp -s - "$work/Packages" \
	|| { echo "Packages.gz does not match Packages" >&2; exit 1; }

package_count=0
for package in "$@"; do
	base=${package##*/}
	hash=$($sha256_cmd "$package" | awk '{print $1}')
	size=$(stat -L -c%s "$package")
	grep -qxF "Filename: $base" "$work/Packages" \
		|| { echo "Missing from index: $base" >&2; exit 1; }
	grep -qxF "SHA256sum: $hash" "$work/Packages" \
		|| { echo "Checksum mismatch in index: $base" >&2; exit 1; }
	grep -qxF "Size: $size" "$work/Packages" \
		|| { echo "Size mismatch in index: $base" >&2; exit 1; }
	package_count=$((package_count + 1))
done
[ "$(grep -c '^Package:' "$work/Packages")" -eq "$package_count" ] \
	|| { echo "Package count mismatch in index" >&2; exit 1; }

for name in Packages Packages.gz Packages.sig; do
	cp "$work/$name" "$output_dir/.$name.new"
	mv -f "$output_dir/.$name.new" "$output_dir/$name"
	chmod 0644 "$output_dir/$name"
done
printf 'Signed and verified opkg index: %s (%d packages)\n' "$output_dir" "$package_count"
