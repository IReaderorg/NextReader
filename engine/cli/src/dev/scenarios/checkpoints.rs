use super::{Check, Failure, Fixture, Trial};
use nextreader_engine::{
    api,
    domain::{
        cloud_sync::CloudChoice,
        downloads::{DownloadAction as Action, DownloadState as State},
        migration::{LinkedState, MigrationDraft},
    },
};

fn linked(fixture: &Fixture) -> Result<LinkedState, Failure> {
    api::linked_state(fixture.db(), 1)?.ok_or(Failure::Check("linkedBook"))
}

pub(super) fn download(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let queue = api::downloads_load(fixture.db())?;
    require(
        queue.jobs.len() == 2
            && queue.jobs[0].state == State::Paused
            && queue.jobs[1].state == State::Failed,
        "interruptedJobs",
    )?;
    // RetryFailed is queue-wide. Interrupted work stays paused until resumed.
    let retry = api::downloads_control(fixture.db(), Action::RetryFailed, None)?;
    require(
        retry.jobs.len() == 2
            && retry.jobs[0].state == State::Paused
            && retry.jobs[1].state == State::Queued
            && retry.jobs[1].failure.is_none(),
        "retry",
    )?;
    let paused = api::downloads_control(fixture.db(), Action::Pause, Some(11))?;
    api::release_idle_library(fixture.db());
    require(
        paused.jobs.len() == 2
            && paused.jobs.iter().all(|job| job.state == State::Paused)
            && api::downloads_load(fixture.db())? == paused,
        "pauseReopen",
    )?;
    api::downloads_control(fixture.db(), Action::Resume, Some(11))?;
    let retried = "The beacon is visible.";
    let retry_index = checkpoint(fixture, 11, retried)?;
    api::release_idle_library(fixture.db());
    require(
        api::read_chapter(fixture.db(), 11, retry_index)?.text == retried,
        "retryOffline",
    )?;
    let resumed = api::downloads_control(fixture.db(), Action::Resume, Some(1))?;
    require(
        resumed.jobs.len() == 1
            && resumed.jobs[0].state == State::Queued
            && resumed.jobs[0].completed == 1,
        "resume",
    )?;
    let prior = api::read_chapter(fixture.db(), 1, 0)?;
    let cancelled = api::downloads_control(fixture.db(), Action::Cancel, Some(1))?;
    api::release_idle_library(fixture.db());
    require(
        cancelled.jobs.is_empty()
            && api::downloads_load(fixture.db())?.jobs.is_empty()
            && api::read_chapter(fixture.db(), 1, 0)? == prior,
        "cancelKeepsCompleted",
    )?;
    let selected = api::downloads_add_books(fixture.db(), vec![1, 11], true)?;
    require(selected.selected == 1 && selected.failed == 0, "queueAgain")?;
    let text = "The ship returned to port.";
    let index = checkpoint(fixture, 1, text)?;
    api::set_position(fixture.db(), 1, index, 0.25)?;
    api::release_idle_library(fixture.db());
    require(
        api::downloads_load(fixture.db())?.jobs.is_empty()
            && api::read_chapter(fixture.db(), 1, index)?.text == text
            && api::shelf_page(fixture.db(), vec![1])?
                .first()
                .is_some_and(|book| book.chapter == index && book.progress == 0.25),
        "offlineRead",
    )
}

// Use the same guarded checkpoint with synthetic or WASM-fetched fixture text.
pub(super) fn checkpoint(fixture: &Fixture, id: u32, text: &str) -> Result<u32, Failure> {
    let state = api::linked_state(fixture.db(), id)?.ok_or(Failure::Check("linkedBook"))?;
    let index = *state.ordinals.last().ok_or(Failure::Check("ordinal"))?;
    let chapter = state
        .details
        .chapters
        .last()
        .ok_or(Failure::Check("chapter"))?;
    api::store_linked_download(
        fixture.db(),
        id,
        state.revision,
        index,
        chapter.url.clone(),
        text.to_owned(),
    )?;
    Ok(index)
}

pub(super) fn replacement(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let original = linked(fixture)?;
    let chapter = api::read_chapter(fixture.db(), 1, 0)?;
    api::bookmark(fixture.db(), 1, 0, true)?;
    api::set_position(fixture.db(), 1, 0, 0.5)?;
    let mut target = original.details.clone();
    target.source_id.push_str("-replacement");
    target.book_url.push_str("/replacement");
    for row in &mut target.chapters {
        row.url.push_str("?edition=2");
    }
    let draft = MigrationDraft {
        book_id: 1,
        target,
        choices: vec![],
    };
    let plan = api::preview_migration(fixture.db(), draft.clone())?;
    require(
        linked(fixture)? == original && plan.unmatched == 0,
        "sourcePreview",
    )?;
    let moved = api::apply_migration(fixture.db(), draft, plan.token)?;
    let current = linked(fixture)?;
    require(
        current.revision > original.revision
            && moved.id == 1
            && moved.progress == 0.5
            && api::read_chapter(fixture.db(), 1, 0)? == chapter,
        "sourceApply",
    )?;
    require(
        api::refresh_linked_book(fixture.db(), 1, original.revision, original.details.clone())
            .is_err(),
        "staleRefresh",
    )?;
    api::undo_migration(fixture.db(), 1, current.revision)?;
    let restored = linked(fixture)?;
    require(
        restored.revision > current.revision
            && restored.details == original.details
            && api::contents(fixture.db(), 1)?
                .first()
                .is_some_and(|c| c.bookmarked),
        "sourceUndo",
    )
}

pub(super) fn translation(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let mut saved = api::translation_get(fixture.db(), 2, 0, true)?
        .ok_or(Failure::Check("savedTranslation"))?;
    let original = api::read_chapter(fixture.db(), 1, 0)?;
    let prepared = api::prepare_text(fixture.db(), 1, original.text.clone(), true)?;
    require(prepared.contains("بندر"), "glossary")?;
    saved.book_id = 1;
    api::translation_save(fixture.db(), saved, Some(original.text))?;
    api::release_idle_library(fixture.db());
    let state = linked(fixture)?;
    let first = state
        .details
        .chapters
        .first()
        .ok_or(Failure::Check("firstChapter"))?;
    // A late first-open response must leave the downloaded edition intact.
    api::store_linked_download(
        fixture.db(),
        1,
        state.revision,
        0,
        first.url.clone(),
        "Late duplicate.".into(),
    )?;
    require(
        api::translation_get(fixture.db(), 1, 0, true)?.is_some(),
        "reopenedTranslation",
    )?;
    // Replacing a saved edition requires an explicit removal or repair.
    api::evict_linked_chapters(fixture.db(), 1, state.revision, vec![first.url.clone()])?;
    api::store_linked_download(
        fixture.db(),
        1,
        state.revision,
        0,
        first.url.clone(),
        "Revised edition.".into(),
    )?;
    require(
        api::read_chapter(fixture.db(), 1, 0)?.text == "Revised edition."
            && api::translation_get(fixture.db(), 1, 0, true)?.is_none()
            && api::translation_get(fixture.db(), 1, 0, false)?.is_some(),
        "staleTranslation",
    )
}

pub(super) fn conflict(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let review = api::cloud_load(fixture.db(), "fixture".into())?;
    let change = review.conflicts.first().ok_or(Failure::Check("conflict"))?;
    let resolved = api::cloud_resolve(
        fixture.db(),
        change.id.clone(),
        CloudChoice::Remote,
        review.revision,
    )?;
    require(
        resolved.conflicts.is_empty() && resolved.queue.is_empty(),
        "resolve",
    )?;
    require(
        api::cloud_resolve(
            fixture.db(),
            change.id.clone(),
            CloudChoice::Local,
            review.revision,
        )
        .is_err(),
        "staleChoice",
    )?;
    api::release_idle_library(fixture.db());
    require(
        api::shelf_page(fixture.db(), vec![2])?
            .first()
            .is_some_and(|b| b.progress == 0.75),
        "remotePosition",
    )
}
