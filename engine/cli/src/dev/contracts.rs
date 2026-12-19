//! Compare native typed calls with the server envelope on two independently
//! seeded libraries. Every check names its expected success or failure so
//! matching failures cannot masquerade as working contracts.
use crate::{
    CliError, CliResult, Context,
    fixture::{Preset, Recipe},
};
use nextreader_engine::api;
use nextreader_server::{ServerConfig, ServerState, rpc};
use serde::Serialize;
use serde_json::{Value, json};

struct Checks<'a> {
    context: &'a Context,
    server: ServerState,
    passed: Vec<&'static str>,
}

impl Checks<'_> {
    fn check<T: Serialize>(
        &mut self,
        method: &'static str,
        params: Value,
        native: Result<T, String>,
        success: bool,
    ) -> CliResult<()> {
        self.context.check()?;
        let wire = rpc::envelope(&self.server, method, &params);
        let same = match native {
            Ok(value) => {
                success && wire == json!({"ok":true,"result":serde_json::to_value(value)?})
            }
            Err(error) => !success && wire == json!({"ok":false,"error":error}),
        };
        if !same {
            return Err(CliError::new("contract")
                .with_details(json!({"method":method, "check":self.passed.len()+1})));
        }
        self.passed.push(method);
        Ok(())
    }
}

pub(super) fn verify(ctx: &Context) -> CliResult<Value> {
    if ctx.dry_run {
        return Ok(json!({"dryRun":true,"checks":0}));
    }
    let recipe = Recipe::preset(Preset::Small, 0);
    let native = super::scoped(ctx, recipe)?;
    let server = super::scoped(ctx, recipe)?;
    let mut checks = Checks {
        context: ctx,
        server: ServerState::new(ServerConfig::new(server.root())).map_err(CliError::engine)?,
        passed: Vec::new(),
    };
    checks.check(
        "library_diagnostics",
        json!({"checkIntegrity":true}),
        api::library_diagnostics(native.db(), true),
        true,
    )?;
    checks.check(
        "shelf_page",
        json!({"ids":[2,1]}),
        api::shelf_page(native.db(), vec![2, 1]),
        true,
    )?;
    checks.check(
        "linked_state",
        json!({"bookId":1}),
        api::linked_state(native.db(), 1),
        true,
    )?;
    checks.check(
        "read_chapter",
        json!({"id":2,"index":0}),
        api::read_chapter(native.db(), 2, 0),
        true,
    )?;
    checks.check(
        "bookmark",
        json!({"id":2,"index":0,"value":true}),
        api::bookmark(native.db(), 2, 0, true),
        true,
    )?;
    checks.check(
        "contents",
        json!({"id":2}),
        api::contents(native.db(), 2),
        true,
    )?;
    checks.check(
        "chapter_health",
        json!({"id":1,"start":0}),
        api::chapter_health(native.db(), 1, 0),
        true,
    )?;
    checks.check(
        "downloads_load",
        json!({}),
        api::downloads_load(native.db()),
        true,
    )?;
    checks.check(
        "read_chapter",
        json!({"id":1,"index":9}),
        api::read_chapter(native.db(), 1, 9),
        false,
    )?;
    checks.check(
        "set_position",
        json!({"id":2,"index":0,"progress":2.0}),
        api::set_position(native.db(), 2, 0, 2.0),
        false,
    )?;
    Ok(
        json!({"dryRun":false,"transport":"inProcessRpc","checks":checks.passed.len(),"methods":checks.passed}),
    )
}
