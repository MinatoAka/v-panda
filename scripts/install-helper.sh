#!/bin/sh
# Install the prebuilt vpanda-helper binary for this machine.
#
# Usage:
#   scripts/install-helper.sh                # latest release, linux only
#   VPANDA_HELPER_VERSION=v0.7.1 scripts/install-helper.sh
#   VPANDA_HELPER_DIR=/some/dir scripts/install-helper.sh
#
# The helper is the stdio JSON bridge for non-V consumers (agent
# tools). V library users do not need it. The binary is verified
# against the release .sha256 sidecar when sha256sum is available.
set -eu

case "$(uname -m)" in
  x86_64|amd64) ASSET="vpanda-helper-linux-x86_64" ;;
  aarch64|arm64) ASSET="vpanda-helper-linux-aarch64" ;;
  *) echo "unsupported architecture: $(uname -m) (prebuilt helper is linux x86_64/aarch64 only; build from source with: v -o vpanda-helper helper)" >&2; exit 1 ;;
esac

VERSION="${VPANDA_HELPER_VERSION:-latest}"
if [ "$VERSION" = "latest" ]; then
  BASE="https://github.com/MinatoAka/v-panda/releases/latest/download"
else
  BASE="https://github.com/MinatoAka/v-panda/releases/download/${VERSION}"
fi

DEST_DIR="${VPANDA_HELPER_DIR:-$HOME/.local/bin}"
mkdir -p "$DEST_DIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "downloading $ASSET ($VERSION)..."
curl -fL -o "$TMP/$ASSET" "$BASE/$ASSET"

if command -v sha256sum >/dev/null 2>&1; then
  if curl -fsL -o "$TMP/$ASSET.sha256" "$BASE/$ASSET.sha256"; then
    (cd "$TMP" && sha256sum -c "$ASSET.sha256")
    echo "checksum OK"
  else
    echo "warning: no .sha256 sidecar found for $ASSET; skipping verification" >&2
  fi
else
  echo "warning: sha256sum not found; skipping checksum verification" >&2
fi

chmod +x "$TMP/$ASSET"
install -m 0755 "$TMP/$ASSET" "$DEST_DIR/vpanda-helper"
echo "installed: $DEST_DIR/vpanda-helper"
case ":$PATH:" in
  *":$DEST_DIR:"*) ;;
  *) echo "note: $DEST_DIR is not on PATH; add it or reference the binary by full path" ;;
esac
