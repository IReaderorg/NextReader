//! Extra offline --trace counters. Inspect only host-checked descriptors and
//! already redacted statuses. No playlist, caption or decoder is opened here.
use super::operations::{Command, Resolution};
use crate::author::Result;
use omnira_source_host::{
    capabilities::Negotiation, content, http::Url, policy::NetworkPolicy, protocol::SourceRequest,
};
use serde_json::{Value, json};
use std::collections::BTreeSet;

fn stage(command: &Command, features: &Negotiation, value: Option<&Value>) -> Option<&'static str> {
    let enabled = |id: &str| {
        features
            .enabled
            .iter()
            .any(|c| c.id == id && c.version == 1)
    };
    let index = enabled(content::PLAYBACK_INDEX_ID);
    match command {
        Command::Basic(
            SourceRequest::BookList { .. }
            | SourceRequest::Search { .. }
            | SourceRequest::BookDetails { .. }
            | SourceRequest::Listings,
        )
        | Command::Discovery(_)
            if index =>
        {
            Some("catalog")
        }
        Command::Content(_)
            if index
                && value.is_some_and(|v| {
                    v.pointer("/work/metadata/omnira.playback/values/catalog")
                        .and_then(Value::as_str)
                        == Some("online")
                }) =>
        {
            Some("catalogMarker")
        }
        Command::Resolve(Resolution::PlaybackIndex(..)) => Some("playbackIndex"),
        Command::Resolve(Resolution::SelectedService { subtitles_only, .. }) => {
            Some(if *subtitles_only {
                "subtitle_provider"
            } else {
                "stream_provider"
            })
        }
        Command::Resolve(Resolution::Provider { .. }) => Some("provider"),
        Command::Resolve(Resolution::Automatic(req))
            if enabled(content::PLAYBACK_LINKS_ID) && content::playback_handle(&req.work_key) =>
        {
            Some("playbackLinks")
        }
        // Mixed-role sources have to opt in with role=playback_index.
        Command::Resolve(Resolution::Automatic(req))
            if index
                && req.part_key.is_none()
                && req.asset_key.is_none()
                && !features.extractor_only()
                && !enabled("source.extractor")
                && !enabled(content::ILLUSTRATED_ID) =>
        {
            Some("playbackIndex")
        }
        Command::Media(request)
            if matches!(request["media_kind"].as_str(), Some("movie" | "serial")) =>
        {
            Some("media")
        }
        Command::Content(_) | Command::Resolve(_)
            if value.is_some_and(|v| {
                parts(v)
                    .iter()
                    .flat_map(|p| rows(&p["segments"]))
                    .any(|s| s["kind"] == "video")
            }) =>
        {
            Some("videoDescriptors")
        }
        _ => None,
    }
}

fn rows(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}

fn parts(value: &Value) -> &[Value] {
    rows(&value["work"]["parts"])
}

#[derive(Default)]
struct Counts {
    qualities: usize,
    hls: usize,
    captions: usize,
    deferred: usize,
    origins: BTreeSet<String>,
}

impl Counts {
    fn track(&mut self, track: &Value, caption: bool, provider: bool) {
        let Some(raw) = track["url"].as_str() else {
            if !caption && track["deferred_key"].is_string() {
                self.deferred += 1;
            }
            return;
        };
        let Ok(url) = Url::parse(raw) else { return };
        if provider && let Ok(origin) = NetworkPolicy::reviewable_origin(&url) {
            self.origins.insert(origin);
        }
        if caption {
            self.captions += 1;
            return;
        }
        self.qualities += 1;
        let hint = track["format"]
            .as_str()
            .unwrap_or_default()
            .split(';')
            .next()
            .unwrap_or_default()
            .trim();
        if url
            .path()
            .rsplit_once('.')
            .is_some_and(|(_, ext)| ext.eq_ignore_ascii_case("m3u8"))
            || [
                "m3u8",
                "hls",
                "application/vnd.apple.mpegurl",
                "application/x-mpegurl",
            ]
            .iter()
            .any(|s| hint.eq_ignore_ascii_case(s))
        {
            self.hls += 1;
        }
    }

    fn descriptors(&mut self, value: &Value, provider: bool) {
        for segment in parts(value).iter().flat_map(|p| rows(&p["segments"])) {
            for track in rows(&segment["tracks"]) {
                match track["kind"].as_str() {
                    Some("video") => self.track(track, false, provider),
                    Some("subtitle") => self.track(track, true, provider),
                    _ => {}
                }
            }
        }
        for part in rows(&value["items"])
            .iter()
            .flat_map(|item| rows(&item["parts"]))
        {
            for choice in rows(&part["choices"]) {
                self.track(choice, false, false);
                self.captions += rows(&choice["subtitles"]).len();
            }
        }
    }
}

pub(super) fn summary(
    command: &Command,
    features: &Negotiation,
    result: &Result<Value>,
    trace: &[Value],
) -> Option<Value> {
    let stage = stage(command, features, result.as_ref().ok())?;
    let mut report = json!({"stage":stage});
    // HTTP evidence is independent of the guest's final result. In
    // particular, a generic error after HTTP 200 does not prove an ID miss.
    for (i, event) in trace.iter().enumerate() {
        if event.get("method").is_none() {
            continue;
        }
        let Some(status) = event["status"].as_u64() else {
            continue;
        };
        report["lastHttpStatus"] = status.into();
        if status >= 400 && report.get("firstHttpError").is_none() {
            report["firstHttpError"] = json!({"request":i+1, "status":status});
        }
    }
    match result {
        Err(code) => {
            report["outcome"] = match *code {
                "source.stale" => "stale",
                "source.invalid_response" | "media.invalid" => "invalidResponse",
                "source.permission" | "media.permission" => "permissionDenied",
                "source.verification" => "verificationRequired",
                _ => "error",
            }
            .into();
        }
        Ok(_) if matches!(stage, "catalog" | "catalogMarker") => {
            report["outcome"] = "catalog".into()
        }
        Ok(value) => {
            let mut counts = Counts::default();
            counts.descriptors(value, command.provider());
            report["outcome"] = "descriptors".into();
            report["parts"] = if stage == "media" {
                rows(&value["items"])
                    .iter()
                    .map(|item| rows(&item["parts"]).len())
                    .sum::<usize>()
            } else {
                parts(value).len()
            }
            .into();
            report["deferredVideos"] = counts.deferred.into();
            report["qualityCandidates"] = counts.qualities.into();
            report["hlsHints"] = counts.hls.into();
            report["captionCandidates"] = counts.captions.into();
            if command.provider() {
                report["originsForReview"] = counts.origins.len().into();
            }
        }
    }
    Some(report)
}

#[cfg(test)]
mod tests {
    use super::super::{Offline, Reply};
    use super::*;
    use omnira_source_host::http::HttpTransport;
    use std::time::Duration;

    #[test]
    fn provider_http_evidence_does_not_guess_an_identity_or_sanitize_by_substring() {
        let command = Command::Resolve(Resolution::Provider {
            request: content::Request {
                work_key: "links.v1.builtin.example.private-handle".into(),
                ..Default::default()
            },
            title: Some("private-title".into()),
            context: None,
            approve_cookies: false,
            exchange: None,
        });
        let transport = Offline::default();
        let url = Url::parse("https://private.example.test/search?q=private-query").expect("url");
        for status in [503, 200] {
            transport.0.lock().expect("lock").replies.push_back(Reply {
                url: url.clone(),
                origin: url.origin().ascii_serialization(),
                method: "GET".into(),
                status,
                headers: vec![("etag".into(), "private-header".into())],
                expected: Default::default(),
                body: b"private-body".to_vec(),
            });
            transport
                .send_once(&url, "GET", &[], None, Duration::from_secs(1), 128)
                .expect("offline GET");
        }
        let state = transport.0.lock().expect("lock");
        let trace = &state.trace;
        let detail = |events: &[Value]| {
            summary(
                &command,
                &Negotiation::default(),
                &Err("source.unavailable"),
                events,
            )
            .expect("provider trace")
        };
        assert_eq!(
            detail(trace),
            json!({
                "stage":"provider","outcome":"error","lastHttpStatus":200,
                "firstHttpError":{"request":1,"status":503}
            })
        );
        assert_eq!(
            detail(&trace[1..]),
            json!({
                "stage":"provider","outcome":"error","lastHttpStatus":200
            })
        );
        assert_eq!(detail(&[]), json!({"stage":"provider","outcome":"error"}));
        assert!(
            !json!([trace, detail(trace)])
                .to_string()
                .contains("private")
        );
    }

    #[test]
    fn playback_index_reports_deferred_servers_separately_from_terminal_links() {
        let index = Command::Resolve(Resolution::PlaybackIndex(
            content::Request::default(),
            vec![],
        ));
        let result = json!({"work":{"parts":[{"segments":[{"tracks":[
            {"kind":"video","deferred_key":"links.v1.private"},
            {"kind":"video","url":"https://private.example.test/master","format":"application/x-mpegURL"},
            {"kind":"subtitle","deferred_key":"private-caption"}
        ]}]}]}});
        let detail = summary(&index, &Negotiation::default(), &Ok(result), &[]).expect("index");
        assert_eq!(
            detail,
            json!({
                "stage":"playbackIndex","outcome":"descriptors","parts":1,"deferredVideos":1,
                "qualityCandidates":1,"captionCandidates":0,"hlsHints":1
            })
        );
        let request = Command::Media(json!({"media_kind":"serial"}));
        let result = json!({"items":[{"parts":[{"kind":"video","choices":[
            {"url":"https://private.example.test/part.mp4","subtitles":[{"url":"private"}]}
        ]}]}]});
        let detail = summary(&request, &Negotiation::default(), &Ok(result), &[]).expect("media");
        assert_eq!(
            detail,
            json!({
                "stage":"media","outcome":"descriptors","parts":1,"deferredVideos":0,
                "qualityCandidates":1,"captionCandidates":1,"hlsHints":0
            })
        );
    }
}
