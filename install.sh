#!/usr/bin/env bash
# installer/install.sh — Single-clone bootstrap for Agentix-Library.
#
# Bootstrap shape (Track "Bootstrap — single clone, single cache, no race"):
#   1. Clone the registry repo to a single cache dir.
#   2. Copy the ax binary from that cache onto PATH.
#   3. Run `ax sync` against the already-populated cache.
#
# The cache dir is the same path ax sync uses, so there is no double-state
# risk: the binary is installed FROM the cache it will then operate ON.
#
# Default-source deploy-key flow (private repo):
#   1st run  -> generate ~/.ssh/agentix_library_ed25519, print public key +
#               GH deploy-key URL, exit 0. User uploads (read-only is fine).
#   2nd run  -> write ~/.ssh/config Host alias 'agentix-library.github.com'
#               (idempotent, marker-fenced), clone via SSH, install ax, sync.
#   Local-path or custom-URL --source skips the deploy-key dance entirely.
#
# Sources:
#   --source <url-or-path>    Override the default SSH URL or use a local path.
#   AX_SOURCE env             Same effect.
#   default                   git@agentix-library.github.com:FocusriteGroup/Agentix-Library.git
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/MA-Ambrose/agentix-bootstrap/main/install.sh | sh
#   sh install.sh [--source <url-or-path>] [--prefix <bin-dir>] [--no-sync]

set -eu

# ---------- args ----------
DEFAULT_SOURCE="git@agentix-library.github.com:FocusriteGroup/Agentix-Library.git"
SOURCE="${AX_SOURCE:-$DEFAULT_SOURCE}"
SOURCE_EXPLICIT=0
[ -n "${AX_SOURCE:-}" ] && SOURCE_EXPLICIT=1
PREFIX="$HOME/.local/bin"
RUN_SYNC=1

# Deploy-key wiring (engaged only when SOURCE == DEFAULT_SOURCE).
SSH_KEY="$HOME/.ssh/agentix_library_ed25519"
SSH_CONFIG="$HOME/.ssh/config"
SSH_ALIAS_HOST="agentix-library.github.com"
SSH_MARKER_BEGIN="# >>> agentix-library deploy key (managed by install.sh) >>>"
SSH_MARKER_END="# <<< agentix-library deploy key <<<"
REPO_KEYS_URL="https://github.com/FocusriteGroup/Agentix-Library/settings/keys/new"

while [ $# -gt 0 ]; do
  case "$1" in
    --source)  SOURCE="$2"; SOURCE_EXPLICIT=1; shift 2 ;;
    --source=*) SOURCE="${1#--source=}"; SOURCE_EXPLICIT=1; shift ;;
    --prefix)  PREFIX="$2"; shift 2 ;;
    --prefix=*) PREFIX="${1#--prefix=}"; shift ;;
    --no-sync) RUN_SYNC=0; shift ;;
    -h|--help)
      sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *)
      echo "install: unknown flag: $1" >&2
      exit 2 ;;
  esac
done

# ---------- deploy-key setup (default-source path only) ----------
# Engages only when SOURCE matches the canonical default SSH URL. Local paths,
# explicit HTTPS overrides, and alternate SSH endpoints all bypass — the caller
# is asserting they've already arranged their own credentials.
#
# Not an "ax" command and not a PATH/shell-rc edit — only ~/.ssh/{config,key} —
# so Track Hard Rule 8 (no shell profile / PATH mutation) holds.
if [ "$SOURCE" = "$DEFAULT_SOURCE" ]; then
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"

  if [ ! -f "$SSH_KEY" ]; then
    host_short="$(hostname -s 2>/dev/null || hostname)"
    echo "install: no deploy key found at $SSH_KEY"
    echo "install: generating per-machine ed25519 keypair…"
    ssh-keygen -t ed25519 -f "$SSH_KEY" -N "" -C "agentix-library@${host_short}" -q
    chmod 600 "$SSH_KEY"
    echo ""
    echo "install: deploy key generated. Upload the PUBLIC key below to GitHub:"
    echo ""
    echo "    $REPO_KEYS_URL"
    echo ""
    echo "    Title:               any identifier (suggest: ${host_short})"
    echo "    Allow write access:  LEAVE UNCHECKED (read-only is sufficient)"
    echo ""
    echo "------ public key (paste into the GH form) ------"
    cat "$SSH_KEY.pub"
    echo "--------------------------------------------------"
    echo ""
    echo "install: after uploading, re-run this installer."
    exit 0
  fi

  # Key exists — ensure ssh config host alias is wired (idempotent via marker).
  if ! grep -qF "$SSH_MARKER_BEGIN" "$SSH_CONFIG" 2>/dev/null; then
    echo "install: adding host alias '$SSH_ALIAS_HOST' to $SSH_CONFIG"
    touch "$SSH_CONFIG"
    chmod 600 "$SSH_CONFIG"
    {
      printf '\n%s\n' "$SSH_MARKER_BEGIN"
      printf 'Host %s\n' "$SSH_ALIAS_HOST"
      printf '  HostName github.com\n'
      printf '  User git\n'
      printf '  IdentityFile %s\n' "$SSH_KEY"
      printf '  IdentitiesOnly yes\n'
      printf '%s\n' "$SSH_MARKER_END"
    } >> "$SSH_CONFIG"
  fi
fi

# ---------- platform detect (one site, matches internal/platform) ----------
goos="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$goos" in
  darwin)  goos="darwin" ;;
  *)       echo "install: unsupported OS: $goos (Mac+Win only)" >&2; exit 1 ;;
esac

case "$(uname -m)" in
  arm64|aarch64) goarch="arm64" ;;
  x86_64|amd64)  goarch="amd64" ;;
  *) echo "install: unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac

PLAT="$goos-$goarch"

# darwin-amd64 is added on demand only (Track rule). For now Intel Mac users
# get a clear error pointing at the structural choice, not a confusing 404.
if [ "$PLAT" = "darwin-amd64" ]; then
  echo "install: darwin-amd64 (Intel Mac) is not currently published." >&2
  echo "install: open an issue if you need this — we will publish on demand." >&2
  exit 1
fi

# ---------- cache (same path ax sync uses; no double state) ----------
CACHE_ROOT="$HOME/.cache/ax"
CACHE_DIR="$CACHE_ROOT/Agentix-Library"

mkdir -p "$CACHE_ROOT"

# Local path source: skip clone, point cache at the existing tree.
if [ -d "$SOURCE" ]; then
  echo "install: using local source: $SOURCE"
  CACHE_DIR="$SOURCE"
else
  if [ -d "$CACHE_DIR/.git" ]; then
    echo "install: updating cache: $CACHE_DIR"
    git -C "$CACHE_DIR" fetch --depth 1 origin >/dev/null
    git -C "$CACHE_DIR" reset --hard origin/HEAD >/dev/null
  else
    echo "install: cloning $SOURCE → $CACHE_DIR"
    rm -rf "$CACHE_DIR"
    git clone --depth 1 "$SOURCE" "$CACHE_DIR" >/dev/null
  fi
fi

# ---------- install binary ----------
SRC_BIN="$CACHE_DIR/installer/ax-binaries/$PLAT/ax"
if [ ! -f "$SRC_BIN" ]; then
  echo "install: binary not found for $PLAT at $SRC_BIN" >&2
  echo "install: cache may be stale or unbuilt — re-run with --source pointing at a fresh checkout" >&2
  exit 1
fi

mkdir -p "$PREFIX"
install -m 755 "$SRC_BIN" "$PREFIX/ax"
echo "install: ax → $PREFIX/ax"

# ---------- persist source for future ax invocations ----------
# Only when the user specified a non-default source; otherwise the in-binary
# defaultSourceURL matches and no config write is needed. Self-hosted-runner
# consumers and explicit-URL overrides land here so `ax sync` works without
# threading --source on every call.
if [ "$SOURCE_EXPLICIT" -eq 1 ]; then
  mkdir -p "$HOME/.agentix"
  printf 'source: %s\n' "$SOURCE" > "$HOME/.agentix/config.yaml"
  echo "install: persisted source → $HOME/.agentix/config.yaml"
fi

# PATH check — non-mutating per Track hard rule 8 (no shell profile edits).
case ":$PATH:" in
  *":$PREFIX:"*) : ;;
  *)
    echo ""
    echo "install: $PREFIX is not on your PATH."
    echo "install: add this line to your shell rc (~/.zshrc, ~/.bashrc, …):"
    echo ""
    echo "    export PATH=\"$PREFIX:\$PATH\""
    echo ""
    ;;
esac

# ---------- first sync ----------
if [ "$RUN_SYNC" -eq 1 ]; then
  echo "install: running first sync"
  "$PREFIX/ax" sync || {
    echo "install: ax sync failed; run 'ax sync' manually once configured" >&2
    exit 1
  }
fi

echo "install: done"
