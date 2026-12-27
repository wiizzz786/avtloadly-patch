# atvloadly Appleseum Patch 

A self-contained Docker patch for [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) that fixes Apple ID login failures (`Authentication SRP error -29004`, [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)) using a built-in pure-Go macOS ADI helper, plus an optional standalone self-hosted Anisette v3 container.

Supports both **`linux/amd64`** (x86_64) and **`linux/arm64`** (Raspberry Pi 4/5, ARM servers).

---

## Why This Works

Apple's GrandSlam servers frequently reject logins from stock `atvloadly` (`plumesign`) and shared public Anisette servers with `-29004` / `-29003`. This patch bundles four fixes inside a **single `atvloadly` container**:

---

## Prerequisites

- **Docker** and **Docker Compose** (`docker compose`)
- **`avahi-daemon`** running on the Linux host (required by `atvloadly` for Apple TV discovery):
  ```sh
  sudo apt-get update && sudo apt-get install -y avahi-daemon
  sudo systemctl enable --now avahi-daemon
  ```

---

## How to Setup

### Option 1: Single Self-Contained Container (Recommended / Default)

Runs everything inside **one `atvloadly` container** with the Appleseum Anisette helper bound privately to `127.0.0.1:6969` (no extra container, no extra port exposed):

```sh
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
./setup.sh
```
*(Or simply `docker compose up -d --build`.)*

> **Build time:** The first build compiles `plumesign` (Rust) and the Appleseum helpers (Go) inside temporary Docker stages (~3–5 min on x86_64, ~12–15 min on a Raspberry Pi 5). Nothing is installed on your host.

Open **`http://<your-server-ip>:5533`** in your browser:
- Leave **Settings → Anisette Server** at `http://127.0.0.1:6969` (auto-configured).
- Click **Login** and wait **5–15 seconds** while the wrapper silently retries any initial `-29004` rejections until 2FA appears.

---

### Option 2: Optional Auto-Configured Self-Hosted Anisette v3 Container (`:6969`)

If you also want a **dedicated self-hosted Anisette v3 URL** (`http://<your-server-ip>:6969`) running in its own Docker container — so you can share it with other apps on your network (e.g., SideStore, iloader, or other containers) while `atvloadly` auto-connects to it:

```sh
git clone https://github.com/wiizzz786/avtloadly-patch.git
cd avtloadly-patch
./setup.sh --selfhosted-anisette
```

What `--selfhosted-anisette` does automatically:
- Builds and starts a dedicated `appleseum-anisette` container (from `Dockerfile.anisette`) listening on port **`6969`** (`http://<your-server-ip>:6969`).
- Saves your choice in `.env` (`COMPOSE_PROFILES=selfhosted-anisette`, `ANISETTE_URL=http://appleseum-anisette:6969`).
- Automatically configures `atvloadly`'s Anisette URL and `PLUME_GSA_URL` to use `http://appleseum-anisette:6969` (without running a duplicate helper inside `atvloadly`).

*(You can also run only the standalone Anisette container without `atvloadly`: `docker build -f Dockerfile.anisette -t appleseum-anisette . && docker run -d --name appleseum-anisette -p 6969:6969 --restart unless-stopped appleseum-anisette`.)*

---

### Option 3: Upgrade an Existing `atvloadly` Setup (Keep Paired Apple TVs & Apps)

1. Stop and remove your old `atvloadly` container (keep its `data` folder!):
   ```sh
   docker stop atvloadly && docker rm atvloadly
   ```
2. Run `setup.sh` pointing at your existing data directory and clearing stale Anisette cache:
   ```sh
   git clone https://github.com/wiizzz786/avtloadly-patch.git
   cd avtloadly-patch
   ./setup.sh --data-dir /path/to/your/existing/atvloadly/data --reset-anisette
   ```
   *(Add `--selfhosted-anisette` if you also want the standalone `:6969` container.)*
3. Open `http://<your-server-ip>:5533` and sign in — your paired Apple TVs and installed apps stay intact.

---

### Option 4: Apply Only the `PlumeImpactor` Source Patch (`apply-v4.py`)

```sh
git clone --depth 1 --branch v2.7.1-patch.23 https://github.com/bitxeno/PlumeImpactor
python3 apply-v4.py ./PlumeImpactor
cd PlumeImpactor && cargo build -p plumesign --release
```

`apply-v4.py` makes `GSA_ENDPOINT` read `PLUME_GSA_URL` (default `http://127.0.0.1:6969/grandslam/GsService2`), expecting `appleseum-anisette` at that address.

---

## Configuration (Environment Variables)

| Variable | Default | Description |
|---|---|---|
| `ATVLOADLY_PORT` | `5533` | Host port for the `atvloadly` web UI. |
| `ATVLOADLY_DATA_DIR` | `./data` | Host path mounted to `/data` inside `atvloadly`. |
| `ANISETTE_PORT` | `6969` | Internal loopback port for the embedded helper (change if using `network_mode: host` and 6969 is busy). |
| `ANISETTE_URL` | *(empty)* | Set to an external self-hosted `appleseum-anisette` URL (e.g. `http://appleseum-anisette:6969`) to skip the embedded helper and auto-point `atvloadly` there. |
| `EXPOSE_ANISETTE` | `false` | If `true`, binds the embedded helper to `0.0.0.0:${ANISETTE_PORT}` instead of loopback. |
| `ANISETTE_HOST_PORT` | `6969` | Host port mapped to the optional `appleseum-anisette` container. |
| `PLUMESIGN_MAX_RETRIES` | `24` | Max automatic retries on `-29004` / transient `502`/`503` during login. |
| `FORCE_LOCAL_ANISETTE` | `true` | Auto-writes `/data/PlumeImpactor/anisette.json` on startup. Set to `false` to manually override the Anisette server in the UI. |

---

## Troubleshooting

- **Check embedded Appleseum ADI & retry logs:**
  ```sh
  docker exec atvloadly tail -n 30 /data/appleseum-adi.log
  ```
  *(Or `docker logs --tail 30 appleseum-anisette` if using `--selfhosted-anisette`.)*
- **Check `atvloadly` logs:**
  ```sh
  docker logs --tail 50 atvloadly
  ```
- **Check container health:**
  ```sh
  docker ps --filter name=atvloadly
  ```
- **Ubuntu 24.04 AppArmor D-Bus error (`ScanServices failed`):**
  Keep `apparmor:unconfined` in `docker-compose.yml` so `atvloadly` can talk to `/var/run/dbus` and `/var/run/avahi-daemon`.
- **Account cooldown:** If you attempted many failed logins before installing this patch, Apple may temporarily soft-flag that Apple ID. Wait a few hours or test with a fresh burner Apple ID.
- **Free Apple ID limits:** Up to 3 active apps per device and 10 App IDs per 7 days. Enable **Remove Extensions** when installing `.ipa` files to save App ID slots.

---

## Credits & Disclaimer

- [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) & [`bitxeno/PlumeImpactor`](https://github.com/bitxeno/PlumeImpactor)
- [`hyperion-cs/appleseum`](https://github.com/hyperion-cs/appleseum) (Apache-2.0) — pure-Go ADI & AuthKit `httpx` implementation
- [`nab138/isideload`](https://github.com/nab138/isideload) & community findings on [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)

Unofficial community workaround provided as-is under the MIT License. Always use a dedicated burner Apple ID for sideloading.
