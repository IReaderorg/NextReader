//! Return only the catalog fields the guest will parse. The selection is
//! consumed by the next request in this invocation. It cannot issue a request
//! or affect a cached body, another worker, HTTP v2, or a subsequent chapter.
use super::INVALID_RESPONSE;
use omnira_source_sdk::protocol::{HostHttpRequest, HostHttpResponse};
use serde::Deserialize;
use serde_json::Value;

const LIMIT: &str = "source.limit";
const DENIED: &str = "source.permission";
const MAX_BYTES: usize = 2 * 1024 * 1024;

#[derive(Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Fields {
    paths: Vec<String>,
}

impl Fields {
    pub(super) fn parse(bytes: &[u8], version: u32) -> Result<Self, String> {
        #[derive(Deserialize)]
        struct Envelope {
            input: Fields,
        }
        if bytes.len() > 8192 {
            return Err(LIMIT.into());
        }
        let Self { paths } = serde_json::from_slice::<Envelope>(bytes)
            .map_err(|_| INVALID_RESPONSE)?
            .input;
        let max_paths = match version {
            1 => 16,
            2 => 32,
            _ => return Err(DENIED.into()),
        };
        if !(1..=max_paths).contains(&paths.len()) {
            return Err(LIMIT.into());
        }
        for path in &paths {
            if path.len() > 256 || path.split('.').count() > 8 {
                return Err(LIMIT.into());
            }
            if path.split('.').any(|key| {
                key.is_empty()
                    || (key != "*"
                        && !key
                            .bytes()
                            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-')))
            }) {
                return Err(INVALID_RESPONSE.into());
            }
        }
        Ok(Self { paths })
    }

    pub(super) fn validate_request(&self, request: &HostHttpRequest) -> Result<(), String> {
        if request.method != "GET"
            || request.allow_redirects
            || request.use_cookies
            || request.body.is_some()
            || !request.headers.is_empty()
            || !request.url.starts_with("https://")
        {
            return Err(DENIED.into());
        }
        Ok(())
    }

    pub(super) fn apply(&self, response: &mut HostHttpResponse) -> Result<(), String> {
        response
            .headers
            .retain(|key, _| !key.eq_ignore_ascii_case("content-length"));
        // Preserve status-based recovery even for HTML error responses.
        if response.status != 200 {
            response.body.clear();
            return Ok(());
        }
        let body = &response.body;
        // Bound the input and the number of containers and values before
        // allocating a JSON tree. Counting punctuation in strings errs high.
        if body.len() > MAX_BYTES
            || body
                .bytes()
                .filter(|ch| matches!(ch, b'{' | b'[' | b','))
                .take(65_537)
                .count()
                > 65_536
        {
            return Err(LIMIT.into());
        }
        let mut root = serde_json::from_str::<Value>(body).map_err(|_| INVALID_RESPONSE)?;
        let fields = self.paths.iter().map(String::as_str).collect::<Vec<_>>();
        project(&mut root, &fields);
        let output = serde_json::to_string(&root).map_err(|_| INVALID_RESPONSE)?;
        if output.len() > MAX_BYTES {
            return Err(LIMIT.into());
        }
        response.body = output;
        Ok(())
    }
}

fn project(value: &mut Value, paths: &[&str]) {
    match value {
        Value::Array(items) => items.iter_mut().for_each(|item| project(item, paths)),
        Value::Object(map) => map.retain(|key, child| {
            let mut nested = Vec::new();
            for path in paths {
                let (first, rest) = path.split_once('.').unwrap_or((path, ""));
                if first == "*" || first == key {
                    if rest.is_empty() {
                        return true;
                    }
                    nested.push(rest);
                }
            }
            if nested.is_empty() {
                return false;
            }
            project(child, &nested);
            true
        }),
        _ => *value = Value::Null,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn mask(paths: &[&str]) -> Result<Fields, String> {
        Fields::parse(
            &serde_json::to_vec(&json!({"input":{"paths":paths}}))
                .expect("serialize projection fixture"),
            1,
        )
    }

    #[test]
    fn wider_catalog_masks_require_the_version_two_contract() {
        let selection = |count| {
            serde_json::to_vec(&json!({"input":{"paths":vec!["episodes.name"; count]}}))
                .expect("synthetic projection paths")
        };
        assert!(Fields::parse(&selection(17), 1).is_err());
        assert!(Fields::parse(&selection(32), 2).is_ok());
        assert!(Fields::parse(&selection(33), 2).is_err());
        assert!(Fields::parse(&selection(1), 0).is_err());
        assert!(Fields::parse(&selection(1), 3).is_err());
    }

    fn response(body: &str) -> HostHttpResponse {
        HostHttpResponse {
            status: 200,
            final_url: "https://example.test/home".into(),
            headers: [("Content-Length".into(), body.len().to_string())].into(),
            body: body.into(),
        }
    }

    #[test]
    fn ordered_arrays_and_named_images_do_not_leak_siblings_or_mutate_original() {
        let mask = mask(&["items.id", "items.links.target", "items.images.*.src"])
            .expect("valid projection");
        let raw = response(
            r#"{"items":[{"id":1,"extra":true,"images":{"wide":{"src":"cover","label":0}}},null,{"id":2,"links":{"target":"a","omit":1}}],"debug":false}"#,
        );
        let mut out = raw.clone();
        mask.apply(&mut out).expect("project response");
        assert_eq!(
            serde_json::from_str::<Value>(&out.body).expect("projected JSON"),
            json!({
                "items":[{"id":1,"images":{"wide":{"src":"cover"}}},null,{"id":2,"links":{"target":"a"}}]
            })
        );
        assert!(raw.body.contains("debug"));
        assert!(out.headers.is_empty());
    }

    #[test]
    fn bounded_selectors_only_accept_anonymous_direct_reads() {
        for key in ["", ".x", "a..x", "a.*z", "a[2]", "a.b.c.d.e.f.g.h.i"] {
            assert!(mask(&[key]).is_err());
        }
        assert!(mask(&["x"; 17]).is_err());
        let mask = mask(&["id"]).expect("valid projection");
        let mut req = HostHttpRequest::get("https://example.test/home");
        req.allow_redirects = false;
        assert!(mask.validate_request(&req).is_err());
        req.use_cookies = false;
        mask.validate_request(&req).expect("anonymous GET");
        req.allow_redirects = true;
        assert!(mask.validate_request(&req).is_err());
        req.allow_redirects = false;
        req.method = "POST".into();
        assert!(mask.validate_request(&req).is_err());
        req.method = "GET".into();
        req.headers
            .insert("Accept".into(), "application/json".into());
        assert!(mask.validate_request(&req).is_err());
    }

    #[test]
    fn invalid_or_hostile_json_is_bounded_and_server_denials_keep_the_status() {
        let mask = mask(&["id"]).expect("valid projection");
        let mut out = response("<html>");
        assert_eq!(
            mask.apply(&mut out).expect_err("malformed JSON"),
            INVALID_RESPONSE
        );
        out.status = 403;
        mask.apply(&mut out).expect("project response");
        assert_eq!(out.status, 403);
        assert!(out.body.is_empty());
        let mut huge = response(&"[[],".repeat(70_000));
        assert_eq!(mask.apply(&mut huge).expect_err("oversized JSON"), LIMIT);
    }
}
