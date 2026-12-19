//! Aggregate by the engine's closed vocabulary. A diagnostic export never
//! includes individual observations, timestamps or opaque identifiers.
use crate::{CliError, CliResult, Context, benchmark::percentile};
use nextreader_engine::data::telemetry::{self, Layer};
use serde_json::{Value, json};
use std::collections::BTreeMap;

const SLOW_DATABASE_US: u64 = 100_000;

#[derive(Default)]
struct Group {
    elapsed: Vec<u64>,
    failures: usize,
    cancellations: usize,
    slow: usize,
    cache_hits: usize,
    cache_misses: usize,
    request_bytes: Option<u64>,
    response_bytes: Option<u64>,
    retries: Option<u64>,
    queue_us: Option<u64>,
}

fn add(total: &mut Option<u64>, value: Option<u64>) {
    if let Some(value) = value {
        *total = Some(total.unwrap_or_default().saturating_add(value))
    }
}

pub(super) fn summary(ctx: &Context) -> CliResult<Value> {
    let (level, rows) = telemetry::snapshot(ctx.root()).map_err(CliError::engine)?;
    let count = rows.len();
    let mut groups = BTreeMap::new();
    for row in rows {
        let group: &mut Group = groups.entry((row.layer, row.operation)).or_default();
        group.elapsed.push(row.elapsed_us);
        group.failures += usize::from(!row.success);
        group.cancellations += usize::from(row.error.as_deref() == Some("interrupted"));
        group.slow +=
            usize::from(row.layer == Layer::Database && row.elapsed_us >= SLOW_DATABASE_US);
        group.cache_hits += usize::from(row.cache_hit == Some(true));
        group.cache_misses += usize::from(row.cache_hit == Some(false));
        add(&mut group.retries, row.retry_count.map(u64::from));
        add(&mut group.request_bytes, row.request_bytes);
        add(&mut group.response_bytes, row.response_bytes);
        add(&mut group.queue_us, row.queue_us);
    }
    let mut items = Vec::new();
    for ((layer, operation), mut group) in groups {
        group.elapsed.sort_unstable();
        items.push(json!({
            "layer":layer, "operation":operation,"samples":group.elapsed.len(),
            "failures":group.failures,"cancellations":group.cancellations,
            "slowDatabaseCalls":group.slow,
            "medianUs":percentile(&group.elapsed,50),
            "p95Us":percentile(&group.elapsed,95),
            "p99Us":percentile(&group.elapsed,99),
            "cacheHits":group.cache_hits,"cacheMisses":group.cache_misses,
            "requestBytes":group.request_bytes, "responseBytes":group.response_bytes,
            "queueUs":group.queue_us, "retries":group.retries
        }));
    }
    ctx.check()?;
    Ok(json!({"level":level,"eventCount":count,"slowDatabaseUs":SLOW_DATABASE_US,"items":items}))
}
