//! Compare native typed calls with the server envelope on two independently
//! seeded libraries. Every check names its expected success or failure so
//! matching failures cannot masquerade as working contracts.
use crate::{
    CliError, CliResult, Context, files,
    fixture::{Preset, Recipe, legacy},
};
use nextreader_engine::{
    api,
    domain::{
        activity::{ActivityQuery, ActivityScope},
        shelf::FilingPurpose,
    },
};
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
    let plugin = serde_json::to_vec(&json!({
        "id":"org.example.translator", "name":"Test translation", "version":1, "abi":1,
        "author":"Fixture", "description":"Offline review", "kind":"translation",
        "config":{"provider":"openAi","endpoint":"https://api.openai.com","model":"gpt-3.5-turbo"}
    }))?;
    let digest = nextreader_source_host::runtime::sha256_hex(&plugin);
    checks.check(
        "plugin_inspect",
        json!({"bytes":files::encode(&plugin)}),
        api::plugin_inspect(plugin.clone()),
        true,
    )?;
    checks.check(
        "plugin_import",
        json!({"bytes":files::encode(&plugin),"sha256":digest,"revision":0,"consent":true}),
        api::plugin_import(native.source_dir(), plugin, digest, 0, true),
        true,
    )?;
    checks.check(
        "plugin_change",
        json!({"id":"org.example.translator","action":"disable","revision":1,"consent":true}),
        api::plugin_change(
            native.source_dir(),
            "org.example.translator".into(),
            "disable".into(),
            1,
            true,
        ),
        true,
    )?;
    checks.check(
        "plugin_list",
        json!({}),
        api::plugin_list(native.source_dir()),
        true,
    )?;
    checks.check(
        "shelf_page",
        json!({"ids":[2,1]}),
        api::shelf_page(native.db(), vec![2, 1]),
        true,
    )?;
    let updates_query = ActivityQuery {
        history: false,
        offset: 0,
        limit: 5,
        scope: ActivityScope::Uncategorized,
        category_id: None,
        search: None,
        group_by_novel: None,
        since: None,
        until: None,
    };
    checks.check(
        "library_activity_query",
        json!({"query": updates_query}),
        api::library_activity_query(native.db(), updates_query.clone()),
        true,
    )?;
    let invalid_updates_query = ActivityQuery {
        history: false,
        offset: 0,
        limit: 5,
        scope: ActivityScope::Category,
        category_id: Some(0),
        search: None,
        group_by_novel: None,
        since: None,
        until: None,
    };
    checks.check(
        "library_activity_query",
        json!({"query": invalid_updates_query}),
        api::library_activity_query(native.db(), invalid_updates_query.clone()),
        false,
    )?;
    let history_query = ActivityQuery {
        history: true,
        offset: 0,
        limit: 5,
        scope: ActivityScope::All,
        category_id: None,
        search: Some("ch".into()),
        group_by_novel: Some(true),
        since: Some(0.0),
        until: Some(4_000_000_000.0),
    };
    checks.check(
        "library_activity_query",
        json!({"query": history_query}),
        api::library_activity_query(native.db(), history_query.clone()),
        true,
    )?;
    let invalid_history_range = ActivityQuery {
        history: true,
        offset: 0,
        limit: 5,
        scope: ActivityScope::All,
        category_id: None,
        search: None,
        group_by_novel: None,
        since: Some(100.0),
        until: Some(50.0),
    };
    checks.check(
        "library_activity_query",
        json!({"query": invalid_history_range}),
        api::library_activity_query(native.db(), invalid_history_range.clone()),
        false,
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
    // Compare the stale reply without introducing two different wall-clock
    // visit times into the independently seeded profiles.
    checks.check(
        "reader_position",
        json!({"id":2}),
        api::reader_position(native.db(), 2),
        true,
    )?;
    let stale = "0".repeat(64);
    let position = api::set_position_checked(native.db(), 2, 0, 0.5, stale.clone());
    if position.as_ref().is_ok_and(|reply| reply.saved) {
        return Err(CliError::new("contract"));
    }
    checks.check(
        "set_position_checked",
        json!({"id":2,"index":0,"progress":0.5,"expectedRevision":stale}),
        position,
        true,
    )?;
    // A filing revision belongs to one database, even for identical copies.
    // Match the exact wire response to its own profile and reject a swap.
    let filing =
        |db| api::review_shelf_filing(db, vec![2], FilingPurpose::Change).map_err(CliError::engine);
    let left = filing(native.db())?;
    let right = filing(server.db())?;
    if left.categories != right.categories || left.revision == right.revision {
        return Err(CliError::new("contract"));
    }
    checks.check(
        "review_shelf_filing",
        json!({"bookIds":[2],"purpose":"change"}),
        Ok(&right),
        true,
    )?;
    checks.check(
        "change_shelf_categories_checked",
        json!({"bookIds":[2],"added":[1],"removed":[],"revision":left.revision}),
        api::change_shelf_categories_checked(native.db(), vec![2], vec![1], vec![], right.revision),
        false,
    )?;
    let unfile =
        |db| api::review_shelf_filing(db, vec![2], FilingPurpose::Unfile).map_err(CliError::engine);
    checks.check(
        "unfile_shelf_checked",
        json!({"bookIds":[2],"revision":unfile(server.db())?.revision}),
        api::unfile_shelf_checked(native.db(), vec![2], unfile(native.db())?.revision),
        true,
    )?;
    checks.check(
        "storage_list",
        json!({"cursor":null,"limit":2}),
        api::storage_list(native.db(), None, 2),
        true,
    )?;
    let preview = api::storage_preview(native.db(), None, true).map_err(CliError::engine)?;
    checks.check(
        "storage_preview",
        json!({"bookId":null,"onlyReadChapters":true}),
        Ok(&preview),
        true,
    )?;
    checks.check(
        "storage_cleanup",
        json!({"bookId":null,"onlyReadChapters":true,"previewId":preview.preview_id}),
        api::storage_cleanup(native.db(), None, true, preview.preview_id),
        true,
    )?;
    checks.check(
        "downloads_repair",
        json!({"bookId":1,"chapters":[0],"tokens":[]}),
        api::downloads_repair(native.db(), 1, vec![0], vec![]),
        false,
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
    // Archive approvals are bound to an absolute database path. Compare the
    // preview against the same snapshot, then require each side to honor its
    // own ID when applying to two independently seeded copies.
    let file = native.root().join("legacy.pb");
    let path = file
        .to_str()
        .ok_or_else(|| CliError::new("storage"))?
        .to_owned();
    std::fs::write(&file, legacy::METADATA)?;
    for db in [native.db(), server.db()] {
        api::restore_backup(db, path.clone(), true).map_err(CliError::engine)?;
    }
    std::fs::write(&file, legacy::COMPLETE)?;
    let preview = |db| api::recover_legacy_preview(db, path.clone()).map_err(CliError::engine);
    let local = preview(native.db())?;
    let remote = preview(server.db())?;
    if (local.books, local.chapters) != (1, 1) || local.preview_id == remote.preview_id {
        return Err(CliError::new("contract"));
    }
    checks.check(
        "recover_legacy_preview",
        json!({"path":path}),
        Ok(&remote),
        true,
    )?;
    checks.check(
        "recover_legacy_checked",
        json!({"path":path,"previewId":local.preview_id}),
        api::recover_legacy_checked(native.db(), path.clone(), remote.preview_id.clone()),
        false,
    )?;
    let saved = api::recover_legacy_checked(native.db(), path.clone(), local.preview_id.clone())
        .map_err(CliError::engine)?;
    if saved != local || (remote.books, remote.chapters) != (saved.books, saved.chapters) {
        return Err(CliError::new("contract"));
    }
    checks.check(
        "recover_legacy_checked",
        json!({"path":path,"previewId":remote.preview_id}),
        Ok(&remote),
        true,
    )?;
    if preview(native.db())?.chapters != 0 || preview(server.db())?.chapters != 0 {
        return Err(CliError::new("contract"));
    }
    checks.check(
        "clear_updates",
        json!({}),
        api::clear_updates(native.db()),
        true,
    )?;
    checks.check(
        "remove_history_entry",
        json!({"id": 2, "index": 0}),
        api::remove_history_entry(native.db(), 2, 0),
        true,
    )?;
    checks.check(
        "remove_history_entry",
        json!({"id": 0, "index": 0}),
        api::remove_history_entry(native.db(), 0, 0),
        false,
    )?;
    Ok(
        json!({"dryRun":false,"transport":"inProcessRpc","checks":checks.passed.len(),"methods":checks.passed}),
    )
}
