# Bambu Suite on Linux

Bambu Lab ships [Bambu Suite](https://bambulab.com/en/download/suite) — the software for their
laser and blade-cutting modules — for **Windows and macOS only**. Unlike Bambu Studio, it is
closed source, so there is no Linux build and no community port.

This repo installs the Windows build into an isolated Wine prefix, with one command.

```bash
git clone https://github.com/nn-home-com/bambu-suite-linux.git
cd bambu-suite-linux
./install.sh
```

Then launch it from your application menu, or run `bambu-suite`.

> **Do not run it with `sudo`.** The script asks for your password only when it needs it. Running
> the whole thing as root would put the Wine prefix in `/root` and the app would never show up for
> your own user — the installer refuses to start in that case.

The installer tells you what it is about to do and waits for confirmation. It checks for disk
space, connectivity, a running package manager and an outdated Wine before touching anything, and
it can be re-run safely at any point — finished steps are skipped.

| Command | What it does |
|---|---|
| `./install.sh` | Install, with a confirmation prompt |
| `./install.sh --yes` | Install without asking (unattended) |
| `./install.sh --check` | Diagnose an existing install and report what is wrong |
| `./install.sh --reset` | Rebuild the Wine prefix from scratch |
| `./install.sh --help` | All options |

**If anything fails**, the script says which step broke, keeps a full log in `/tmp`, and points at
the issue tracker. Start with `./install.sh --check`.

![Bambu Suite running on Ubuntu 26.04 under Wine](docs/screenshot.png)

---

## Why this needs Wine 11

Earlier attempts at this (Wine 10.0 and older) crash on startup before a window ever appears:

```
wine: Unhandled page fault on read access to 0000000000000000
```

Bambu Suite queries the network status through `Windows.Networking.Connectivity` during startup.
Wine 10.0 implemented that as a stub returning `E_NOINTERFACE`, and the app dereferences the
resulting null pointer without checking.

The usual workaround was to disable the networking DLLs entirely
(`WINEDLLOVERRIDES="netprofm=d;winnsi=d"`). That stops the crash, but it also breaks everything
that depends on knowing the network is up — cloud sync, account login, device discovery.

**Wine 11.x implements these properly and the workaround is no longer needed.** `install.sh`
pulls `winehq-staging` from WineHQ rather than using the distro's Wine, which on most
distributions is still 10.x or older.

## Why the login window is blank (and how the launcher fixes it)

Since 01.06, the login panel, MakerWorld and the Library are Qt WebEngine (Chromium 122) views.
Started plainly under Wine, every one of them stays white: the app logs
`LoginWebView loading changed status= 0` and never reaches `status= 2`.

A Chromium net log shows the network is fine — each page's HTML is downloaded completely — but
not a single subresource (JS, CSS, images) is ever requested. The sandboxed renderer processes
start, receive the page, then hang. Chromium's Windows sandbox (restricted tokens, job objects,
alternate desktop) does not work under Wine.

The generated launcher sets `QTWEBENGINE_DISABLE_SANDBOX=1`, after which the sign-in page loads
in under a second. Wine is not a security boundary, so the sandbox protected nothing here anyway.
If you start `BambuSuite.exe` with `wine` directly, set that variable yourself.

## Status

Verified on the setup listed under [Tested environment](#tested-environment):

| Area | Status | Notes |
|---|---|---|
| Application starts, UI renders | ✅ verified | No crash, no workarounds, clean run for 20+ min |
| Wine error log | ✅ verified | Zero `err:` lines during a normal session |
| GPU rendering | ✅ verified | DXVK 3.0.2 → Vulkan → RADV, discrete GPU selected |
| Cloud account login | ✅ verified | Login completes, session persists. 01.06+ needs the launcher's `QTWEBENGINE_DISABLE_SANDBOX=1` — [why](#why-the-login-window-is-blank-and-how-the-launcher-fixes-it) |
| Library / MakerWorld browsing | ✅ verified | Listings and thumbnails load from the cloud (same requirement) |
| `bambusuite://` deep links | ✅ verified | Protocol handler registered; "Open in Bambu Suite" works |
| LAN device discovery | ⚠️ partial | SSDP announcements on `239.255.255.250:2021` reach the host and parse correctly; **not yet confirmed that the in-app device list populates** |
| Laser / cutting workflow | ❓ untested | Needs an H2-series machine with the module attached |
| Camera stream | ❓ untested | Same |
| Firmware update from within the app | ❓ untested | Same |
| Mesh repair | ❓ untested | Used a Windows system service on older releases; may not work |

Please open an issue if you can confirm or refute any of the ❓ rows — especially the laser path.

## What install.sh actually does

Each step exists for a reason; these are the ones that are not obvious.

**1. WineHQ repository.** Adds `dl.winehq.org` for your distro codename and installs
`winehq-staging`. Falls back to the distro Wine (with a warning) if WineHQ has no repo for your
release yet.

> On Ubuntu 26.04, `apt` rejects WineHQ's ASCII-armored key with *"the file has an unsupported
> filetype"*. The script dearmors it to a binary `.gpg` keyring and rewrites `Signed-By:` in the
> `.sources` file to match.

**2. Restores `wine` on `PATH`.** WineHQ installs to `/opt/wine-staging` and replaces the distro
`wine` metapackage, which leaves the system with no `/usr/bin/wine` at all. The script symlinks the
binaries into `/usr/local/bin`.

**3. Pre-seeds Wine Mono and Gecko.** `wineboot` otherwise opens a modal dialog asking to download
them, which blocks any unattended install. The script reads the exact versions the installed Wine
expects out of `appwiz.cpl` and drops the MSIs into `~/.cache/wine` so `wineboot` installs them
silently.

**4. Configures the prefix.**

| Component | Why |
|---|---|
| `win10` | The prefix defaults to Windows 8.1; Bambu Suite requires Windows 10 or newer |
| `vcrun2022` | MSVC runtime — the bundled redistributable does not cover every DLL |
| `corefonts` | Without them the UI falls back to substitute fonts and clips labels |
| `dxvk` | Qt 6 Quick renders through Direct3D 11. DXVK translates to Vulkan and is markedly more stable than wined3d's OpenGL path |

**5. Installs Bambu Suite.** Resolves the current installer URL: release-notes wiki first (the
official download page sits behind a Cloudflare challenge curl cannot pass), then the download
page, then a pinned fallback. An installer you already downloaded yourself — in `~/Downloads` or
in the script's download dir — is preferred over re-downloading if it is the same or newer;
`./install.sh --file PATH` forces one explicitly. Then runs it with
`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`. It is an Inno Setup installer — NSIS's `/S` is *not*
the right flag, even though it appears to work.

**6. Installs the launcher** to `~/.local/bin/bambu-suite` and a desktop entry with
`StartupWMClass=bambusuite.exe`, so the window is matched to the correct task manager entry. Both
are generated by the script, so a piped install (`curl … | bash`) works with no other files present.
The launcher sets `QTWEBENGINE_DISABLE_SANDBOX=1`, without which login and MakerWorld stay blank
(see [above](#why-the-login-window-is-blank-and-how-the-launcher-fixes-it)); `--check` flags a
launcher generated before this fix.

**7. Smoke-tests the result** by starting the app once and checking it stays alive, so a broken
install is reported immediately instead of the first time you try to use it.

### What it refuses to do

Most of the script is failure handling rather than installation. The checks that matter:

- **Refuses to run under `sudo`** — `sudo` sets `HOME=/root`, which would put the prefix, launcher
  and menu entry in root's home where your user can never reach them. This is the single most
  common way to end up with a "successful" install that does not work.
- **Verifies the download is really a Windows binary** before handing it to Wine. A CDN error page
  saved as `.exe` otherwise fails much later with a confusing message.
- **Refuses to start** if another package manager holds the apt lock, if there is less than 6 GiB
  free, or if there is no route to WineHQ.
- **Detects a stale prefix** carrying the old `netprofm` workaround and offers to rebuild it.
- **Never reads from stdin** — prompts go to `/dev/tty`, so `curl … | bash` cannot accidentally
  answer its own questions with the script's own source.
- **Resumes** partial downloads and skips completed steps, so re-running after a failure is cheap.

## Tested environment

| | |
|---|---|
| OS | Ubuntu 26.04 LTS (resolute), KDE Plasma on Wayland |
| Wine | wine-staging 11.13 (WineHQ) |
| DXVK | 3.0.2 |
| GPU | AMD Radeon RX 9070 XT, RADV (Mesa 26.0.3) |
| Bambu Suite | 01.03.00.00 (build 20260601) |
| Prefix size | ~3 GB |

`install.sh` has been run start-to-finish against a clean prefix on this setup, not just assembled
from notes.

All paths can be overridden if the defaults do not suit you:

```bash
WINEPREFIX_DIR=~/wine/bambu BIN_DIR=~/bin ./install.sh
```

## Troubleshooting

**Nothing happens / no window appears**

```bash
bambu-suite --debug
```

This enables `WINEDEBUG=err+all,fixme-all`, which shows real errors without the `fixme:` flood.

**`wine: command not found` after installing**

WineHQ does not provide `/usr/bin/wine`. Re-run the symlink step:

```bash
for b in wine wine64 wineboot winecfg wineserver; do
  sudo ln -sf "/opt/wine-staging/bin/$b" "/usr/local/bin/$b"
done
```

**The printer or laser is not found on the network**

Bambu devices announce themselves via SSDP multicast on `239.255.255.250:2021`. Confirm the
announcements reach your machine at all:

```bash
python3 - <<'EOF'
import socket, struct
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('', 2021))
s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP,
             struct.pack('4s4s', socket.inet_aton('239.255.255.250'),
                                 socket.inet_aton('0.0.0.0')))
print(s.recvfrom(4096)[0].decode('utf-8', 'replace'))
EOF
```

If nothing arrives, the problem is on the network side, not in Wine — multicast does not cross
VLANs or most VPN interfaces, and many access points filter it by default. If announcements *do*
arrive but the app still shows no device, check that no firewall rule blocks inbound UDP 2021.

**Rendering glitches or a black window**

Disable DXVK and fall back to wined3d:

```bash
WINEPREFIX=~/.wine-bambu-suite winetricks -q dxvk=disabled
```

**Start over from scratch**

```bash
./uninstall.sh && ./install.sh
```

## Updating

Bambu Suite's built-in updater is not reliable under Wine. Install the new release over the
existing prefix instead:

```bash
./install.sh --version-only   # check what upstream currently offers
./install.sh                  # reuses the existing prefix, installs the new version
```

If you already downloaded the new installer yourself, the script picks it up automatically from
`~/Downloads` (or `~/Downloads/bambu-suite/`) — or point at it explicitly:

```bash
./install.sh --file ~/Downloads/Bambu_Suite_Public_Win_01.06.01.01.exe
```

## Uninstalling

```bash
./uninstall.sh                # removes the prefix, launcher, downloads, menu entries
./uninstall.sh --purge-wine   # also removes wine-staging and the WineHQ repo
```

## Disclaimer

Not affiliated with Bambu Lab. Bambu Suite is proprietary software — this repo contains no Bambu
Lab code, only an installer that downloads it from the official source. Running it under Wine is
unsupported by the vendor; laser cutters are dangerous, so do not rely on this for safety-critical
behaviour without verifying it yourself.

## License

[MIT](LICENSE) — applies to the scripts in this repo only.
