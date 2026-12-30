//! Diagnose one authored reference against local binaries. The reserved repository
//! identity only groups the reviewed files. No index or module is fetched.
use super::{Options, USAGE, read, replay};
use omnira_engine::data::wasm_sources::video::probe;
use omnira_source_host::{
    content,
    dependencies::Requirement,
    protocol::ABI_VERSION,
    repository::{
        InstalledWasmSource, RepoSourceEntry, ReviewedModule, SourceInstaller,
        approve_manifest_origins, is_valid_source_id, read_module,
    },
    runtime::{WasmSourceHost, sha256_hex},
};
use serde_json::{Value, json};
use std::path::Path;

const REPOSITORY: &str = "https://offline.example.test/index.json";
const INVALID: &str = "source.invalid";
const LIMIT: &str = "source.limit";

struct Module {
    entry: RepoSourceEntry,
    requirements: Vec<Requirement>,
    bytes: Vec<u8>,
}

fn inspect(
    host: &WasmSourceHost,
    path: &Path,
    id: Option<&str>,
    origins: &Value,
    remaining: &mut usize,
    catalog: bool,
) -> Result<Module, String> {
    let bytes = read_module(path)?;
    *remaining = remaining.checked_sub(bytes.len()).ok_or(LIMIT)?;
    let selected = id.map(|key| host.for_source(key)).transpose()?;
    let contract = selected
        .as_ref()
        .unwrap_or(host)
        .installation_review(&bytes)
        .map_err(|(_, code)| code)?;
    if catalog
        && (contract.features.extractor_only()
            || !contract
                .features
                .enabled
                .iter()
                .any(|cap| cap.id == content::ID && cap.version == content::VERSION))
    {
        return Err("source.unsupported".into());
    }
    let manifest = contract.review.manifest;
    if manifest.nsfw || id.is_some_and(|id| id != manifest.id) {
        return Err("source.permission".into());
    }
    let origins: Vec<String> = serde_json::from_value(origins.clone()).map_err(|_| INVALID)?;
    approve_manifest_origins(&manifest.base_urls, &origins)?;
    let entry = RepoSourceEntry {
        id: manifest.id,
        name: manifest.name,
        lang: manifest.lang,
        abi: ABI_VERSION,
        version: manifest.version,
        nsfw: manifest.nsfw,
        description: manifest.description,
        origins,
        cover_origins: Vec::new(),
        icon_url: None,
        wasm_url: "https://offline.example.test/module.wasm".into(),
        sha256: sha256_hex(&bytes),
    };
    Ok(Module {
        entry,
        requirements: contract.dependencies,
        bytes,
    })
}

fn install(
    installer: &SourceInstaller,
    host: &WasmSourceHost,
    modules: &[Module],
) -> Result<InstalledWasmSource, String> {
    let mut set = Vec::new();
    for module in modules {
        let entry = &module.entry;
        let referenced = modules
            .iter()
            .any(|other| other.requirements.iter().any(|dep| dep.id == entry.id));
        if !referenced && module.requirements.is_empty() {
            installer.install_wasm(
                &host.for_source(&entry.id)?,
                &module.bytes,
                Some(&entry.sha256),
                entry.origins.clone(),
                Vec::new(),
                Some(REPOSITORY.into()),
            )?;
            continue;
        }
        let row = ReviewedModule {
            entry,
            requirements: &module.requirements,
            bytes: &module.bytes,
        };
        // One declared set, root first. Only the real installer evaluates
        // reachability, version ranges, pinned digests and missing members.
        if referenced {
            set.push(row);
        } else {
            set.insert(0, row);
        }
    }
    if !set.is_empty() {
        installer.install_reviewed_set(host, REPOSITORY, &set, &[])?;
    }
    installer
        .list_sources()?
        .into_iter()
        .find(|row| row.id == modules[0].entry.id)
        .ok_or_else(|| "source.unavailable".into())
}

fn modules(
    catalog: &Path,
    id: Option<&str>,
    path: &Path,
    plan: &Value,
    out: &mut Value,
) -> Result<(WasmSourceHost, Vec<Module>), String> {
    let rows = plan["modules"].as_array().ok_or(INVALID)?;
    if rows.len() > 16 {
        return Err(LIMIT.into());
    }
    out["moduleCount"] = rows.len().into();
    let plan_stage = out["stage"].take();
    out["stage"] = "catalog".into();
    let host = replay::Sandbox::default().host;
    let mut remaining = 64 * 1024 * 1024;
    let owner = inspect(
        &host,
        catalog,
        id,
        &plan["catalogOrigins"],
        &mut remaining,
        true,
    )?;
    let mut modules = vec![owner];
    for (index, row) in rows.iter().enumerate() {
        out["stage"] = "module".into();
        out["moduleIndex"] = index.into();
        let file = row["file"].as_str().ok_or(INVALID)?;
        let id = row["id"].as_str().ok_or(INVALID)?;
        if row.as_object().is_none_or(|o| o.len() != 3)
            || !is_valid_source_id(id)
            || !file.ends_with(".wasm")
            || file.len() > 240
            || !file
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.'))
        {
            return Err(INVALID.into());
        }
        if modules.iter().any(|m| m.entry.id.eq_ignore_ascii_case(id)) {
            return Err("source.conflict".into());
        }
        modules.push(inspect(
            &host,
            &path.with_file_name(file),
            Some(id),
            &row["origins"],
            &mut remaining,
            false,
        )?);
    }
    out["moduleIndex"] = Value::Null;
    // The caller still has to validate the selected route and origin grants.
    out["stage"] = plan_stage;
    Ok((host, modules))
}

fn taps<'a>(
    plan: &'a Value,
    modules: &'a [Module],
) -> Result<Vec<probe::ExtractorTap<'a>>, String> {
    let Some(route) = plan.get("route") else {
        return Ok(Vec::new());
    };
    let route = route.as_array().ok_or(INVALID)?;
    if route.len() >= omnira_source_host::dependencies::MAX_EXTRACTORS {
        return Err(LIMIT.into());
    }
    let mut used = std::collections::HashSet::new();
    route
        .iter()
        .map(|step| {
            let row = step.as_object().ok_or(INVALID)?;
            let index = step["module"]
                .as_u64()
                .and_then(|n| usize::try_from(n).ok())
                .ok_or(INVALID)?;
            let module = &modules.get(index).ok_or(INVALID)?.entry;
            let label = row
                .get("label")
                .map(|name| {
                    name.as_str()
                        .filter(|s| {
                            !s.trim().is_empty()
                                && s.len() <= 256
                                && !s.chars().any(char::is_control)
                        })
                        .ok_or(INVALID)
                })
                .transpose()?;
            if !used.insert(index) || row.len() != 1 + usize::from(label.is_some()) {
                return Err(INVALID.into());
            }
            Ok(probe::ExtractorTap {
                source: &module.id,
                origins: &module.origins,
                label,
            })
        })
        .collect()
}

/// The plan describes local files. Only the separate command-line list
/// authorizes public origins for this isolated live operation.
pub(super) fn live(
    options: &Options<'_>,
    target: &probe::Probe<'_>,
    wasm: &[u8],
    out: &mut Value,
    caption: Option<std::num::NonZeroUsize>,
) -> Result<(), String> {
    out["stage"] = "extractorPlan".into();
    if options.get("--live").is_none() {
        return Err("source.permission".into());
    }
    let path = Path::new(options.get("--modules").ok_or(INVALID)?);
    let approved = options
        .get("--extractor-origins")
        .ok_or("source.permission")?
        .split(',')
        .collect::<Vec<_>>();
    if approved.len() > 32
        || approved
            .iter()
            .enumerate()
            .any(|(index, origin)| origin.is_empty() || approved[..index].contains(origin))
    {
        return Err(INVALID.into());
    }
    let bytes = read(path, 64 * 1024).map_err(|_| INVALID)?;
    let plan: Value = serde_json::from_slice(&bytes).map_err(|_| INVALID)?;
    if plan["version"].as_u64() != Some(1)
        || plan
            .as_object()
            .is_none_or(|o| o.len() != 3 + usize::from(o.contains_key("route")))
        || plan["catalogOrigins"] != json!(target.catalog.origins)
    {
        return Err(INVALID.into());
    }
    let catalog = Path::new(options.single().map_err(|_| INVALID)?);
    let (host, set) = modules(catalog, Some(target.catalog.source), path, &plan, out)?;
    if set.len() <= 1
        || set[0].bytes != wasm
        || set[1..]
            .iter()
            .flat_map(|m| &m.entry.origins)
            .any(|origin| !approved.contains(&origin.as_str()))
        || approved.iter().any(|origin| {
            !set[1..]
                .iter()
                .any(|m| m.entry.origins.iter().any(|o| o.as_str() == *origin))
        })
    {
        return Err("source.permission".into());
    }
    let route = taps(&plan, &set[1..])?;
    out["moduleSha256"] = json!(set[1..].iter().map(|m| &m.entry.sha256).collect::<Vec<_>>());
    target.run_registered(
        out,
        options.get("--part-key"),
        caption,
        &route,
        |installer| install(installer, &host, &set),
    )
}

fn select(
    catalog: &Path,
    id: Option<&str>,
    path: &Path,
    chain: bool,
    out: &mut Value,
) -> Result<(), String> {
    let bytes = read(path, 64 * 1024).map_err(|_| INVALID)?;
    let plan: Value = serde_json::from_slice(&bytes).map_err(|_| INVALID)?;
    if plan["version"].as_u64() != Some(1)
        || plan.as_object().is_none_or(|o| {
            o.len() != 4 + usize::from(chain) + usize::from(chain && o.contains_key("route"))
        })
    {
        return Err(INVALID.into());
    }
    let work = if chain {
        Some(
            plan["workKey"]
                .as_str()
                .filter(|k| (1..=256).contains(&k.len()))
                .ok_or(INVALID)?,
        )
    } else {
        None
    };
    let reference = plan["reference"].as_str().ok_or(INVALID)?;
    let (host, modules) = modules(catalog, id, path, &plan, out)?;
    let route = taps(&plan, &modules[1..])?;
    out["stage"] = "install".into();
    let (selected, stage) = probe::extractor_path(reference, work, &route, |installer| {
        let installed = install(installer, &host, &modules)?;
        out["stage"] = if chain { "chain" } else { "selection" }.into();
        Ok(installed)
    })?;
    let index_of = |id: &str| {
        modules[1..]
            .iter()
            .position(|m| m.entry.id == id)
            .ok_or("source.stale")
    };
    let index = index_of(&selected)?;
    let (endpoint, network) = match stage {
        probe::ExtractorStage::Selection(needed) => {
            out["selectedVersion"] = modules[index + 1].entry.version.into();
            (index, needed)
        }
        probe::ExtractorStage::NetworkReview(id) => {
            out["stage"] = "networkReview".into();
            (index_of(&id)?, true)
        }
        probe::ExtractorStage::Choices { deferred, direct } => {
            out["selectedIndex"] = index.into();
            out["stage"] = "extractorChoices".into();
            out["extractorChoices"] = deferred.into();
            out["qualities"] = direct.into();
            return Ok(());
        }
        probe::ExtractorStage::Terminal(id, captions) => {
            out["stage"] = "terminal".into();
            out["captions"] = captions.into();
            (index_of(&id)?, false)
        }
    };
    out["selectedIndex"] = index.into();
    if chain {
        out["moduleIndex"] = endpoint.into();
    }
    out["originCount"] = modules[endpoint + 1].entry.origins.len().into();
    out["reviewRequired"] = network.into();
    Ok(())
}

pub(super) fn run(options: &Options<'_>) -> super::Result<()> {
    let catalog = Path::new(options.single()?);
    let plan = Path::new(options.get("--modules").ok_or(USAGE)?);
    let mut report = json!({"version":1,"offline":true,"stage":"plan"});
    let result = select(
        catalog,
        options.get("--source"),
        plan,
        options.get("--chain").is_some(),
        &mut report,
    );
    report["ok"] = result.is_ok().into();
    if let Err(error) = &result {
        report["error"] = match error.as_str() {
            "video.expired" => "source.expired",
            "video.limit" => LIMIT,
            "video.permission" => "source.permission",
            "video.stale" => "source.stale",
            "video.invalid" => "source.invalid_response",
            "video.unsupported" => "source.unsupported",
            "registry.limit" => LIMIT,
            "registry.unavailable" | "source.storage" => "source.storage",
            "source.conflict"
            | "source.dependency_conflict"
            | "source.id_mismatch"
            | "source.selection_required" => error.as_str(),
            _ => replay::public_error(error),
        }
        .into();
    }
    println!("{report}");
    result.map_err(|_| "offline extractor selection failed. Check the reported stage, module IDs, origins and required versions")
}
