use super::{Options, Result, USAGE, module, read};
use nextreader_source_host::capabilities::{Capability, Negotiation, SUPPORTED};
use nextreader_source_host::media::ManifestReview;
use nextreader_source_host::policy::NetworkPolicy;
use nextreader_source_host::preferences::Schema;
use nextreader_source_host::protocol::ABI_VERSION;
use nextreader_source_host::repository::{
    WASM_LIMIT, is_valid_source_id, manifest_origins, releases, verify_release,
};
use nextreader_source_host::runtime::{SourceContext, WasmSourceHost, sha256_hex};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::Write;
use std::path::Path;
use std::sync::Arc;

const CONTRACT: &str = "cannot read a compatible source manifest. Check the ABI, capabilities and --source ID";
const INDEX: &str = "invalid release index. Check the schema, channels, assets and --repo-url";
const MISMATCH: &str = "release does not match the module identity, version, permissions, size or digest";
const UTILITIES: &str = "Prefer host.utilities v1 for JSON paths, XML, regex, encoding, dates, images, archives and playlists. Keep parsers and codecs out of the guest.";

pub(super) struct Contract {
    pub review: ManifestReview,
    pub origins: Vec<String>,
    pub features: Negotiation,
    pub settings: Option<Arc<Schema>>,
    pub account_origins: Vec<String>,
}

pub(super) fn inspect(host: &WasmSourceHost, bytes: &[u8]) -> Result<Contract> {
    let closed = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let (review, features) = host.inspect_contract(bytes, &closed).map_err(|error| {
        match error.as_str() {
            "source.selection_required" => "select a bundle variant with --source ID",
            "source.incompatible" => "this guest needs an unsupported capability version",
            _ => CONTRACT,
        }
    })?;
    if !is_valid_source_id(&review.manifest.id) {
        return Err(CONTRACT);
    }
    let settings = if features.enabled.iter().any(|entry| entry.id == nextreader_source_host::preferences::ID) {
        host.preferences(bytes, &closed).map_err(|_| "invalid guest preferences schema")?
    } else {
        None
    };
    let account_origins = if features.enabled.iter().any(|entry| entry.id == nextreader_source_host::accounts::ID) {
        host.accounts(bytes, &closed).map_err(|_| "invalid public device-account configuration")?
            .into_iter().map(|account| account.origin).collect()
    } else {
        Vec::new()
    };
    let origins = manifest_origins(&review.manifest.base_urls).map_err(|_| "invalid public source origin")?;
    Ok(Contract { review, origins, features, settings, account_origins })
}

struct Index {
    catalog: releases::Catalog,
    signed: Option<(i64, i64)>,
}

fn catalog(path: &str, url: &str, options: &Options<'_>) -> Result<Index> {
    let raw = read(Path::new(path), 2 * 1024 * 1024)?;
    let signed = match (options.get("--public-key"), options.get("--signature")) {
        (None, None) => None,
        (Some(key), Some(file)) => {
            let signature = read(Path::new(file), 130)?;
            let metadata = releases::verify_signature(url, key, &raw, &signature)
                .map_err(|_| "invalid or expired signed index. Check the trusted key, signature and repository URL")?;
            Some((metadata.sequence, metadata.expires_at))
        }
        _ => return Err("supply both --public-key KEY and --signature FILE"),
    };
    Ok(Index { catalog: releases::parse(&raw, url).map_err(|_| INDEX)?, signed })
}

fn release_summary(index: &Index, output: &mut Value) {
    let mut channels = BTreeMap::new();
    for row in &index.catalog.rows {
        *channels.entry(&row.channel).or_insert(0usize) += 1;
    }
    output["releases"] = index.catalog.rows.len().into();
    output["channels"] = json!(channels);
    output["supportedAbiRows"] = index.catalog.rows.iter().filter(|row| row.entry.abi == ABI_VERSION).count().into();
    output["signatureVerified"] = index.signed.is_some().into();
    if let Some((sequence, expiry)) = index.signed {
        output["sequence"] = sequence.into();
        output["expiresAt"] = expiry.into();
    }
}

pub(super) fn run(command: &str, options: &Options<'_>) -> Result<()> {
    let input = options.single()?;
    let selected = options.get("--source");
    let index = match (options.get("--index"), options.get("--repo-url")) {
        (None, None) if options.get("--public-key").is_none() && options.get("--signature").is_none() => None,
        (Some(path), Some(url)) => Some(catalog(path, url, options)?),
        (None, Some(url)) if selected.is_none() && input.to_ascii_lowercase().ends_with(".json") => {
            let mut out = json!({"moduleVerified":false, "digestVerified":false});
            release_summary(&catalog(input, url, options)?, &mut out);
            println!("{out:#}");
            return Ok(());
        }
        _ => return Err("supply both --index FILE and --repo-url HTTPS_URL for a module, or validate <index.json> --repo-url HTTPS_URL"),
    };
    let bytes = module(input)?;
    let digest = sha256_hex(&bytes);
    let host = WasmSourceHost::default();
    let closed = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let variants = if selected.is_none() {
        host.inspect_variants(&bytes, &closed).map_err(|_| CONTRACT)?
    } else {
        Vec::new()
    };
    let mut contracts = Vec::new();
    if let Some(id) = selected {
        contracts.push(inspect(&host.for_source(id).map_err(|_| CONTRACT)?, &bytes)?);
    } else if variants.is_empty() {
        contracts.push(inspect(&host, &bytes)?);
    } else {
        for variant in &variants {
            let pinned = host.for_source(&variant.id).map_err(|_| CONTRACT)?;
            contracts.push(inspect(&pinned, &bytes)?);
        }
    }
    if command == "docs" {
        docs(&contracts, &digest, bytes.len());
        return Ok(());
    }

    // Preserve the original inspect JSON, including top-level manifest or variants.
    let mut out = if variants.is_empty() {
        report(&contracts[0])
    } else {
        json!({"variants":variants, "contracts":contracts.iter().map(report).collect::<Vec<_>>()})
    };
    out["sha256"] = json!(digest);
    out["bytes"] = bytes.len().into();
    out["maxBytes"] = WASM_LIMIT.into();
    out["abi"] = ABI_VERSION.into();
    out["compatible"] = true.into();
    out["supportedCapabilities"] = json!(SUPPORTED);
    out["guidance"] = UTILITIES.into();
    if command == "validate" {
        out["signatureVerified"] = false.into();
        out["moduleVerified"] = false.into();
        out["digestVerified"] = false.into();
    }
    if let Some(index) = index {
        let mut verified = Vec::new();
        for contract in &contracts {
            let manifest = &contract.review.manifest;
            let mut found = false;
            for row in index.catalog.rows.iter().filter(|row| {
                row.entry.id == manifest.id && row.entry.version == manifest.version
                    && row.entry.sha256 == digest
            }) {
                if row.size.is_some_and(|size| size as usize != bytes.len()) {
                    return Err(MISMATCH);
                }
                verify_release(&host, &bytes, &row.entry).map_err(|_| MISMATCH)?;
                verified.push(json!({"id":row.entry.id, "channel":row.channel, "version":row.entry.version}));
                found = true;
            }
            if !found {
                return Err(MISMATCH);
            }
        }
        release_summary(&index, &mut out);
        out["verifiedReleases"] = Value::Array(verified);
        out["moduleVerified"] = true.into();
        out["digestVerified"] = true.into();
    }
    if command == "package" {
        let output = options.get("--out").ok_or(USAGE)?;
        write_package(Path::new(output), &bytes)?;
        out["packaged"] = true.into();
    }
    println!("{out:#}");
    Ok(())
}

fn report(contract: &Contract) -> Value {
    let mut result = json!(contract.review);
    result["origins"] = json!(contract.origins);
    if !contract.account_origins.is_empty() {
        result["accountCount"] = contract.account_origins.len().into();
        result["accountOrigins"] = json!(contract.account_origins);
    }
    if !contract.features.enabled.is_empty() || !contract.features.skipped.is_empty() {
        result["negotiation"] = json!(contract.features);
    }
    result
}

fn write_package(output: &Path, bytes: &[u8]) -> Result<()> {
    const ERROR: &str = "cannot create package. Choose a new path in a writable directory that supports hard links";
    let parent = output.parent().ok_or(ERROR)?;
    let temporary = parent.join(format!(".nextreader-build-{}.tmp", std::process::id()));
    if temporary == output {
        return Err(ERROR);
    }
    let mut file = File::create_new(&temporary).map_err(|_| ERROR)?;
    let written = file.write_all(bytes).and_then(|_| file.sync_all());
    drop(file);
    // Link a complete file atomically. Unlike rename, never replace an existing target.
    let result = written.and_then(|_| fs::hard_link(&temporary, output));
    let _ = fs::remove_file(temporary);
    result.map_err(|_| ERROR)
}

fn label(value: &str) -> String {
    let mut safe = String::new();
    for c in value.chars().take(256) {
        if c.is_control() || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}') {
            safe.push(' ');
        } else {
            if c.is_ascii_punctuation() {
                safe.push('\\');
            }
            safe.push(c);
        }
    }
    safe
}

fn features(caps: &[Capability]) -> String {
    if caps.is_empty() {
        return "None".to_owned();
    }
    caps.iter().map(|cap| {
        let required = if cap.required { " required" } else { "" };
        format!("'{}' v{}{required}", cap.id, cap.version)
    }).collect::<Vec<_>>().join(", ")
}

fn docs(contracts: &[Contract], digest: &str, size: usize) {
    println!("# Source package\n\nABI {ABI_VERSION} · {size} of {WASM_LIMIT} bytes\n\nSHA-256 {digest}\n");
    for contract in contracts {
        let m = &contract.review.manifest;
        println!("## {}\n", label(&m.name));
        println!("- ID {}", label(&m.id));
        println!("- Version {}", m.version);
        println!("- Language {}", label(&m.lang));
        println!("- Adult content {}", m.nsfw);
        println!("- Latest listing {}", m.supports_latest);
        println!("- Page actions {}", contract.review.page_actions.len());
        if !contract.account_origins.is_empty() {
            println!("- Device account origins {}", contract.account_origins.len());
        }
        println!("- Enabled capabilities {}", features(&contract.features.enabled));
        println!("- Skipped optional capabilities {}", features(&contract.features.skipped));
        for origin in &contract.origins {
            println!("- Declared origin {}", label(origin));
        }
        println!();
    }
    println!("## Authoring\n\n{UTILITIES}\n\nDeclared origins still require explicit user approval.");
}
