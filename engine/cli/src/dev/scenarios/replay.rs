//! Capture only the result of a known standalone scenario. Reproduce by
//! re-seeding and running that typed scenario, never by replaying an RPC.
mod record;
mod store;
#[cfg(test)]
mod tests;

use super::{Check, Failure, Scenario, Trial, require};
use crate::{
    CliError, CliResult, Context,
    fixture::{VERSION, profile},
};
use nextreader_engine::data::{
    telemetry::{self, Layer, Level, Metrics, Trace},
    trace_scope,
};
use record::{MAX_EVENTS, Record, plan, revision};
use serde_json::{Value, json};
use std::path::Path;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Capture {
    Never,
    Failures,
    Always,
}

struct Observation {
    assertions: Vec<&'static str>,
    failure: Option<(CliError, &'static str)>,
}

impl Observation {
    fn run(trial: impl FnOnce(&mut Check<'_>) -> Trial) -> Self {
        let mut assertions = Vec::new();
        let outcome = trial(&mut |ok, stage| {
            require(ok, stage)?;
            assertions.push(stage);
            Ok(())
        });
        Self {
            assertions,
            failure: outcome.err().map(Failure::classify),
        }
    }

    fn record(&self, root: &Path, scenario: Scenario, trace: Trace) -> CliResult<Record> {
        let expected = plan(scenario)?;
        let operation_id = trace.id().to_owned();
        trace.finish(
            self.failure.as_ref().map(|(error, _)| error.code),
            Metrics::default(),
        );
        let mut trace = telemetry::events(root, Some(&operation_id)).map_err(CliError::engine)?;
        // Preserve the most recent child measurements and the terminal verdict.
        trace.drain(..trace.len().saturating_sub(MAX_EVENTS));
        let record = Record {
            operation_id,
            revision: revision().map(str::to_owned),
            scenario,
            fixture_version: VERSION,
            fixture: expected.fixture,
            network: expected.network,
            assertions: self.assertions.iter().map(|s| (*s).to_owned()).collect(),
            failed_at: self.failure.as_ref().map(|(_, stage)| (*stage).to_owned()),
            trace,
        };
        record.validate()?;
        Ok(record)
    }

    fn matches(&self, saved: &Record) -> bool {
        self.assertions == saved.assertions
            && self.failure.as_ref().map(|(_, stage)| *stage) == saved.failed_at.as_deref()
            && self.failure.as_ref().map(|(error, _)| error.code) == saved.error()
    }

    fn result(
        self,
        scenario: Scenario,
        recorded: CliResult<Option<String>>,
    ) -> CliResult<Option<String>> {
        if let Some((error, stage)) = self.failure {
            let mut details = json!({"scenario":scenario, "stage":stage});
            if let Ok(Some(id)) = recorded {
                details["reproductionId"] = Value::String(id);
            }
            return Err(error.with_details(details));
        }
        recorded
    }
}

pub(super) fn run(
    ctx: &Context,
    scenario: Scenario,
    capture: Capture,
) -> CliResult<Option<String>> {
    let expected = plan(scenario)?;
    let fixture = crate::dev::scoped(ctx, expected.fixture)?;
    let root = fixture.root();
    let trace = if capture != Capture::Never && telemetry::configure(root, Level::Timings).is_ok() {
        Trace::start(root, None, Layer::Cli, expected.operation)
    } else {
        None
    };
    let observed = trace_scope::during(trace.as_ref(), || {
        Observation::run(|check| scenario.trial(ctx, &fixture, check))
    });
    let keep =
        capture == Capture::Always || (capture == Capture::Failures && observed.failure.is_some());
    let saved = if keep && !ctx.cancelled() {
        trace
            .ok_or_else(|| CliError::new("unavailable"))
            .and_then(|span| observed.record(root, scenario, span))
            .and_then(|entry| store::append(&profile::home(true)?, entry))
            .map(Some)
    } else {
        Ok(None)
    };
    observed.result(scenario, saved)
}

pub(in crate::dev) fn reproduce(ctx: &Context, id: &str) -> CliResult<Value> {
    if !telemetry::valid_id(id) {
        return Err(CliError::new("invalid_input"));
    }
    let record = store::load(&profile::home(false)?, id)?;
    let scenario = record.scenario;
    let expected = plan(scenario)?;
    let mut report = json!({
        "reproductionId":id, "scenario":scenario, "fixtureVersion":VERSION, "fixture":expected.fixture,
        "network":expected.network, "recordedRevision":record.revision, "currentRevision":revision(),
        "sameRevision":record.revision.as_deref().zip(revision()).map(|(a,b)|a==b),
        "recordedFailure":record.failed_at, "recordedError":record.error(),
        "assertions":record.assertions, "traceEvents":record.trace.len(),
        "dryRun":ctx.dry_run,"replayed":false,
    });
    if ctx.verbose {
        report["trace"] = serde_json::to_value(&record.trace)?;
    }
    if ctx.dry_run {
        return Ok(report);
    }
    let fixture = crate::dev::scoped(ctx, expected.fixture)?;
    let observed = Observation::run(|check| scenario.trial(ctx, &fixture, check));
    report["replayed"] = Value::Bool(true);
    report["matchesRecording"] = Value::Bool(observed.matches(&record));
    report["observedAssertions"] = json!(observed.assertions);
    if let Some((error, stage)) = observed.failure {
        report["stage"] = Value::String(stage.into());
        return Err(error.with_details(report));
    }
    ctx.check()?;
    Ok(report)
}
