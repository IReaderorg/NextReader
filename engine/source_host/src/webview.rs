use crate::cookies::StoredCookie;
use nextreader_source_sdk::protocol::{HostHttpResponse, HostWebViewRequest};

/// Result returned by a native platform WebView (Android/iOS/Desktop) when a source
/// requests JS-rendered HTML or Cloudflare clearance.
#[derive(Debug, Clone)]
pub struct WebViewResult {
    pub response: HostHttpResponse,
    /// Cookies harvested from the WebView session to merge into the source's Rust cookie jar.
    pub cookies: Vec<StoredCookie>,
}

/// Platform-implemented bridge for CSR/SPA pages and Cloudflare/WAF challenges.
pub trait WebViewFetcher: Send + Sync {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String>;
}

/// Default implementation used when no native WebView bridge is attached.
#[derive(Debug, Default)]
pub struct UnavailableWebView;

impl WebViewFetcher for UnavailableWebView {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String> {
        Err(format!(
            "WebView challenge required for {} (no native WebView bridge attached)",
            request.url
        ))
    }
}
