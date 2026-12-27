//! Offline compatibility review only. Never open a registry, accept a grant,
//! or infer that stored book keys and reading progress will survive a change.
use super::{
    Options, Result, USAGE,
    manifest::{Contract, inspect},
    module, replay,
};
use nextreader_source_host::{
    policy::NetworkPolicy,
    preferences::{Field, Schema},
    protocol::ABI_VERSION,
    repository::{WASM_LIMIT, approve_manifest_origins},
    runtime::{SourceContext, WasmSourceHost, sha256_hex},
};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default)]
struct Module {
    sandbox: replay::Sandbox,
    summary: Value,
    variants: BTreeMap<String, Result<Contract>>,
}

impl Module {
    fn load(bytes: &[u8], selection: Option<&str>) -> Self {
        let closed = SourceContext::new(NetworkPolicy::strict(Vec::new()));
        let mut output = Self {
            summary: json!({"bytes":bytes.len(),"sha256":sha256_hex(bytes)}),
            ..Self::default()
        };
        let host = &output.sandbox.host;
        let variants = match host.inspect_variants(bytes, &closed) {
            Ok(variants) => variants,
            Err(error) => {
                // Use the ABI checked by the production runtime. Never pass
                // through a guest-provided message or decoder exception.
                let abi = error
                    .strip_prefix("unsupported source ABI version ")
                    .and_then(|s| s.split_once(" (expected "))
                    .and_then(|(number, _)| number.parse::<u32>().ok());
                let issue = match error.as_str() {
                    "source.incompatible" => "unsupportedRequiredCapability",
                    "source.capabilities" => "invalidCapabilities",
                    "source.limit" | "media.limit" => "hostLimit",
                    _ if abi.is_some() => "unsupportedAbi",
                    _ => "invalidModuleOrManifest",
                };
                output.summary["abi"] = json!(abi);
                output.summary["issue"] = issue.into();
                return output;
            }
        };
        output.summary["abi"] = ABI_VERSION.into();
        output.summary["bundle"] = (!variants.is_empty()).into();
        if let Some(id) = selection {
            output.variants.insert(id.into(), selected(host, bytes, id));
        } else if variants.is_empty() {
            match inspect(host, bytes) {
                Ok(contract) => {
                    output
                        .variants
                        .insert(contract.review.manifest.id.clone(), Ok(contract));
                }
                Err(error) => output.summary["issue"] = error.into(),
            }
        } else {
            for row in variants {
                let report = selected(host, bytes, &row.id);
                output.variants.insert(row.id, report);
            }
        }
        output
    }

    fn rejected(&self) -> bool {
        self.variants.is_empty() || self.variants.values().any(|entry| entry.is_err())
    }
}

fn selected(host: &WasmSourceHost, bytes: &[u8], id: &str) -> Result<Contract> {
    let source = host.for_source(id).map_err(|_| "invalid source ID")?;
    inspect(&source, bytes)
}

fn details(id: &str, contract: Option<&Result<Contract>>) -> Value {
    let Some(contract) = contract else {
        return Value::Null;
    };
    let contract = match contract {
        Ok(value) => value,
        Err(issue) => return json!({"id":id, "issue":issue}),
    };
    let manifest = &contract.review.manifest;
    let language = (manifest.lang.len() <= 64
        && manifest
            .lang
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-')))
    .then_some(&manifest.lang);
    json!({
        "id":id, "language":language, "version":manifest.version, "nsfw":manifest.nsfw,
        "supportedTypes":contract.supported_types,
        "origins":contract.origins,
        "accountOrigins":contract.account_origins,
        "packageVariant":contract.bundled, "discovery":contract.discovery,
        "extractorOnly":contract.features.extractor_only(),
        "dependencies":contract.dependencies.iter().map(|r| &r.id).collect::<Vec<_>>(),
        "requirements":contract.dependencies,
        "reviewableOrigins":approve_manifest_origins(&manifest.base_urls, &contract.origins).is_ok(),
        "enabled":contract.features.enabled, "skipped":contract.features.skipped,
        "required":contract.features.enabled.iter().filter(|cap| cap.required)
            .map(|cap| &cap.id).collect::<Vec<_>>(),
        "settingsVersion":contract.settings.as_ref().map(|schema| schema.version),
        "pageActions":contract.review.page_actions,
        "media":contract.review.media,
        "supportsLatest":manifest.supports_latest,
    })
}

fn fields(schema: Option<&Schema>) -> &[Field] {
    schema.map_or(&[], |schema| schema.items.as_slice())
}

fn recognizes(field: &Field, name: &str) -> bool {
    field.key == name || field.aliases.iter().any(|alias| alias == name)
}

// Only keys and the kind of change leave this function. Do not output labels,
// values, credentials, login origins or visibility operands from either guest.
fn settings(old: Option<&Schema>, new: Option<&Schema>) -> Value {
    let before = fields(old);
    let after = fields(new);
    let mut changes = Vec::new();
    if old.map(|s| s.version) > new.map(|s| s.version) {
        changes.push(json!({"change":"previousSettingsVersionNewer"}));
    }
    for field in before {
        let Some(next) = after.iter().find(|f| recognizes(f, &field.key)) else {
            changes.push(json!({"key":field.key, "change":"keyRemoved"}));
            continue;
        };
        if field.key != next.key {
            changes.push(json!({
                "key":field.key, "change":"renamedWithAlias", "newKey":next.key,
                "rollbackAlias":recognizes(field, &next.key),
            }));
        }
        for alias in field
            .aliases
            .iter()
            .filter(|alias| !recognizes(next, alias))
        {
            changes.push(json!({"key":field.key,"change":"aliasRemoved","alias":alias}));
        }
        if field.kind != next.kind {
            changes.push(
                json!({"key":field.key,"change":"kindChanged","old":field.kind,"new":next.kind}),
            );
        }
        if field.origin != next.origin {
            changes.push(json!({"key":field.key,"change":"loginOrSecretOriginChanged"}));
        }
        if field.defaults != next.defaults {
            changes.push(json!({"key":field.key, "change":"defaultChanged"}));
        }
        let condition = |f: &Field| f.when.as_ref().map(|c| (c.key.clone(), c.equals.clone()));
        if field.required != next.required
            || field.min != next.min
            || field.max != next.max
            || field.limit != next.limit
            || field.step != next.step
            || condition(field) != condition(next)
            || field
                .choices
                .iter()
                .any(|choice| !next.choices.iter().any(|new| new.key == choice.key))
        {
            changes.push(json!({"key":field.key,"change":"savedValuesNeedReview"}));
        }
    }
    for field in after {
        let mapped = before
            .iter()
            .filter(|previous| recognizes(field, &previous.key))
            .count();
        if mapped == 0 {
            changes.push(json!({"key":field.key,"change":"keyAdded","required":field.required}));
        } else if mapped > 1 {
            changes.push(json!({"key":field.key,"change":"multiplePriorKeys"}));
        }
    }
    Value::Array(changes)
}

fn compare(old: &Module, new: &Module, from: &str, to: &str) -> Value {
    let before = old.variants.get(from);
    let after = new.variants.get(to);
    let previous = details(from, before);
    let proposed = details(to, after);
    let mut result = json!({"previous":previous, "proposed":proposed});
    let (Some(Ok(a)), Some(Ok(b))) = (before, after) else {
        result["status"] = match (before, after) {
            (None, Some(Ok(_))) => "added",
            (Some(Ok(_)), None) => "removed",
            _ => "rejected",
        }
        .into();
        return result;
    };
    let left = &a.review.manifest;
    let right = &b.review.manifest;
    let mut changes: Vec<&str> = [
        "id",
        "language",
        "version",
        "nsfw",
        "supportedTypes",
        "origins",
        "enabled",
        "required",
        "skipped",
        "settingsVersion",
        "pageActions",
        "media",
        "supportsLatest",
        "accountOrigins",
        "packageVariant",
        "discovery",
        "extractorOnly",
        "requirements",
    ]
    .into_iter()
    .filter(|key| previous[*key] != proposed[*key])
    .collect();
    if a.account_contracts.iter().any(|(origin, descriptor)| {
        b.account_contracts
            .get(origin)
            .is_some_and(|new| new != descriptor)
    }) {
        changes.push("accountAuthorizationChanged");
    }
    if a.ireader_ids != b.ireader_ids {
        changes.push("ireaderMigrationIdsChanged");
    }
    if left.name != right.name {
        changes.push("displayName");
    }
    if left.description != right.description {
        changes.push("description");
    }
    if a.origins.first() != b.origins.first() {
        changes.push("primaryOrigin");
    }
    let same_bytes = old.summary["sha256"] == new.summary["sha256"];
    if right.version < left.version {
        changes.push("versionDecreased");
    } else if right.version == left.version && !same_bytes {
        changes.push("sameVersionDifferentBytes");
    }
    let migration = settings(a.settings.as_deref(), b.settings.as_deref());
    if migration.as_array().is_some_and(|items| !items.is_empty()) {
        changes.push("settingsMigration");
    }
    let introduced = b
        .origins
        .iter()
        .filter(|value| !a.origins.contains(value))
        .collect::<Vec<_>>();
    result["status"] = if from != to {
        "differentIdentity"
    } else if a.features.extractor_only() != b.features.extractor_only() {
        "incompatibleRole"
    } else if same_bytes && changes.is_empty() {
        "unchanged"
    } else {
        "review"
    }
    .into();
    result["changes"] = json!(changes);
    result["settings"] = migration;
    result["addedOrigins"] = json!(introduced);
    result["removedOrigins"] = json!(
        a.origins
            .iter()
            .filter(|value| !b.origins.contains(value))
            .collect::<Vec<_>>()
    );
    result
}

pub(super) fn run(options: &Options<'_>) -> Result<()> {
    let [old, new] = options.args.as_slice() else {
        return Err(USAGE);
    };
    let selected = options.get("--source");
    if selected.is_none() && options.get("--previous-source").is_some() {
        return Err("--previous-source requires --source ID");
    }
    let cases = options.get("--cases");
    if cases.is_none() && options.get("--case").is_some() {
        return Err("--case requires --cases FILE");
    }
    // Both reports describe the exact same bytes, even while a watch build runs.
    let previous = module(old)?;
    let proposed = module(new)?;
    let old = Module::load(&previous, options.get("--previous-source").or(selected));
    let new = Module::load(&proposed, selected);
    let mut pairs = Vec::new();
    if !old.variants.is_empty() && !new.variants.is_empty() {
        if old.variants.len() == 1 && new.variants.len() == 1 {
            let from = old.variants.keys().next().ok_or(USAGE)?;
            let to = new.variants.keys().next().ok_or(USAGE)?;
            pairs.push(compare(&old, &new, from, to));
        } else {
            let ids: BTreeSet<_> = old.variants.keys().chain(new.variants.keys()).collect();
            for id in ids {
                pairs.push(compare(&old, &new, id, id));
            }
        }
    }
    let accepted = !old.rejected() && !new.rejected();
    let role_change = pairs
        .iter()
        .any(|pair| pair["status"] == "incompatibleRole");
    let delta =
        new.summary["bytes"].as_i64().ok_or(USAGE)? - old.summary["bytes"].as_i64().ok_or(USAGE)?;
    let mut report = json!({
        "operation":"compare","hostAbi":ABI_VERSION,"maxBytes":WASM_LIMIT,"byteDelta":delta,
        "previous":old.summary, "proposed":new.summary,"variants":pairs,
        "contractsAccepted":accepted, "incompatibleRole":role_change,
        "dependencyAvailabilityChecked":false,
        "profileChecked":false, "releaseVerified":false,
    });
    let mut status = Ok(());
    if !accepted {
        status = Err("one or more guest contracts were rejected. Review the offline comparison");
        if cases.is_some() {
            report["replay"] = json!({"issue":"rejectedContract"});
        }
    } else if role_change {
        status = Err("an installed catalog cannot change into a dedicated extractor or vice versa");
        if cases.is_some() {
            report["replay"] = json!({"issue":"incompatibleRole"});
        }
    } else if let Some(path) = cases {
        match replay::compare(
            (&old.sandbox, &previous),
            (&new.sandbox, &proposed),
            options,
            path,
        ) {
            Ok((summary, failed)) => {
                report["replay"] = summary;
                if failed {
                    status = Err(
                        "offline behavior changed or expectations failed. Reproduce the affected --case with run --trace on each module",
                    );
                }
            }
            Err(reason) => {
                report["replay"] = json!({"issue":reason});
                status = Err(reason);
            }
        }
    }
    println!("{report:#}");
    status
}
