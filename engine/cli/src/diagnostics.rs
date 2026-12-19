use crate::{CliError, CliResult, Context, args::DatabaseCommand};
use nextreader_engine::{
    data::sqlite::SCHEMA_VERSION,
    domain::diagnostics::{LibraryDiagnostics, LibraryHealth},
};
use serde_json::{Value, json};

pub(crate) fn valid(result: &LibraryDiagnostics) -> CliResult<()> {
    use LibraryHealth::*;
    let code = match result.status {
        Healthy | Counted => return Ok(()),
        Missing => "not_found",
        TimedOut => "timeout",
        Busy => "busy",
        Unavailable => "unavailable",
        Damaged | Inconsistent => "damaged",
        NeedsUpgrade | NewerSchema => "incompatible",
    };
    Err(CliError::new(code).with_details(json!({"status":result.status,"schemaVersion":result.schema_version,"targetSchema":SCHEMA_VERSION})))
}

pub(crate) fn database(ctx: &Context, command: DatabaseCommand) -> CliResult<Value> {
    let verify = matches!(command, DatabaseCommand::Verify);
    let stats = ctx.diagnostics(verify)?;
    if verify {
        valid(&stats)?;
    }
    let mut value = serde_json::to_value(stats)?;
    value["targetSchema"] = SCHEMA_VERSION.into();
    if matches!(command, DatabaseCommand::MigrationStatus) {
        value
            .as_object_mut()
            .expect("diagnostics object")
            .remove("counts");
    }
    Ok(value)
}

pub(crate) fn doctor(ctx: &Context, extended: bool) -> CliResult<Value> {
    let data = ctx.diagnostics(false)?;
    let mut report = json!({
        "version":env!("CARGO_PKG_VERSION"),"platform":env!("NEXTREADER_TARGET"),
        "mode":if ctx.is_server() {"server"}else{"local"},
        "database":data,"targetSchema":SCHEMA_VERSION,
        "offline":true,"authRequired":false,
        "developmentProfile":ctx.profile.is_some()
    });
    if extended {
        report["runtime"] = json!({"profile":env!("NEXTREADER_PROFILE"),"rust":env!("NEXTREADER_RUSTC"),"availableThreads":std::thread::available_parallelism().ok().map(|n|n.get()),"binaryBytes":std::env::current_exe().and_then(std::fs::metadata).ok().map(|file|file.len())});
    }
    Ok(report)
}
