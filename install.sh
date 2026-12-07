#!/usr/bin/env bash
#
# Bambu Suite on Linux — installer
# https://github.com/nn-home-com/bambu-suite-linux
#
# Installs Bambu Lab's Bambu Suite (Windows build) into an isolated Wine prefix.
# Self-contained: safe to run as ./install.sh or piped from curl.
#
#   ./install.sh                 install (asks before doing anything)
#   ./install.sh --yes           install without asking (unattended)
#   ./install.sh --check         diagnose an existing installation
#   ./install.sh --version-only  print the current upstream version
#   ./install.sh --help          full option list
#
set -Eeuo pipefail

SELF_VERSION="1.2"
REPO_URL="https://github.com/nn-home-com/bambu-suite-linux"

# ---------------------------------------------------------------- configuration

WINEPREFIX_DIR="${WINEPREFIX_DIR:-$HOME/.wine-bambu-suite}"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-$HOME/Downloads/bambu-suite}"
BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
APPS_DIR="${APPS_DIR:-$HOME/.local/share/applications}"

DOWNLOAD_PAGE="https://bambulab.com/en/download/suite"
# Fallback in two stages: the download page is behind a Cloudflare challenge
# that curl cannot pass, and the release-notes wiki lists every past release,
# so a single pinned URL goes stale within weeks. If both fail, the newest
# installer already in DOWNLOAD_DIR is used.
FALLBACK_URL="https://public-cdn.bblmw.com/general_pkg/prod/setup/20261124_164213_20/Bambu_Suite_Public_Win_01.06.01.00.exe"
RELEASE_NOTES_PAGE="https://wiki.bambulab.com/en/software/bambu-suite/release-notes"

MONO_VERSION_DEFAULT="11.2.0"
GECKO_VERSION_DEFAULT="2.47.4"

# Prefix ~3 GB + installer ~0.4 GB + winetricks cache + headroom.
REQUIRED_GIB=6

ASSUME_YES=0
RUN_SMOKE_TEST=1
RESET_PREFIX=0
MODE="install"

# ------------------------------------------------------------------- output ui

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YEL=$'\e[33m'; C_BLU=$'\e[34m'
  C_DIM=$'\e[2m';  C_BLD=$'\e[1m'; C_RST=$'\e[0m'
else
  C_RED=''; C_GRN=''; C_YEL=''; C_BLU=''; C_DIM=''; C_BLD=''; C_RST=''
fi

STEP_NO=0
STEP_TOTAL=10   # kept in sync with the step() calls below; 9 without the smoke test
step() { STEP_NO=$((STEP_NO + 1)); printf '\n%s[%d/%d] %s%s\n' "$C_BLD$C_BLU" "$STEP_NO" "$STEP_TOTAL" "$*" "$C_RST"; }
info() { printf '      %s\n' "$*"; }
dim()  { printf '      %s%s%s\n' "$C_DIM" "$*" "$C_RST"; }
ok()   { printf '  %s✓%s   %s\n' "$C_GRN" "$C_RST" "$*"; }
warn() { printf '  %s!%s   %s\n' "$C_YEL" "$C_RST" "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

# True when $1 is at least as new as $2 (dot-separated version strings).
# sort -V is ascending, so the *last* line is the newer of the two.
ver_ge() {
  [[ "$1" == "$2" ]] && return 0
  local top
  top=$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)
  [[ "$top" == "$1" ]]
}

die() {
  printf '\n%s┌─ Abbruch ───────────────────────────────────────────%s\n' "$C_RED$C_BLD" "$C_RST"
  printf '%s│%s %s\n' "$C_RED" "$C_RST" "$1"
  if [[ -n "${2:-}" ]]; then
    printf '%s│%s\n' "$C_RED" "$C_RST"
    printf '%s│%s %s\n' "$C_RED" "$C_RST" "$2"
  fi
  printf '%s└─────────────────────────────────────────────────────%s\n\n' "$C_RED" "$C_RST"
  exit 1
}

# --------------------------------------------------------------------- logging

LOG_FILE="${LOG_FILE:-${TMPDIR:-/tmp}/bambu-suite-install-$(date +%Y%m%d-%H%M%S).log}"
# Logging must never be the thing that breaks the install: if the file cannot be
# written, carry on without it rather than dying on a redirect.
if [[ "${BAMBU_NO_LOG:-0}" != "1" ]] && : >>"$LOG_FILE" 2>/dev/null; then
  exec > >(tee -a "$LOG_FILE") 2>&1
else
  LOG_FILE="(kein Protokoll — $LOG_FILE nicht beschreibbar)"
fi

on_error() {
  local ec=$? line=${1:-?}
  printf '\n%s┌─ Fehlgeschlagen ────────────────────────────────────%s\n' "$C_RED$C_BLD" "$C_RST"
  printf '%s│%s Schritt %s/%s brach ab (Zeile %s, Exit-Code %s).\n' "$C_RED" "$C_RST" "$STEP_NO" "$STEP_TOTAL" "$line" "$ec"
  printf '%s│%s\n' "$C_RED" "$C_RST"
  printf '%s│%s Nichts ist kaputt — das Skript kann einfach neu\n' "$C_RED" "$C_RST"
  printf '%s│%s gestartet werden, fertige Schritte werden übersprungen.\n' "$C_RED" "$C_RST"
  printf '%s│%s\n' "$C_RED" "$C_RST"
  printf '%s│%s Hilft das nicht, bitte ein Issue aufmachen und dieses\n' "$C_RED" "$C_RST"
  printf '%s│%s Logfile anhängen:\n' "$C_RED" "$C_RST"
  printf '%s│%s   %s\n' "$C_RED" "$C_RST" "$LOG_FILE"
  printf '%s│%s   %s/issues\n' "$C_RED" "$C_RST" "$REPO_URL"
  printf '%s└─────────────────────────────────────────────────────%s\n\n' "$C_RED" "$C_RST"
  exit "$ec"
}
trap 'on_error $LINENO' ERR
trap 'printf "\n\n%sAbgebrochen.%s Bereits erledigte Schritte bleiben erhalten.\n\n" "$C_YEL" "$C_RST"; exit 130' INT

# --------------------------------------------------------------------- helpers

# Ask a yes/no question. Auto-yes when --yes, or when there is no terminal to
# ask on (piped installs) — never read from stdin, that would eat the script
# itself when running `curl … | bash`.
ask() {
  local prompt="$1" reply
  [[ "$ASSUME_YES" == "1" ]] && return 0
  printf '  %s?%s   %s [J/n] ' "$C_BLU" "$C_RST" "$prompt"
  # Testing `-r /dev/tty` is not enough — it can pass while the open still
  # fails, e.g. under a service manager or in a container.
  if ! read -r reply 2>/dev/null < /dev/tty; then
    printf '(keine Eingabemöglichkeit — es wird mit "ja" fortgefahren)\n'
    return 0
  fi
  [[ -z "$reply" || "$reply" =~ ^[JjYy] ]]
}

retry() {
  local n=1 max=3
  until "$@"; do
    if (( n >= max )); then return 1; fi
    warn "Versuch $n von $max fehlgeschlagen, neuer Versuch in $((n * 3))s …"
    sleep $((n * 3)); n=$((n + 1))
  done
}

# Downloads with resume, retries and a progress bar on interactive terminals.
fetch() {
  local url="$1"
  local dest="$2"
  # Must be a separate `local`: arguments to `local` are expanded before any of
  # its assignments take effect, so "$dest" would still be empty here.
  local args=(-fL --retry 3 --retry-delay 2 --connect-timeout 20 -C - -o "$dest")
  if [[ -t 1 ]] && [[ -w /dev/tty ]]; then
    curl "${args[@]}" --progress-bar "$url" 2>/dev/tty
  else
    curl "${args[@]}" -sS "$url"
  fi
}

# Release-notes wiki: every past release listed, newest first — the official
# download page sits behind a Cloudflare challenge curl cannot pass.
resolve_installer_url() {
  local url=""
  url=$(curl -fsSL --retry 2 --connect-timeout 20 -A 'Mozilla/5.0 (X11; Linux x86_64)' "$RELEASE_NOTES_PAGE" 2>/dev/null \
        | grep -oE 'https://[^"]*Bambu[^"]*Win_[^"]*\.exe' | sort -uV | tail -1) || true
  [[ -z "$url" ]] && url=$(curl -fsSL --retry 2 --connect-timeout 20 -A 'Mozilla/5.0 (X11; Linux x86_64)' "$DOWNLOAD_PAGE" 2>/dev/null \
        | grep -oE 'https://[^"]*BambuSuite[^"]*\.exe' | sort -uV | tail -1) || true
  [[ -z "$url" ]] && url="$FALLBACK_URL"
  printf '%s' "$url"
}

# The user may have dropped a newer installer next to our download dir
# (browser download, or a copy) — prefer it over whatever upstream offers, so
# re-running ./install.sh upgrades from a local file without re-downloading.
local_newest_installer() {
  local d f v best="" bestv=""
  for d in "$DOWNLOAD_DIR" "$HOME/Downloads"; do
    for f in "$d"/*Bambu*Win_*.exe "$d"/*Bambu*win*.exe; do
      [[ -s "$f" ]] || continue
      v=$(version_from_url "$f")
      [[ "$v" == "unbekannt" ]] && continue
      if [[ -z "$best" ]] || ver_ge "$v" "$bestv"; then
        bestv="$v"; best="$f"
      fi
    done
  done
  [[ -n "$best" ]] && printf '%s' "$best"
}

version_from_url() { basename "$1" | grep -oE '[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}' || echo "unbekannt"; }

wine_major() { wine --version 2>/dev/null | grep -oE '[0-9]+' | head -1 || echo 0; }

# ------------------------------------------------------------------ modes/args

usage() {
  cat <<EOF
Bambu Suite Linux-Installer v$SELF_VERSION
$REPO_URL

Verwendung: ./install.sh [Option]

  (ohne Option)     Installation, fragt vorher nach
  --file PATH       Lokalen Installer stattdessen verwenden
  --yes, -y         Installation ohne Rückfragen (unbeaufsichtigt)
  --check           Bestehende Installation prüfen und Diagnose ausgeben
  --reset           Wine-Prefix vorher löschen und komplett neu aufbauen
  --version-only    Aktuelle Version von Bambu Lab anzeigen, sonst nichts tun
  --no-smoke-test   Am Ende nicht testweise starten
  --help, -h        Diese Hilfe

Pfade lassen sich per Umgebungsvariable überschreiben:
  WINEPREFIX_DIR    (Standard: \$HOME/.wine-bambu-suite)
  DOWNLOAD_DIR      (Standard: \$HOME/Downloads/bambu-suite)
  BIN_DIR           (Standard: \$HOME/.local/bin)
  APPS_DIR          (Standard: \$HOME/.local/share/applications)
EOF
}

FORCE_EXE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)       usage; exit 0 ;;
    -y|--yes)        ASSUME_YES=1 ;;
    --check)         MODE="check" ;;
    --reset)         RESET_PREFIX=1 ;;
    --version-only)  MODE="version" ;;
    --no-smoke-test) RUN_SMOKE_TEST=0 ;;
    --file)          [[ $# -ge 2 ]] || die "--file erwartet einen Pfad." "Beispiel: ./install.sh --file ~/Downloads/Bambu_Suite_Public_Win_01.06.01.01.exe"
                     FORCE_EXE="$2"; shift ;;
    --file=*)        FORCE_EXE="${1#--file=}" ;;
    *) die "Unbekannte Option: $1" "./install.sh --help zeigt alle Optionen." ;;
  esac
  shift
done

if [[ -n "$FORCE_EXE" ]]; then
  [[ -s "$FORCE_EXE" ]] || die "--file: Datei nicht gefunden: $FORCE_EXE"
  file -b "$FORCE_EXE" 2>/dev/null | grep -qi 'PE32\|MS-DOS executable' \
    || die "--file: kein Windows-Installer: $FORCE_EXE"
fi

if [[ "$MODE" == "version" ]]; then
  u=$(resolve_installer_url)
  printf 'Version:   %s\nInstaller: %s\n' "$(version_from_url "$u")" "$u"
  exit 0
fi

# ------------------------------------------------------------------ check mode

if [[ "$MODE" == "check" ]]; then
  printf '\n%sDiagnose%s\n\n' "$C_BLD" "$C_RST"
  problems=0
  stale=0
  note_bad()  { printf '  %s✗%s   %s\n' "$C_RED" "$C_RST" "$*"; problems=$((problems + 1)); }

  if have wine; then ok "Wine gefunden: $(wine --version)"; else note_bad "wine ist nicht installiert oder nicht im PATH"; fi
  if have wine && (( $(wine_major) < 11 )); then
    note_bad "Wine $(wine --version) ist zu alt — Bambu Suite stürzt beim Start ab (Wine 11+ nötig)"
  fi
  if [[ -d "$WINEPREFIX_DIR" ]]; then ok "Wine-Prefix vorhanden: $WINEPREFIX_DIR"; else note_bad "Kein Wine-Prefix unter $WINEPREFIX_DIR"; fi
  if [[ -f "$WINEPREFIX_DIR/drive_c/Program Files/Bambu Suite/BambuSuite.exe" ]]; then
    ok "Bambu Suite ist installiert"
  else
    note_bad "BambuSuite.exe fehlt im Prefix"
  fi
  if [[ -x "$BIN_DIR/bambu-suite" ]]; then ok "Launcher: $BIN_DIR/bambu-suite"; else note_bad "Launcher fehlt unter $BIN_DIR/bambu-suite"; fi
  if [[ -x "$BIN_DIR/bambu-suite" ]] && ! grep -q 'QTWEBENGINE_DISABLE_SANDBOX=1' "$BIN_DIR/bambu-suite"; then
    note_bad "Launcher ist veraltet — Anmeldefenster, MakerWorld und Bibliothek bleiben leer."
  fi
  if [[ -f "$APPS_DIR/bambu-suite.desktop" ]]; then ok "Menüeintrag vorhanden"; else note_bad "Menüeintrag fehlt"; fi
  if [[ -f "$WINEPREFIX_DIR/drive_c/windows/system32/d3d11.dll" ]] &&
     [[ $(stat -c%s "$WINEPREFIX_DIR/drive_c/windows/system32/d3d11.dll" 2>/dev/null || echo 0) -gt 2000000 ]]; then
    ok "DXVK ist aktiv"
  else
    warn "DXVK scheint nicht installiert — Grafik läuft über wined3d (langsamer)"
  fi
  if [[ -f "$WINEPREFIX_DIR/user.reg" ]] && grep -qi 'netprofm' "$WINEPREFIX_DIR/user.reg" 2>/dev/null; then
    stale=1
    note_bad "Veralteter netprofm-Workaround im Prefix — der bricht Cloud-Login und Geräteerkennung."
  fi

  printf '\n'
  if (( problems == 0 )); then
    printf '  %sAlles in Ordnung.%s\n\n' "$C_GRN$C_BLD" "$C_RST"
    exit 0
  fi
  if (( problems == 1 )); then
    printf '  %s1 Problem gefunden.%s\n' "$C_YEL$C_BLD" "$C_RST"
  else
    printf '  %s%d Probleme gefunden.%s\n' "$C_YEL$C_BLD" "$problems" "$C_RST"
  fi
  printf '  Reparieren mit:  ./install.sh%s\n\n' "$( (( stale )) && printf ' --reset' )"
  exit 1   # non-zero so this is usable from scripts
fi

# ------------------------------------------------------------------- preflight

printf '\n%sBambu Suite für Linux%s  %s(Installer v%s)%s\n' "$C_BLD" "$C_RST" "$C_DIM" "$SELF_VERSION" "$C_RST"

step "Voraussetzungen prüfen"

# The single most damaging mistake: sudo sets HOME=/root, so the prefix, the
# launcher and the menu entry would all land in root's home and the app would
# never appear for the actual user.
if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
  die "Bitte NICHT mit sudo oder als root starten." \
      "Einfach './install.sh' ohne sudo aufrufen — nach dem Passwort wird nur dann gefragt, wenn es gebraucht wird."
fi

[[ "$(uname -s)" == "Linux" ]] || die "Dieses Skript läuft nur unter Linux."
[[ "$(uname -m)" == "x86_64" ]] || die "Bambu Suite gibt es nur für 64-Bit-x86 (erkannt: $(uname -m))."

have curl || die "Das Programm 'curl' fehlt." "Installieren mit:  sudo apt install curl"
have sudo || die "Das Programm 'sudo' fehlt." "Ohne sudo kann Wine nicht installiert werden."

[[ -r /etc/os-release ]] || die "/etc/os-release nicht lesbar — Distribution nicht erkennbar."
# shellcheck disable=SC1091
. /etc/os-release

if ! have apt-get; then
  die "Dieses Skript unterstützt nur Debian/Ubuntu und Derivate (erkannt: ${PRETTY_NAME:-unbekannt})." \
      "Auf Fedora/Arch/openSUSE: Wine 11+ und winetricks über die Paketverwaltung installieren, dann die Schritte aus der README von Hand ausführen."
fi

# Mint/Pop!_OS/Zorin ship their own VERSION_CODENAME; UBUNTU_CODENAME is the one
# WineHQ publishes repositories for.
CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
[[ -n "$CODENAME" ]] || die "Codename der Distribution nicht ermittelbar."

info "System:        ${PRETTY_NAME:-unbekannt} ($CODENAME)"

if sudo -n true 2>/dev/null; then
  info "sudo:          ohne Passwort verfügbar"
else
  info "sudo:          fragt gleich nach deinem Passwort"
fi

# Internet.
retry curl -fsS --connect-timeout 10 -o /dev/null https://dl.winehq.org/ \
  || die "Keine Verbindung zu dl.winehq.org." "Internetverbindung prüfen. Hinter einem Proxy zusätzlich http_proxy/https_proxy setzen."
info "Internet:      erreichbar"

# Disk space.
avail_kib=$(df -Pk "$HOME" | awk 'NR==2{print $4}')
avail_gib=$(( avail_kib / 1024 / 1024 ))
if (( avail_gib < REQUIRED_GIB )); then
  die "Zu wenig freier Speicherplatz: ${avail_gib} GiB frei, ${REQUIRED_GIB} GiB nötig." \
      "Die Installation braucht ~3 GB für den Wine-Prefix und ~0,4 GB für den Installer."
fi
info "Speicherplatz: ${avail_gib} GiB frei (${REQUIRED_GIB} GiB nötig)"

# A running apt would make every install step fail with a confusing lock error.
if have fuser && fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then
  die "Ein anderes Paketverwaltungs-Programm läuft gerade." \
      "Warte bis z.B. die Software-Aktualisierung fertig ist, dann starte das Skript erneut."
fi

if [[ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
  warn "Keine grafische Sitzung erkannt — installieren geht, starten später nur mit Bildschirm."
  RUN_SMOKE_TEST=0
fi
(( RUN_SMOKE_TEST )) || STEP_TOTAL=$((STEP_TOTAL - 1))

ok "Alle Voraussetzungen erfüllt"

# ------------------------------------------------------------ existing install

EXISTING=0
[[ -f "$WINEPREFIX_DIR/drive_c/Program Files/Bambu Suite/BambuSuite.exe" ]] && EXISTING=1

# A prefix carrying the old netprofm workaround, or one built by Wine 10 or
# older, is exactly the broken state this project exists to fix.
STALE=0
if [[ -f "$WINEPREFIX_DIR/user.reg" ]] && grep -qi 'netprofm' "$WINEPREFIX_DIR/user.reg" 2>/dev/null; then
  STALE=1
fi
if (( STALE )) && (( RESET_PREFIX == 0 )); then
  warn "Der vorhandene Prefix enthält den veralteten netprofm-Workaround."
  info "Der verhindert Cloud-Login und Geräteerkennung und wird nicht mehr gebraucht."
  if ask "Prefix neu aufbauen? (empfohlen)"; then RESET_PREFIX=1; fi
fi

# ---------------------------------------------------------------- confirmation

cat <<EOF

  Installiert wird:
    Bambu Suite (Windows-Version) in einem eigenen Wine-Container
    Wine 11 (wine-staging) aus dem offiziellen WineHQ-Repository

  Angelegt wird:
    $WINEPREFIX_DIR
    $BIN_DIR/bambu-suite
    Eintrag im Anwendungsmenü

  Dauer: 10-20 Minuten. Ca. 3,5 GB werden heruntergeladen.
  Protokoll: $LOG_FILE
EOF
(( EXISTING )) && printf '\n  %sHinweis:%s Es ist bereits eine Installation vorhanden — sie wird aktualisiert.\n' "$C_YEL" "$C_RST"
printf '\n'

ask "Jetzt starten?" || { printf '\nAbgebrochen, es wurde nichts verändert.\n\n'; exit 0; }

# ----------------------------------------------------------------- WineHQ repo

step "WineHQ-Paketquelle einrichten"

USE_WINEHQ=1
if ! curl -fsI --connect-timeout 15 "https://dl.winehq.org/wine-builds/ubuntu/dists/$CODENAME/" >/dev/null 2>&1; then
  USE_WINEHQ=0
  warn "WineHQ bietet (noch) kein Paket für '$CODENAME'."
  if have wine && (( $(wine_major) >= 11 )); then
    info "Das bereits installierte $(wine --version) ist aber neu genug."
  else
    warn "Es wird das Wine deiner Distribution benutzt — das ist meist zu alt und"
    warn "Bambu Suite stürzt dann beim Start ab. Details stehen in der README."
    ask "Trotzdem fortfahren?" || die "Abgebrochen."
  fi
fi

if (( USE_WINEHQ )); then
  sudo dpkg --add-architecture i386
  sudo mkdir -pm755 /etc/apt/keyrings

  # Ubuntu 26.04's apt rejects ASCII-armored keys named *.key ("unsupported
  # filetype"), so dearmor to a binary keyring and point Signed-By at it.
  tmpkey=$(mktemp)
  retry curl -fsSL --connect-timeout 20 -o "$tmpkey" https://dl.winehq.org/wine-builds/winehq.key \
    || die "WineHQ-Signaturschlüssel konnte nicht geladen werden."
  sudo gpg --batch --yes --dearmor -o /etc/apt/keyrings/winehq-archive.gpg "$tmpkey"
  rm -f "$tmpkey"
  sudo rm -f /etc/apt/keyrings/winehq-archive.key

  tmpsrc=$(mktemp)
  retry curl -fsSL --connect-timeout 20 -o "$tmpsrc" \
    "https://dl.winehq.org/wine-builds/ubuntu/dists/$CODENAME/winehq-$CODENAME.sources" \
    || die "WineHQ-Paketquelle konnte nicht geladen werden."
  sudo install -m644 "$tmpsrc" "/etc/apt/sources.list.d/winehq-$CODENAME.sources"
  rm -f "$tmpsrc"
  sudo sed -i 's#^Signed-By:.*#Signed-By: /etc/apt/keyrings/winehq-archive.gpg#' \
    "/etc/apt/sources.list.d/winehq-$CODENAME.sources"

  sudo apt-get update -qq || die "'apt-get update' ist fehlgeschlagen." "Details stehen im Protokoll: $LOG_FILE"
  ok "Paketquelle eingerichtet"
else
  ok "Übersprungen"
fi

# -------------------------------------------------------------------- packages

step "Wine installieren"
export DEBIAN_FRONTEND=noninteractive

if (( USE_WINEHQ )); then
  sudo apt-get install -y --install-recommends winehq-staging winetricks cabextract \
    || die "Die Wine-Installation ist fehlgeschlagen." "Häufigste Ursache: eine kaputte Paketquelle. Prüfen mit: sudo apt update"
else
  sudo apt-get install -y --install-recommends wine winetricks cabextract \
    || die "Die Wine-Installation ist fehlgeschlagen."
fi

# WineHQ installs to /opt/wine-staging and drops the distro's /usr/bin/wine,
# which would otherwise leave the system with no `wine` command at all.
if [[ -x /opt/wine-staging/bin/wine ]]; then
  for b in wine wine64 wineboot winecfg wineserver winepath winedbg wineconsole msiexec regedit notepad; do
    [[ -e "/opt/wine-staging/bin/$b" ]] && sudo ln -sf "/opt/wine-staging/bin/$b" "/usr/local/bin/$b"
  done
  hash -r
fi

have wine || die "'wine' ist nach der Installation immer noch nicht auffindbar." "Bitte ein Issue mit dem Protokoll aufmachen: $LOG_FILE"
if (( $(wine_major) < 11 )); then
  warn "Installiert ist $(wine --version) — Bambu Suite braucht eigentlich Wine 11+."
  ask "Trotzdem weitermachen?" || die "Abgebrochen."
fi
ok "$(wine --version)"

# --------------------------------------------------------- mono/gecko pre-seed

step "Wine-Komponenten vorbereiten"
# Without these in the cache, wineboot opens a modal download dialog and an
# unattended run just hangs there forever.
APPWIZ=$(find /opt/wine-staging/lib/wine /usr/lib/*/wine -name appwiz.cpl 2>/dev/null | head -1 || true)
MONO_VERSION="$MONO_VERSION_DEFAULT"; GECKO_VERSION="$GECKO_VERSION_DEFAULT"
if [[ -n "$APPWIZ" ]] && have strings; then
  m=$(strings -el "$APPWIZ" 2>/dev/null | grep -oE 'wine-mono-[0-9.]+' | head -1 | sed 's/wine-mono-//; s/\.$//') || true
  g=$(strings -el "$APPWIZ" 2>/dev/null | grep -oE 'wine-gecko-[0-9.]+' | head -1 | sed 's/wine-gecko-//; s/\.$//') || true
  [[ -n "${m:-}" ]] && MONO_VERSION="$m"
  [[ -n "${g:-}" ]] && GECKO_VERSION="$g"
fi
dim "Mono $MONO_VERSION, Gecko $GECKO_VERSION"

mkdir -p "$HOME/.cache/wine"
for f in "wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86.msi" \
         "wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86_64.msi" \
         "wine-mono/$MONO_VERSION/wine-mono-$MONO_VERSION-x86.msi"; do
  n=$(basename "$f")
  if [[ ! -s "$HOME/.cache/wine/$n" ]]; then
    dim "lade $n"
    fetch "https://dl.winehq.org/wine/$f" "$HOME/.cache/wine/$n" \
      || warn "$n nicht ladbar — Wine fragt eventuell in einem Fenster nach."
  fi
done
ok "Komponenten bereit"

# ----------------------------------------------------------------- wine prefix

step "Wine-Container aufbauen"
export WINEPREFIX="$WINEPREFIX_DIR"
export WINEARCH=win64
export WINEDEBUG=-all

if (( RESET_PREFIX )) && [[ -d "$WINEPREFIX_DIR" ]]; then
  info "Alter Container wird entfernt …"
  wineserver -k 2>/dev/null || true
  sleep 2
  rm -rf "$WINEPREFIX_DIR"
fi

if [[ -d "$WINEPREFIX_DIR" ]]; then
  dim "Container existiert bereits, wird weiterverwendet"
else
  # 32-bit prefixes cannot run Bambu Suite; fail loudly instead of half-working.
  wineboot --init >/dev/null 2>&1 || die "Der Wine-Container konnte nicht angelegt werden." "Protokoll: $LOG_FILE"
  wineserver -w
fi
[[ -d "$WINEPREFIX_DIR/drive_c/windows/system32" ]] || die "Der Wine-Container ist unvollständig." "Mit './install.sh --reset' neu aufbauen."
ok "Container bereit"

step "Container konfigurieren"
# win10      — the prefix defaults to Windows 8.1 and Bambu Suite refuses that
# vcrun2022  — MSVC runtime; the bundled redistributable is incomplete
# corefonts  — otherwise the UI falls back to substitutes and clips labels
# dxvk       — Qt 6 Quick renders via Direct3D 11; DXVK→Vulkan beats wined3d
for verb in win10 vcrun2022 corefonts dxvk; do
  if grep -qx "$verb" "$WINEPREFIX_DIR/winetricks.log" 2>/dev/null; then
    dim "$verb bereits vorhanden"
    continue
  fi
  info "installiere $verb …"
  winetricks -q "$verb" >/dev/null 2>&1 || warn "$verb konnte nicht installiert werden — weiter geht's."
done
wineserver -w
ok "Container konfiguriert"

# ------------------------------------------------------------------- installer

step "Bambu Suite herunterladen"
mkdir -p "$DOWNLOAD_DIR"

URL=$(resolve_installer_url)
VERSION=$(version_from_url "$URL")

# Prefer an installer the user already has locally over re-downloading.
# (Only in install mode: --check/--version-only must not touch the download
# dir, and --file paths were already validated above.)
LOCAL_EXE=""
if [[ -n "$FORCE_EXE" ]]; then
  LOCAL_EXE="$FORCE_EXE"
else
  LOCAL_EXE=$(local_newest_installer || true)
fi

# A CDN error page saved as .exe is the classic silent failure here, so verify
# it really is a Windows binary before handing it to Wine.
valid_exe() { [[ -s "$1" ]] && { ! have file || file -b "$1" | grep -qi 'PE32\|MS-DOS executable'; }; }

SKIP_DOWNLOAD=0
if [[ -n "$LOCAL_EXE" ]] && valid_exe "$LOCAL_EXE"; then
  v=$(version_from_url "$LOCAL_EXE")
  if [[ "$v" != "unbekannt" ]] && ver_ge "$v" "$VERSION"; then
    info "Verwende lokalen Installer (Version $v)."
    VERSION="$v"
    URL="$LOCAL_EXE"
    [[ "$(dirname "$LOCAL_EXE")" == "$DOWNLOAD_DIR" ]] || cp -f "$LOCAL_EXE" "$DOWNLOAD_DIR/"
    EXE="$DOWNLOAD_DIR/$(basename "$LOCAL_EXE")"
    SKIP_DOWNLOAD=1
    ok "Installer bereit: $EXE ($(du -h "$EXE" | cut -f1))"
  else
    dim "Upstream-Version $VERSION ist neuer als der lokale Installer — lade sie."
  fi
fi

if (( SKIP_DOWNLOAD == 0 )); then
  EXE="$DOWNLOAD_DIR/$(basename "$URL")"
  info "Version $VERSION"
  if valid_exe "$EXE"; then
    dim "bereits heruntergeladen"
  else
    [[ -e "$EXE" ]] && rm -f "$EXE"
    retry fetch "$URL" "$EXE" || die "Der Download ist fehlgeschlagen." "Internetverbindung prüfen und Skript erneut starten — es macht dort weiter, wo es aufgehört hat."
    valid_exe "$EXE" || { rm -f "$EXE"; die "Die heruntergeladene Datei ist kein gültiger Installer." "Vermutlich hat Bambu Lab die Adresse geändert. Bitte ein Issue aufmachen: $REPO_URL/issues"; }
  fi
  ok "Installer bereit ($(du -h "$EXE" | cut -f1))"
fi

step "Bambu Suite installieren"
info "Das dauert einige Minuten, bitte nicht abbrechen …"
# Inno Setup — /VERYSILENT, not NSIS's /S.
( cd "$DOWNLOAD_DIR" && wine "$EXE" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART >/dev/null 2>&1 ) || true
wineserver -w

APP_EXE="$WINEPREFIX_DIR/drive_c/Program Files/Bambu Suite/BambuSuite.exe"
[[ -f "$APP_EXE" ]] || die "Die Installation ist fehlgeschlagen — BambuSuite.exe wurde nicht angelegt." \
  "Mit './install.sh --reset' komplett neu aufsetzen. Hilft das nicht, bitte Issue mit Protokoll: $LOG_FILE"
ok "Bambu Suite $VERSION installiert"

# ------------------------------------------------------- launcher and shortcut

step "Startprogramm und Menüeintrag anlegen"
mkdir -p "$BIN_DIR" "$APPS_DIR"

cat > "$BIN_DIR/bambu-suite" <<LAUNCHER
#!/usr/bin/env bash
#
# Bambu Suite launcher — generated by install.sh
#   bambu-suite            start normally
#   bambu-suite --debug    start with Wine errors visible, for bug reports
#
set -euo pipefail
export WINEPREFIX="\${WINEPREFIX:-$WINEPREFIX_DIR}"
APP="\$WINEPREFIX/drive_c/Program Files/Bambu Suite/BambuSuite.exe"

# Login, MakerWorld and Library are Qt WebEngine (Chromium) views. Chromium's
# Windows sandbox does not work under Wine: the renderers start, receive the
# page, then hang — every web view stays blank. Wine is no security boundary,
# so the sandbox protects nothing here anyway.
export QTWEBENGINE_DISABLE_SANDBOX=1

if [[ ! -f "\$APP" ]]; then
  echo "Bambu Suite ist nicht installiert (\$WINEPREFIX)." >&2
  echo "Installation: $REPO_URL" >&2
  exit 1
fi

if [[ "\${1:-}" == "--debug" ]]; then
  shift
  export WINEDEBUG="\${WINEDEBUG:-err+all,fixme-all}"
else
  export WINEDEBUG="\${WINEDEBUG:--all}"
fi

exec wine "\$APP" "\$@"
LAUNCHER
chmod +x "$BIN_DIR/bambu-suite"

cat > "$APPS_DIR/bambu-suite.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Bambu Suite
GenericName=Laser & Cutting Software
Comment=Bambu Lab laser engraving and blade cutting software (via Wine)
Exec=$BIN_DIR/bambu-suite %f
Icon=2A3E_BambuSuite.0
Terminal=false
Categories=Graphics;Engineering;3DGraphics;
Keywords=bambu;laser;engraving;cutting;h2d;h2c;
StartupNotify=true
StartupWMClass=bambusuite.exe
MimeType=x-scheme-handler/bambusuite;
DESKTOP

update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
ok "Startprogramm: $BIN_DIR/bambu-suite"

# ------------------------------------------------------------------ smoke test

if (( RUN_SMOKE_TEST )); then
  step "Testlauf"
  info "Bambu Suite wird kurz gestartet — ein Fenster öffnet und schließt sich."
  smoke_log=$(mktemp)
  ( WINEDEBUG=-all QTWEBENGINE_DISABLE_SANDBOX=1 setsid wine "$APP_EXE" >"$smoke_log" 2>&1 & ) || true

  # Match the full path, not just the exe name: another prefix's instance
  # already running would otherwise be mistaken for our own success.
  alive=0
  for _ in $(seq 1 24); do
    sleep 1
    if pgrep -f "$APP_EXE" >/dev/null 2>&1; then alive=1; fi
  done

  wineserver -k 2>/dev/null || true
  sleep 1

  if (( alive )); then
    ok "Bambu Suite startet einwandfrei"
  else
    warn "Der Testlauf war nicht eindeutig — das muss nichts heißen."
    if grep -qi "page fault" "$smoke_log" 2>/dev/null; then
      warn "Im Protokoll steht ein Absturz. Meist hilft: ./install.sh --reset"
    fi
    info "Manuell testen mit:  bambu-suite --debug"
  fi
  rm -f "$smoke_log"
fi

# ---------------------------------------------------------------------- finish

printf '\n%s┌─ Fertig ────────────────────────────────────────────%s\n' "$C_GRN$C_BLD" "$C_RST"
printf '%s│%s Bambu Suite %s ist installiert.\n' "$C_GRN" "$C_RST" "$VERSION"
printf '%s│%s\n' "$C_GRN" "$C_RST"
printf '%s│%s Starten:  über das Anwendungsmenü ("Bambu Suite")\n' "$C_GRN" "$C_RST"
printf '%s│%s           oder im Terminal mit:  bambu-suite\n' "$C_GRN" "$C_RST"
printf '%s│%s\n' "$C_GRN" "$C_RST"
printf '%s│%s Probleme?  ./install.sh --check\n' "$C_GRN" "$C_RST"
printf '%s└─────────────────────────────────────────────────────%s\n' "$C_GRN" "$C_RST"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) printf '\n  %sHinweis:%s %s ist nicht im PATH. Der Menüeintrag funktioniert trotzdem;\n  für den Terminal-Befehl einmal ab- und wieder anmelden.\n' "$C_YEL" "$C_RST" "$BIN_DIR" ;;
esac
printf '\n'
