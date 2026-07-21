#!/usr/bin/env bash
#
# Bambu Suite launcher.
#
#   bambu-suite [args...]     start normally (Wine logging suppressed)
#   bambu-suite --debug       start with Wine errors on stderr, for bug reports
#
set -euo pipefail

export WINEPREFIX="${WINEPREFIX:-$HOME/.wine-bambu-suite}"
APP="$WINEPREFIX/drive_c/Program Files/Bambu Suite/BambuSuite.exe"

if [[ ! -f "$APP" ]]; then
  echo "Bambu Suite is not installed in $WINEPREFIX" >&2
  echo "Run install.sh from https://github.com/nn-home-com/bambu-suite-linux" >&2
  exit 1
fi

if [[ "${1:-}" == "--debug" ]]; then
  shift
  export WINEDEBUG="${WINEDEBUG:-err+all,fixme-all}"
else
  # Wine is chatty with fixme: noise that is harmless here.
  export WINEDEBUG="${WINEDEBUG:--all}"
fi

exec wine "$APP" "$@"
