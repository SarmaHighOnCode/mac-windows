# MacScreen

Use a MacBook as a wireless **extended** second monitor for a Windows gaming laptop: drag windows onto it like any external display, at 2560x1600 and a steady 60 fps.

It glues together three existing tools and adds the parts they were missing for this job: setup, a 60 fps fix, a self-healing background guard, live dashboards on both machines, and tests.

| Piece | Role |
|---|---|
| [Apollo](https://github.com/ClassicOldSong/Apollo) (Windows) | Captures a screen and encodes it on the NVIDIA GPU (HEVC) |
| [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver) (Windows) | Gives Windows a second screen that does not physically exist |
| [Moonlight](https://moonlight-stream.org) (macOS) | Receives and shows the stream fullscreen |
| **This repo** | PowerShell + bash scripts that configure, run, watch and repair the above |

Tested on an ASUS ROG Strix G16 (RTX 4060, Windows 11) with a MacBook Air M1, over a phone hotspot.

## Results

| | Apollo's built-in virtual display | With this repo |
|---|---|---|
| Frames delivered to the Mac | ~30 fps (3 frames, then a ~100 ms freeze) | **60 fps**, 0 % dropped |
| Network latency / decode time | | 8 ms / 5.5 ms |
| Virtual display driver memory | grows ~1-2 MB/s while the screen changes (5.9 GB seen) | **flat** (~90 MB) |
| Windows memory under load | up to 96 %, laptop slows down | 60 % |

## How it works

```
 Windows laptop                                                         MacBook
 ┌─────────────────────────────────────────────────────────┐           ┌──────────────────┐
 │ desktop ──► Virtual Display Driver screen (2560x1600)   │           │                  │
 │                  │ Desktop Duplication                  │  HEVC,    │ Moonlight        │
 │                  ▼                                      │  encrypted│ (fullscreen,     │
 │             Apollo ──► NVENC ──────────────────────────────────────►│  60 fps, V-Sync) │
 │                                                         │  Wi-Fi    │                  │
 │ MacScreen guard ── watches driver, memory, mode, client │           │ MacScreen monitor│
 │ dashboard (127.0.0.1 only)                              │           │ dashboard (file) │
 └─────────────────────────────────────────────────────────┘           └──────────────────┘
```

## What was wrong, and how it was found

**The 30 fps cap.** Windows drew ~98 fps on the virtual screen, yet the Mac received ~28. Power, GPU clocks, Apollo's capture settings and a 120 Hz virtual mode all made no difference. A small probe that reads the screen through the same Desktop Duplication API Apollo uses showed the real pattern: frames arrived in groups of exactly three, then nothing for 95-100 ms, over and over. The same probe on the laptop's own panel saw ~100 fps, so the loss happened before Apollo.

Apollo's virtual display driver (SudoVDA, unmaintained since April 2025) never calls `IddCxSwapChainReportFrameStatistics`; it is a `TODO` in its swap-chain loop. The driver it was forked from added that call upstream. Switching Apollo to stream the signed, maintained Virtual Display Driver instead took the stream to a clean 60 fps, with Apollo's own code unchanged.

**The slowdown.** The same old driver's host process (`WUDFHost.exe`) leaked about 1-2 MB and 9 handles per second while the screen changed, until Windows ran out of memory budget. It matches open upstream reports (Apollo #1634, #1544). The new driver's memory stays flat. The guard still cleans up after the old driver if it is ever used again.

## Windows side

Run from the repo folder in PowerShell (Windows PowerShell 5.1 is enough):

```powershell
powershell -File windows\macscreen.ps1 <command>
```

### First-time setup

1. **Install Apollo** (0.4.6 tested) from its releases page.
2. **Configure Apollo:** `setup` (admin). It backs up Apollo's config, sets "extend" mode so the laptop screen stays primary, keeps sound on the laptop, limits Apollo's web UI to this PC, requires encryption, and stops Apollo starting with Windows.
3. **Create the Apollo login** at `https://localhost:47990` (your own PC; accept the certificate warning).
4. **Install the Virtual Display Driver** from its [releases page](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases) (26.12.3 tested; signed by SignPath Foundation, no Windows test mode needed). In `C:\VirtualDisplayDriver\vdd_settings.xml` keep one monitor, set `<gpu><friendlyname>` to your NVIDIA GPU, and list only your Mac's resolution at 60 and 120 Hz (for an M1 Air: 2560x1600).
5. **Point Apollo at that screen:** `use-vdd` (admin). It finds the screen's ID in Apollo's log, sets it as Apollo's output and stops the "Mac Screen" app from creating Apollo's own display. Both files are backed up first.
6. **Check:** `doctor`. Anything marked `[FAIL]` has a "fix:" line under it.

### Daily use

| Command | What it does |
|---|---|
| `start` | Switches the Mac screen on (2560x1600, 120 Hz, right of the laptop screen) and starts Apollo (admin) |
| `stop` | Stops Apollo and switches the Mac screen off, so no window is left on it and nothing is reachable |
| `status` | Lists the active screens and whether the Mac screen is connected |
| `arrange [Right\|Left\|Above\|Below]` | Moves the Mac screen next to the laptop screen. Only the Mac screen moves |
| `scale [100..250]` | Windows scaling for the Mac screen (default 175) |
| `doctor` | Checks Apollo, driver, firewall, network and Wi-Fi, with a fix for each problem |
| `handoff "<App name>"` | Prints the six settings lines the Mac needs |
| `dashboard` | Opens the live dashboard |
| `guard install\|uninstall\|status` | Background guard (below) |
| `restore` | Puts Apollo's original config back |

### Guard and dashboard

`guard install` (admin, once) adds a hidden task that starts at logon and checks every 5 s while Apollo runs (every 30 s otherwise, below-normal priority). A check reads everything in-process through native APIs (NVIDIA's NVML for the encoder, the Windows Wi-Fi API, display and memory calls) and takes about 15-25 ms of CPU; it starts no other programs, and it leaves the NVIDIA GPU alone while Apollo is stopped so the GPU can power down. It:

- restarts only the virtual display driver when it holds leaked memory and no Mac screen exists;
- ends a session the Mac left more than 5 minutes ago;
- ends the session if Windows' memory budget reaches 95 % (warns at 90 %);
- puts the Mac screen back to its own size at 60/120 Hz if Windows drives it at another mode;
- never touches the laptop's own screen; only one copy can run.

It logs JSON lines to `C:\ProgramData\MacScreen\logs` only while the Mac screen is in use, and keeps 14 days.

`dashboard` serves a page at `http://127.0.0.1:47999/`: the frame rate the NVIDIA encoder really sends, the Mac screen's mode, GPU/CPU/memory, Wi-Fi, driver memory and every guard action. It answers only on this PC, only to GET, only with a local `Host` header, and closes after 30 minutes without a viewer.

## Mac side

Run from the repo folder with the built-in `/bin/bash` (3.2):

```bash
bash mac/macscreen.sh <command>
```

### First-time setup

1. **Settings from Windows:** on Windows run `handoff "Mac Screen"`, then on the Mac `init` and paste the six lines (Ctrl+D). The resolution is set to the Mac's own panel. Saved to `~/.config/macscreen/config`, which is read, never executed.
2. **Install Moonlight:** `install` (asks first; uses Homebrew if present).
3. **Pair:** `pair` shows a PIN; enter it in Apollo's web UI on Windows.
4. **Dock app:** `app` builds `~/Applications/MacScreen.app`.
5. **Check:** `doctor`.

### Daily use

Run `start` on Windows, then click **MacScreen** in the Dock (or `connect`). It streams 2560x1600 at 60 fps, 80 Mbps HEVC, with V-Sync and frame pacing, keeps the Mac awake and leaves sound on Windows. Quit with Ctrl+Option+Shift+Q; stats overlay with Ctrl+Option+Shift+S. In the Moonlight app itself, open **Mac Screen**, never **Desktop** (that mirrors the laptop's screen).

### Monitor (optional)

`monitor install` adds a per-user LaunchAgent (asks first; no admin, no network port). While a stream runs it logs Moonlight's CPU and memory, memory pressure, thermal state, power and Wi-Fi to `~/Library/Logs/MacScreen/` (14 days), records each session's frame-rate and latency summary, and notifies at most every 10 minutes about memory pressure, heat throttling, low battery or 2.4 GHz Wi-Fi. `dashboard` opens a local status page. `monitor status|uninstall` as expected.

## Security

- **Network:** Apollo 0.4.6 has an unpatched pairing bypass from the same network (CVE-2026-32253). `setup` therefore limits Apollo's firewall rules to the iPhone Personal Hotspot range (`172.20.10.0/28`): both machines join your phone's hotspot, and on any other network the Mac cannot connect, by design. Run `stop` when you are done.
- **Stream:** always encrypted; Apollo's web UI answers only on the PC itself.
- **Driver:** only a signed driver, installed normally. Secure Boot and driver signature checks stay on.
- **Background tasks:** the Windows guard runs from `C:\Program Files\MacScreen` and writes to `C:\ProgramData\MacScreen`; both are writable by administrators only. Neither background task opens a network port.
- **Wi-Fi profile:** keep shared networks (school, office, cafe) on Public in Windows. Private shares files with everyone on that network.
- **Secrets:** the scripts never read, store or print the Apollo password; the paired-device check reads only the device list.

## Tests

```powershell
Invoke-Pester windows\tests      # Pester 5+, Windows PowerShell 5.1
```

```bash
bash mac/tests/run.sh            # macOS, /bin/bash 3.2
```

Pure logic (config merging, display arrangement, guard decisions, log parsing, dashboard history, Moonlight stats) is tested with fixtures; the scripts that touch the system are thin wrappers around it.

## Layout

```
windows/
  macscreen.ps1        CLI
  MacScreen.psm1       setup, displays (Win32 via P/Invoke), doctor, guard, dashboard server
  MacScreenGuard.ps1   guard entry point for the scheduled task
  dashboard.html       dashboard page
  tests/               Pester tests and fixtures
mac/
  macscreen.sh         CLI
  lib.sh               pure helpers and parsers
  tests/               test runner and fixtures
```

## Limitations

- The Mac's panel is 60 Hz, so 60 fps is the ceiling there.
- Built and tested for one laptop pair; other GPUs and resolutions need the driver settings adjusted.
- Moonlight on macOS reports frame-rate statistics only when a session ends, so the Mac dashboard shows the last session, not live fps (the Windows dashboard shows live encoder fps).

## License

MIT, see [LICENSE](LICENSE). Apollo, Moonlight and the Virtual Display Driver are separate projects under their own licenses.
