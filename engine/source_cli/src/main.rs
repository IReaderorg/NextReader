use nextreader_source_host::policy::NetworkPolicy;
use nextreader_source_host::runtime::{SourceContext, WasmSourceHost, sha256_hex};
use std::env;
use std::fs;
use std::process::ExitCode;

fn usage() {
    eprintln!(
        "Usage:
  nextreader-source inspect <file.wasm>
  nextreader-source popular <file.wasm> <origin> [page]
  nextreader-source search  <file.wasm> <origin> <query> [page]
  nextreader-source details <file.wasm> <origin> <book_key>
  nextreader-source chapters <file.wasm> <origin> <book_key> [page]
  nextreader-source chapter <file.wasm> <origin> <chapter_key>"
    );
}

fn run() -> Result<(), String> {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.len() < 2 {
        usage();
        return Err("missing command or .wasm path".into());
    }
    let cmd = args[0].as_str();
    let wasm_path = &args[1];
    let wasm_bytes =
        fs::read(wasm_path).map_err(|e| format!("failed reading '{wasm_path}': {e}"))?;
    let host = WasmSourceHost::default();

    if cmd == "inspect" {
        let mut ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
        let manifest = host.inspect_manifest(&wasm_bytes, &mut ctx)?;
        let out = serde_json::json!({
            "sha256": sha256_hex(&wasm_bytes),
            "bytes": wasm_bytes.len(),
            "manifest": manifest,
        });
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
    let allow_loopback =
        origin.starts_with("http://127.0.0.1") || origin.starts_with("http://localhost");
    let policy = if allow_loopback {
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
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}
