use nextreader_source_host::policy::NetworkPolicy;
use nextreader_source_host::repository::read_module;
use nextreader_source_host::runtime::{SourceContext, WasmSourceHost, sha256_hex};
use std::env;
use std::path::Path;
use std::process::ExitCode;

fn usage() {
    eprintln!(
        "Usage:
  nextreader-source inspect <file.wasm> [--source ID]
  nextreader-source popular <file.wasm> <origin> [page]
  nextreader-source search  <file.wasm> <origin> <query> [page]
  nextreader-source details <file.wasm> <origin> <book_key>
  nextreader-source chapters <file.wasm> <origin> <book_key> [page]
  nextreader-source chapter <file.wasm> <origin> <chapter_key>"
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

fn run() -> Result<(), String> {
    let mut args: Vec<String> = env::args().skip(1).collect();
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

    if cmd == "inspect" {
        let ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
        if source.is_none() {
            let variants = host.inspect_variants(&wasm_bytes, &ctx)?;
            if !variants.is_empty() {
                let out = serde_json::json!({
                    "variants": variants,
                    "sha256": sha256_hex(&wasm_bytes),
                    "bytes": wasm_bytes.len(),
                });
                println!("{}", serde_json::to_string_pretty(&out).map_err(|e| e.to_string())?);
                return Ok(());
            }
        }
        let (review, features) = host.inspect_contract(&wasm_bytes, &ctx)?;
        let mut out = serde_json::json!(review);
        if !features.enabled.is_empty() || !features.skipped.is_empty() {
            out["negotiation"] = serde_json::json!(features);
        }
        out["sha256"] = sha256_hex(&wasm_bytes).into();
        out["bytes"] = wasm_bytes.len().into();
        println!(
            "{}",
            serde_json::to_string_pretty(&out).map_err(|e| e.to_string())?
        );
        return Ok(());
    }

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
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            let reason = match err.as_str() {
                "registry.limit" => "module exceeds the size limit",
                "registry.unavailable" => "cannot read the local module",
                _ if err.contains(nextreader_source_host::webview::WEBVIEW_REQUIRED_MARKER) => {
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
