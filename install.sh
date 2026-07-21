#!/usr/bin/env bash
#
# Bambu Suite on Linux — automated installer
#
# Installs Bambu Lab's Bambu Suite (Windows build) into an isolated Wine prefix
# on Debian/Ubuntu. See README.md for what each step does and why.
#
# Usage:
#   ./install.sh                 # full install
#   ./install.sh --version-only  # just print the current upstream version and exit
#
set -euo pipefail

WINEPREFIX_DIR="${WINEPREFIX_DIR:-$HOME/.wine-bambu-suite}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-$HOME/Downloads/bambu-suite}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
APPS_DIR="${APPS_DIR:-$HOME/.local/share/applications}"

DOWNLOAD_PAGE="https://bambulab.com/en/download/suite"
# Fallback if scraping the download page fails (verified 2026-07-21).
FALLBACK_URL="https://public-cdn.bblmw.com/general_pkg/prod/setup/20260601_205006_680/BambuSuite_Public_Win_01.03.00.00.exe"

# Wine runtime components. Versions are read from the installed Wine at runtime,
# these are only the defaults used when detection fails.
MONO_VERSION_DEFAULT="11.2.0"
GECKO_VERSION_DEFAULT="2.47.4"

RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BLUE=$'\e[34m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
step() { printf '\n%s==> %s%s\n' "$BOLD$BLUE" "$*" "$RESET"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%s !  %s%s\n' "$YELLOW" "$*" "$RESET"; }
die()  { printf '%s !! %s%s\n' "$RED" "$*" "$RESET" >&2; exit 1; }
ok()   { printf '%s ✓  %s%s\n' "$GREEN" "$*" "$RESET"; }

# ---------------------------------------------------------------- upstream URL

resolve_installer_url() {
  local url
  url=$(curl -fsSL -A 'Mozilla/5.0 (X11; Linux x86_64)' "$DOWNLOAD_PAGE" 2>/dev/null \
        | grep -oE 'https://[^"]*BambuSuite[^"]*\.exe' | sort -u | head -1) || true
  if [[ -z "$url" ]]; then
    warn "Could not read the download page, falling back to the pinned URL."
    url="$FALLBACK_URL"
  fi
  printf '%s' "$url"
}

if [[ "${1:-}" == "--version-only" ]]; then
  u=$(resolve_installer_url)
  printf 'Installer: %s\n' "$u"
  printf 'Version:   %s\n' "$(basename "$u" | grep -oE '[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}')"
  exit 0
fi

# ------------------------------------------------------------------ preflight

step "Preflight checks"
[[ "$(uname -m)" == "x86_64" ]] || die "Bambu Suite is 64-bit x86 only; this machine is $(uname -m)."
command -v apt-get >/dev/null || die "This script targets Debian/Ubuntu (apt-get not found)."
command -v curl    >/dev/null || die "curl is required. Install it with: sudo apt install curl"
command -v sudo    >/dev/null || die "sudo is required to install Wine."

# Don't use `sudo -v` here: it insists on a TTY even when the user has NOPASSWD,
# which breaks unattended runs. Just report what to expect and let the first real
# sudo call do the asking.
if sudo -n true 2>/dev/null; then
  info "sudo:    passwordless"
else
  info "sudo:    will prompt for your password"
fi

# shellcheck disable=SC1091
. /etc/os-release
CODENAME="${VERSION_CODENAME:-}"
[[ -n "$CODENAME" ]] || die "Could not determine the distro codename from /etc/os-release."
info "Distro:  $PRETTY_NAME (codename: $CODENAME)"
ok "Preflight passed"

# ------------------------------------------------------------------ WineHQ repo

step "Setting up the WineHQ repository"
if ! curl -fsI "https://dl.winehq.org/wine-builds/ubuntu/dists/$CODENAME/" >/dev/null 2>&1; then
  warn "WineHQ has no repo for '$CODENAME' yet — falling back to your distro's wine."
  warn "Wine 10.x or older is known to crash Bambu Suite on startup (see README)."
  SKIP_WINEHQ=1
else
  SKIP_WINEHQ=0
fi

if [[ "$SKIP_WINEHQ" == "0" ]]; then
  sudo dpkg --add-architecture i386
  sudo mkdir -pm755 /etc/apt/keyrings

  # NOTE: Ubuntu 26.04's apt rejects ASCII-armored keys named *.key ("unsupported
  # filetype"). We dearmor to a binary .gpg keyring and rewrite Signed-By to match.
  tmpkey=$(mktemp)
  curl -fsSL -o "$tmpkey" https://dl.winehq.org/wine-builds/winehq.key
  sudo gpg --batch --yes --dearmor -o /etc/apt/keyrings/winehq-archive.gpg "$tmpkey"
  rm -f "$tmpkey"
  sudo rm -f /etc/apt/keyrings/winehq-archive.key

  sudo curl -fsSL -o "/etc/apt/sources.list.d/winehq-$CODENAME.sources" \
    "https://dl.winehq.org/wine-builds/ubuntu/dists/$CODENAME/winehq-$CODENAME.sources"
  sudo sed -i 's#^Signed-By:.*#Signed-By: /etc/apt/keyrings/winehq-archive.gpg#' \
    "/etc/apt/sources.list.d/winehq-$CODENAME.sources"

  sudo apt-get update -qq
  ok "WineHQ repository ready"
fi

# --------------------------------------------------------------------- packages

step "Installing Wine and helpers"
export DEBIAN_FRONTEND=noninteractive
if [[ "$SKIP_WINEHQ" == "0" ]]; then
  # Replaces the distro 'wine' metapackage; WineHQ installs to /opt/wine-staging.
  sudo apt-get install -y --install-recommends winehq-staging winetricks cabextract
else
  sudo apt-get install -y --install-recommends wine winetricks cabextract
fi

# WineHQ installs into /opt/wine-staging and removes Ubuntu's /usr/bin/wine, so
# nothing outside this script would find `wine` any more. Restore it.
if [[ -x /opt/wine-staging/bin/wine ]]; then
  for b in wine wine64 wineboot winecfg wineserver winepath winedbg wineconsole msiexec regedit notepad; do
    [[ -e "/opt/wine-staging/bin/$b" ]] && sudo ln -sf "/opt/wine-staging/bin/$b" "/usr/local/bin/$b"
  done
  hash -r
fi
command -v wine >/dev/null || die "wine is still not on PATH after installation."
ok "$(wine --version)"

# ------------------------------------------------------- mono / gecko pre-seed

step "Pre-seeding Wine Mono and Gecko"
# wineboot pops up a blocking GUI dialog if these are missing. Dropping the
# matching MSIs into ~/.cache/wine makes it install them silently instead.
APPWIZ=$(find /opt/wine-staging/lib/wine /usr/lib/*/wine -name appwiz.cpl 2>/dev/null | head -1 || true)
MONO_VERSION="$MONO_VERSION_DEFAULT"; GECKO_VERSION="$GECKO_VERSION_DEFAULT"
if [[ -n "$APPWIZ" ]]; then
  m=$(strings -el "$APPWIZ" 2>/dev/null | grep -oE 'wine-mono-[0-9.]+' | head -1 | sed 's/wine-mono-//;s/\.$//') || true
  g=$(strings -el "$APPWIZ" 2>/dev/null | grep -oE 'wine-gecko-[0-9.]+' | head -1 | sed 's/wine-gecko-//;s/\.$//') || true
  [[ -n "${m:-}" ]] && MONO_VERSION="$m"
  [[ -n "${g:-}" ]] && GECKO_VERSION="$g"
fi
info "Mono $MONO_VERSION, Gecko $GECKO_VERSION"

mkdir -p "$HOME/.cache/wine"
for f in "wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86.msi" \
         "wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86_64.msi" \
         "wine-mono/$MONO_VERSION/wine-mono-$MONO_VERSION-x86.msi"; do
  n=$(basename "$f")
  if [[ ! -s "$HOME/.cache/wine/$n" ]]; then
    info "downloading $n"
    curl -fsSL -o "$HOME/.cache/wine/$n" "https://dl.winehq.org/wine/$f" \
      || warn "could not fetch $n — wineboot may show a dialog"
  fi
done
ok "Runtime components cached"

# ----------------------------------------------------------------- wine prefix

step "Creating the Wine prefix at $WINEPREFIX_DIR"
export WINEPREFIX="$WINEPREFIX_DIR"
export WINEARCH=win64
export WINEDEBUG=-all

if [[ -d "$WINEPREFIX" ]]; then
  warn "Prefix already exists — reusing it. Run ./uninstall.sh first for a clean slate."
else
  wineboot --init
  wineserver -w
fi
ok "Prefix ready"

step "Configuring the prefix (Windows 10, VC++ runtime, fonts, DXVK)"
# win10      — Bambu Suite refuses to start on the default Windows 8.1 profile
# vcrun2022  — MSVC runtime; the bundled one does not cover every DLL
# corefonts  — without these the UI falls back to substitutes and clips labels
# dxvk       — Qt 6 Quick renders through Direct3D 11; DXVK (D3D11→Vulkan) is
#              markedly more stable than wined3d's OpenGL path
winetricks -q win10
winetricks -q vcrun2022 corefonts
winetricks -q dxvk
wineserver -w
ok "Prefix configured"

# ------------------------------------------------------------------- installer

step "Downloading the Bambu Suite installer"
mkdir -p "$DOWNLOAD_DIR"
URL=$(resolve_installer_url)
EXE="$DOWNLOAD_DIR/$(basename "$URL")"
VERSION=$(basename "$URL" | grep -oE '[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}' || echo "unknown")
info "Version $VERSION"
if [[ -s "$EXE" ]]; then
  info "already downloaded: $EXE"
else
  curl -fL --progress-bar -o "$EXE" "$URL"
fi
ok "Installer at $EXE"

step "Running the installer (silent, this takes a few minutes)"
# Inno Setup — /VERYSILENT, not NSIS's /S.
( cd "$DOWNLOAD_DIR" && wine "$EXE" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART ) || true
wineserver -w

APP_EXE="$WINEPREFIX/drive_c/Program Files/Bambu Suite/BambuSuite.exe"
[[ -f "$APP_EXE" ]] || die "Installation failed — $APP_EXE not found."
ok "Bambu Suite $VERSION installed"

# --------------------------------------------------------- launcher + desktop

step "Installing the launcher and desktop entry"
mkdir -p "$BIN_DIR" "$APPS_DIR"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
install -m755 "$SCRIPT_DIR/bambu-suite.sh" "$BIN_DIR/bambu-suite"

sed "s|@BIN@|$BIN_DIR/bambu-suite|g" "$SCRIPT_DIR/bambu-suite.desktop" \
  > "$APPS_DIR/bambu-suite.desktop"
update-desktop-database "$APPS_DIR" 2>/dev/null || true
ok "Launcher at $BIN_DIR/bambu-suite"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) warn "$BIN_DIR is not on your PATH — add it to use the 'bambu-suite' command." ;;
esac

printf '\n%sDone.%s Start it from your application menu, or run:\n\n    bambu-suite\n\n' "$BOLD$GREEN" "$RESET"
