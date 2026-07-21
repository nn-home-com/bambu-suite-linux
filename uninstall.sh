#!/usr/bin/env bash
#
# Removes everything install.sh created. Leaves Wine itself installed —
# pass --purge-wine to remove wine-staging and the WineHQ repository too.
#
set -euo pipefail

WINEPREFIX_DIR="${WINEPREFIX_DIR:-$HOME/.wine-bambu-suite}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-$HOME/Downloads/bambu-suite}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
APPS_DIR="$HOME/.local/share/applications"

PURGE_WINE=0
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --purge-wine) PURGE_WINE=1 ;;
    -y|--yes)     ASSUME_YES=1 ;;
    -h|--help)    echo "Usage: ./uninstall.sh [--purge-wine] [--yes]"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  echo "Do not run this with sudo — it would delete root's files, not yours." >&2
  exit 1
fi

echo "This will remove:"
echo "  $WINEPREFIX_DIR              (Wine prefix, ~3 GB)"
echo "  $DOWNLOAD_DIR                (downloaded installer, ~370 MB)"
echo "  $BIN_DIR/bambu-suite         (launcher)"
echo "  desktop entries, menu entries and icons"
[[ "$PURGE_WINE" == "1" ]] && echo "  wine-staging + the WineHQ apt repository"
echo
if [[ "$ASSUME_YES" != "1" ]]; then
  # Read from the terminal, never stdin — a piped invocation would otherwise
  # consume the script itself as the answer. Testing `-r /dev/tty` is not
  # enough: it can pass while opening the device still fails.
  if ! read -r -p "Continue? [y/N] " reply 2>/dev/null < /dev/tty; then
    echo "No terminal to confirm on. Re-run with --yes if you are sure." >&2
    exit 1
  fi
  [[ "$reply" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
fi

# Stop anything still running in the prefix, otherwise files stay locked.
if [[ -d "$WINEPREFIX_DIR" ]] && command -v wineserver >/dev/null; then
  WINEPREFIX="$WINEPREFIX_DIR" wineserver -k 2>/dev/null || true
  sleep 1
fi

rm -rf "$WINEPREFIX_DIR" "$DOWNLOAD_DIR"
rm -f  "$BIN_DIR/bambu-suite"
rm -f  "$APPS_DIR/bambu-suite.desktop"
rm -f  "$APPS_DIR/wine-protocol-bambusuite.desktop"
rm -rf "$APPS_DIR/wine/Programs/Bambu Suite"
rm -f  "$HOME/Desktop/Bambu Suite.desktop"
rm -f  "$HOME/.local/share/icons/hicolor/"*/apps/*BambuSuite*.png
rm -f  "$HOME/.local/share/desktop-directories/wine-Programs-Bambu Suite.directory"
rm -f  "$HOME/.config/menus/applications-merged/wine-Programs-Bambu Suite-Bambu Suite.menu"

update-desktop-database "$APPS_DIR" 2>/dev/null || true
gtk-update-icon-cache -f -t "$HOME/.local/share/icons/hicolor" 2>/dev/null || true

if [[ "$PURGE_WINE" == "1" ]]; then
  sudo apt-get remove -y winehq-staging wine-staging 2>/dev/null || true
  sudo rm -f /etc/apt/sources.list.d/winehq-*.sources /etc/apt/keyrings/winehq-archive.gpg
  # install.sh created these because WineHQ does not ship /usr/bin/wine.
  for b in wine wine64 wineboot winecfg wineserver winepath winedbg wineconsole msiexec regedit notepad; do
    [[ -L "/usr/local/bin/$b" ]] && sudo rm -f "/usr/local/bin/$b"
  done
  sudo apt-get update -qq 2>/dev/null || true
fi

echo "Done."
