# avtloadly-patch

> **Originally created by [bitxeno](https://github.com/bitxeno) ([`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly)).**

A patched build of [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) **v0.9.6** (with [`bitxeno/PlumeImpactor`](https://github.com/bitxeno/PlumeImpactor) **v2.7.1-patch.24**) that fixes Apple ID login failures (`Authentication SRP error -29004`, [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)) by auto-starting a local pure-Go macOS Anisette v3 server (`appleseum-anisette`) and AuthKit TLS relay right inside the Docker container.

Supports **Linux**, **OpenWrt**, **macOS**, and **Windows** (`amd64` / `arm64`).

---

## Out-of-the-Box Behavior

When you clone this repo, cd into it, and start the container (`./setup.sh`, `.\setup.ps1`, or `docker compose up -d`):
- **Prebuilt multi-arch Docker images (`linux/amd64` + `linux/arm64`)** are published automatically to GHCR (`ghcr.io/wiizzz786/avtloadly-patch:latest`), so setup takes ~5 seconds with automatic fallback to local source builds (`--build` / `-Build` to force building locally)
- **Automatic updates every 6 hours** are enabled by default (Watchtower in Docker mode, or a native updater for macOS/Windows; pass `--no-auto-update` / `-NoAutoUpdate` to opt out)
- **`avtloadly-patch`** (Docker container name kept as `atvloadly` for seamless upgrades) starts on port **`5533`** (`http://<your-ip>:5533`)
- **Your local self-hosted Anisette v3 server** auto-starts on port **`6969`** (`http://<your-ip>:6969`) — automatically wired into `avtloadly-patch` (`http://127.0.0.1:6969`), dynamically capturing Apple's live `X-Apple-I-MD-RINFO` during provisioning, and ready to use in SideStore, iloader, or other apps on your network
- Startup logs immediately print the exact URLs to use:
  ```text
  ==================================================================
    avtloadly-patch + Appleseum Anisette v3 started!
    (Originally based on bitxeno/atvloadly)
    avtloadly-patch Web UI: http://<your-ip>:5533
    Use this Anisette URL:  http://<your-ip>:6969
    (Inside container, auto-set to: http://127.0.0.1:6969)
  ==================================================================
  ```
  *(Pass `--private-anisette` / `-PrivateAnisette` or `EXPOSE_ANISETTE=false` if you prefer to keep Anisette private on loopback only.)*

---

## Platform Matrix

| Platform | Quick Command | Compose File | Native Desktop Option |
|---|---|---|---|
| **Linux** (x86_64 / arm64, Raspberry Pi, NAS) | `./setup.sh` | `docker-compose.yml` | — |
| **OpenWrt** (x86_64 / arm64 routers) | `./setup.sh` | `docker-compose.openwrt.yml` | — |
| **macOS** (Intel / Apple Silicon) | `./setup.sh` or double-click `install-macos.command` | `docker-compose.desktop.yml` | `./setup.sh --native-mac` (`atvloadly.app`) |
| **Windows 10/11** (x64 / arm64) | `.\setup.ps1` or double-click `install-windows.bat` | `docker-compose.desktop.yml` | `.\setup.ps1 -NativeBuild` (`atvloadly.exe`) |

---

## How to Setup

### 1. Linux (Ubuntu, Debian, Raspberry Pi, NAS)

1. Install & start `avahi-daemon` on the host (needed for Apple TV discovery):
   ```sh
   sudo apt-get update && sudo apt-get install -y avahi-daemon
   sudo systemctl enable --now avahi-daemon
   ```
2. Clone and start:
   ```sh
   git clone https://github.com/wiizzz786/avtloadly-patch.git
   cd avtloadly-patch
   ./setup.sh
   ```
   *(Or `docker compose up -d` directly to pull the prebuilt image, or `docker compose up -d --build` to compile locally — run `docker logs atvloadly` to see your URLs.)*
3. Open **`http://<your-server-ip>:5533`** and sign in — wait **5–15 seconds** after clicking Login while the wrapper silently retries any initial `-29004` rejections until 2FA appears.

---

### 2. OpenWrt (Routers with Docker)

1. Install and start `avahi-dbus-daemon` on OpenWrt:
   ```sh
   opkg update && opkg install avahi-dbus-daemon
   /etc/init.d/avahi-daemon enable
   /etc/init.d/avahi-daemon start
   ```
2. Clone and run `setup.sh` (POSIX `sh`/`ash` compatible — no `bash` needed; auto-detects `/etc/openwrt_release` and uses `docker-compose.openwrt.yml` with `network_mode: host`):
   ```sh
   git clone https://github.com/wiizzz786/avtloadly-patch.git
   cd avtloadly-patch
   ./setup.sh
   ```
3. Open **`http://<router-ip>:5533`** (and use **`http://<router-ip>:6969`** as your self-hosted Anisette URL if needed in other apps).

---

### 3. macOS (Intel & Apple Silicon)

#### Option A — Docker Desktop
```sh
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
./setup.sh
```
`setup.sh` auto-detects macOS and uses `docker-compose.desktop.yml`. Open **`http://127.0.0.1:5533`** and add your Apple TV by its LAN IP (**Apple TV → Settings → Network**).

#### Option B — Native `atvloadly.app` (No Docker)
Requires `atvloadly.app` (`brew install --cask bitxeno/tap/atvloadly`). The installer downloads prebuilt binaries from GitHub Releases (no Go or Rust needed). If the download fails, it builds from source (needs Xcode Command Line Tools, Go, and Rust):
```sh
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
./setup.sh --native-mac
```
Downloads `appleseum-anisette`, `plumesign` (wrapper), and `plumesign.real` (Intel or Apple Silicon), installs a LaunchAgent (`com.appleseum.anisette` on port `6969`), patches `/Applications/atvloadly.app/Contents/Resources/bin/plumesign` (original backed up as `plumesign.orig`), and sets up 6-hour auto-updates via `com.appleseum.autoupdate` (opt out with `--no-auto-update`). Set **Settings → Anisette Server** in `atvloadly.app` to `http://127.0.0.1:6969`, clear old Anisette data, and log in.

---

### 4. Windows 10/11 (x64 & arm64)

#### Option A — Docker Desktop (PowerShell)
```powershell
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
.\setup.ps1
```
Uses `docker-compose.desktop.yml`. Open the printed Web UI URL (`http://<your-ip>:5533`) and add your Apple TV by its LAN IP.

#### Option B — Native Windows Desktop App (No Docker)
Downloads prebuilt binaries from GitHub Releases (no Go or Rust needed). If the download fails, it builds from source (needs `git`, `go`, `cargo`, and `python` in `PATH`):
```powershell
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
.\setup.ps1 -NativeBuild
```
Places `dist-windows\appleseum-anisette.exe`, `dist-windows\plumesign.exe`, `dist-windows\plumesign.real.exe`, and `dist-windows\update-native.ps1`, and registers the 6-hour `AvtloadlyPatchAutoUpdate` Scheduled Task (opt out with `-NoAutoUpdate`). Start `appleseum-anisette.exe`, replace the stock `plumesign.exe` in your `atvloadly` folder with both `plumesign.exe` and `plumesign.real.exe`, and set **Anisette Server** in `atvloadly` to `http://127.0.0.1:6969`.

---

## Self-Test (`--doctor` / `-Doctor` & Live Apple Handshake)

Run one command to check the whole setup:
- **Linux / OpenWrt / macOS:** `./setup.sh --doctor` (add `--test-apple` for a live Apple provisioning handshake test — no Apple ID needed)
- **Windows (PowerShell):** `.\setup.ps1 -Doctor` (add `-TestApple` for the live Apple handshake test)

It loads your `.env`, checks Docker, Avahi/mDNS, the `atvloadly` container, Watchtower auto-update status (non-failing `[ OK ]` / `[INFO]`), Web UI `/api/version`, Anisette `/health` (including private loopback mode), the live `rinfo` value, and the last 200 log lines for login or Anisette errors. Passing `--test-apple` / `-TestApple` also calls `/v3/self_test` to run an end-to-end `midStartProvisioning` + `midFinishProvisioning` handshake against Apple's servers. If `.env` sets `ANISETTE_URL`, it checks that external `/health` URL instead of the local port. It prints `[ OK ]`, `[FAIL]`, `[WARN]`, or `[INFO]` for each check, and exits with code 1 if a check fails.

On macOS, `./setup.sh --native-mac --doctor` (or `--native-mac --doctor --test-apple`) checks the installed native binaries, saved release version, `com.appleseum.anisette` and `com.appleseum.autoupdate` LaunchAgents, and Anisette `/health` instead of Docker.

Re-running `./setup.sh` or `.\setup.ps1` keeps extra keys you added to `.env` (for example `ANISETTE_URL`, `AUTO_UPDATE_SCHEDULE`, or `PLUMESIGN_MAX_RETRIES`). Setup only rewrites the keys it manages.

---

## Automatic Updates (Enabled by Default)

Automatic updates run every **6 hours** by default when you install with `./setup.sh`, `.\setup.ps1`, `./setup.sh --native-mac`, or `.\setup.ps1 -NativeBuild`:

- **Docker (Linux / OpenWrt / macOS / Windows):** Starts Watchtower (`--profile auto-update`, default `AUTO_UPDATE_SCHEDULE="0 0 */6 * * *"`), updating only containers labeled `com.centurylinklabs.watchtower.enable=true` and cleaning up old images.
  - Opt out (and stop/remove any existing Watchtower container) with `./setup.sh --no-auto-update` or `.\setup.ps1 -NoAutoUpdate`.
  - `--auto-update` / `-AutoUpdate` are still accepted for compatibility; raw `docker compose` still uses `docker compose --profile auto-update up -d`.
- **Native macOS (`./setup.sh --native-mac`):** Installs `~/.local/bin/avtloadly-patch-updater` and the `com.appleseum.autoupdate` LaunchAgent (every 6 hours), which auto-updates from GitHub Releases and automatically re-patches `plumesign` if `atvloadly.app` updates.
  - Trigger an immediate check with `./setup.sh --native-mac --update-now`.
  - Opt out (and remove the LaunchAgent) with `./setup.sh --native-mac --no-auto-update`.
- **Native Windows (`.\setup.ps1 -NativeBuild`):** Installs `dist-windows\update-native.ps1` and registers the `AvtloadlyPatchAutoUpdate` Scheduled Task (every 6 hours).
  - Run `.\dist-windows\update-native.ps1` directly with optional `-AtvloadlyDir <path>` (saved for subsequent runs) and `-Force`.
  - Opt out (and remove the Scheduled Task) with `.\setup.ps1 -NativeBuild -NoAutoUpdate`.

---

## No-Terminal Launchers (macOS & Windows)

- **Windows:** Double-click **`install-windows.bat`** (automatically bypasses PowerShell's execution policy prompt and opens a menu for Docker + Auto-Updates, Native App + Auto-Updates, Self-Test + Live Apple Handshake, or Docker without Auto-Updates).
- **macOS:** Double-click **`install-macos.command`** in Finder for the same interactive menu (if macOS asks on first run, right-click → **Open**).

---

## Built-in Recovery and Retries

- **Anisette watchdog:** `entrypoint-appleseum.sh` restarts `appleseum-anisette` with exponential backoff (`1s` → `30s`, resetting after 10s uptime) if it exits, and caps `/data/appleseum-adi.log` on boot so logs never fill up disk. The container keeps running, and each restart is logged.
- **Gentler `-29004` backoff:** the wrapper retries up to 12 times with delays of 300 ms, 600 ms, 1.2 s, then 2 s (plus a little random jitter). It stops at once on account lock (`-20209`) or rate-limit (`429`/`too many requests`) errors, so Apple does not cool down the IP or account.

---

## Prebuilt Native Binaries (GitHub Releases)

Pushing a `v*` tag (or an automated release triggered by **Check Upstream Updates**) runs the **Build Native Binaries & Release** workflow. It builds and attaches these files to the GitHub Release:

- `native-macos-intel.tar.gz`: `appleseum-anisette`, `plumesign`, `plumesign.real` (x86_64)
- `native-macos-arm64.tar.gz`: same three files (Apple Silicon)
- `native-windows-x64.zip`: `appleseum-anisette.exe`, `plumesign.exe`, `plumesign.real.exe`

`./setup.sh --native-mac` and `.\setup.ps1 -NativeBuild` download the matching file from the latest release first, so users do not need Go or Rust.

---

## Automatic Upstream Update Checks

The **Check Upstream Updates** workflow (`.github/workflows/upstream-watch.yml`) runs every **6 hours** (`17 */6 * * *`) and on manual dispatch (with an optional `dry_run` mode). It checks all upstream sources:

- `bitxeno/atvloadly` (latest release tag, verified to exist on Docker Hub before bumping)
- `bitxeno/PlumeImpactor` / `plumesign` (latest release including prereleases)
- `hyperion-cs/appleseum` (latest commit touching `applekit/`)
- `alpine` 3.x base image in `Dockerfile.anisette`
- `node` Active LTS base image in `Dockerfile` (verified on Docker Hub; `ubuntu:22.04` remains pinned for glibc compatibility)
- Weekly **Dependabot** updates for GitHub Actions (`.github/dependabot.yml`)

When an update is detected, the workflow runs full pre-push verification: shell/Python syntax checks, unit tests, `docker compose config` validation across all compose files and profiles, `apply-v4.py` and `patch-ui.py` clean apply + idempotency checks, `go vet` / `go test`, and Docker smoke builds. If **all checks pass**, it automatically commits to `main`, tags the next semver release (`vX.Y.Z`), and invokes `docker-publish.yml` and `native-release.yml` via `workflow_call` (no custom PAT needed). If **any check fails**, it opens or updates a pull request (`chore/upstream-update`) instead of breaking `main`.

---

## Standalone Anisette-Only Container (Optional)

If you ONLY want the pure-Go Appleseum Anisette v3 server without `atvloadly` (also published at `ghcr.io/wiizzz786/avtloadly-patch/anisette:latest`):
```sh
docker compose --profile standalone-anisette up -d appleseum-anisette
```
*(Add `--build` to compile locally.)* Your Anisette v3 URL will be live at **`http://<your-ip>:6969`**.

---

## Upgrading an Existing `atvloadly` Setup (Keep Paired Devices & Apps)

Stop and remove your old `atvloadly` container (keep its `data` folder), then point `setup` at your existing data directory:

- **Linux / OpenWrt / macOS:**
  ```sh
  docker stop atvloadly && docker rm atvloadly
  ./setup.sh --data-dir /path/to/your/existing/atvloadly/data --reset-anisette
  ```
- **Windows (PowerShell):**
  ```powershell
  docker stop atvloadly; docker rm atvloadly
  .\setup.ps1 -DataDir "C:\path\to\your\existing\atvloadly\data" -ResetAnisette
  ```

---

## Applying Only the `PlumeImpactor` Source Patch (`apply-v4.py`)

```sh
git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor
python3 apply-v4.py ./PlumeImpactor
cd PlumeImpactor && cargo build -p plumesign --release
```

`apply-v4.py` routes `GSA_ENDPOINT` through `PLUME_GSA_URL` (default `http://127.0.0.1:6969/grandslam/GsService2`) and makes `plumesign account login` retry `-29004` with a fresh device identity. Run it again on the same tree to check the patch: existing changes are skipped, missing targets fail with a clear message.

---

## Configuration (Environment Variables)

| Variable | Default | Description |
|---|---|---|
| `HOST_IP` | *(auto in `setup`)* | Displayed in the startup banner (`Use this Anisette URL: http://<HOST_IP>:6969`). |
| `ATVLOADLY_PORT` | `5533` | Host port for the `atvloadly` web UI. |
| `ATVLOADLY_DATA_DIR` | `./data` | Host path mounted to `/data` inside `atvloadly`. |
| `ANISETTE_PORT` | `6969` | Port for the built-in Appleseum Anisette v3 server inside the container. |
| `ANISETTE_HOST_PORT` | `6969` | Host port mapped to the built-in Anisette v3 server. |
| `EXPOSE_ANISETTE` | `true` | `true` binds `0.0.0.0:6969` (usable on LAN); `false` keeps Anisette private on container loopback `127.0.0.1:6969`. |
| `ANISETTE_URL` | *(empty)* | Optional external `appleseum-anisette` URL; skips starting the built-in helper. |
| `PLUMESIGN_MAX_RETRIES` | `12` | Max login attempts the wrapper makes on `-29004` / transient `502`/`503`/network errors. |
| `PLUMESIGN_LOGIN_ATTEMPTS` | `12` | Max `-29004` retries inside `plumesign.real` when it runs without the wrapper. The wrapper sets it to `1` and keeps its own loop. |
| `FORCE_LOCAL_ANISETTE` | `true` | Auto-writes `/data/PlumeImpactor/anisette.json` on startup. |
| `AUTO_UPDATE_SCHEDULE` | `0 0 */6 * * *` | 6-field cron schedule used by Watchtower for Docker auto-updates (default: every 6 hours). |

---

## Troubleshooting

- **First build time (only if building locally with `--build`):** ~3–5 min on x86_64, ~12–15 min on a Raspberry Pi 5; pulling the prebuilt GHCR image takes ~5 seconds (nothing is installed on your host in Docker mode).
- **See your startup URLs again:** `docker logs atvloadly | head -n 15`
- **Check Appleseum ADI & retry logs:** `docker exec atvloadly tail -n 30 /data/appleseum-adi.log`
- **Run the self-test:** `./setup.sh --doctor`
- **Check container health:** `docker ps --filter name=atvloadly` (checks both `atvloadly` and `appleseum-anisette` `/health`)
- **Ubuntu 24.04 AppArmor D-Bus error (`ScanServices failed`):** Keep `apparmor:unconfined` in `docker-compose.yml` so `atvloadly` can reach `/var/run/dbus` and `/var/run/avahi-daemon`.
- **Account cooldown:** After many failed logins before patching, Apple may temporarily soft-flag an account — wait a few hours or test with a fresh burner Apple ID.
- **Free Apple ID limits:** Up to 3 active apps per device and 10 App IDs per 7 days. Turn on **Remove Extensions** when installing `.ipa` files to save App ID slots.

---

## Credits & Attribution

- **Original app & upstream maintainer:** [**bitxeno**](https://github.com/bitxeno) — [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) & [`bitxeno/PlumeImpactor`](https://github.com/bitxeno/PlumeImpactor)
- **Appleseum ADI & AuthKit TLS engine:** [**hyperion-cs**](https://github.com/hyperion-cs) — [`hyperion-cs/appleseum`](https://github.com/hyperion-cs/appleseum) (Apache-2.0)
- **Community research:** [`nab138/isideload`](https://github.com/nab138/isideload) & contributors on [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)
- **Patch, self-hosted Anisette packaging & CI:** [**wiizzz786**](https://github.com/wiizzz786) — [`wiizzz786/avtloadly-patch`](https://github.com/wiizzz786/avtloadly-patch)

Unofficial community patch provided as-is under the MIT License. All credit for the original `atvloadly` application belongs to `bitxeno`. Use a dedicated burner Apple ID for sideloading.
