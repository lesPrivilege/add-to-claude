#!/bin/bash
# Build and optionally install a self-contained macOS app.
set -euo pipefail
[[ "$(uname -s)" == "Darwin" ]] || { echo 'macOS is required.' >&2; exit 1; }
[[ $# -eq 0 || ( $# -eq 1 && "$1" == "--no-install" ) ]] || {
  echo "Usage: bash scripts/install-local.sh [--no-install]" >&2
  exit 1
}

project_root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$project_root/dist"
work="$(mktemp -d "$project_root/dist/local.XXXXXX")"
built="$work/Add to Claude.app"
bash "$project_root/scripts/build-macos.sh" "$built"
if [[ "${1:-}" == "--no-install" ]]; then
  exit 0
fi

target="/Applications/Add to Claude.app"
if pgrep -x add-to-claude >/dev/null; then
  echo "Quit Add to Claude before installing. The verified build is at $built." >&2
  exit 1
fi

# Stage on the destination volume. Keep any previous installation beside the staged
# app so rollback does not depend on another copy, even if the destination is full.
stage="$(mktemp -d "/Applications/.add-to-claude-install.XXXXXX")"
staged="$stage/New.app"
backup="$stage/Previous.app"
ditto "$built" "$staged"
codesign --verify --deep --strict "$staged"

if [[ -e "$target" || -L "$target" ]]; then
  mv "$target" "$backup"
fi
if ! mv -h "$staged" "$target"; then
  if [[ -e "$backup" || -L "$backup" ]]; then mv -h "$backup" "$target"; fi
  echo "Installation failed. Staging is at $stage." >&2
  exit 1
fi
if [[ -e "$backup" || -L "$backup" ]]; then
  echo "Previous installation kept at $backup."
else
  rmdir "$stage"
fi
echo "Installed $target."
open -a "$target"
