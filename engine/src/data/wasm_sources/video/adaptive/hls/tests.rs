use super::*;

const PLAYLIST: &str = "#EXTM3U\n#EXT-X-TARGETDURATION:5\n\
    #EXT-X-KEY:METHOD=AES-128,URI=\"session.bin\",IV=0x00000000000000000000000000000001\n\
    #EXTINF:4.5,\npart.ts\n#EXT-X-ENDLIST\n";

#[test]
fn decoder_accepts_standard_identity_transport_while_rejecting_drm() {
    assert_eq!(validate(PLAYLIST), Ok(false));
    assert!(inspect(PLAYLIST, false).is_err());
    assert_eq!(
        inspect("#EXTM3U\n#EXT-X-KEY:METHOD=NONE\n", false),
        Ok(false)
    );
    assert!(transport("METHOD=AES-128,URI=\"k.bin\"").is_ok());
    assert!(transport("METHOD=AES-128,URI=\"\"").is_err());
    assert!(transport("METHOD=AES-128,URI=\"k.bin\",IV=0x").is_err());
    for unsupported in [
        "SAMPLE-AES",
        "SAMPLE-AES-CTR",
        "AES-128,KEYFORMAT=\"vendor.drm\"",
        "AES-128,KEYFORMATVERSIONS=\"9\"",
        "AES-128,KEYFORMAT=\"identity\",KEYFORMAT=\"identity\"",
        "AES-128,UNKNOWN=1",
    ] {
        assert!(validate(&PLAYLIST.replace("AES-128", unsupported)).is_err());
    }
    assert!(validate(&PLAYLIST.replace("#EXT-X-KEY", "#EXT-X-SESSION-KEY")).is_err());
    assert!(validate(&PLAYLIST.replace("IV=0x", "IV=z")).is_err());
    assert!(validate(&PLAYLIST.replace("METHOD=AES-128", "METHOD=NONE")).is_err());
    assert!(validate(&PLAYLIST.replace("#EXTINF:4.5,", "#EXT-X-STREAM-INF:BANDWIDTH=1")).is_err());
}

fn master_rows(text: &str) -> Result<Vec<Rendition>, String> {
    let base = Url::parse("https://media.example.org/path/list?session=fixture").expect("base");
    assert!(inspect(text, false)?);
    master::parse(&base, text, false, |path| {
        super::super::playlist_reference(&base, path)
    })
}

#[test]
fn variant_slots_survive_an_unsupported_sibling_without_merging_mirrors() {
    let text = "#EXTM3U\n\
        #EXT-X-STREAM-INF:BANDWIDTH=91000,CODECS=\"mp4a.40.2\"\nonly-sound\n\
        #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360\n../first?format=hls\n\
        #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360\n../first?format=hls\n\
        #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360\nmirror.php?stream=one\n\
        #EXT-X-STREAM-INF:BANDWIDTH=bad,RESOLUTION=1920x1080\nbroken\n\
        #EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280X720\n?variant=high\n";
    let rows = master_rows(text).expect("alternative qualities");
    let ids: Vec<_> = rows.iter().map(Rendition::id).collect();
    assert_eq!(ids, ["v1", "v3", "v5"]);
    assert_eq!(
        rows[0].url.as_str(),
        "https://media.example.org/first?format=hls"
    );
    assert_eq!(
        rows[1].url.as_str(),
        "https://media.example.org/path/mirror.php?stream=one"
    );
    assert_eq!(
        rows[2].url.as_str(),
        "https://media.example.org/path/list?variant=high"
    );
    assert_eq!(rows[2].info.height, Some(720));
    assert_eq!(rows[0].info.bandwidth, rows[1].info.bandwidth);
    assert_ne!(mse::quality(&rows[0], &rows), mse::quality(&rows[1], &rows));
    assert_eq!(mse::quality(&rows[2], &rows).as_deref(), Some("2400 kbps"));
    assert!(rows.iter().all(|row| !row.id().contains("fixture")));
}

#[test]
fn alternate_audio_must_belong_to_a_retained_picture_group() {
    let raw = "#EXTM3U\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"unused\",LANGUAGE=\"ja\",URI=\"orphan\"\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"main\",LANGUAGE=\"es\",URI=\"dub\",DEFAULT=NO\n\
        #EXT-X-STREAM-INF:BANDWIDTH=1200000,AUDIO=\"main\",SUBTITLES=\"words\",CODECS=\"avc1.42E01E,mp4a.40.2,wvtt\"\nvisual\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"main\",LANGUAGE=\"en\",URI=\"default\",DEFAULT=YES\n";
    let choices = master_rows(raw).expect("group");
    assert_eq!(choices.len(), 3);
    let picture = choices.iter().find(|row| !row.audio).expect("video");
    assert_eq!(picture.id(), "v2");
    assert_eq!(mse_info(picture, choices.iter()).codecs, "avc1.42E01E");
    let audio: Vec<_> = choices.iter().filter(|row| row.audio).collect();
    assert!(audio.iter().all(
        |row| row.group == picture.group && mse_info(row, choices.iter()).codecs == "mp4a.40.2"
    ));
    assert!(
        audio
            .iter()
            .any(|a| a.primary && a.info.language.as_deref() == Some("en"))
    );
    assert!(
        audio
            .iter()
            .any(|a| !a.primary && a.info.language.as_deref() == Some("es"))
    );
    assert!(
        master_rows("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=23,CODECS=\"mp4a.40.2\"\nonly-sound")
            .is_err()
    );
}

#[test]
fn rejected_master_urls_do_not_consume_or_reassign_reviewed_slots() {
    for target in [
        "http://media.example.org/a",
        "https://other.example.org/video",
        "//user@media.example.org/movie",
        "data:video/mp4,unsupported",
        "foo#bar",
        "/path/list?session=fixture",
    ] {
        let raw = format!("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=123\n{target}\n");
        assert!(master_rows(&raw).is_err());
        let mixed = format!("{raw}#EXT-X-STREAM-INF:BANDWIDTH=456\nok\n");
        let rows = master_rows(&mixed).expect("isolated valid row");
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id(), "v1");
        assert!(rows[0].url.as_str().ends_with("/path/ok"));
    }
    let repeated = "#EXT-X-STREAM-INF:BANDWIDTH=123\none\n".repeat(MAX_TRACKS + 1);
    assert!(matches!(master_rows(&format!("#EXTM3U\n{repeated}")),Err(e) if e==LIMIT));
    for malformed in [
        "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=12\n",
        "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=12\n#EXT-X-STREAM-INF:BANDWIDTH=2\ntwo",
        "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=12\none\n#EXTINF:2,\npart",
        "#EXTM3U\n#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES\n#EXT-X-STREAM-INF:BANDWIDTH=12\none",
    ] {
        assert!(master_rows(malformed).is_err());
    }
}

#[test]
fn selected_failure_and_security_boundaries_do_not_fall_back() {
    for error in [
        DENIED,
        LIMIT,
        STALE,
        "video.expired",
        "source.permission",
        "video.busy",
    ] {
        assert!(!mse::skippable(error, false));
    }
    for error in [UNSUPPORTED, INVALID, "video.network"] {
        assert!(mse::skippable(error, false));
        assert!(!mse::skippable(error, true));
    }
}

#[test]
fn native_master_exposes_only_ticket_paths_and_validated_quality_fields() {
    let raw = "#EXTM3U\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"voices\",LANGUAGE=\"en\",NAME=\"Provider Name\",URI=\"../sound?dub=en\",DEFAULT=YES\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"voices\",LANGUAGE=\"fr\",URI=\"../sound?dub=fr\",AUTOSELECT=NO\n\
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"words\",LANGUAGE=\"fr\",NAME=\"Français\",URI=\"subtitles?dub=fr\"\n\
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,AVERAGE-BANDWIDTH=1850000,FRAME-RATE=23.976,RESOLUTION=1280x720,AUDIO=\"voices\",SUBTITLES=\"words\",CODECS=\"avc1.4d401f,mp4a.40.2,wvtt\"\n../high?id=one\n\
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,FRAME-RATE=NaN,AVERAGE-BANDWIDTH=unknown,RESOLUTION=1280x720,AUDIO=\"voices\"\n../high?id=two\n";
    let rows = master_rows(raw).expect("native variants");
    let output =
        native_master(&rows, |row| Ok(format!("/local/{}.m3u8", row.id()))).expect("local");
    assert_eq!(output.matches("#EXT-X-STREAM-INF:").count(), 2);
    assert_eq!(output.matches("#EXT-X-MEDIA:TYPE=AUDIO").count(), 2);
    assert_eq!(
        output
            .matches("AVERAGE-BANDWIDTH=1850000,FRAME-RATE=23.976")
            .count(),
        1
    );
    assert!(output.contains("DEFAULT=YES,AUTOSELECT=YES,LANGUAGE=\"en\""));
    assert!(output.contains("DEFAULT=NO,AUTOSELECT=NO,LANGUAGE=\"fr\""));
    assert!(output.contains("CODECS=\"avc1.4d401f,mp4a.40.2\""));
    for row in &rows {
        assert!(output.contains(&format!("/local/{}.m3u8", row.id())));
    }
    for hidden in [
        "voices",
        "words",
        "SUBTITLES",
        "wvtt",
        "Provider Name",
        "../",
        "?",
        "NaN",
        "unknown",
        "https:",
    ] {
        assert!(!output.contains(hidden));
    }
    assert!(matches!(native_master(&rows, |_| Err(STALE.into())), Err(e) if e == STALE));
}

#[test]
fn a_later_default_in_band_language_wins_without_an_extra_player() {
    let rows = master_rows(
        "#EXTM3U\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"dub\",NAME=\"French\",LANGUAGE=\"fr\"\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"dub\",NAME=\"English\",LANGUAGE=\"en\",DEFAULT=YES\n\
        #EXT-X-STREAM-INF:BANDWIDTH=600,AUDIO=\"dub\"\nvideo\n",
    )
    .expect("in-band track");
    assert_eq!(rows.len(), 1);
    let chosen = rows[0].embedded.as_ref().expect("default");
    assert!(chosen.primary);
    assert_eq!(chosen.language.as_deref(), Some("en"));
}

#[test]
fn captions_filter_before_the_limit_and_remain_bound_to_the_current_ticket() {
    let base = Url::parse("https://media.example.org/path/list?session=fixture").expect("base");
    let mut text = String::from("#EXTM3U\n");
    for n in 0..=MAX_TRACKS {
        text.push_str(&format!("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"unused\",NAME=\"Unused {n}\",URI=\"other-{n}\"\n"));
    }
    text.push_str(
        "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"words\",NAME=\"Foreign\",URI=\"//else.example.org/track\"\n\
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"words\",NAME=\"Self\",URI=\"?session=fixture\"\n\
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"words\",NAME=\"English\",LANGUAGE=\"en\",URI=\"../text?format=vtt\"\n\
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"other\",NAME=\"Duplicate\",URI=\"/text?format=vtt\"\n\
        #EXT-X-STREAM-INF:BANDWIDTH=bad,SUBTITLES=\"unused\"\nbroken\n\
        #EXT-X-STREAM-INF:BANDWIDTH=300,SUBTITLES=\"words\"\nvideo\n\
        #EXT-X-STREAM-INF:BANDWIDTH=600,SUBTITLES=\"other\"\nmirror\n"
    );
    let rows = master_rows(&text).expect("master");
    let discover = |ticket: &str| {
        captions::discover(
            ticket,
            &base,
            &base,
            &text,
            rows.iter().filter_map(|row| row.subtitles.as_deref()),
            |uri| {
                assert!(!uri.starts_with("other-"));
                super::super::playlist_reference(&base, uri)
            },
        )
    };
    let first = discover("fixture-a");
    assert_eq!(first.len(), 1);
    let item = &first[0].item;
    assert_eq!(item.title, "English");
    assert_eq!(item.language.as_deref(), Some("en"));
    assert_eq!(item.extension, "vtt");
    assert_eq!(item.origins, ["https://media.example.org"]);
    assert!(item.id.starts_with("hls.") && !item.id.contains("fixture"));
    assert_eq!(item.id, discover("fixture-a")[0].item.id);
    assert_ne!(item.id, discover("fixture-b")[0].item.id);
}

#[test]
fn failed_audio_group_never_silences_or_relabels_an_unrelated_quality() {
    let rows = master_rows(
        "#EXTM3U\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"main\",LANGUAGE=\"en\",URI=\"voice\"\n\
        #EXT-X-STREAM-INF:BANDWIDTH=600,AUDIO=\"main\"\nmedium\n\
        #EXT-X-STREAM-INF:BANDWIDTH=900,AUDIO=\"main\"\nlarge\n\
        #EXT-X-STREAM-INF:BANDWIDTH=300\nmuxed\n",
    )
    .expect("choices");
    let kept = |slots: &[usize]| {
        let mut available = [false; MAX_TRACKS];
        for &slot in slots {
            available[slot] = true;
        }
        let compatible = mse::compatible(&rows, &available);
        rows.iter()
            .filter(|row| compatible[row.slot])
            .map(Rendition::id)
            .collect::<Vec<_>>()
    };
    assert_eq!(kept(&[0, 1, 2, 3]), ["a0", "v1", "v2"]);
    assert_eq!(kept(&[1, 2, 3]), ["v3"]);
    assert_eq!(kept(&[0, 2]), ["a0", "v2"]);
    assert!(kept(&[1, 2]).is_empty());
    assert!(kept(&[0]).is_empty());
    let embedded = master_rows(
        "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"in\",LANGUAGE=\"en\"\n\
        #EXT-X-STREAM-INF:BANDWIDTH=500,AUDIO=\"in\",CODECS=\"avc1.42001e,mp4a.40.2\"\ncombined\n",
    )
    .expect("embedded");
    assert_eq!(embedded.len(), 1);
    assert_eq!(
        mse_info(&embedded[0], embedded.iter()).codecs,
        "avc1.42001e,mp4a.40.2"
    );
}

#[test]
fn only_selected_fragment_capabilities_leave_a_partial_build() {
    let track = Track::new(
        "v3".into(),
        false,
        Info::default(),
        "ticket/r/shared.m4s".into(),
        vec![super::super::Piece {
            id: "1".into(),
            url: "ticket/r/valid.m4s".into(),
            start_ms: 0,
            duration_ms: 1000,
        }],
    )
    .expect("track");
    let tracks = [track];
    let paths = mse::paths("ticket", &tracks);
    assert!(paths.contains("/r/shared.m4s"));
    assert!(paths.contains("/r/valid.m4s"));
    assert!(!paths.contains("/r/failed.m4s"));
    assert!(mse::paths("other", &tracks).is_empty());
}

#[test]
fn native_in_band_audio_does_not_acquire_a_synthetic_uri() {
    let rows = master_rows(
        "#EXTM3U\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"g\",LANGUAGE=\"en\",NAME=\"English\",DEFAULT=YES\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"g\",URI=\"conflict\",URI=\"ignore\"\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"g\",LANGUAGE=\"es\",URI=\"dub\",AUTOSELECT=YES\n\
        #EXT-X-STREAM-INF:BANDWIDTH=900000,AUDIO=\"g\",CODECS=\"avc1.42001e,mp4a.40.2\"\nhigh\n\
        #EXT-X-STREAM-INF:BANDWIDTH=450000,AUDIO=\"g\",CODECS=\"avc1.42001e,mp4a.40.2\"\nmedium\n",
    )
    .expect("mixed in-band and alternate audio");
    let native =
        native_master(&rows, |row| Ok(format!("/local/{}.m3u8", row.id()))).expect("rewritten");
    assert_eq!(native.matches("#EXT-X-MEDIA:TYPE=AUDIO").count(), 2);
    assert_eq!(native.matches("DEFAULT=YES").count(), 1);
    assert_eq!(native.matches("URI=").count(), 1);
    assert!(native.contains("LANGUAGE=\"en\"\n"));
    assert!(native.contains("LANGUAGE=\"es\",URI=\"/local/a1.m3u8\""));
    assert!(!native.contains("conflict"));
    let mut ready = [false; MAX_TRACKS];
    ready[2] = true;
    ready[3] = true;
    let keep = mse::compatible(&rows, &ready);
    for row in rows.iter().filter(|row| !row.alternative) {
        assert!(keep[row.slot]);
        assert_eq!(
            mse_info(row, rows.iter().filter(|r| keep[r.slot])).codecs,
            "avc1.42001e,mp4a.40.2"
        );
    }
}

#[test]
fn selective_refresh_requires_current_distinct_ids_from_one_complete_group() {
    let rows = master_rows(
        "#EXTM3U\n\
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"main\",URI=\"sound\"\n\
        #EXT-X-STREAM-INF:BANDWIDTH=bad\nskipped\n\
        #EXT-X-STREAM-INF:BANDWIDTH=600000,AUDIO=\"main\"\nmedium\n\
        #EXT-X-STREAM-INF:BANDWIDTH=900000,AUDIO=\"main\"\nlarge\n\
        #EXT-X-STREAM-INF:BANDWIDTH=300000\nmuxed\n",
    )
    .expect("choices");
    let ids = selection("/stream/a0,v2,v3.json").expect("selected switch");
    let selected = mse::requested(&rows, Some(ids)).expect("two video qualities with common audio");
    assert!(selected[0] && selected[2] && selected[3] && !selected[4]);
    for stale in [
        "v1", "a2", "v04", "v4,v4", "a0", "v2", "a0,v2,v4", "a0,v2,v1",
    ] {
        assert!(matches!(mse::requested(&rows,Some(stale)),Err(e) if e==STALE));
    }
}
