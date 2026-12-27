#!/usr/bin/env python3
"""
Source patch for bitxeno/PlumeImpactor (tested on v2.7.1-patch.23).

Usage:
    python3 apply-v4.py /path/to/PlumeImpactor

Changes applied:
1. Forces MacBookPro17,1 / Mac OS X 27.2.1 / Darwin 27.2.0 identity so the
   provisioned identity always matches the login User-Agent.
2. Aligns GrandSlam login & app-token headers and CPD fields with iloader v2.4.8
   (Xcode 27.0, X-Apple-I-SRL-NO, capp=Xcode, loc=en_US, Accept, Connection).
3. Routes GrandSlam GsService2 through PLUME_GSA_URL (defaulting to the local
   loopback Appleseum AuthKit TLS relay: http://127.0.0.1:6969/grandslam/GsService2).
"""
import pathlib
import sys

ROOT = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path("/src")


def patch(rel_path: str, replacements: list[tuple[str, str]]) -> None:
    p = ROOT / rel_path
    s = p.read_text()
    for old, new in replacements:
        assert old in s, f"Missing target in {p}:\n{old}"
        s = s.replace(old, new, 1)
    p.write_text(s)


# 1. remote_anisette_v3.rs: always force MacBookPro17,1 / Mac OS X 27.2.1 / Darwin 27.2.0
#    and forward Apple's dynamic X-Apple-I-MD-RINFO from midFinishProvisioning over WS.
patch("3rdparty/omnisette/src/remote_anisette_v3.rs", [
    (
'''fn provisioning_identity(info: AnisetteClientInfo) -> AnisetteClientInfo {
    if !writes_os_as_macos(&info.client_info) {
        return info;
    }
    warn!(
        "Anisette server advertises {}, which Apple refuses at login; using {} instead",
        info.client_info, MAC_OS_X_CLIENT_INFO
    );''',
'''fn provisioning_identity(info: AnisetteClientInfo) -> AnisetteClientInfo {
    warn!(
        "[v4] Anisette server advertises {}; forcing {}",
        info.client_info, MAC_OS_X_CLIENT_INFO
    );'''
    ),
    (
'''fn parse_finish_provisioning_response(
    http_status: reqwest::StatusCode,
    body: &str,
) -> Result<(String, String), AnisetteError> {''',
'''fn parse_finish_provisioning_rinfo(body: &str) -> Option<String> {
    let val = plist::Value::from_reader(Cursor::new(body.as_bytes())).ok()?;
    let resp = val.as_dictionary()?.get("Response")?.as_dictionary()?;
    match resp.get("X-Apple-I-MD-RINFO") {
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
) -> Result<(String, String), AnisetteError> {'''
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
}''',
    ),
])

# 3. anisette_data.rs: Xcode 27.0, loc=en_US, capp=Xcode
patch("crates/plume_core/src/auth/anisette_data.rs", [
    (
        'headers.insert("X-Xcode-Version".to_owned(), "11.2 (11B41)".to_owned());',
        'headers.insert("X-Xcode-Version".to_owned(), "27.0 (27A5218g)".to_owned());',
    ),
    (
'''            headers.insert("loc".to_owned(), "en_GB".to_owned());
            headers.insert("pbe".to_owned(), "false".to_owned());
            headers.insert("prkgen".to_owned(), "true".to_owned());
            headers.insert("svct".to_owned(), "iCloud".to_owned());''',
'''            headers.insert("loc".to_owned(), "en_US".to_owned());
            headers.insert("pbe".to_owned(), "false".to_owned());
            headers.insert("prkgen".to_owned(), "true".to_owned());
            headers.insert("svct".to_owned(), "iCloud".to_owned());
            headers.insert("capp".to_owned(), "Xcode".to_owned());'''
    ),
])

# 4. login.rs: match iloader v2.4.8 headers, strip X-Apple-I-SRL-NO from cpd, use gsa_endpoint()
patch("crates/plume_core/src/auth/account/login.rs", [
    (
'''    headers.insert("Accept", HeaderValue::from_static("*/*"));
    headers.insert(
        "User-Agent",
        HeaderValue::from_static("akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0"),
    );
    headers.insert(
        "X-MMe-Client-Info",
        HeaderValue::from_str(client_info).unwrap(),
    );''',
'''    headers.insert("Accept", HeaderValue::from_static("text/x-xml-plist"));
    headers.insert(
        "User-Agent",
        HeaderValue::from_static("akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0"),
    );
    headers.insert(
        "X-Apple-App-Info",
        HeaderValue::from_static("com.apple.gs.xcode.auth"),
    );
    headers.insert("X-Xcode-Version", HeaderValue::from_static("27.0 (27A5218g)"));
    headers.insert("X-Apple-I-SRL-NO", HeaderValue::from_static("C02000000000"));
    headers.insert("Connection", HeaderValue::from_static("close"));
    headers.insert(
        "X-Mme-Client-Info",
        HeaderValue::from_str(client_info).unwrap(),
    );'''
    ),
    (
'''        let init_body = InitRequestBody {
            a_pub: plist::Value::Data(a_pub),
            cpd: anisette.to_plist(true, false, false),''',
'''        let mut cpd = anisette.to_plist(true, false, false);
        cpd.remove("X-Apple-I-SRL-NO");
        let init_body = InitRequestBody {
            a_pub: plist::Value::Data(a_pub),
            cpd: cpd.clone(),'''
    ),
    (
        ".post(GSA_ENDPOINT)",
        ".post(crate::auth::gsa_endpoint())",
    ),
    (
'''        let challenge_body = ChallengeRequestBody {
            m: plist::Value::Data(verifier.proof().to_vec()),
            c: c.to_string(),
            cpd: anisette.to_plist(true, false, false),''',
'''        let challenge_body = ChallengeRequestBody {
            m: plist::Value::Data(verifier.proof().to_vec()),
            c: c.to_string(),
            cpd,'''
    ),
    (
        ".post(GSA_ENDPOINT)",
        ".post(crate::auth::gsa_endpoint())",
    ),
])

# 5. token.rs: match iloader v2.4.8 headers, strip X-Apple-I-SRL-NO from cpd, use gsa_endpoint()
patch("crates/plume_core/src/auth/account/token.rs", [
    (
'''        gsa_headers.insert("Accept", HeaderValue::from_str("*/*").unwrap());
        gsa_headers.insert(
            "User-Agent",
            HeaderValue::from_str("akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0").unwrap(),
        );
        gsa_headers.insert(
            "X-MMe-Client-Info",
            HeaderValue::from_str(&valid_anisette.get_header("x-mme-client-info")?).unwrap(),
        );

        let header = RequestHeader {
            version: "1.0.1".to_string(),
        };
        let body = AuthTokenRequestBody {
            cpd: valid_anisette.to_plist(true, false, false),''',
'''        gsa_headers.insert("Accept", HeaderValue::from_static("text/x-xml-plist"));
        gsa_headers.insert(
            "User-Agent",
            HeaderValue::from_static("akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0"),
        );
        gsa_headers.insert(
            "X-Mme-Client-Info",
            HeaderValue::from_str(&valid_anisette.get_header("x-mme-client-info")?).unwrap(),
        );
        gsa_headers.insert("X-Apple-Client-App-Name", HeaderValue::from_static("Xcode"));
        gsa_headers.insert("X-Apple-I-Client-Bundle-Id", HeaderValue::from_static("com.apple.dt.Xcode"));
        gsa_headers.insert("X-Apple-App-Info", HeaderValue::from_static("com.apple.gs.xcode.auth"));
        gsa_headers.insert("X-Xcode-Version", HeaderValue::from_static("27.0 (27A5218g)"));
        gsa_headers.insert("X-Apple-I-SRL-NO", HeaderValue::from_static("C02000000000"));
        gsa_headers.insert("Connection", HeaderValue::from_static("close"));

        let mut cpd = valid_anisette.to_plist(true, false, false);
        cpd.remove("X-Apple-I-SRL-NO");
        let header = RequestHeader {
            version: "1.0.1".to_string(),
        };
        let body = AuthTokenRequestBody {
            cpd,'''
    ),
    (
        ".post(GSA_ENDPOINT)",
        ".post(crate::auth::gsa_endpoint())",
    ),
])

print("All v4 + PLUME_GSA_URL patches applied cleanly!")
