#!/bin/sh
# bloodguard installer — POSIX sh, safe to pipe to `sh`.
#
#   curl -fsSL https://raw.githubusercontent.com/braincomb/bloodguard/main/install.sh | sh
#
# Downloads the latest release tarball for this Linux machine, verifies its
# SHA-256 checksum, installs the binary (and, when run as root, a sample
# config and the systemd unit), then prints next steps.
#
# Environment overrides:
#   BLOODGUARD_REPO              GitHub repo (default: braincomb/bloodguard)
#   BLOODGUARD_VERSION           release tag without "v" (default: latest)
#   BLOODGUARD_BASE_URL          download base URL (overrides repo/version;
#                                may be a file:// directory for local testing)
#   BLOODGUARD_INSTALL_DIR       binary destination
#                                (default: /usr/local/sbin as root, else ~/.local/bin)
#   BLOODGUARD_SKIP_VERIFY=1     skip SHA-256 verification (not recommended)
#   BLOODGUARD_ENABLE_SERVICE=1  as root with systemd: enable and start the unit
#   BLOODGUARD_NO_SYSTEMD=1      do not install the systemd unit
set -eu

REPO="${BLOODGUARD_REPO:-braincomb/bloodguard}"
VERSION="${BLOODGUARD_VERSION:-}"
SKIP_VERIFY="${BLOODGUARD_SKIP_VERIFY:-0}"
ENABLE_SERVICE="${BLOODGUARD_ENABLE_SERVICE:-0}"
NO_SYSTEMD="${BLOODGUARD_NO_SYSTEMD:-0}"

say() { printf '%s\n' "$*" >&2; }
die() { say "bloodguard install: $*"; exit 1; }

# --- platform detection -----------------------------------------------------
[ "$(uname -s)" = "Linux" ] || die "only Linux is supported (found $(uname -s))"
case "$(uname -m)" in
  x86_64|amd64) ARCH=x86_64 ;;
  aarch64|arm64) ARCH=aarch64 ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac

if [ "$(id -u)" = "0" ]; then
  IS_ROOT=1
  INSTALL_DIR="${BLOODGUARD_INSTALL_DIR:-/usr/local/sbin}"
else
  IS_ROOT=0
  INSTALL_DIR="${BLOODGUARD_INSTALL_DIR:-$HOME/.local/bin}"
fi

# --- resolve download base --------------------------------------------------
if [ -n "${BLOODGUARD_BASE_URL:-}" ]; then
  BASE="${BLOODGUARD_BASE_URL%/}"
elif [ -n "$VERSION" ]; then
  BASE="https://github.com/$REPO/releases/download/v$VERSION"
else
  BASE="https://github.com/$REPO/releases/latest/download"
fi

ASSET="bloodguard-linux-$ARCH.tar.gz"
URL="$BASE/$ASSET"
SUM_URL="$URL.sha256"

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT INT TERM

fetch() { # fetch URL DEST
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$2" "$1"
  else
    die "need curl or wget to download $1"
  fi
}

say "downloading $URL"
fetch "$URL" "$TMPDIR/$ASSET" || die "download failed: $URL"

if [ "$SKIP_VERIFY" != "1" ]; then
  if fetch "$SUM_URL" "$TMPDIR/$ASSET.sha256" 2>/dev/null; then
    ( cd "$TMPDIR" && sha256sum -c "$ASSET.sha256" >/dev/null 2>&1 ) \
      || ( cd "$TMPDIR" && shasum -a 256 -c "$ASSET.sha256" >/dev/null 2>&1 ) \
      || die "SHA-256 verification failed for $ASSET"
    say "checksum ok"
  else
    die "could not download checksum $SUM_URL (set BLOODGUARD_SKIP_VERIFY=1 to bypass)"
  fi
fi

# --- unpack + install -------------------------------------------------------
tar -xzf "$TMPDIR/$ASSET" -C "$TMPDIR"
SRC="$TMPDIR/bloodguard-linux-$ARCH"
[ -f "$SRC/bloodguard" ] || die "archive did not contain the bloodguard binary"

mkdir -p "$INSTALL_DIR"
if [ "$IS_ROOT" = "1" ] || [ -w "$INSTALL_DIR" ]; then
  install -m 755 "$SRC/bloodguard" "$INSTALL_DIR/bloodguard"
else
  die "no write access to $INSTALL_DIR (set BLOODGUARD_INSTALL_DIR)"
fi
say "installed $INSTALL_DIR/bloodguard"

# --- config + systemd unit (root only) --------------------------------------
CONF=/etc/bloodguard.conf
UNIT=/etc/systemd/system/bloodguard.service
if [ "$IS_ROOT" = "1" ]; then
  if [ ! -e "$CONF" ] && [ -f "$SRC/bloodguard.conf.sample" ]; then
    install -m 644 "$SRC/bloodguard.conf.sample" "$CONF"
    say "installed sample config $CONF (review it)"
  fi
  if [ "$NO_SYSTEMD" != "1" ] && [ -d /run/systemd/system ] && [ -f "$SRC/bloodguard.service" ]; then
    sed "s#/usr/local/sbin/bloodguard#$INSTALL_DIR/bloodguard#" "$SRC/bloodguard.service" > "$UNIT"
    chmod 644 "$UNIT"
    systemctl daemon-reload || true
    say "installed systemd unit $UNIT"
    if [ "$ENABLE_SERVICE" = "1" ]; then
      systemctl enable --now bloodguard || die "could not enable bloodguard.service"
      say "bloodguard service enabled and started"
    else
      say "start it with: systemctl enable --now bloodguard"
    fi
  fi
fi

say ""
say "bloodguard installed. Next steps:"
if [ "$IS_ROOT" = "1" ]; then
  say "  1. review $CONF"
  say "     (BACKEND=nft needs no firewall setup; for BACKEND=iptables create the chain:"
  say "        iptables -N bloodguard && iptables -I INPUT -j bloodguard"
  say "        ip6tables -N bloodguard && ip6tables -I INPUT -j bloodguard)"
  say "  2. systemctl enable --now bloodguard"
  say "  3. journalctl -u bloodguard -f"
else
  say "  binary is at $INSTALL_DIR/bloodguard — run it as root (it manages the firewall),"
  say "  e.g. sudo $INSTALL_DIR/bloodguard -c /etc/bloodguard.conf"
fi
