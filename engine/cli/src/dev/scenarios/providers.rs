//! Exercise actual engine adapters over bounded loopback HTTP. The provider
//! returns only its own synthetic data. No user account or device is involved.
use super::{Check, Failure, Fixture, Trial};
use crate::{
    CliError, Context,
    dev::services::{self, Loopback, Preset},
};
use nextreader_engine::{
    api,
    domain::{
        reading_preferences::ReadingServer,
        translation_service::{
            TranslationAction as Action, TranslationIssue, TranslationRequest,
            TranslationTaskRecord, TranslationTaskStatus as Status,
        },
    },
};
use std::{
    thread,
    time::{Duration, Instant},
};

fn settled(ctx: &Context, fixture: &Fixture, id: &str) -> Result<TranslationTaskRecord, Failure> {
    let deadline = Instant::now() + Duration::from_secs(8);
    loop {
        if let Err(error) = ctx.check().and_then(|_| {
            (Instant::now() < deadline)
                .then_some(())
                .ok_or_else(|| CliError::new("timeout"))
        }) {
            let _ = api::translation_control(fixture.db(), Action::Cancel, Some(id.into()), None);
            return Err(error.into());
        }
        let task = api::translation_state(fixture.db())?
            .tasks
            .into_iter()
            .find(|task| task.id == id)
            .ok_or(Failure::Check("translationTask"))?;
        if !matches!(task.status, Status::Running | Status::Queued) {
            return Ok(task);
        }
        thread::sleep(Duration::from_millis(10));
    }
}

pub(super) fn translation(ctx: &Context, fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let provider = Loopback::bind()?;
    let settings = api::reading_preferences(fixture.db())?;
    let profile = ReadingServer {
        endpoint: provider.origin(),
        source: "auto".into(),
        target: "fr".into(),
        provider: "libreTranslate".into(),
        model: String::new(),
        prompt: String::new(),
        tuning: None,
    };
    let approved = api::reading_server_set(fixture.db(), Some(profile), settings.revision)?;
    let mut request = TranslationRequest {
        book_id: 1,
        chapter_indices: vec![0],
        text: None,
        use_glossary: true,
        revision: approved.revision,
        approved: false,
        api_key: String::new(),
    };
    provider.serve(Preset::Success, |requests| -> Trial {
        require(
            matches!(api::translation_start(fixture.db(), request.clone()), Err(code) if code == "translation.rejected")
                && api::translation_state(fixture.db())?.tasks.is_empty()
                && requests.try_recv().is_err(),
            "translationConsent",
        )
    })??;
    request.approved = true;
    // The local provider returns an HTTP gateway timeout. The engine classifies
    // this as provider unavailability, distinct from its own request deadline.
    let failed = provider.serve(Preset::GatewayTimeout, |_| {
        let start = api::translation_start(fixture.db(), request)?;
        let id = start
            .submitted
            .first()
            .ok_or(Failure::Check("translationSubmitted"))?;
        settled(ctx, fixture, id)
    })??;
    require(
        failed.status == Status::Failed
            && failed.issue == Some(TranslationIssue::Unavailable)
            && api::translation_get(fixture.db(), 1, 0, true)?.is_none(),
        "gatewayTimeout",
    )?;
    let completed = provider.serve(Preset::Success, |_| {
        api::translation_control(fixture.db(), Action::Retry, Some(failed.id.clone()), None)?;
        settled(ctx, fixture, &failed.id)
    })??;
    api::release_idle_library(fixture.db());
    require(
        completed.saved
            && completed.status == Status::Completed
            && completed.done == completed.total
            && api::translation_get(fixture.db(), 1, 0, true)?
                .is_some_and(|entry| entry.target_lang == "fr" && entry.text.contains("Harbor")),
        "translatedReopen",
    )
}

pub(super) fn speech(ctx: &Context, fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let provider = Loopback::bind()?;
    let profiles = api::speech_profiles_load(fixture.db())?;
    let mut selected = profiles
        .items
        .into_iter()
        .find(|voice| Some(&voice.id) == profiles.active_id.as_ref())
        .ok_or(Failure::Check("selectedVoice"))?;
    selected.server.address = provider.origin();
    let saved = api::speech_profile_save(fixture.db(), selected, profiles.revision)?;
    let voice = saved
        .items
        .first()
        .ok_or(Failure::Check("voiceProfile"))?
        .server
        .clone();
    let first = api::read_chapter(fixture.db(), 2, 0)?.text;
    let next = api::read_chapter(fixture.db(), 2, 1)?.text;
    for text in [&first, &next] {
        let ends = api::speech_passage_ends(text.clone())?;
        require(
            ends == [text.encode_utf16().count() as u32],
            "passageBounds",
        )?;
    }
    provider.serve(Preset::Success, |requests| {
        require(
            matches!(api::speech_probe(voice.clone(), first.clone(), false, "refused".into()),
                     Err(code) if code == "speech.rejected")
                && requests.try_recv().is_err(),
            "speechConsent",
        )
    })??;
    let initial = provider.serve(Preset::Success, |_| {
        api::speech_probe(voice.clone(), first.clone(), true, "initial".into())
    })??;
    require(
        initial.sample_rate == 16_000 && initial.channels == 1,
        "initialSpeech",
    )?;
    api::set_position(fixture.db(), 2, 0, 0.5)?;

    const ID: &str = "scenario-interrupt";
    provider.serve(Preset::Timeout, |received| {
        thread::scope(|scope| -> Trial {
            let request = thread::Builder::new().spawn_scoped(scope, || {
                api::speech_probe(voice.clone(), first, true, ID.into())
            })?;
            let active = received.recv_timeout(Duration::from_secs(3)).is_ok();
            api::speech_cancel(ID.into())?;
            let result = request.join().map_err(|_| Failure::Check("speechWorker"))?;
            require(
                active && matches!(result, Err(code) if code == "speech.cancelled"),
                "speechInterrupted",
            )
        })
    })??;
    ctx.check()?;
    api::release_idle_library(fixture.db());
    require(
        api::speech_profiles_load(fixture.db())? == saved
            && api::shelf_page(fixture.db(), vec![2])?
                .first()
                .is_some_and(|book| book.chapter == 0 && book.progress == 0.5),
        "listeningReopen",
    )?;
    provider.serve(Preset::Success, |_| -> Trial {
        require(
            matches!(api::speech_probe(voice.clone(), next.clone(), true, ID.into()),
                     Err(code) if code == "speech.cancelled"),
            "speechReplay",
        )?;
        let resumed = api::speech_probe(voice, next, true, "next-chapter".into())?;
        require(resumed == initial, "nextChapterSpeech")
    })??;
    api::set_position(fixture.db(), 2, 1, 0.0)?;
    api::release_idle_library(fixture.db());
    require(
        api::shelf_page(fixture.db(), vec![2])?
            .first()
            .is_some_and(|book| book.chapter == 1),
        "nextChapterReopen",
    )
}

pub(super) fn reconnect(ctx: &Context, fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let service = Loopback::bind()?;
    let config = api::sync_config_load(fixture.db(), None)?;
    let project = api::sync_config_project(
        fixture.db(),
        config.revision,
        service.origin(),
        Some(services::PUBLIC_KEY.into()),
    )?;
    require(project.reading_url == Some(service.origin()), "syncOrigin")?;
    // Non-Windows fixture databases have their own process-only device key.
    // The temporary profile and its encrypted synthetic account die together.
    #[cfg(not(windows))]
    {
        api::device_vault_slot(fixture.db())?;
        let key = api::device_vault_create(fixture.db())?;
        api::device_vault_unlock(fixture.db(), key)?;
    }
    let pending = api::cloud_load(fixture.db(), "fixture".into())?;
    require(
        pending.queue.len() == 1 && pending.queue[0].attempts == 1,
        "offlineQueue",
    )?;
    api::set_position(fixture.db(), 2, 1, 0.625)?;
    let login = || api::community_sign_in(fixture.db(), services::login());
    let upload = |revision| {
        api::cloud_sync_configured_queue(fixture.db(), revision, project.revision, service.origin())
    };
    service.serve(Preset::Success, |_| login())??;
    let before = api::cloud_revision(fixture.db())?;
    service.serve(Preset::Success, |requests| {
        require(
            matches!(upload(before), Err(code) if code == "cloud.requeue")
                && requests.try_recv().is_err(),
            "freshApproval",
        )
    })??;
    let selected = api::cloud_enqueue_snapshot(fixture.db(), before)?;
    require(
        matches!(selected.queue.as_slice(), [change] if change.chapter == Some(1) && change.progress == Some(0.625)),
        "syncSelection",
    )?;
    ctx.check()?;
    let expired = service.serve(Preset::Expired, |_| upload(selected.revision))?;
    require(
        matches!(expired, Err(code) if code == "cloud.rejected"),
        "expiredSession",
    )?;
    service.serve(Preset::Success, |_| login())??;
    let revision = api::cloud_revision(fixture.db())?;
    let interrupted = service.serve(Preset::Interrupted, |_| upload(revision))?;
    require(
        matches!(interrupted, Err(code) if code == "cloud.network"),
        "syncInterrupted",
    )?;
    api::release_idle_library(fixture.db());
    let retry = api::cloud_load(fixture.db(), "fixture".into())?;
    require(retry.queue == selected.queue, "preserveQueue")?;
    ctx.check()?;
    let result = service.serve(Preset::Success, |_| upload(retry.revision))??;
    require(
        result.queue.is_empty()
            && result
                .report
                .is_some_and(|report| report.pushed == 1 && report.failed == 0),
        "syncReconnect",
    )?;
    service.serve(Preset::Success, |_| api::community_sign_out(fixture.db()))??;
    api::release_idle_library(fixture.db());
    require(
        api::shelf_page(fixture.db(), vec![2])?
            .first()
            .is_some_and(|book| book.chapter == 1 && book.progress == 0.625),
        "signedOutPosition",
    )
}
