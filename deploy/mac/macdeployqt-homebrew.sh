#!/bin/bash
# SPDX-FileCopyrightText: (C) 2026 Deskflow Contributors
# SPDX-License-Identifier: MIT
#
# Wrapper around Homebrew's macdeployqt. build-dmg.sh passes it to CMake as
# -DDEPLOYQT=..., so deploy/mac/deploy.cmake calls it in place of macdeployqt.
#
# It works around three issues when bundling against Homebrew Qt:
#
# 1. Homebrew splits Qt into per-module prefixes. The qsvgicon plugin (qtsvg)
#    links @rpath/QtSvg.framework and carries the rpath
#    @loader_path/../../../../lib, which, once copied into
#    <dir>/Deskflow.app/Contents/PlugIns/iconengines, resolves to <dir>/lib.
#    macdeployqt only consults rpaths, so <dir>/lib is pointed at the Homebrew
#    lib dir for the duration of the deployment. Without this, QtSvg is not
#    bundled and SVG icons fail to load.
# 2. Homebrew Qt frameworks use absolute install names, so deskflow-core (the
#    second executable in the bundle) must be fixed up explicitly, otherwise it
#    keeps loading Qt from the Homebrew prefix.
# 3. If DESKFLOW_CODESIGN_IDENTITY is set, it replaces the -codesign= argument.
#    This lets the bundle be signed for distribution without configuring
#    APPLE_CODESIGN_DEV, which signs the build tree with entitlements-dev.plist
#    (get-task-allow, disable-library-validation); macdeployqt preserves those
#    entitlements, which breaks notarization.
#
# Environment:
#   DESKFLOW_CODESIGN_IDENTITY  identity to sign with ("-" for ad-hoc)
#   DESKFLOW_HOMEBREW_PREFIX    Homebrew prefix (default: `brew --prefix`)

set -u

if [ $# -lt 1 ]; then
  echo "usage: $0 <app bundle> [macdeployqt options...]" >&2
  exit 2
fi

prefix="${DESKFLOW_HOMEBREW_PREFIX:-$(brew --prefix 2>/dev/null || echo /opt/homebrew)}"
app="$1"

args=()
for a in "$@"; do
  case "$a" in
    -codesign=*)
      if [ -n "${DESKFLOW_CODESIGN_IDENTITY:-}" ]; then
        a="-codesign=$DESKFLOW_CODESIGN_IDENTITY"
      fi
      ;;
  esac
  args+=("$a")
done

if [ -x "$app/Contents/MacOS/deskflow-core" ]; then
  args+=("-executable=$app/Contents/MacOS/deskflow-core")
fi

lib_link="$(dirname "$app")/lib"
created=0
if [ ! -e "$lib_link" ]; then
  ln -s "$prefix/lib" "$lib_link"
  created=1
fi

status=0
"$prefix/bin/macdeployqt" "${args[@]}" || status=$?

if [ "$created" = 1 ]; then
  rm -f "$lib_link"
fi
exit $status
