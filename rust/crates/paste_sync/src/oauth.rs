use crate::config::GoogleAuthTokens;
use anyhow::{Context, Result, anyhow};
use base64::Engine as _;
use paste_model::now_ms;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

pub const GOOGLE_DRIVE_SCOPE: &str = "https://www.googleapis.com/auth/drive.file email";
const GOOGLE_AUTH_ENDPOINT: &str = "https://accounts.google.com/o/oauth2/v2/auth";
const GOOGLE_TOKEN_ENDPOINT: &str = "https://oauth2.googleapis.com/token";
const GOOGLE_DRIVE_ABOUT_ENDPOINT: &str =
    "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,displayName)";

/// Pure-Rust RFC 3986 percent-encoder (avoids extra URL crate downloads).
pub fn percent_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 16);
    for b in input.bytes() {
        let unreserved = b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~');
        if unreserved {
            out.push(b as char);
        } else {
            out.push('%');
            out.push(hex_digit(b >> 4));
            out.push(hex_digit(b & 0x0F));
        }
    }
    out
}

fn hex_digit(n: u8) -> char {
    match n {
        0..=9 => (b'0' + n) as char,
        10..=15 => (b'A' + (n - 10)) as char,
        _ => '0',
    }
}

pub fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (from_hex(bytes[i + 1]), from_hex(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        } else if bytes[i] == b'+' {
            out.push(b' ');
            i += 1;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn from_hex(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// Generate a high-entropy 64-byte URL-safe PKCE `code_verifier` (86 chars, RFC 7636).
pub fn generate_pkce_verifier() -> String {
    let mut entropy = Vec::with_capacity(64);
    for _ in 0..4 {
        entropy.extend_from_slice(uuid::Uuid::new_v4().as_bytes());
    }
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(entropy)
}

/// Compute RFC 7636 S256 `code_challenge = BASE64URL-ENCODE(SHA256(ASCII(verifier)))`.
pub fn pkce_challenge_s256(verifier: &str) -> String {
    let digest = Sha256::digest(verifier.as_bytes());
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(digest)
}

pub fn build_google_auth_url(
    client_id: &str,
    redirect_uri: &str,
    state: &str,
    code_challenge: &str,
) -> String {
    format!(
        "{GOOGLE_AUTH_ENDPOINT}?client_id={}&redirect_uri={}&response_type=code&scope={}&access_type=offline&prompt=consent&code_challenge={}&code_challenge_method=S256&state={}",
        percent_encode(client_id.trim()),
        percent_encode(redirect_uri),
        percent_encode(GOOGLE_DRIVE_SCOPE),
        percent_encode(code_challenge),
        percent_encode(state),
    )
}

#[derive(Debug, Deserialize)]
struct TokenEndpointResponse {
    access_token: String,
    #[serde(default)]
    refresh_token: Option<String>,
    #[serde(default)]
    expires_in: Option<i64>,
}

fn oauth_http_client() -> Result<reqwest::blocking::Client> {
    Ok(reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(25))
        .user_agent("PasteAcademicReader/0.2")
        .build()?)
}

pub fn exchange_code_for_tokens(
    client_id: &str,
    client_secret: Option<&str>,
    code: &str,
    redirect_uri: &str,
    code_verifier: &str,
) -> Result<GoogleAuthTokens> {
    let mut form: Vec<(&str, String)> = vec![
        ("client_id", client_id.trim().to_string()),
        ("code", code.trim().to_string()),
        ("redirect_uri", redirect_uri.to_string()),
        ("grant_type", "authorization_code".to_string()),
        ("code_verifier", code_verifier.to_string()),
    ];
    if let Some(secret) = client_secret.map(str::trim).filter(|s| !s.is_empty()) {
        form.push(("client_secret", secret.to_string()));
    }

    let client = oauth_http_client()?;
    let resp = client.post(GOOGLE_TOKEN_ENDPOINT).form(&form).send()?;
    if !resp.status().is_success() {
        let status = resp.status();
        let body = resp.text().unwrap_or_default();
        return Err(anyhow!("Google OAuth token exchange failed ({status}): {body}"));
    }
    let parsed: TokenEndpointResponse = resp.json()?;
    let expires_in = parsed.expires_in.unwrap_or(3500).max(60);
    let expires_at_ms = now_ms() + expires_in * 1000;
    let email = fetch_google_drive_email(&client, &parsed.access_token).ok().flatten();

    Ok(GoogleAuthTokens {
        access_token: parsed.access_token,
        refresh_token: parsed.refresh_token,
        expires_at_ms,
        account_email: email,
    })
}

pub fn refresh_access_token(
    client_id: &str,
    client_secret: Option<&str>,
    existing: &GoogleAuthTokens,
) -> Result<GoogleAuthTokens> {
    let refresh_token = existing
        .refresh_token
        .as_deref()
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| anyhow!("Google Drive refresh_token 缺失，请重新授权登录"))?;

    let mut form: Vec<(&str, String)> = vec![
        ("client_id", client_id.trim().to_string()),
        ("refresh_token", refresh_token.to_string()),
        ("grant_type", "refresh_token".to_string()),
    ];
    if let Some(secret) = client_secret.map(str::trim).filter(|s| !s.is_empty()) {
        form.push(("client_secret", secret.to_string()));
    }

    let client = oauth_http_client()?;
    let resp = client.post(GOOGLE_TOKEN_ENDPOINT).form(&form).send()?;
    if !resp.status().is_success() {
        let status = resp.status();
        let body = resp.text().unwrap_or_default();
        return Err(anyhow!("Google OAuth token refresh failed ({status}): {body}"));
    }
    let parsed: TokenEndpointResponse = resp.json()?;
    let expires_in = parsed.expires_in.unwrap_or(3500).max(60);
    let email = existing.account_email.clone().or_else(|| {
        fetch_google_drive_email(&client, &parsed.access_token)
            .ok()
            .flatten()
    });

    Ok(GoogleAuthTokens {
        access_token: parsed.access_token,
        refresh_token: parsed
            .refresh_token
            .or_else(|| existing.refresh_token.clone()),
        expires_at_ms: now_ms() + expires_in * 1000,
        account_email: email,
    })
}

fn fetch_google_drive_email(
    client: &reqwest::blocking::Client,
    access_token: &str,
) -> Result<Option<String>> {
    let resp = client
        .get(GOOGLE_DRIVE_ABOUT_ENDPOINT)
        .bearer_auth(access_token)
        .send()?;
    if !resp.status().is_success() {
        return Ok(None);
    }
    let val: serde_json::Value = resp.json()?;
    Ok(val
        .get("user")
        .and_then(|u| u.get("emailAddress"))
        .and_then(|e| e.as_str())
        .map(str::to_string))
}

/// Bind an ephemeral localhost loopback port (`127.0.0.1:0`) for desktop OAuth2 PKCE.
pub fn bind_loopback_listener() -> Result<(TcpListener, String)> {
    let listener = TcpListener::bind("127.0.0.1:0")
        .with_context(|| "failed to bind OAuth loopback listener on 127.0.0.1")?;
    let port = listener.local_addr()?.port();
    listener.set_nonblocking(true)?;
    Ok((listener, format!("http://127.0.0.1:{port}/callback")))
}

/// Wait on a non-blocking loopback listener until either:
/// - Google redirects back with `?code=...&state=...`
/// - User cancels / starts a newer OAuth flow (`generation` changes)
/// - `timeout_secs` elapses (default 180s)
pub fn wait_for_loopback_code(
    listener: TcpListener,
    expected_state: &str,
    generation_counter: &Arc<AtomicU64>,
    my_generation: u64,
    timeout_secs: u64,
) -> Result<String> {
    let deadline = Instant::now() + Duration::from_secs(timeout_secs);
    loop {
        if generation_counter.load(Ordering::SeqCst) != my_generation {
            return Err(anyhow!("OAuth 授权流程已取消"));
        }
        if Instant::now() >= deadline {
            return Err(anyhow!("等待浏览器授权超时（{timeout_secs} 秒），请重试"));
        }

        match listener.accept() {
            Ok((mut stream, _)) => {
                let _ = stream.set_nonblocking(false);
                let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                let mut buf = [0u8; 8192];
                let n = stream.read(&mut buf).unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first_line = req.lines().next().unwrap_or_default();
                let target = first_line.split_whitespace().nth(1).unwrap_or_default();

                // Ignore browser favicon probes and keep listening
                if target.starts_with("/favicon") {
                    let _ = stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n");
                    continue;
                }

                let query = target.split_once('?').map(|(_, q)| q).unwrap_or_default();
                let mut code: Option<String> = None;
                let mut state: Option<String> = None;
                let mut err: Option<String> = None;
                for pair in query.split('&') {
                    if let Some((k, v)) = pair.split_once('=') {
                        match k {
                            "code" => code = Some(percent_decode(v)),
                            "state" => state = Some(percent_decode(v)),
                            "error" => err = Some(percent_decode(v)),
                            _ => {}
                        }
                    }
                }

                if let Some(e) = err {
                    write_html_response(
                        &mut stream,
                        "400 Bad Request",
                        &format!("<h2>Google Drive 授权未完成</h2><p>原因：{e}</p>"),
                    );
                    return Err(anyhow!("Google 拒绝或取消了授权：{e}"));
                }

                if state.as_deref() != Some(expected_state) {
                    write_html_response(
                        &mut stream,
                        "400 Bad Request",
                        "<h2>授权校验失败 (state mismatch)</h2><p>请返回 Paste 重新发起授权。</p>",
                    );
                    return Err(anyhow!("OAuth state 校验不匹配"));
                }

                if let Some(c) = code.filter(|s| !s.trim().is_empty()) {
                    write_html_response(
                        &mut stream,
                        "200 OK",
                        "<h2>Paste 已成功连接 Google Drive</h2><p>现在可以关闭此浏览器标签页并返回 Paste。</p>",
                    );
                    return Ok(c);
                }

                write_html_response(
                    &mut stream,
                    "400 Bad Request",
                    "<h2>缺少授权码</h2><p>请返回 Paste 重试。</p>",
                );
                return Err(anyhow!("回调 URL 中未包含授权码"));
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(120));
            }
            Err(e) => {
                return Err(anyhow!("本地 OAuth 回调监听异常：{e}"));
            }
        }
    }
}

fn write_html_response(stream: &mut std::net::TcpStream, status: &str, body_inner: &str) {
    let html = format!(
        "<!doctype html><html><head><meta charset=\"utf-8\"><title>Paste</title>\
         <style>body{{font-family:system-ui,sans-serif;max-width:460px;margin:72px auto;padding:24px;\
         border:1px solid #e2e8f0;border-radius:12px;color:#0f172a;text-align:center}}</style></head>\
         <body>{body_inner}</body></html>"
    );
    let resp = format!(
        "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{html}",
        html.len()
    );
    let _ = stream.write_all(resp.as_bytes());
    let _ = stream.flush();
}
