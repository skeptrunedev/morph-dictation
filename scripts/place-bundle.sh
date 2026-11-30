#!/bin/bash
# Internal install step. Moves the staged bundle and removes known stale copies.
set -euo pipefail
if [ "$#" -lt 2 ]; then echo 'Usage: place-bundle.sh staged.app installed.app [stale.app ...]' >&2; exit 1; fi
staged="$1"
destination="$2"
shift 2
for candidate in "$staged" "$destination" "$@"; do
  case "$candidate" in /*.app) ;; *) echo 'Bundle paths must be absolute .app paths.' >&2; exit 1 ;; esac
  if [ -L "$candidate" ]; then echo "Refusing a symlinked bundle: $candidate" >&2; exit 1; fi
  if [ -e "$candidate" ]; then
    identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$candidate/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$identifier" != com.morph.dictation ]; then
      echo "A different or invalid app was not changed: $candidate" >&2; exit 1
    fi
  fi
done
if [ ! -d "$staged" ] || [ "$staged" = "$destination" ]; then echo 'A separate staged bundle is required.' >&2; exit 1; fi
for stale in "$@"; do
  if [ "$stale" = "$staged" ] || [ "$stale" = "$destination" ]; then echo 'A stale path overlaps the install source or destination.' >&2; exit 1; fi
done

# The caller stages beside Applications, so these are same-volume renames.
# Keep the old installation only until replacement succeeds; restore on failure.
backup="$(dirname "$staged")/previous-install.bundle"
if [ -e "$backup" ]; then echo 'Unexpected backup in the staging directory.' >&2; exit 1; fi
restore_on_failure() {
  result=$?
  if [ "$result" -ne 0 ] && [ -e "$backup" ] && [ ! -e "$destination" ]; then
    mv "$backup" "$destination"
  fi
  exit "$result"
}
trap restore_on_failure EXIT
if [ -e "$destination" ]; then mv "$destination" "$backup"; fi
mv "$staged" "$destination"
rm -rf "$backup"
for stale in "$@"; do
  # Only the explicitly supplied, identity-checked old build outputs are removed.
  if [ -e "$stale" ]; then rm -rf "$stale"; fi
done
