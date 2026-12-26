//! Declarative target assessment. A report can only narrow the current
//! sandbox's supported set. Never load a target runtime, consult a repository,
//! alter a grant, or treat a supplied version report as evidence of execution.
use super::{Result, manifest::Contract, read};
use nextreader_source_host::protocol::ABI_VERSION;
use serde_json::{Value, json};
use std::collections::BTreeSet;
use std::path::Path;

const BAD: &str = "use --target-host legacy or a UTF-8 nextreader-source --version --json report containing hostContracts";

pub(super) fn assessment(input: &str, contracts: &[Contract]) -> Result<(Value, bool)> {
    let legacy = input == "legacy";
    let mut features = BTreeSet::new();
    let mut variants = false;
    let mut abi = ABI_VERSION;
    if !legacy {
        let bytes = read(Path::new(input), 64 * 1024)?;
        let report: Value =
            serde_json::from_slice(bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(&bytes))
                .map_err(|_| BAD)?;
        if report["name"] != "nextreader-source" || report["protocol"] != 1 {
            return Err(BAD);
        }
        let number = |value: &Value| {
            value
                .as_u64()
                .and_then(|n| u32::try_from(n).ok())
                .filter(|n| *n != 0)
                .ok_or(BAD)
        };
        abi = number(&report["abi"])?;
        variants = report["packageVariants"] == 1;
        let entries = report["hostContracts"]
            .as_array()
            .filter(|list| list.len() <= 256)
            .ok_or(BAD)?;
        for entry in entries {
            let id = entry["id"]
                .as_str()
                .filter(|id| {
                    (1..=64).contains(&id.len())
                        && id.bytes().all(|c| {
                            c.is_ascii_lowercase()
                                || c.is_ascii_digit()
                                || matches!(c, b'.' | b'-' | b'_')
                        })
                })
                .ok_or(BAD)?;
            if !features.insert((id.to_owned(), number(&entry["version"])?)) {
                return Err(BAD);
            }
        }
    }
    let mut accepted = abi == ABI_VERSION;
    let mut proposals = Vec::new();
    for contract in contracts {
        let report = contract.features.restricted_to(|id, version| {
            abi == ABI_VERSION && features.contains(&(id.to_owned(), version))
        });
        let requires_selection = contract.bundled && !variants;
        let incompatible = requires_selection || !report.compatible() || abi != ABI_VERSION;
        let missing: Vec<_> = report.skipped.iter().filter(|f| f.required).collect();
        let fallback: Vec<_> = report.skipped.iter().filter(|f| !f.required).collect();
        proposals.push(json!({
            "source":contract.review.manifest.id,
            "compatible":!incompatible,
            "requiresVariantSelection":requires_selection,
            "missingRequired":missing,
            "needsFallback":fallback,
            "enabled":report.enabled,
        }));
        accepted &= !incompatible;
    }
    Ok((
        json!({
            "scope":"declaredContractsOnly", "executedOnTarget":false, "legacy":legacy,
            "abi":abi, "abiMatches":abi==ABI_VERSION, "compatible":accepted, "sources":proposals,
        }),
        accepted,
    ))
}
