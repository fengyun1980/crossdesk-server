#!/bin/bash
# Build fnOS .fpk packages for CrossDesk Server.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$ROOT/../.." && pwd)"
CACHE="$ROOT/.cache"
BUILD="$ROOT/build"
OUT="$ROOT/dist"

VERSION="$(sed -n 's/^version=//p' "$ROOT/manifest" | head -1)"
ARCH="x86"
NOSIGN=1
KEY=""
CERT=""
SERVER_AMD64=""
SERVER_ARM64=""

usage() {
  cat <<'EOF'
Usage: scripts/build-fpk.sh [options]

  --arch x86|arm64|all   Target architecture (default: x86)
  --version VER          Package version (default: manifest version)
  --server-amd64 PATH    Use a local crossdesk_server binary for amd64
  --server-arm64 PATH    Use a local crossdesk_server binary for arm64
  --key PATH             Signing private key
  --cert PATH            Signing certificate
  --signed               Sign the package instead of building --nosign
  --out DIR              Output directory (default: packaging/fnos/dist)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --server-amd64) SERVER_AMD64="$2"; shift 2 ;;
    --server-arm64) SERVER_ARM64="$2"; shift 2 ;;
    --key) KEY="$2"; NOSIGN=0; shift 2 ;;
    --cert) CERT="$2"; NOSIGN=0; shift 2 ;;
    --signed) NOSIGN=0; shift ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

case "$ARCH" in
  x86|arm64|all) ;;
  *) echo "--arch must be x86, arm64 or all" >&2; exit 1 ;;
esac
case "$VERSION" in
  *[!0-9A-Za-z._-]*) echo "invalid version: $VERSION" >&2; exit 1 ;;
esac

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "missing dependency: $1" >&2; exit 1; }
}
need curl
need python3
need awk
need sha256sum

mkdir -p "$CACHE/server" "$CACHE/coturn" "$BUILD" "$OUT"

if [ ! -f "$ROOT/ICON.PNG" ] || [ ! -f "$ROOT/ICON_256.PNG" ]; then
  python3 "$ROOT/scripts/make-icons.py"
fi

fetch_server() {
  local arch="$1" dest="$CACHE/server/crossdesk_server-linux-$arch"
  if [ ! -x "$dest" ]; then
    echo "==> downloading crossdesk_server ($arch) v$VERSION" >&2
    curl -fL --retry 3 --connect-timeout 15 \
      -o "$dest" \
      "https://github.com/kunkundi/crossdesk-server/releases/download/v$VERSION/crossdesk_server-linux-$arch"
    chmod +x "$dest"
  fi
  echo "$dest"
}

ensure_coturn() {
  local arch="$1" dest="$CACHE/coturn/$arch"
  if [ ! -x "$dest/bin/turnserver" ]; then
    echo "==> bundling coturn ($arch)"
    python3 "$ROOT/scripts/fetch-coturn.py" --arch "$arch" --dest "$dest"
  fi
}

fnpack_bin() {
  if command -v fnpack >/dev/null 2>&1; then
    command -v fnpack
    return
  fi
  local dest="$CACHE/fnpack"
  if [ ! -x "$dest" ]; then
    local url
    case "$(uname -m)" in
      x86_64) url="https://static2.fnnas.com/fnpack/fnpack-1.3.4-linux-amd64" ;;
      aarch64|arm64) url="https://static2.fnnas.com/fnpack/fnpack-1.3.4-linux-arm" ;;
      *) echo "unsupported build host: $(uname -m)" >&2; exit 1 ;;
    esac
    echo "==> downloading fnpack" >&2
    curl -fL --retry 3 -o "$dest" "$url"
    chmod +x "$dest"
  fi
  echo "$dest"
}

stage() {
  local arch="$1"
  local platform server_src stage
  case "$arch" in
    amd64) platform="x86" ;;
    arm64) platform="arm" ;;
  esac

  case "$arch" in
    amd64) server_src="${SERVER_AMD64:-}" ;;
    arm64) server_src="${SERVER_ARM64:-}" ;;
  esac
  [ -n "$server_src" ] || server_src="$(fetch_server "$arch")"
  [ -x "$server_src" ] || { echo "server binary not executable: $server_src" >&2; exit 1; }
  ensure_coturn "$arch"

  stage="$BUILD/crossdesk-$arch"
  rm -rf "$stage"
  mkdir -p "$stage"
  cp -a "$ROOT/manifest" "$ROOT/config" "$ROOT/cmd" "$ROOT/wizard" "$ROOT/app" "$ROOT/ICON.PNG" "$ROOT/ICON_256.PNG" "$stage/"
  rm -rf "$stage/app/server" "$stage/app/turn" "$stage/app/certs"
  mkdir -p "$stage/app/server" "$stage/app/turn"

  install -m 0755 "$server_src" "$stage/app/server/crossdesk_server"
  cp -a "$REPO/src/admin/web" "$stage/app/server/admin"
  mkdir -p "$stage/app/certs"
  install -m 0755 "$ROOT/assets/generate_certs.sh" "$stage/app/certs/generate_certs.sh"
  install -m 0755 "$ROOT/assets/renew_server_cert.sh" "$stage/app/certs/renew_server_cert.sh"
  cp -a "$CACHE/coturn/$arch/bin" "$CACHE/coturn/$arch/lib" "$stage/app/turn/"

  awk -v v="$VERSION" -v p="$platform" '
    /^version=/ { print "version=" v; next }
    /^platform=/ { print "platform=" p; next }
    { print }
  ' "$ROOT/manifest" > "$stage/manifest"

  chmod 0755 "$stage/cmd/"*

  python3 - "$stage" <<'PY'
import json, os, sys
stage = sys.argv[1]
for rel in ("config/privilege", "config/resource", "app/ui/config", "wizard/install", "wizard/config"):
    with open(os.path.join(stage, rel), encoding="utf-8") as fh:
        json.load(fh)
required = ["manifest", "ICON.PNG", "ICON_256.PNG", "app", "cmd", "wizard",
            "cmd/main", "cmd/install_callback", "app/ui/config",
            "app/server/crossdesk_server", "app/server/admin/index.html",
            "app/certs/generate_certs.sh", "app/certs/renew_server_cert.sh", "app/turn/bin/turnserver"]
missing = [p for p in required if not os.path.exists(os.path.join(stage, p))]
if missing:
    raise SystemExit("missing files: " + ", ".join(missing))
PY

  local fnpack args
  fnpack="$(fnpack_bin)"
  args=(build)
  if [ "$NOSIGN" = "1" ]; then
    args+=(--nosign)
  else
    args+=(--key "$KEY" --cert "$CERT")
  fi
  echo "==> fnpack ${args[*]} ($arch)"
  ( cd "$stage" && "$fnpack" "${args[@]}" )

  local produced
  produced="$(find "$stage" -maxdepth 2 -type f -name '*.fpk' | head -1)"
  [ -n "$produced" ] || { echo "fnpack did not produce a .fpk" >&2; exit 1; }

  local target="$OUT/crossdesk_${VERSION}_${arch}.fpk"
  cp -f "$produced" "$target"
  echo "==> $target"
  sha256sum "$target"
}

targets=()
case "$ARCH" in
  x86) targets=(amd64) ;;
  arm64) targets=(arm64) ;;
  all) targets=(amd64 arm64) ;;
esac

for target in "${targets[@]}"; do
  stage "$target"
done
