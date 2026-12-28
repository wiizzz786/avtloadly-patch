#!/usr/bin/env python3
"""
Source patch for bitxeno/PlumeImpactor (tested on v2.7.1-patch.24).

Usage:
    python3 apply-v4.py /path/to/PlumeImpactor

Changes applied:
1. Routes GrandSlam GsService2 through PLUME_GSA_URL (defaulting to the local
   loopback Appleseum AuthKit TLS relay: http://127.0.0.1:6969/grandslam/GsService2).
2. Forwards the live X-Apple-I-MD-RINFO from midFinishProvisioning to the
   anisette server, so the server can report Apple's dynamic rinfo value.
3. On -29004, resets the account's anisette identity, waits a progressive
   delay (300ms doubling to 2s) and retries login (PLUMESIGN_LOGIN_ATTEMPTS,
   default 12), because Apple now refuses most freshly provisioned identities.
   Lock and rate-limit errors stop at once.

The script is idempotent: run it again on an already patched tree and it
skips each change that is present.

The Xcode identity, serial number and app headers (-20970 / -29004 fixes) are
part of upstream v2.7.1-patch.24 and need no local patch.
"""
from __future__ import annotations

import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path("/src")

applied = 0
skipped = 0


def patch(rel_path: str, replacements: list[tuple[str, str]]) -> None:
    global applied, skipped
    p = ROOT / rel_path
    if not p.is_file():
        raise SystemExit(f"Missing file: {p} (wrong PlumeImpactor version?)")
    s = p.read_text()
    for index, (old, new) in enumerate(replacements, 1):
        if new in s:
            skipped += 1
        elif old in s:
            s = s.replace(old, new, 1)
            applied += 1
        else:
            raise SystemExit(
                f"Patch target {index} not found in {p}. "
                "Use the tested PlumeImpactor branch (v2.7.1-patch.24)."
            )
    p.write_text(s)


# 1. remote_anisette_v3.rs: forward Apple's dynamic X-Apple-I-MD-RINFO from
#    midFinishProvisioning over the provisioning websocket.
patch("3rdparty/omnisette/src/remote_anisette_v3.rs", [
    (
'''fn parse_finish_provisioning_response(
    http_status: reqwest::StatusCode,
    body: &str,
) -> Result<(String, String), AnisetteError> {
    const STAGE: &str = "midFinishProvisioning";''',
'''fn parse_finish_provisioning_rinfo(body: &str) -> Option<String> {
    let value: plist::Value = plist::from_bytes(body.as_bytes()).ok()?;
    let payload = value.as_dictionary()?.get("Response")?.as_dictionary()?;
    match payload.get("X-Apple-I-MD-RINFO") {
        Some(plist::Value::Integer(n)) => n
            .as_unsigned()
            .map(|u| u.to_string())
            .or_else(|| n.as_signed().map(|s| s.to_string())),
        Some(plist::Value::String(s)) if !s.trim().is_empty() => Some(s.trim().to_string()),
        _ => None,
    }
}

fn parse_finish_provisioning_response(
    http_status: reqwest::StatusCode,
    body: &str,
) -> Result<(String, String), AnisetteError> {
    const STAGE: &str = "midFinishProvisioning";'''
    ),
    (
'''                        let (ptm, tk) = parse_finish_provisioning_response(http_status, &text)?;

                        debug!("GiveEndProvisioningData");

                        #[derive(Serialize)]
                        struct EndProvisioning<'t> {
                            ptm: &'t str,
                            tk: &'t str,
                        }
                        let end_provisioning = EndProvisioning { ptm: &ptm, tk: &tk };''',
'''                        let (ptm, tk) = parse_finish_provisioning_response(http_status, &text)?;
                        let rinfo = parse_finish_provisioning_rinfo(&text);

                        debug!("GiveEndProvisioningData");

                        #[derive(Serialize)]
                        struct EndProvisioning<'t> {
                            ptm: &'t str,
                            tk: &'t str,
                            #[serde(skip_serializing_if = "Option::is_none")]
                            rinfo: Option<String>,
                        }
                        let end_provisioning = EndProvisioning {
                            ptm: &ptm,
                            tk: &tk,
                            rinfo,
                        };'''
    ),
])

# 2. auth/mod.rs: configurable GSA_ENDPOINT via PLUME_GSA_URL env var
patch("crates/plume_core/src/auth/mod.rs", [
    (
        'const GSA_ENDPOINT: &str = "https://gsa.apple.com/grandslam/GsService2";',
'''const GSA_ENDPOINT: &str = "http://127.0.0.1:6969/grandslam/GsService2";

pub(crate) fn gsa_endpoint() -> String {
    std::env::var("PLUME_GSA_URL").unwrap_or_else(|_| GSA_ENDPOINT.to_string())
}'''
    ),
])

# 3. login.rs: use gsa_endpoint() for the SRP init and complete requests
patch("crates/plume_core/src/auth/account/login.rs", [
    (
'''use crate::auth::{
    APPLE_SERIAL_NUMBER, Account, ChallengeRequest, ChallengeRequestBody, GSA_ENDPOINT,
    InitRequest, InitRequestBody, LoginState, RequestHeader, TrustedPhoneNumber, TwoFactorAction,
    TwoFactorMethod, TwoFactorRequest,
};''',
'''use crate::auth::{
    APPLE_SERIAL_NUMBER, Account, ChallengeRequest, ChallengeRequestBody, InitRequest,
    InitRequestBody, LoginState, RequestHeader, TrustedPhoneNumber, TwoFactorAction,
    TwoFactorMethod, TwoFactorRequest,
};'''
    ),
    (
        ".post(GSA_ENDPOINT)\n            .headers(gsa_headers.clone())",
        ".post(crate::auth::gsa_endpoint())\n            .headers(gsa_headers.clone())",
    ),
    (
        ".post(GSA_ENDPOINT)\n            .headers(gsa_headers)",
        ".post(crate::auth::gsa_endpoint())\n            .headers(gsa_headers)",
    ),
])

# 4. token.rs: use gsa_endpoint() for the app token request
patch("crates/plume_core/src/auth/account/token.rs", [
    (
'''use crate::auth::{
    APPLE_SERIAL_NUMBER, Account, AppToken, AuthTokenRequest, AuthTokenRequestBody, GSA_ENDPOINT,
    RequestHeader,
};''',
'''use crate::auth::{
    APPLE_SERIAL_NUMBER, Account, AppToken, AuthTokenRequest, AuthTokenRequestBody, RequestHeader,
};'''
    ),
    (
        ".post(GSA_ENDPOINT)",
        ".post(crate::auth::gsa_endpoint())",
    ),
])

# 5. account.rs: on -29004, reset the account's anisette identity and retry login
patch("apps/plumesign/src/commands/account.rs", [
    (
'''    // The email is the account key in `accounts.json` and is known before
    // login, so the state can go straight into its final directory.
    let anisette_config = crate::commands::anisette::build(&username, true);

    let password = if let Some(pass) = args.password {''',
'''    // The email is the account key in `accounts.json` and is known before
    // login, so the state can go straight into its final directory.
    let password = if let Some(pass) = args.password {'''
    ),
    (
'''    let login_closure = || -> std::result::Result<(String, String), String> {
        std::result::Result::Ok((username.clone(), password.clone()))
    };

    println!("Logging in...");
    let logged_in = Account::login(login_closure, tfa_closure, anisette_config).await?;''',
'''    let login_closure = || -> std::result::Result<(String, String), String> {
        std::result::Result::Ok((username.clone(), password.clone()))
    };

    println!("Logging in...");
    let max_attempts: u32 = std::env::var("PLUMESIGN_LOGIN_ATTEMPTS")
        .ok()
        .and_then(|v| v.parse().ok())
        .filter(|n| (1..=64).contains(n))
        .unwrap_or(12);
    let data_root = get_data_path();
    let mut attempt = 1;
    let logged_in = loop {
        let anisette_config = crate::commands::anisette::build(&username, true);
        match Account::login(&login_closure, &tfa_closure, anisette_config).await {
            std::result::Result::Ok(account) => break account,
            Err(plume_core::Error::AuthSrpWithMessage(-29004, _)) if attempt < max_attempts => {
                log::info!(
                    "Apple refused this device identity (-29004, attempt {}/{}); trying a new one...",
                    attempt, max_attempts
                );
                plume_store::anisette_paths::reset_account_state(&data_root, &username)?;
                let shift = (attempt - 1).min(3);
                let delay_ms = 300u64.saturating_mul(1u64 << shift).min(2000);
                let jitter = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| u64::from(d.subsec_nanos()) % 100)
                    .unwrap_or(0);
                std::thread::sleep(std::time::Duration::from_millis(delay_ms + jitter));
                attempt += 1;
            }
            Err(e) => return Err(e.into()),
        }
    };'''
    ),
])

print(f"Patch ready: {applied} change(s) applied, {skipped} already applied.")
