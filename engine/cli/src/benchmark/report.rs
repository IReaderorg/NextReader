use super::{MAX_ITERATIONS, Workload, measure::Measurement};
use crate::{
    CliError, CliResult,
    fixture::{self, FixtureSpec},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub(super) const VERSION: u32 = 2;
const LEGACY: u32 = 1;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Case {
    ProcessStartup,
    EngineStartup,
    Shelf,
    ShelfPage,
    ChapterOpen,
    Search,
    DatabaseCounts,
    DatabaseIntegrity,
    ImportEpub,
    BackupCreate,
    DownloadQueue,
    TranslationLookup,
    ReadingRules,
    HttpShelf,
    HttpSearch,
    HttpShelfPage,
    HttpChapterText,
}

impl Case {
    pub(super) fn http(self) -> bool {
        matches!(
            self,
            Self::HttpShelf | Self::HttpSearch | Self::HttpShelfPage | Self::HttpChapterText
        )
    }
}

impl Workload {
    pub(super) fn cases(self, version: u32) -> Vec<Case> {
        use Case::*;
        const GROUPS: &[(Workload, &[Case])] = &[
            (Workload::Startup, &[ProcessStartup, EngineStartup]),
            (Workload::Library, &[Shelf, ShelfPage, ChapterOpen]),
            (Workload::Search, &[Search]),
            (Workload::Database, &[DatabaseCounts, DatabaseIntegrity]),
            (Workload::Import, &[ImportEpub]),
            (Workload::Backup, &[BackupCreate]),
            (Workload::Downloads, &[DownloadQueue]),
            (Workload::Translation, &[TranslationLookup]),
            (Workload::Rules, &[ReadingRules]),
            (
                Workload::Http,
                &[HttpShelf, HttpSearch, HttpShelfPage, HttpChapterText],
            ),
        ];
        GROUPS
            .iter()
            .filter(|(group, _)| self == Workload::All || *group == self)
            .flat_map(|(_, cases)| cases.iter().copied())
            .filter(|case| version != LEGACY || !case.http())
            .collect()
    }
}

/// Compatibility is explicit. Never collect hostnames, IDs or hardware serials.
#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Identity {
    pub workload: Workload,
    pub books: u32,
    pub chapters: u32,
    pub iterations: u32,
    fixture_version: u32,
    database_schema: u32,
    profile: String,
    rustc: String,
    target: String,
    os: String,
    arch: String,
    logical_cpus: Option<usize>,
    cpu_class: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cpu_features: Option<String>,
}

fn cpu_class() -> &'static str {
    #[cfg(any(target_arch = "x86_64", target_arch = "x86"))]
    if std::is_x86_feature_detected!("avx2") {
        return "avx2";
    }
    #[cfg(target_arch = "aarch64")]
    if std::arch::is_aarch64_feature_detected!("neon") {
        return "neon";
    }
    "generic"
}

// Bucket by a small, fixed feature list. No environment-specific user input,
// model strings, hostnames, serial numbers or persistent machine IDs.
fn cpu_features() -> String {
    #[cfg(any(target_arch = "x86_64", target_arch = "x86"))]
    let features = [
        ("sse4.2", std::is_x86_feature_detected!("sse4.2")),
        ("popcnt", std::is_x86_feature_detected!("popcnt")),
        ("bmi2", std::is_x86_feature_detected!("bmi2")),
        ("fma", std::is_x86_feature_detected!("fma")),
        ("avx2", std::is_x86_feature_detected!("avx2")),
        ("avx512bw", std::is_x86_feature_detected!("avx512bw")),
    ];
    #[cfg(target_arch = "aarch64")]
    let features = [
        ("neon", std::arch::is_aarch64_feature_detected!("neon")),
        (
            "dotprod",
            std::arch::is_aarch64_feature_detected!("dotprod"),
        ),
        ("sve", std::arch::is_aarch64_feature_detected!("sve")),
    ];
    #[cfg(not(any(target_arch = "x86_64", target_arch = "x86", target_arch = "aarch64")))]
    let features: [(&str, bool); 0] = [];
    let names = features
        .into_iter()
        .filter_map(|(name, present)| present.then_some(name))
        .collect::<Vec<_>>();
    if names.is_empty() {
        "base".to_owned()
    } else {
        names.join("+")
    }
}

impl Identity {
    pub fn current(workload: Workload, spec: FixtureSpec, iterations: u32, version: u32) -> Self {
        Self {
            workload,
            books: spec.books,
            chapters: spec.chapters,
            iterations,
            fixture_version: fixture::VERSION,
            database_schema: nextreader_engine::data::sqlite::SCHEMA_VERSION,
            profile: env!("NEXTREADER_PROFILE").into(),
            rustc: env!("NEXTREADER_RUSTC").into(),
            target: env!("NEXTREADER_TARGET").into(),
            os: std::env::consts::OS.into(),
            arch: std::env::consts::ARCH.into(),
            logical_cpus: std::thread::available_parallelism().ok().map(usize::from),
            cpu_class: cpu_class().into(),
            cpu_features: (version == VERSION).then(cpu_features),
        }
    }

    pub fn require_compatible(&self, baseline: &Self) -> CliResult<()> {
        if self == baseline {
            return Ok(());
        }
        // Only emit keys from our typed identity. Baseline values are untrusted.
        let current = serde_json::to_value(self)?;
        let saved = serde_json::to_value(baseline)?;
        let mut reasons: Vec<_> = current
            .as_object()
            .ok_or_else(|| CliError::new("contract"))?
            .iter()
            .filter(|(key, value)| saved.get(key.as_str()) != Some(*value))
            .map(|(key, _)| key)
            .collect();
        reasons.sort_unstable();
        Err(CliError::new("incompatible").with_details(json!({"reasons": reasons})))
    }

    pub fn preview(&self, action: &str, version: u32) -> Value {
        json!({"dryRun":true,"action":action,"identity":self,"reportVersion":version,"cases":self.workload.cases(version)})
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Report {
    pub report_version: u32,
    pub cli_version: String,
    pub identity: Identity,
    pub executable_bytes: u64,
    pub database_bytes: u64,
    pub fixture_setup_us: u64,
    pub cases: Vec<Measurement>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Comparison {
    threshold_percent: u32,
    min_delta_us: u64,
    baseline_executable_bytes: u64,
    pub regressions: usize,
    changes: Vec<Change>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Change {
    name: Case,
    baseline_us: u64,
    current_us: u64,
    regressed: bool,
}

fn regressed(previous: u64, current: u64, percent: u32, allowance: u64) -> bool {
    let extra = current.saturating_sub(previous);
    extra > allowance && u128::from(extra) * 100 > u128::from(previous) * u128::from(percent)
}

impl Report {
    pub fn decode(bytes: &[u8]) -> CliResult<Self> {
        let report: Self =
            serde_json::from_slice(bytes).map_err(|_| CliError::new("incompatible"))?;
        let identity = &report.identity;
        let version = report.report_version;
        if !matches!(version, LEGACY | VERSION)
            || (version == LEGACY && identity.workload == Workload::Http)
            || (version == VERSION) != identity.cpu_features.is_some()
            || report.executable_bytes == 0
            || report.database_bytes == 0
            || !(1..=MAX_ITERATIONS).contains(&identity.iterations)
            || FixtureSpec::resolve(Some(identity.books), Some(identity.chapters)).is_err()
            || !report
                .cases
                .iter()
                .map(|m| m.name)
                .eq(identity.workload.cases(version))
            || report
                .cases
                .iter()
                .any(|row| !row.valid(version, identity.iterations))
        {
            return Err(CliError::new("incompatible"));
        }
        Ok(report)
    }

    pub fn compare(
        &self,
        previous: &Self,
        threshold_percent: u32,
        min_delta_us: u64,
    ) -> CliResult<Comparison> {
        if self.report_version != previous.report_version
            || self.identity != previous.identity
            || self.cases.len() != previous.cases.len()
        {
            return Err(CliError::new("incompatible"));
        }
        let mut changes = Vec::with_capacity(self.cases.len());
        for (now, before) in self.cases.iter().zip(&previous.cases) {
            if now.name != before.name
                || now.units_per_run != before.units_per_run
                || now.unit != before.unit
            {
                return Err(CliError::new("incompatible"));
            }
            changes.push(Change {
                name: now.name,
                baseline_us: before.median_us,
                current_us: now.median_us,
                regressed: regressed(
                    before.median_us,
                    now.median_us,
                    threshold_percent,
                    min_delta_us,
                ),
            });
        }
        Ok(Comparison {
            threshold_percent,
            min_delta_us,
            baseline_executable_bytes: previous.executable_bytes,
            regressions: changes.iter().filter(|c| c.regressed).count(),
            changes,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::regressed;

    #[test]
    fn regression_requires_exceeding_both_margins_without_float_rounding_or_overflow() {
        assert!(!regressed(1_000, 1_200, 20, 0));
        assert!(!regressed(1_000, 1_201, 20, 201));
        assert!(regressed(1_000, 1_201, 20, 200));
        assert!(regressed(0, 1, 0, 0));
        assert!(!regressed(u64::MAX, 0, 0, 0));
        assert!(!regressed(u64::MAX - 1, u64::MAX, u32::MAX, 0));
        assert!(regressed(1, u64::MAX, u32::MAX, 0));
    }
}
