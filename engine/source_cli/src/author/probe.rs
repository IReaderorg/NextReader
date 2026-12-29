//! Explicitly gated live diagnostics. The offline replay commands stay offline.
use super::{Options, Result, USAGE, module, replay};
use omnira_engine::data::wasm_sources::video::probe::{Browse, Catalog, Probe};
use omnira_source_host::runtime::sha256_hex;
use serde_json::json;

fn browse<'a>(options: &Options<'a>) -> Result<Option<Browse<'a>>> {
    let action = match (options.get("--listing"), options.get("--query")) {
        (None, None) if options.get("--page").is_none() => return Ok(None),
        (Some(id), None)
            if (1..=128).contains(&id.len())
                && id
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b)) =>
        {
            Browse::Listing(id)
        }
        (None, Some(q))
            if !q.trim().is_empty() && q.len() <= 2048 && !q.chars().any(char::is_control) =>
        {
            Browse::Search(q)
        }
        _ => return Err(USAGE),
    };
    if [
        "--work",
        "--provider-origin",
        "--season",
        "--episode",
        "--media-origin",
        "--part-key",
        "--caption",
        "--redirect-origins",
        "--modules",
        "--extractor-origins",
    ]
    .iter()
    .any(|flag| options.get(flag).is_some())
    {
        return Err("catalog checks and playback require separate probes");
    }
    Ok(Some(action))
}

pub(super) fn run(options: &Options<'_>) -> Result<()> {
    if options.get("--live").is_none() {
        return Err("probe requires --live and public media you have permission to access");
    }
    let catalog = Catalog {
        source: options.get("--source").ok_or(USAGE)?,
        origins: options
            .get("--catalog-origins")
            .ok_or(USAGE)?
            .split(',')
            .map(str::to_owned)
            .collect(),
    };
    if !catalog.valid() {
        return Err("use distinct public HTTPS origins for the catalog");
    }
    let wasm = module(options.single()?)?;
    let mut report = json!({"version":1,"sha256":sha256_hex(&wasm),"decoder":"notRun"});
    let result = if let Some(action) = browse(options)? {
        let page = options
            .get("--page")
            .unwrap_or("1")
            .parse::<u32>()
            .map_err(|_| USAGE)?;
        if page == 0 {
            return Err(USAGE);
        }
        catalog.browse(&wasm, action, page, &mut report)
    } else {
        let coordinates = match (options.get("--season"), options.get("--episode")) {
            (None, None) => None,
            (Some(s), Some(e)) => {
                Some((s.parse().map_err(|_| USAGE)?, e.parse().map_err(|_| USAGE)?))
            }
            _ => return Err("supply --season and --episode together"),
        };
        let probe = Probe {
            catalog,
            work: options.get("--work").ok_or(USAGE)?,
            provider: options.get("--provider-origin").ok_or(USAGE)?,
            media: options.get("--media-origin"),
            redirects: options
                .get("--redirect-origins")
                .map(|list| list.split(',').collect())
                .unwrap_or_default(),
            coordinates,
        };
        if !probe.valid() {
            return Err(
                "use exact public HTTPS origins and a public work URL without a query or fragment",
            );
        }
        let part_key = options.get("--part-key");
        if !probe.valid_selection(part_key) {
            return Err("use one public part key or season and episode numbers");
        }
        let caption = options
            .get("--caption")
            .map(str::parse::<std::num::NonZeroUsize>)
            .transpose()
            .map_err(|_| "use a caption number starting at 1")?;
        if caption.is_some() && probe.media.is_none() {
            return Err("caption probes require a reviewed --media-origin");
        }
        match (options.get("--modules"), options.get("--extractor-origins")) {
            (None, None) => probe.run_selected(&wasm, &mut report, part_key, caption),
            (Some(_), Some(_)) => {
                super::extractor::live(options, &probe, &wasm, &mut report, caption)
            }
            _ => return Err("supply --modules with explicit --extractor-origins"),
        }
    };
    report["ok"] = result.is_ok().into();
    if let Err(error) = &result {
        report["error"] = match error.as_str() {
            "video.permission"
            | "video.expired"
            | "video.network"
            | "video.invalid"
            | "video.range"
            | "video.stale"
            | "video.unsupported"
            | "video.limit"
            | "video.caption"
            | "source.storage"
            | "source.conflict"
            | "source.selection_required"
            | "source.dependency_conflict" => error.as_str(),
            _ => replay::public_error(error),
        }
        .into();
    }
    println!("{report}");
    result.map_err(|_| "probe stopped at the reported stage. Review access and retry only with permitted media")
}
