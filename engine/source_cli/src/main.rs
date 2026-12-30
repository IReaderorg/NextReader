use omnira_source_host::policy::NetworkPolicy;
use omnira_source_host::repository::read_module;
use omnira_source_host::runtime::{SourceContext, WasmSourceHost};
use std::env;
use std::path::Path;
use std::process::ExitCode;

mod author;

fn usage() {
    eprintln!(
        "Usage:
  omnira-source --version [--json]
  omnira-source new <lang> <slug> <name> <origin> [--template direct|simple_html] [--nsfw]
      [--category CATEGORY] [--supported-types TYPE[,TYPE...]]
  omnira-source build <cargo-package> [--watch] [--cases FILE [--source ID] [--case NAME] [--trace]]
  omnira-source inspect <file.wasm> [--source ID] [--target-host legacy|FILE]
  omnira-source compare <previous.wasm> <proposed.wasm> [--source ID [--previous-source OLD_ID]] [--cases FILE [--case NAME]]
  omnira-source docs <file.wasm> [--source ID]
  omnira-source test|run <file.wasm> [--source ID] [--cases FILE [--case NAME]] [--trace] [--watch]
  omnira-source package <file.wasm> --out FILE [--source ID] [--index FILE --repo-url HTTPS_URL]
  omnira-source validate <file.wasm> [--source ID] [--index FILE --repo-url HTTPS_URL] [--target-host legacy|FILE]
  omnira-source validate <index.json> --repo-url HTTPS_URL
    All index checks accept --public-key KEY --signature FILE
    Declared package requirements are compared offline. No packages are installed or granted access.
  omnira-source selector <page.html> [CSS] [--attr NAME] [--preview]

Run new and build at the root of a trusted source workspace. Build uses Cargo offline and locked.
New creates sources/CATEGORY/lang/slug. CATEGORY defaults to novels.
  Categories: novels, manga, video/movies, video/series, video/anime, video/multi, audio, universal
  Optional supported types: novel, manga, manhwa, manhua, movie, series, anime, audio
  Types describe the source independently of its folder. Omission leaves supported_types unset.
  omnira-source new en demo Demo https://catalog.example.org --supported-types novel
  omnira-source new en cinema Cinema https://catalog.example.org --category video/multi --supported-types movie,series --template direct
If needed, add the printed crate path to [workspace].members before refreshing Cargo.lock.
Test and run are offline. Without cases they exercise the manifest, listings and filters.
  For source.playback_links v1, use resolve with work_key links.v1.<stable-key> and optional cursor.
  Omit role, part_key and asset_key. The playback_index role selects a catalog.
  For a reviewed service use role stream_provider or subtitle_provider, slot 1 or 2,
  its manifest URL and matching links.v1.svc.<slot>.<target> work_key. Put the
  service origin first in grants, followed only by approved media origins.
  Grant only synthetic fixture origins. Add --trace for redacted request counts and status.
  For one built-in provider use playbackProvider with a matching links.v1.builtin handle,
  one explicit grant, optional playbackTitle and optional playbackContext.
  A negotiated host.playback_steps v1 handle links.v1.builtin.<key>.steps.<selection>
  may use up to four different anonymous GETs on that origin. The ordinary limit is two.
  Replay each step in order. A step cannot reuse credentials or a write exchange.
  Offline playbackContext cookies=temporary needs approveCookies. Only the synthetic
  setSession fixture value is accepted, never a reader session or raw Cookie header.
  Service bootstrap fixtures require playbackExchange and explicit approveWrite. The
  synthetic POST must expect the original test credential. No live write is allowed.
  omnira-source extractor <catalog.wasm> --modules plan.json [--source ID] [--chain]
  Inspect selection in a temporary registry. Add --chain and workKey in the plan
  to follow offline modules up to a terminal choice or network review.
  omnira-source probe <file.wasm> --live --source ID --catalog-origins HTTPS_ORIGIN[,ORIGIN]
      (--listing ID | --query PUBLIC_TERM) [--page N]
  omnira-source probe <file.wasm> --live --source ID --catalog-origins HTTPS_ORIGIN[,ORIGIN]
      --work PUBLIC_HTTPS_URL --provider-origin HTTPS_ORIGIN [--season N --episode N | --part-key PUBLIC_ID]
      [--modules plan.json --extractor-origins HTTPS_ORIGIN[,ORIGIN]]
      [--media-origin HTTPS_ORIGIN [--caption N] [--redirect-origins HTTPS_ORIGIN[,ORIGIN]]]
  With --chain or an approved live module plan, route names each selected extractor
  by zero-based module index and an optional exact label. Ambiguous choices stop.
  Probe uses a temporary installation. Add a media origin only for authorized media checks.
  For direct renditions, pass their exact HTTPS origin as --provider-origin.
  Add the same --media-origin to test transport. Descriptors alone do not play media.
  --caption N checks one authorized sidecar, starting at 1. It prints a cue count only.
  The player and its decoder must still be tested in Omnira.
Selector reads CSS from standard input when omitted. Enter :quit to leave.
Use --preview only with synthetic local input to print short text samples.

Live operations require an explicit origin. Add --source ID to select a bundle variant.
  omnira-source popular <file.wasm> <origin> [page]
  omnira-source search  <file.wasm> <origin> <query> [page]
  omnira-source details <file.wasm> <origin> <book_key>
  omnira-source chapters <file.wasm> <origin> <book_key> [page]
  omnira-source chapter <file.wasm> <origin> <chapter_key>"
    );
}

fn is_loopback(origin: &str) -> bool {
    let Some(address) = origin.strip_prefix("http://") else {
        return false;
    };
    let host = if let Some((host, port)) = address.split_once(':') {
        if !port.parse::<u16>().is_ok_and(|value| value > 0) {
            return false;
        }
        host
    } else {
        address
    };
    matches!(host, "127.0.0.1" | "localhost")
}

fn run(mut args: Vec<String>) -> Result<(), String> {
    let source = if args.len() >= 4 && args[args.len() - 2] == "--source" {
        let id = args.pop();
        args.pop();
        id
    } else {
        None
    };
    if args.len() < 2 {
        usage();
        return Err("missing command or .wasm path".into());
    }
    let cmd = args[0].as_str();
    let wasm_path = &args[1];
    let wasm_bytes = read_module(Path::new(wasm_path))?;
    let host = WasmSourceHost::default();
    let host = match source.as_deref() {
        Some(id) => host.for_source(id)?,
        None => host,
    };

    if args.len() < 3 {
        usage();
        return Err("missing approved origin".into());
    }
    let origin = args[2].clone();
    let policy = if is_loopback(&origin) {
        NetworkPolicy::for_local_test(vec![origin.clone()])
    } else {
        NetworkPolicy::strict(vec![origin.clone()])
    };
    let mut ctx = SourceContext::new(policy);
    ctx.settings.insert("base_url".into(), origin);

    let output = match cmd {
        "popular" => {
            let page = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(1);
            serde_json::to_string_pretty(&host.book_list(
                &wasm_bytes,
                "popular",
                page,
                Vec::new(),
                &mut ctx,
            )?)
        }
        "search" => {
            let query = args
                .get(3)
                .ok_or_else(|| "missing search query".to_string())?;
            let page = args.get(4).and_then(|s| s.parse().ok()).unwrap_or(1);
            serde_json::to_string_pretty(&host.search(
                &wasm_bytes,
                query,
                page,
                Vec::new(),
                &mut ctx,
            )?)
        }
        "details" => {
            let key = args.get(3).ok_or_else(|| "missing book_key".to_string())?;
            serde_json::to_string_pretty(&host.book_details(&wasm_bytes, key, &mut ctx)?)
        }
        "chapters" => {
            let key = args.get(3).ok_or_else(|| "missing book_key".to_string())?;
            let page = args.get(4).and_then(|s| s.parse().ok());
            serde_json::to_string_pretty(&host.chapters(&wasm_bytes, key, page, &mut ctx)?)
        }
        "chapter" => {
            let key = args
                .get(3)
                .ok_or_else(|| "missing chapter_key".to_string())?;
            serde_json::to_string_pretty(&host.chapter_content(&wasm_bytes, key, &mut ctx)?)
        }
        other => return Err(format!("unknown command '{other}'")),
    }
    .map_err(|e| format!("encode JSON: {e}"))?;

    println!("{output}");
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    if let Some(result) = author::dispatch(&args) {
        return match result {
            Ok(()) => ExitCode::SUCCESS,
            Err(reason) => {
                eprintln!("error: {reason}");
                ExitCode::FAILURE
            }
        };
    }
    match run(args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            let reason = match err.as_str() {
                "registry.limit" => "module exceeds the size limit",
                "registry.unavailable" => "cannot read the local module",
                _ if err.contains(omnira_source_host::webview::WEBVIEW_REQUIRED_MARKER) => {
                    "verification required"
                }
                _ => "source command failed",
            };
            eprintln!("error: {reason}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn loopback_permissions_are_never_granted_to_origin_prefix_matches() {
        for origin in [
            "http://localhost:80",
            "http://127.0.0.1:8080",
            "http://localhost",
        ] {
            assert!(is_loopback(origin));
        }
        for origin in [
            "http://localhost.other.invalid",
            "http://127.0.0.10",
            "http://localhost:80@other.invalid",
            "http://127.0.0.1:80/path",
            "http://localhost?private",
            "http://localhost:0",
        ] {
            assert!(!is_loopback(origin));
        }
    }
}
