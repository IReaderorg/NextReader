//! Only the explicit, compiled fixture_novel module is supported. Exercise the
//! real installer, sandbox, HTTP broker and offline library without weakening
//! the network policy used by installed application sources.
use super::{Failure, Fixture, Scenario, Trial, checkpoints::checkpoint, require};
use crate::{
    CliError, CliResult, Context,
    dev::services::{Loopback, Preset},
    files,
};
use nextreader_engine::{
    api,
    data::wasm_sources,
    domain::linked::{LinkedChapter, LinkedDetails},
};
use nextreader_source_host::{
    policy::NetworkPolicy,
    protocol::ChapterPageContent,
    repository::SourceInstaller,
    runtime::{SourceContext, WasmSourceHost},
};
use serde_json::json;
use std::{path::Path, time::Duration};

const ID: &str = "test.fixture.novel";
const DECLARED: &str = "https://fixture.example.test";
const BOOK: &str = "/book/starlight";
const CHAPTER: &str = "/chapter/1";

pub(super) fn unavailable() -> CliError {
    CliError::new("unavailable").with_details(json!({
        "scenario":Scenario::SourceLifecycle,"stage":"fixtureUnavailable",
    }))
}

pub(super) struct Module {
    bytes: Vec<u8>,
    digest: String,
}

pub(super) fn load(path: &Path) -> CliResult<Module> {
    let bytes = files::read(path, 8 * 1024 * 1024).map_err(|error| {
        if error.code == "not_found" {
            unavailable()
        } else {
            error
        }
    })?;
    // Inspect with the engine's no-network manifest policy before creating
    // the profile. A matching ID never grants access to the manifest's URL.
    let reject = || {
        CliError::new("invalid_input").with_details(json!({
            "scenario":Scenario::SourceLifecycle,"stage":"fixtureManifest",
        }))
    };
    let manifest = wasm_sources::inspect_bytes(&bytes).map_err(|_| reject())?;
    if manifest.id != ID
        || manifest.base_urls != [DECLARED]
        || manifest.nsfw
        || manifest.version != 1
        || manifest.lang != "en"
    {
        return Err(reject());
    }
    Ok(Module {
        bytes,
        digest: manifest.sha256,
    })
}

pub(super) fn lifecycle(ctx: &Context, fixture: &Fixture, module: &Module) -> Trial {
    let service = Loopback::bind()?;
    let origin = service.origin();
    let installer = SourceInstaller::for_local_test(fixture.source_dir());
    let host = WasmSourceHost::default();
    let install = |wasm: &[u8], digest: Option<&str>, approved| {
        installer.install_wasm(&host, wasm, digest, approved, Vec::new(), None)
    };
    require(
        install(&module.bytes, None, Vec::new()).is_err() && installer.list_sources()?.is_empty(),
        "sourceApproval",
    )?;
    let approved = vec![origin.clone()];
    let initial = install(&module.bytes, Some(&module.digest), approved.clone())?;
    require(
        initial.id == ID
            && initial.enabled
            && initial.approved_origins == approved
            && initial.cover_origins.is_empty()
            && initial.sha256 == module.digest,
        "installedIdentity",
    )?;
    let settings = [("base_url".into(), origin.clone())].into();
    installer.save_settings(ID, &settings)?;
    // Reject malformed bytes both with an expected update digest and via
    // the local-file path. Re-open the unchanged binary before execution.
    let invalid = b"invalid fixture";
    require(
        install(invalid, Some(&module.digest), approved.clone()).is_err()
            && install(invalid, None, approved.clone()).is_err()
            && installer.list_sources()? == [initial]
            && installer.load_settings(ID) == settings,
        "updateRollback",
    )?;
    let bytes = installer.read_wasm(ID)?;
    require(bytes == module.bytes, "retainedModule")?;
    let mut guest = SourceContext::new(NetworkPolicy::for_local_test(approved.clone()));
    guest.settings = settings;
    guest.limits.deadline = Duration::from_secs(5);
    guest.limits.max_requests = 2;
    guest.limits.max_response_bytes = 64 * 1024;
    ctx.check()?;
    service.serve(Preset::Success, |requests| -> Trial {
        let listing = host.search(&bytes, "harbor", 1, vec![], &mut guest)?;
        let [item] = listing.books.as_slice() else {
            return Err(Failure::Check("sourceSearch"));
        };
        require(
            requests.try_recv().is_ok()
                && item.key == format!("{origin}{BOOK}")
                && item.title == "Starlight Harbor",
            "loopbackSearch",
        )?;
        let details = host.book_details(&bytes, item.key.clone(), &mut guest)?;
        let listing = host.chapters(&bytes, details.key.clone(), Some(1), &mut guest)?;
        let [entry] = listing.chapters.as_slice() else {
            return Err(Failure::Check("sourceChapters"));
        };
        require(
            details.key == item.key
                && details.title == item.title
                && entry.key == format!("{origin}{CHAPTER}"),
            "sourceKeys",
        )?;
        // Production linked books use stable public HTTPS keys. The synthetic
        // declared origin is metadata only. Every fetch uses the listener above.
        let id = api::link_source_book(
            fixture.db(),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: ID.into(),
                book_url: format!("{DECLARED}{BOOK}"),
                title: details.title,
                author: details.author.unwrap_or_default(),
                synopsis: details.description.unwrap_or_default(),
                chapters: vec![LinkedChapter {
                    uploaded_at_ms: None,
                    title: entry.title.clone(),
                    url: format!("{DECLARED}{CHAPTER}"),
                }],
            },
        )?
        .id;
        let selection = api::downloads_add_books(fixture.db(), vec![id], false)?;
        require(
            selection.selected == 1 && selection.failed == 0,
            "sourceQueued",
        )?;
        api::wasm_set_source_enabled(fixture.source_dir(), ID.into(), false)?;
        require(
            api::wasm_source_listings(fixture.source_dir(), ID.into()).is_err()
                && installer
                    .list_sources()?
                    .first()
                    .is_some_and(|entry| !entry.enabled),
            "sourceDisabled",
        )?;
        api::wasm_uninstall_source(fixture.source_dir(), ID.into())?;
        api::release_idle_library(fixture.db());
        require(
            installer.read_wasm(ID).is_err()
                && installer.load_settings(ID).is_empty()
                && api::downloads_load(fixture.db())? == selection.queue,
            "removedWhileQueued",
        )?;
        ctx.check()?;
        install(&module.bytes, Some(&module.digest), approved.clone())?;
        let restored = installer.read_wasm(ID)?;
        let mut fresh = SourceContext::new(NetworkPolicy::for_local_test(approved));
        fresh.settings.insert("base_url".into(), origin);
        fresh.limits = guest.limits;
        let pages = host.chapter_content(&restored, entry.key.clone(), &mut fresh)?;
        let [ChapterPageContent::Text { text }] = pages.as_slice() else {
            return Err(Failure::Check("sourceContent"));
        };
        require(
            text == "A small boat crossed the harbor before dawn.",
            "downloadedText",
        )?;
        let index = checkpoint(fixture, id, text)?;
        api::set_position(fixture.db(), id, index, 0.75)?;
        api::wasm_uninstall_source(fixture.source_dir(), ID.into())?;
        api::release_idle_library(fixture.db());
        require(
            installer.list_sources()?.is_empty()
                && api::downloads_load(fixture.db())?.jobs.is_empty()
                && api::read_chapter(fixture.db(), id, index)?.text == *text
                && api::shelf_page(fixture.db(), vec![id])?
                    .first()
                    .is_some_and(|book| book.chapter == index && book.progress == 0.75),
            "sourceOfflineRead",
        )
    })??;
    Ok(())
}
