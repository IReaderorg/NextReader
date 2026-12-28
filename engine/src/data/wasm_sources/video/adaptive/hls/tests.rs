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
