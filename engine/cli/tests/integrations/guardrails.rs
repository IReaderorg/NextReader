use super::{Case, api};
use nextreader_server::{ServerConfig, ServerState, rpc};
use serde_json::json;

#[test]
fn terminal_reads_never_install_client_defaults_or_accept_credential_overrides() {
    let case = Case::new();
    case.seed();
    let state = ServerState::new(ServerConfig::new(case.root())).expect("isolated server");
    let stored = json!({"inspectStored":true});
    let before = rpc::terminal(&state, "sync_config_load", &stored).expect("stored settings");
    // The full app can install build defaults. A terminal read has no such authority.
    let defaults = json!({"projects":[],"communityProxyUrl":"https://fixture.invalid"});
    let rejected = rpc::terminal(&state, "sync_config_load", &json!({"defaults":defaults}));
    let after = rpc::terminal(&state, "sync_config_load", &stored).expect("stored settings");
    assert_eq!(before, after);
    assert_eq!(
        rejected.expect_err("reject app-only defaults"),
        "profile.unsafe"
    );
    for (method, params) in [
        (
            "sync_config_load",
            json!({"inspectStored":true,"defaults":defaults}),
        ),
        ("reading_preferences", json!({"inspectStored":"true"})),
        ("speech_profiles_load", json!({"address":"private"})),
        ("speech_render", json!({"approved":true,"url":"private"})),
        (
            "speech_cancel",
            json!({"requestId":"x","credentials":"private"}),
        ),
        (
            "cloud_load",
            json!({"platform":"cli","consent":true,"anonKey":"private"}),
        ),
        ("cloud_status", json!({"accessToken":"private"})),
        (
            "cloud_sync_configured_library",
            json!({"consent":true,"url":"private"}),
        ),
        (
            "cloud_sync_configured_queue",
            json!({"consent":true,"includeManifest":true}),
        ),
        (
            "tracking_accounts",
            json!({"inspectStored":true,"origin":"private"}),
        ),
        (
            "tracking_change",
            json!({"consent":true,"change":{"action":"send","apiKey":"private"}}),
        ),
        (
            "translation_state",
            json!({"inspectStored":true,"requestId":"private"}),
        ),
        (
            "translation_page",
            json!({"inspectStored":true,"input":"private"}),
        ),
        (
            "translation_control",
            json!({"action":"cancel","requestId":"0123456789abcdef0123456789abcdef","jobId":"private"}),
        ),
        (
            "translation_start_exclusive",
            json!({"submission":{"approved":true,"apiKey":""},"request":{"apiKey":"private"}}),
        ),
    ] {
        let issue = rpc::terminal(&state, method, &params).expect_err("unknown terminal input");
        assert_eq!(issue, "profile.unsafe", "{method}");
    }
    assert!(
        api::translation_state(case.db())
            .expect("queue")
            .tasks
            .is_empty()
    );
}
