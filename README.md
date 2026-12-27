# atvloadly Appleseum Patch

A self-contained patch for [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) that fixes Apple ID login failures (`Authentication SRP error -29004`, [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)) using a built-in pure-Go macOS ADI helper and AuthKit TLS relay, plus an optional standalone self-hosted Anisette v3 container.

Supports **Linux**, **OpenWrt**, **macOS**, and **Windows** (`amd64` / `arm64`).

---

## Platform Matrix

| Platform | Recommended Method | Optional Self-Hosted `:6969` URL | Native Desktop Support |
|---|---|---|---|
| **Linux** (x86_64 / arm64, Raspberry Pi, NAS) | `./setup.sh` (`docker-compose.yml`) | `./setup.sh --selfhosted-anisette` | — |
| **OpenWrt** (x86_64 / arm64 routers) | `./setup.sh` (`docker-compose.openwrt.yml`, host network) | `./setup.sh --selfhosted-anisette` | — |
| **macOS** (Intel / Apple Silicon) | `./setup.sh` (Docker Desktop) **or** `./setup.sh --native-mac` | `./setup.sh --selfhosted-anisette` | Yes (`atvloadly.app`) |
| **Windows 10/11** (x64 / arm64) | `.\setup.ps1` (Docker Desktop) **or** `.\setup.ps1 -NativeBuild` | `.\setup.ps1 -SelfHostedAnisette` | Yes (`atvloadly.exe`) |

---

## How to Setup

### 1. Linux (Ubuntu, Debian, Raspberry Pi, NAS)

1. Install & start `avahi-daemon` on the host (needed for Apple TV discovery):
   ```sh
   sudo apt-get update && sudo apt-get install -y avahi-daemon
   sudo systemctl enable --now avahi-daemon
   ```
2. Clone and run the setup script:
   ```sh
   git clone https://github.com/wiizzz786/avtloadly-patch.git
   cd avtloadly-patch
   ./setup.sh
   ```
3. Open **`http://<your-server-ip>:5533`**, leave **Anisette Server** at `http://127.0.0.1:6969`, and log in (wait **5–15 seconds** while the wrapper silently retries any initial `-29004` rejections until 2FA appears).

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
3. Open **`http://<router-ip>:5533`**.

---

### 3. macOS (Intel & Apple Silicon)

#### Option A — Docker Desktop
```sh
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
./setup.sh
```
`setup.sh` auto-detects macOS and uses `docker-compose.desktop.yml` (no Linux Avahi socket mounts). Open **`http://127.0.0.1:5533`** and add your Apple TV by its LAN IP (**Apple TV → Settings → Network**).

#### Option B — Native `atvloadly.app` (No Docker)
Requires Xcode Command Line Tools, Go, Rust (`cargo`), and `atvloadly.app` installed (`brew install --cask bitxeno/tap/atvloadly`):
```sh
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
./setup.sh --native-mac
```
This builds native `appleseum-anisette`, `plumesign`, and `plumesign-wrapper`, installs a background LaunchAgent (`com.appleseum.anisette` on `127.0.0.1:6969`), and patches `/Applications/atvloadly.app/Contents/Resources/bin/plumesign` (backing up the original as `plumesign.orig`). Open `atvloadly.app`, set **Settings → Anisette Server** to `http://127.0.0.1:6969`, clear old Anisette data, and log in.

---

### 4. Windows 10/11 (x64 & arm64)

#### Option A — Docker Desktop (PowerShell)
```powershell
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
.\setup.ps1
```
Uses `docker-compose.desktop.yml`. Open **`http://127.0.0.1:5533`** and add your Apple TV by its LAN IP.

#### Option B — Native Windows Desktop App (No Docker)
Requires `git`, `go`, `cargo` (Rust), and `python` in `PATH`:
```powershell
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
.\setup.ps1 -NativeBuild
```
This builds native `dist-windows\appleseum-anisette.exe`, `dist-windows\plumesign.exe` (wrapper), and `dist-windows\plumesign.real.exe` (patched engine). Start `appleseum-anisette.exe`, replace the stock `plumesign.exe` in your `atvloadly` installation folder with both `plumesign.exe` and `plumesign.real.exe`, and set **Anisette Server** in `atvloadly` to `http://127.0.0.1:6969`.

---

## Optional: Auto-Configured Self-Hosted Anisette v3 Container (`:6969`)

By default, the Appleseum ADI helper runs privately on loopback (`127.0.0.1:6969`) inside the single `atvloadly` container with no extra ports exposed.

If you want a **dedicated self-hosted Anisette v3 URL (`http://<your-ip>:6969`)** in its own container (for example, to share across `atvloadly`, SideStore, iloader, or other containers) and have `atvloadly` auto-configured to use it:

- **Linux / OpenWrt / macOS:**
  ```sh
  ./setup.sh --selfhosted-anisette
  ```
- **Windows (PowerShell):**
  ```powershell
  .\setup.ps1 -SelfHostedAnisette
  ```

This builds `Dockerfile.anisette`, starts `appleseum-anisette` on port `6969`, saves `COMPOSE_PROFILES=selfhosted-anisette` in `.env`, and automatically points `atvloadly` + `PLUME_GSA_URL` at it.

*(To run ONLY the standalone Anisette v3 container without `atvloadly`: `docker build -f Dockerfile.anisette -t appleseum-anisette . && docker run -d --name appleseum-anisette -p 6969:6969 --restart unless-stopped appleseum-anisette`.)*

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
git clone --depth 1 --branch v2.7.1-patch.23 https://github.com/bitxeno/PlumeImpactor
python3 apply-v4.py ./PlumeImpactor
cd PlumeImpactor && cargo build -p plumesign --release
```

`apply-v4.py` routes `GSA_ENDPOINT` through `PLUME_GSA_URL` (default `http://127.0.0.1:6969/grandslam/GsService2`), expecting `appleseum-anisette` at that URL.

---

## Configuration (Environment Variables)

| Variable | Default | Description |
|---|---|---|
| `ATVLOADLY_PORT` | `5533` | Host port for the `atvloadly` web UI. |
| `ATVLOADLY_DATA_DIR` | `./data` | Host path mounted to `/data` inside `atvloadly`. |
| `ANISETTE_PORT` | `6969` | Internal loopback port for the embedded helper (change if using `network_mode: host` and 6969 is busy). |
| `ANISETTE_URL` | *(empty)* | External self-hosted `appleseum-anisette` URL; skips the embedded helper and auto-points `atvloadly` there. |
| `EXPOSE_ANISETTE` | `false` | If `true`, binds the embedded helper to `0.0.0.0:${ANISETTE_PORT}` instead of loopback. |
| `ANISETTE_HOST_PORT` | `6969` | Host port mapped to the optional `appleseum-anisette` container. |
| `PLUMESIGN_MAX_RETRIES` | `24` | Max automatic retries on `-29004` / transient `502`/`503` during login. |
| `FORCE_LOCAL_ANISETTE` | `true` | Auto-writes `/data/PlumeImpactor/anisette.json` on startup. Set to `false` to manually override in the UI. |

---

## Troubleshooting

- **First build time:** ~3–5 min on x86_64, ~12–15 min on a Raspberry Pi 5 (nothing is installed on your host in Docker mode).
- **Check Appleseum ADI & retry logs:**
  ```sh
  docker exec atvloadly tail -n 30 /data/appleseum-adi.log
  ```
  *(Or `docker logs --tail 30 appleseum-anisette` when using `--selfhosted-anisette`.)*
- **Check `atvloadly` logs:** `docker logs --tail 50 atvloadly`
- **Ubuntu 24.04 AppArmor D-Bus error (`ScanServices failed`):** Keep `apparmor:unconfined` in `docker-compose.yml` so `atvloadly` can reach `/var/run/dbus` and `/var/run/avahi-daemon`.
- **Account cooldown:** After many failed logins before patching, Apple may temporarily soft-flag an account — wait a few hours or test with a fresh burner Apple ID.
- **Free Apple ID limits:** Up to 3 active apps per device and 10 App IDs per 7 days. Turn on **Remove Extensions** when installing `.ipa` files to save App ID slots.

---

## Credits & Disclaimer

- [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) & [`bitxeno/PlumeImpactor`](https://github.com/bitxeno/PlumeImpactor)
- [`hyperion-cs/appleseum`](https://github.com/hyperion-cs/appleseum) (Apache-2.0) — pure-Go ADI & AuthKit `httpx` implementation
- [`nab138/isideload`](https://github.com/nab138/isideload) & community findings on [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)

Unofficial community workaround provided as-is under the MIT License. Use a dedicated burner Apple ID for sideloading.
