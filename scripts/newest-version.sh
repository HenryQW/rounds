#!/bin/sh
# Prints the newer of two app versions: the one that an appcast (scripts/appcast.sh) offers, and <version>.
# X.Y.Z.N (a beta) is above X.Y.Z and below the next release. Fails when either is not a version.
# Usage: scripts/newest-version.sh <appcast.xml> <version>
set -eu
offered="$(sed -n 's|.*<sparkle:version>\(.*\)</sparkle:version>.*|\1|p' "$1" | head -n 1)"
for version in "$offered" "$2"; do
    printf '%s\n' "$version" | grep -Eqx '[0-9]+(\.[0-9]+)+' || { echo "Not a version: '$version'" >&2; exit 2; }
done
printf '%s\n%s\n' "$offered" "$2" | sort -V | tail -n 1
