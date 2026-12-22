#!/bin/bash
# SPDX-FileCopyrightText: (C) 2026 Deskflow Contributors
# SPDX-License-Identifier: MIT
#
# Builds a signed and notarized macOS DMG against Homebrew Qt:
#   configure -> build -> unit tests -> package (macdeployqt + codesign)
#   -> verify bundle -> sign DMG -> notarize -> staple
#
# Usage: deploy/mac/build-dmg.sh [options]
#   --build-dir DIR   Build directory (default: <repo>/build)
#   --skip-tests      Do not run the unit tests
#   --no-notarize     Sign with Developer ID but do not notarize/staple
#   --no-sign         Ad-hoc sign only (implies --no-notarize)
#   -h, --help        Show this help
#
# Environment:
#   DESKFLOW_CODESIGN_IDENTITY  Codesign identity. Default: the only
#                               "Developer ID Application" identity in the keychain.
#   DESKFLOW_NOTARY_PROFILE     notarytool keychain profile (default: deskflow-notary)
#
# One-time setup:
#   brew install cmake ninja openssl@3 qtbase qttools qtsvg qttranslations
#   xcrun notarytool store-credentials deskflow-notary \
#     --apple-id <Apple ID> --team-id <Team ID>
#
# Note: the DMG bundles Homebrew libraries, so it requires at least the macOS
# version those bottles were built for (usually the build machine's version).

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source_dir="$(cd "$script_dir/../.." && pwd)"
build_dir="$source_dir/build"
run_tests=1
sign=1
notarize=1
notary_profile="${DESKFLOW_NOTARY_PROFILE:-deskflow-notary}"

usage() { sed -n '/^# Usage:/,/^# version those/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }
log() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --build-dir) [ $# -ge 2 ] || die "--build-dir needs a value"; build_dir="$2"; shift ;;
    --skip-tests) run_tests=0 ;;
    --no-notarize) notarize=0 ;;
    --no-sign) sign=0; notarize=0 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

[ "$(uname -s)" = Darwin ] || die "this script only runs on macOS"
mkdir -p "$build_dir"
build_dir="$(cd "$build_dir" && pwd)"
jobs="$(sysctl -n hw.ncpu)"

# --- Prerequisites ---------------------------------------------------------
log "Checking prerequisites"
command -v brew >/dev/null || die "Homebrew is required (https://brew.sh)"
brew_prefix="$(brew --prefix)"
missing=()
for tool in cmake ninja; do
  command -v "$tool" >/dev/null || missing+=("$tool")
done
for formula in openssl@3 qtbase qttools qtsvg qttranslations; do
  [ -d "$brew_prefix/opt/$formula" ] || missing+=("$formula")
done
[ ${#missing[@]} -eq 0 ] || die "missing dependencies, run: brew install ${missing[*]}"

identity="-"
if [ "$sign" = 1 ]; then
  identity="${DESKFLOW_CODESIGN_IDENTITY:-}"
  if [ -z "$identity" ]; then
    ids="$(security find-identity -v -p codesigning |
      sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | sort -u)"
    count="$(printf '%s' "$ids" | grep -c . || true)"
    case "$count" in
      0) die "no 'Developer ID Application' identity in the keychain; use --no-sign or set DESKFLOW_CODESIGN_IDENTITY" ;;
      1) identity="$ids" ;;
      *) die "several Developer ID identities found, set DESKFLOW_CODESIGN_IDENTITY to one of:"$'\n'"$ids" ;;
    esac
  fi
  echo "Signing identity: $identity"
fi

if [ "$notarize" = 1 ]; then
  xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1 ||
    die "notarytool profile '$notary_profile' is not usable; create it with
  xcrun notarytool store-credentials $notary_profile --apple-id <Apple ID> --team-id <Team ID>
or pass --no-notarize"
  echo "Notary profile: $notary_profile"
fi

# --- Configure -------------------------------------------------------------
log "Configuring ($build_dir)"
cache="$build_dir/CMakeCache.txt"
generator_args=()
if [ -f "$cache" ]; then
  # A tree previously built with APPLE_CODESIGN_DEV carries dev entitlements in
  # its binaries; force a relink so they do not leak into the bundle.
  if [ -n "$(sed -n 's/^APPLE_CODESIGN_DEV:[A-Z]*=//p' "$cache")" ]; then
    echo "APPLE_CODESIGN_DEV was set previously, forcing a relink"
    rm -f "$build_dir"/bin/*.app/Contents/MacOS/* "$build_dir/CMakeFiles/codesign-dev.stamp"
  fi
else
  generator_args=(-G Ninja)
fi

# ${arr[@]+...} guards against "unbound variable" for empty arrays in bash 3.2.
cmake -S "$source_dir" -B "$build_dir" ${generator_args[@]+"${generator_args[@]}"} \
  -DCMAKE_BUILD_TYPE=Release \
  -DSKIP_BUILD_TESTS=ON \
  -DCMAKE_OSX_ARCHITECTURES="$(uname -m)" \
  -DOPENSSL_ROOT_DIR="$brew_prefix/opt/openssl@3" \
  -DDEPLOYQT="$script_dir/macdeployqt-homebrew.sh" \
  -DAPPLE_CODESIGN_DEV=

# --- Build & test ----------------------------------------------------------
log "Building"
cmake --build "$build_dir" -j "$jobs"

if [ "$run_tests" = 1 ]; then
  log "Running unit tests"
  # Run serially like CI: SettingsTests and I18NTests share tmp/test/Deskflow.conf
  # and race when run in parallel.
  ctest --test-dir "$build_dir/src/unittests" --output-on-failure ||
    die "unit tests failed. OSXKeyStateTests posts real key events and can fail
depending on the live session; rerun, or pass --skip-tests to package anyway"
fi

# --- Package ---------------------------------------------------------------
log "Packaging"
rm -f "$build_dir"/deskflow-*.dmg
export DESKFLOW_CODESIGN_IDENTITY="$identity"
export DESKFLOW_HOMEBREW_PREFIX="$brew_prefix"
packaged=0
for attempt in 1 2 3; do
  # hdiutil occasionally fails with "resource busy"; retry like CI does.
  if cmake --build "$build_dir" --target package; then
    packaged=1
    break
  fi
  echo "Package attempt $attempt failed, retrying..." >&2
  sleep 2
done
[ "$packaged" = 1 ] || die "packaging failed"

dmgs=("$build_dir"/deskflow-*.dmg)
[ ${#dmgs[@]} -eq 1 ] && [ -f "${dmgs[0]}" ] || die "expected exactly one DMG in $build_dir"
dmg="${dmgs[0]}"

# --- Verify the bundle that went into the DMG --------------------------------
log "Verifying app bundle"
apps=("$build_dir"/_CPack_Packages/Darwin/DragNDrop/*/*.app)
[ -d "${apps[0]}" ] || die "staged app bundle not found"
app="${apps[0]}"
problems=0
while IFS= read -r -d '' f; do
  [[ "$(file -b "$f")" == *Mach-O* ]] || continue
  name="${f#"$app"/}"
  own_id="$(otool -D "$f" | sed -n 2p)"
  while IFS= read -r dep; do
    echo "  external dependency: $name -> $dep"
    problems=1
  done < <(otool -L "$f" | tail -n +2 | awk '{print $1}' |
    grep -vE '^(/System/|/usr/lib/|@executable_path/|@loader_path/|@rpath/)' |
    grep -vxF "$own_id" || true)
  entitlements="$(codesign -d --entitlements - "$f" 2>/dev/null || true)"
  if [[ "$entitlements" =~ get-task-allow|disable-library-validation ]]; then
    echo "  development entitlements: $name"
    problems=1
  fi
done < <(find "$app" -type f \( -perm -u+x -o -name '*.dylib' \) -print0)

if [ -e "$app/Contents/PlugIns/iconengines/libqsvgicon.dylib" ] &&
  [ ! -d "$app/Contents/Frameworks/QtSvg.framework" ]; then
  echo "  QtSvg.framework missing (needed by the SVG icon engine)"
  problems=1
fi
codesign --verify --deep --strict "$app" || problems=1
[ "$problems" = 0 ] || die "app bundle verification failed"
echo "Bundle OK"

# --- Sign, notarize, staple ------------------------------------------------
if [ "$sign" = 1 ]; then
  log "Signing DMG"
  codesign --force --timestamp -s "$identity" "$dmg"
fi

if [ "$notarize" = 1 ]; then
  log "Notarizing (this usually takes a few minutes)"
  result="$(xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" \
    --wait --timeout 30m --output-format json)" || true
  submission_id="$(plutil -extract id raw -o - - <<<"$result" 2>/dev/null || true)"
  status="$(plutil -extract status raw -o - - <<<"$result" 2>/dev/null || true)"
  echo "Submission: ${submission_id:-unknown}, status: ${status:-unknown}"
  if [ "$status" != Accepted ]; then
    [ -z "$submission_id" ] && echo "$result" >&2
    [ -n "$submission_id" ] &&
      xcrun notarytool log "$submission_id" --keychain-profile "$notary_profile" >&2 || true
    die "notarization failed"
  fi

  log "Stapling"
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl -a -t open --context context:primary-signature -v "$dmg"
fi

log "Done"
echo "DMG:     $dmg"
echo "SHA-256: $(shasum -a 256 "$dmg" | awk '{print $1}')"
if [ "$notarize" = 0 ]; then
  echo "Note: not notarized; Gatekeeper will block it on other Macs once downloaded."
fi
