//! Offline guide example. In `ExtendedSource::capabilities` return
//! `vec![CONTENT.required(), BROADCAST.required()]` from the capabilities module.
use omnira_source_sdk::{
    broadcast::{self, ChannelKind, Programme},
    capabilities::Failure,
    content::{Page, Track},
    templates::media::Edition,
};

// Synthetic schedule in UTC Unix seconds, independent of the runner's clock.
const START: u64 = 1_900_000_000;
const CHANGEOVER: u64 = START + 1_800;
const REPLAY_END: u64 = CHANGEOVER + 86_400;

/// Return from `ExtendedSource::content` for the selected station. The host
/// applies the programme window and track rights together at playback time.
fn guide(kind: ChannelKind) -> Result<Page, Failure> {
    let (edition, key, channel, replay_until) = match kind {
        ChannelKind::Tv => (Edition::television(), "tv-7", "Bay TV", Some(REPLAY_END)),
        ChannelKind::Radio => (Edition::radio(), "fm-4", "Bay Radio", None),
    };
    let seek = kind == ChannelKind::Tv;
    let stream = Track {
        format: Some("hls".into()),
        adaptive: true,
        seekable: seek,
        download: false,
        ..Track::file(
            "original",
            edition.primary,
            "Original",
            format!("https://media.example.test/{key}/briefing.m3u8"),
        )
    };
    let segment = edition.segment("main", vec![stream]);
    let mut news = edition.part("briefing-42", "Morning briefing", vec![segment]);
    Programme {
        kind,
        channel: channel.into(),
        starts_at: Some(START),
        ends_at: Some(CHANGEOVER),
        replay_until,
        live_allowed: true,
        seek_allowed: seek,
    }
    .attach(&mut news)?;

    // Preserve the provider's next slot without inventing a stream or rights.
    let mut next = edition.part("weather-43", "Coastal forecast", vec![]);
    Programme {
        kind,
        channel: channel.into(),
        starts_at: Some(CHANGEOVER),
        ends_at: Some(CHANGEOVER + 300),
        replay_until: None,
        live_allowed: false,
        seek_allowed: false,
    }
    .attach(&mut next)?;
    Ok(edition.work(key, channel, vec![news, next]).into())
}

#[test]
fn ordered_guide_keeps_replay_and_seeking_on_the_licensed_programme() -> Result<(), Failure> {
    for (kind, media, seek, replay) in [
        (ChannelKind::Tv, "video", true, Some(REPLAY_END)),
        (ChannelKind::Radio, "audio", false, None),
    ] {
        let guide = guide(kind)?;
        let [news, next] = &guide.work.parts[..] else {
            panic!("expected the briefing followed by the forecast");
        };
        assert_eq!(news.key, "briefing-42");
        assert_eq!(next.key, "weather-43");
        let rights = &news.metadata[broadcast::ID].values;
        let track = &news.segments[0].tracks[0];
        assert_eq!(track.kind, media);
        assert!(!track.download);
        assert_eq!(rights["live"], "true");
        assert_eq!(rights["seek"], seek.to_string());
        assert_eq!(track.seekable, seek);
        assert_eq!(
            rights.get("replay_until").cloned(),
            replay.map(|end| end.to_string())
        );

        let slot = &next.metadata[broadcast::ID].values;
        assert_eq!(slot["starts_at"], rights["ends_at"]);
        assert_eq!(slot["ends_at"], (CHANGEOVER + 300).to_string());
        assert!(next.segments.is_empty());
        assert_eq!(slot["live"], "false");
        assert_eq!(slot["seek"], "false");
        assert!(!slot.contains_key("replay_until"));
    }
    Ok(())
}
