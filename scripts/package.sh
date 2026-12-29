#!/bin/sh
# Build a release tarball + SHA-256 checksum for bloodguard.
#
#   sh scripts/package.sh
#
# Outputs:
#   dist/bloodguard-linux-<arch>.tar.gz
#   dist/bloodguard-linux-<arch>.tar.gz.sha256
#
# Upload both to a GitHub release; install.sh downloads and verifies them.
set -eu
cd "$(dirname "$0")/.."

command -v blood >/dev/null 2>&1 || {
  echo "blood toolchain not found (add ~/.blood/bin to PATH)" >&2
  exit 1
}

case "$(uname -m)" in
  x86_64|amd64) ARCH=x86_64 ;;
  aarch64|arm64) ARCH=aarch64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

echo "building bloodguard..."
blood build

NAME="bloodguard-linux-$ARCH"
STAGE="dist/$NAME"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp main "$STAGE/bloodguard"
chmod 755 "$STAGE/bloodguard"
cp bloodguard.conf.sample "$STAGE/"
cp bloodguard.service "$STAGE/"
cp LICENSE NOTICE "$STAGE/"

tar -C dist -czf "dist/$NAME.tar.gz" "$NAME"
( cd dist && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256" )
echo "wrote dist/$NAME.tar.gz"
cat "dist/$NAME.tar.gz.sha256"
