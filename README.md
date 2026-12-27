# atvloadly Appleseum Patch (Fix for SRP Error `-29004`)

A self-contained Docker patch for [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) that resolves Apple ID login failures caused by **`Authentication SRP error -29004: This action could not be completed due to possible environment mismatch`** ([bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)) — without needing any external public Anisette server or extra container.

Supports both **`linux/amd64`** (x86_64) and **`linux/arm64`** (Raspberry Pi 4/5, ARM servers).

---

## Why This Works

Apple's GrandSlam servers frequently reject logins from stock `atvloadly` (`plumesign`) and shared public Anisette servers with `-29004` / `-29003`. This patch bundles four fixes inside a **single `atvloadly` container**:

1. **Embedded Pure-Go macOS ADI (`appleseum-anisette`)**: Wraps [`hyperion-cs/appleseum`](https://github.com/hyperion-cs/appleseum)'s pure-Go `applekit/internal/adi` in a lightweight Anisette v3 server running strictly on container loopback (`127.0.0.1:6969`, ~6 MB RAM, no port exposed). No Android `libCoreADI.so` emulation and no shared public servers.
2. **AuthKit TLS GrandSlam Relay**: Forwards `plumesign`'s GrandSlam requests (`init`, `complete`, `apptokens`) through Appleseum's `httpx` client (`utls` macOS AuthKit TLS fingerprint, `X-Apple-I-MD*` HTTP headers, and a TTL-cleaned per-device cookie jar).
3. **Patched `plumesign` (`apply-v4.py`)**: Updates `bitxeno/PlumeImpactor` headers and CPD (`Darwin/27.2.0`, `X-Apple-I-SRL-NO`, `X-Xcode-Version: 27.0`, `capp: Xcode`, `loc: en_US`) and routes GrandSlam requests through `PLUME_GSA_URL`.
4. **Automatic `-29004` / `503` Retry (`plumesign-wrapper`)**: Apple probabilistically rejects some brand-new machine identities on the first attempt. The wrapper automatically clears fresh Anisette state and retries with jittered backoff (up to 24 attempts, ~5–15 seconds total) while passing interactive 2FA prompts straight through to `atvloadly`.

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

### Option 1: Fresh Install (Recommended)

1. **Clone this repository:**
   ```sh
   git clone https://github.com/wiizzz786/avtloadly-patch.git
   cd avtloadly-patch
   ```

2. **Build and start the container:**
   ```sh
   docker compose up -d --build
   ```
   > **Note:** The first build compiles `plumesign` (Rust) and the Appleseum helper (Go) inside temporary build stages (~3–5 min on x86_64, ~12–15 min on a Raspberry Pi 5). Nothing is installed on your host system.

3. **Open the web UI:**
   Visit `http://<your-server-ip>:5533` in your browser.
   - Leave **Settings → Anisette Server** set to `http://127.0.0.1:6969` (configured automatically).
   - Pair your Apple TV and sign in with your Apple ID.
   - After clicking **Login**, wait **5–15 seconds** while the wrapper silently retries any initial `-29004` responses until Apple accepts the fresh machine identity and shows the 2FA prompt.

---

### Option 2: Upgrade an Existing `atvloadly` Setup (Keep Paired Devices & Apps)

If you already have an `atvloadly` container with a `./data` directory:

1. Stop your existing `atvloadly` container:
   ```sh
   docker stop atvloadly && docker rm atvloadly
   ```
2. Clone this repository and copy (or symlink/point) your existing `data` folder in `docker-compose.yml`:
   ```yaml
   volumes:
     - /path/to/your/existing/atvloadly/data:/data
   ```
3. Build and start:
   ```sh
   docker compose up -d --build
   ```
4. Clear any old cached Anisette state from previous failed servers before logging in:
   ```sh
   docker exec atvloadly sh -c 'rm -rf /data/PlumeImpactor/anisette/*'
   ```
5. Open `http://<your-server-ip>:5533` and sign in. Your paired Apple TVs and installed apps are preserved.

---

### Option 3: Apply Only the `PlumeImpactor` Source Patch (`apply-v4.py`)

If you want to build `plumesign` yourself from [`bitxeno/PlumeImpactor`](https://github.com/bitxeno/PlumeImpactor):

```sh
git clone --depth 1 --branch v2.7.1-patch.23 https://github.com/bitxeno/PlumeImpactor
python3 apply-v4.py ./PlumeImpactor
cd PlumeImpactor && cargo build -p plumesign --release
```

Note that `apply-v4.py` alone points `GSA_ENDPOINT` at `http://127.0.0.1:6969/grandslam/GsService2` (overridable via `PLUME_GSA_URL`), which expects `appleseum-anisette` to be running locally.

---

## Configuration (Environment Variables)

| Variable | Default | Description |
|---|---|---|
| `ANISETTE_PORT` | `6969` | Internal loopback port for `appleseum-anisette`. Change this if using `network_mode: host` and port `6969` is already occupied. |
| `PLUMESIGN_MAX_RETRIES` | `24` | Maximum automatic retry attempts when Apple returns `-29004` or HTTP `503` during fresh-identity login. |
| `FORCE_LOCAL_ANISETTE` | `true` | Automatically ensures `/data/PlumeImpactor/anisette.json` points at `http://127.0.0.1:${ANISETTE_PORT}` on container start. Set to `false` to manually override the Anisette URL in the UI. |

---

## Troubleshooting

- **Check embedded Appleseum ADI & GSA relay logs:**
  ```sh
  docker exec atvloadly tail -n 30 /data/appleseum-adi.log
  ```
- **Check `atvloadly` logs:**
  ```sh
  docker logs --tail 50 atvloadly
  ```
- **Apple TV discovery / D-Bus AppArmor errors on Ubuntu 24.04:**
  Keep `apparmor:unconfined` under `security_opt` in `docker-compose.yml` so the container can communicate with the host's `/var/run/dbus` and `/var/run/avahi-daemon` sockets.
- **Account cooldown:** If you attempted dozens of failed logins before switching to this patch, Apple may temporarily soft-flag the account. Wait a couple of hours or test with a fresh burner Apple ID.
- **Free Apple ID limits:** Free Apple IDs are limited to 3 active apps per device and 10 App IDs per 7 days (turn on **Remove Extensions** when installing `.ipa` files to save App IDs).

---

## Credits & Disclaimer

- [`bitxeno/atvloadly`](https://github.com/bitxeno/atvloadly) & [`bitxeno/PlumeImpactor`](https://github.com/bitxeno/PlumeImpactor)
- [`hyperion-cs/appleseum`](https://github.com/hyperion-cs/appleseum) (Apache-2.0) — pure-Go ADI & AuthKit `httpx` implementation
- [`nab138/isideload`](https://github.com/nab138/isideload) & community findings on [bitxeno/atvloadly#344](https://github.com/bitxeno/atvloadly/issues/344)

This is an unofficial community workaround provided as-is under the MIT License. Use a dedicated burner Apple ID for sideloading.
