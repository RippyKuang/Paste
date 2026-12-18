use anyhow::{Result, anyhow};
use reqwest::blocking::{Client, Response};
use std::time::Duration;

pub(crate) fn client(endpoint: &str, timeout: Duration) -> Result<Client> {
    let builder = Client::builder()
        .connect_timeout(Duration::from_secs(8))
        .timeout(timeout)
        .user_agent("PasteAcademicReader/0.2");
    #[cfg(target_os = "linux")]
    let builder = desktop_proxy(builder, endpoint)?;
    #[cfg(not(target_os = "linux"))]
    let _ = endpoint;
    Ok(builder.build()?)
}

// A .desktop launch may have the desktop's proxy settings but no shell
// environment. Look up the service on the sync worker, once per client.
#[cfg(target_os = "linux")]
fn desktop_proxy(
    builder: reqwest::blocking::ClientBuilder,
    endpoint: &str,
) -> Result<reqwest::blocking::ClientBuilder> {
    use gio::prelude::ProxyResolverExt;
    if ["HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"]
        .iter()
        .any(|key| std::env::var_os(key).is_some_and(|v| !v.is_empty()))
    {
        return Ok(builder);
    }
    let routes = gio::ProxyResolver::default()
        .lookup(endpoint, gio::Cancellable::NONE)
        .map_err(|_| anyhow!("无法读取系统代理设置，请检查网络和代理配置"))?;
    let Some(route) = routes.first().filter(|r| r.as_str() != "direct://") else {
        return Ok(builder);
    };
    let proxy = reqwest::Proxy::https(route.as_str())
        .map_err(|_| anyhow!("系统 HTTPS 代理地址无效，请检查代理设置"))?
        .no_proxy(reqwest::NoProxy::from_env());
    Ok(builder.proxy(proxy))
}

// Never display query strings, file IDs, OAuth parameters or proxy credentials.
pub(crate) fn network_error(err: reqwest::Error) -> anyhow::Error {
    if err.is_timeout() {
        anyhow!("连接 Google Drive 超时，请检查网络或系统代理后重试")
    } else if err.is_connect() {
        anyhow!("无法连接 Google Drive，请检查网络或系统代理是否可用")
    } else if err.is_decode() {
        anyhow!("无法解析 Google Drive 返回的数据，请稍后重试")
    } else {
        anyhow!("Google Drive 请求中断，请检查网络后重试")
    }
}

pub(crate) fn check_status(status: reqwest::StatusCode) -> Result<()> {
    if status.is_success() {
        return Ok(());
    }
    let hint = match status.as_u16() {
        401 => "授权已失效，请重新连接 Google Drive",
        403 => "请求被拒绝，请检查云盘权限或配额",
        404 => "找不到云端文件或文件夹，请检查同步目录",
        407 => "代理要求身份验证，请检查系统代理设置",
        429 => "请求过于频繁，请稍后重试",
        500..=599 => "服务暂时不可用，请稍后重试",
        _ => "请求失败，请检查同步设置",
    };
    Err(anyhow!("Google Drive {hint}（HTTP {}）", status.as_u16()))
}

/// Only retry reads. A lost response to a file creation or code exchange
/// does not tell us whether Google has already processed it.
pub(crate) fn get(client: &Client, url: &str, token: &str) -> Result<Response> {
    let mut rest = [250, 1000].into_iter();
    loop {
        let result = client.get(url).bearer_auth(token).send();
        let retry = match &result {
            Ok(r) => matches!(r.status().as_u16(), 408 | 429 | 500 | 502 | 503 | 504),
            Err(e) => e.is_connect() || e.is_timeout() || e.is_request(),
        };
        let Some(ms) = rest.next().filter(|_| retry) else {
            return result.map_err(network_error);
        };
        let wait = match result
            .as_ref()
            .ok()
            .and_then(|r| r.headers().get("retry-after"))
        {
            Some(header) => match header.to_str().ok().and_then(|s| s.parse::<u64>().ok()) {
                Some(sec) if sec <= 5 => Duration::from_secs(sec),
                _ => return result.map_err(network_error),
            },
            None => Duration::from_millis(ms),
        };
        drop(result);
        std::thread::sleep(wait);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    // A zero status closes the connection before sending a response.
    fn endpoint(responses: &'static [u16]) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!(
            "http://{}/files?q=private-folder",
            listener.local_addr().unwrap()
        );
        std::thread::spawn(move || {
            for status in responses {
                let (mut stream, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(&stream);
                let mut line = String::new();
                while reader.read_line(&mut line).unwrap() > 0 && line != "\r\n" {
                    line.clear();
                }
                if *status > 0 {
                    write!(stream, "HTTP/1.1 {status} status\r\nRetry-After: 0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").unwrap();
                }
            }
        });
        url
    }

    fn test_client() -> Client {
        Client::builder()
            .timeout(Duration::from_secs(2))
            .no_proxy()
            .build()
            .unwrap()
    }

    #[test]
    fn retries_disconnected_or_throttled_reads_but_only_twice() {
        let client = test_client();
        let url = endpoint(&[0, 429, 200]);
        assert_eq!(get(&client, &url, "test").unwrap().status(), 200);
        let url = endpoint(&[503, 503, 503]);
        assert_eq!(get(&client, &url, "test").unwrap().status(), 503);
    }

    #[test]
    fn authentication_failures_are_not_retried() {
        let url = endpoint(&[401]);
        let response = get(&test_client(), &url, "test").unwrap();
        assert_eq!(response.status(), 401);
        assert!(
            check_status(response.status())
                .unwrap_err()
                .to_string()
                .contains("授权")
        );
    }

    #[test]
    fn connection_errors_do_not_expose_request_details() {
        let url = endpoint(&[0, 0, 0]);
        let error = get(&test_client(), &url, "secret-token")
            .unwrap_err()
            .to_string();
        assert!(error.contains("Google Drive"));
        for private in ["http://", "private-folder", "secret-token"] {
            assert!(!error.contains(private));
        }
    }
}
