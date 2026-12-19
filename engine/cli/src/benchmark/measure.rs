use super::report::{Case, VERSION};
use crate::resources;
use crate::{CliResult, Context};
use nextreader_engine::{api, data::sqlite};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::time::{Duration, Instant};

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Measurement {
    pub name: Case,
    pub unit: String,
    pub units_per_run: u32,
    cold_us: u64,
    pub median_us: u64,
    pub p95_us: u64,
    pub p99_us: u64,
    units_per_second: Option<f64>,
    json_median_us: Option<u64>,
    request_bytes: Option<u64>,
    response_bytes: Option<u64>,
    pub artifact_bytes: Option<u64>,
    bridge_calls: u32,
    cold_pool_reuses: u64,
    warm_pool_reuses: u64,
    case_cpu_us: Option<u64>,
    resident_before_bytes: Option<u64>,
    resident_after_bytes: Option<u64>,
    process_peak_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    warm_samples_us: Vec<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    warm_calls_with_pool_reuse: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wire: Option<Wire>,
}

impl Case {
    fn unit(self) -> &'static str {
        use Case::*;
        match self {
            ProcessStartup => "launches",
            EngineStartup => "opens",
            Shelf | ShelfPage | Search | DownloadQueue | HttpShelf | HttpSearch | HttpShelfPage => {
                "books"
            }
            ChapterOpen | DatabaseCounts | DatabaseIntegrity | ImportEpub | BackupCreate
            | TranslationLookup | HttpChapterText => "chapters",
            ReadingRules => "characters",
        }
    }
}

pub(super) fn micros(start: Instant) -> u64 {
    duration_us(start.elapsed())
}

pub(super) fn duration_us(duration: Duration) -> u64 {
    duration
        .as_nanos()
        .div_ceil(1_000)
        .try_into()
        .unwrap_or(u64::MAX)
}

pub(crate) fn percentile(sorted: &[u64], rank: usize) -> u64 {
    sorted[(sorted.len() * rank).div_ceil(100) - 1]
}

/// Exact HTTP JSON body sizes, excluding headers, plus client-side codecs
/// inside the timed exchange. No envelope values survive in the report.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Wire {
    pub request_body_bytes: u64,
    pub response_body_bytes: u64,
    pub request_encode_median_us: u64,
    pub response_decode_median_us: u64,
}

impl Measurement {
    pub(super) fn valid(&self, version: u32, iterations: u32) -> bool {
        if self.unit != self.name.unit()
            || self.units_per_run == 0
            || self.median_us > self.p95_us
            || self.p95_us > self.p99_us
            || self.bridge_calls != u32::from(self.name.http())
            || self.json_median_us.is_some() != (self.name != Case::ProcessStartup)
            || self.response_bytes.is_some() != (self.name != Case::ProcessStartup)
        {
            return false;
        }
        if let Some(wire) = &self.wire {
            if !self.name.http()
                || self
                    .request_bytes
                    .is_none_or(|size| size >= wire.request_body_bytes)
                || self
                    .response_bytes
                    .is_none_or(|size| size >= wire.response_body_bytes)
            {
                return false;
            }
        } else if self.name.http() {
            return false;
        }
        if version != VERSION {
            return self.warm_samples_us.is_empty() && self.warm_calls_with_pool_reuse.is_none();
        }
        if self.warm_samples_us.len() != iterations as usize
            || iterations == 0
            || self
                .warm_calls_with_pool_reuse
                .is_none_or(|n| n > iterations || u64::from(n) > self.warm_pool_reuses)
        {
            return false;
        }
        let mut sorted = self.warm_samples_us.clone();
        sorted.sort_unstable();
        self.median_us == percentile(&sorted, 50)
            && self.p95_us == percentile(&sorted, 95)
            && self.p99_us == percentile(&sorted, 99)
    }
}

pub(super) struct Sampler<'a> {
    pub ctx: &'a Context,
    pub iterations: u32,
    pub version: u32,
}

impl Sampler<'_> {
    /// Time only the operation. Serialization and validation cannot change
    /// the sample. Fixture preparation and cold-handle eviction happen first.
    pub fn measure<T: Serialize>(
        &self,
        name: Case,
        db: Option<&str>,
        units_per_run: u32,
        request: Value,
        mut run: impl FnMut() -> CliResult<T>,
        mut verify: impl FnMut(T) -> CliResult<()>,
    ) -> CliResult<Measurement> {
        self.ctx.check()?;
        if let Some(path) = db {
            api::release_idle_library(path.to_owned());
        }
        let process = name == Case::ProcessStartup;
        let request_bytes = if process || request.is_null() {
            None
        } else {
            Some(serde_json::to_vec(&request)?.len() as u64)
        };
        let mut elapsed = Vec::with_capacity(self.iterations as usize);
        let mut json = Vec::with_capacity(self.iterations as usize);
        let mut response_bytes = None;
        let mut cold_us = 0;
        let mut cold_pool_reuses = 0;
        let mut warm_pool_reuses = 0;
        let mut warm_calls_with_pool_reuse = 0;
        // The child's CPU and RSS do not belong to this process.
        let counters = || {
            if process {
                resources::Snapshot::default()
            } else {
                resources::snapshot()
            }
        };
        let before = counters();
        for index in 0..=self.iterations {
            self.ctx.check()?;
            let old = sqlite::pool_reuse_count();
            let start = Instant::now();
            let output = run()?;
            let time = micros(start);
            let reuses = sqlite::pool_reuse_count().saturating_sub(old);
            if index == 0 {
                cold_us = time;
                cold_pool_reuses = reuses;
            } else {
                elapsed.push(time);
                warm_pool_reuses += reuses;
                warm_calls_with_pool_reuse += u32::from(reuses > 0);
            }
            if !process {
                let start = Instant::now();
                let bytes = serde_json::to_vec(&output)?;
                let encoded = micros(start);
                if index != 0 {
                    json.push(encoded);
                }
                response_bytes = response_bytes.max(Some(bytes.len() as u64));
            }
            verify(output)?;
        }
        let after = counters();
        self.ctx.check()?;
        let warm_samples_us = if self.version == VERSION {
            elapsed.clone()
        } else {
            Vec::new()
        };
        elapsed.sort_unstable();
        json.sort_unstable();
        let median_us = percentile(&elapsed, 50);
        Ok(Measurement {
            name,
            unit: name.unit().to_owned(),
            units_per_run,
            cold_us,
            median_us,
            p95_us: percentile(&elapsed, 95),
            p99_us: percentile(&elapsed, 99),
            units_per_second: (median_us > 0)
                .then(|| f64::from(units_per_run) * 1_000_000.0 / median_us as f64),
            json_median_us: (!json.is_empty()).then(|| percentile(&json, 50)),
            request_bytes,
            response_bytes,
            artifact_bytes: None,
            bridge_calls: u32::from(name.http()),
            cold_pool_reuses,
            warm_pool_reuses,
            case_cpu_us: after
                .cpu_us
                .zip(before.cpu_us)
                .and_then(|(end, start)| end.checked_sub(start)),
            resident_before_bytes: before.resident_bytes,
            resident_after_bytes: after.resident_bytes,
            process_peak_bytes: after.peak_bytes,
            warm_samples_us,
            warm_calls_with_pool_reuse: (self.version == VERSION)
                .then_some(warm_calls_with_pool_reuse),
            wire: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::percentile;

    #[test]
    fn nearest_rank_keeps_the_cold_call_out_of_warm_percentiles() {
        let warm: Vec<_> = (1..=100).collect();
        assert_eq!(percentile(&warm, 50), 50);
        assert_eq!(percentile(&warm, 95), 95);
        assert_eq!(percentile(&warm, 99), 99);
        assert_eq!(percentile(&warm[..7], 95), 7);
        assert_eq!(percentile(&warm[..1], 50), 1);
    }
}
