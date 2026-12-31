//! The actual CLI, installer and selector. No HTTP imports or resolve replies.
use omnira_source_host::protocol::pack_ptr_len;
use serde_json::{Value, json};
use std::{fs, path::PathBuf, process::Command};

const CATALOG: &str = "https://catalog.example.test";
const SITE: &str = "https://video.example.test";
const HOST: &str = "extract/host/video.example.test/private_key";
const MEDIA: &str = "https://media.example.test";
const RELAY: &str = "extract/fixture.relay/private_key";
const END: &str = "extract/fixture.end/private_key";
const ROUTING: &[&str] = &[
    "source.content",
    "source.extractor",
    "source.extractor_only",
    "host.extractor_routing",
];
const MIXED: &[&str] = &["source.content", "source.extractor"];
const DEDICATED: &[&str] = &[
    "source.content",
    "source.extractor",
    "source.extractor_only",
    "source.resolve",
];

struct Fixture(PathBuf);

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

impl Fixture {
    fn new(case: &str) -> Self {
        let root =
            std::env::temp_dir().join(format!("omnira-extractor-{}-{case}", std::process::id()));
        fs::create_dir(&root).expect("exclusive scratch directory");
        fs::create_dir(root.join("local")).expect("plan directory");
        let fixture = Self(root);
        fixture.catalog(json!([]));
        fixture
    }

    fn catalog(&self, requirements: Value) {
        self.write(
            "catalog",
            CATALOG,
            &["source.content", "source.metadata"],
            requirements,
        );
    }

    fn candidate(&self, name: &str, roles: &[&str]) -> Value {
        self.write(name, SITE, roles, json!([]));
        json!({"file":format!("{name}.wasm"),"id":format!("fixture.{name}"),"origins":[SITE]})
    }

    fn write(&self, name: &str, origin: &str, roles: &[&str], requirements: Value) {
        self.module(name, &[origin], roles, requirements, None);
    }

    fn module(
        &self,
        name: &str,
        origins: &[&str],
        roles: &[&str],
        requirements: Value,
        tracks: Option<Value>,
    ) {
        // Same import-free ABI 1 dispatch table as playback_links.rs. Only
        // chain fixtures have a content reply. No module can resolve online.
        const MODULE: &[u8] = b"\0asm\x01\0\0\0\
            \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
            \x03\x04\x03\0\x01\x02\x05\x04\x01\x01\x01\x01\
            \x07\x3c\x04\x06memory\x02\0\x12omnira_abi_version\0\0\
            \x0comnira_alloc\0\x01\x0bomnira_call\0\x02\
            \x0a\x1a\x03\x04\0\x41\x01\x0b\x05\0\x41\x80\x20\x0b\
            \x0d\0\x20\0\x2d\0\x07\x41\x03\x74\x29\x03\0\x0b\
            \x0b\x87\x20\x01\0\x41\0\x0b\x80\x20";
        let deps = requirements[0].is_object();
        let capabilities: Vec<_> = roles
            .iter()
            .copied()
            .chain(deps.then_some("source.dependencies"))
            .map(|id| json!({"id":id,"version":1,"required":true}))
            .collect();
        let manifest = json!({
            "kind":"manifest",
            "manifest":{"id":format!("fixture.{name}"),"name":"Private label",
                        "lang":"en","version":1,"base_urls":origins},
            "extensions":{"capabilities":capabilities}
        });
        let mut data = [0u8; 4096];
        let mut offset = 2048;
        let mut commands = vec![
            (b'm', manifest),
            (b'l', json!({"kind":"listings","listings":[]})),
            (
                b'd',
                json!({"kind":"dependencies","version":1,"requirements":requirements}),
            ),
        ];
        if let Some(tracks) = tracks {
            let work = if name == "catalog" {
                "private_title"
            } else {
                "private_key"
            };
            commands.push((
                b'c',
                json!({
                    "kind":"content","version":1,
                    "work":{"key":work,"kind":"mixed","title":"Private label","parts":[{
                        "key":"episode","kind":"episode","title":"First","segments":[{
                            "key":"media","kind":"video","tracks":tracks
                        }]
                    }]}
                }),
            ));
        }
        for (op, reply) in commands {
            let bytes = serde_json::to_vec(&reply).expect("static reply");
            let end = offset + bytes.len();
            data[offset..end].copy_from_slice(&bytes);
            let slot = usize::from(op) * 8;
            let packed = pack_ptr_len(offset as i32, bytes.len() as i32);
            data[slot..slot + 8].copy_from_slice(&packed.to_le_bytes());
            offset = end;
        }
        fs::write(
            self.0.join("local").join(format!("{name}.wasm")),
            [MODULE, &data].concat(),
        )
        .expect("compiled module");
    }

    fn run(&self, reference: &str, modules: &[Value], error: Option<&str>) -> Value {
        self.invoke(reference, modules, error, false)
    }

    fn invoke(
        &self,
        reference: &str,
        modules: &[Value],
        error: Option<&str>,
        chain: bool,
    ) -> Value {
        self.invoke_path(reference, modules, error, chain, None)
    }

    fn invoke_path(
        &self,
        reference: &str,
        modules: &[Value],
        error: Option<&str>,
        chain: bool,
        route: Option<Value>,
    ) -> Value {
        let mut plan =
            json!({"version":1,"catalogOrigins":[CATALOG],"reference":reference,"modules":modules});
        if let Some(steps) = route {
            plan["route"] = steps;
        }
        if chain {
            plan["workKey"] = "private_title".into();
        }
        fs::write(self.0.join("local/plan.json"), plan.to_string()).expect("private plan");
        let output = Command::new(env!("CARGO_BIN_EXE_omnira-source"))
            .current_dir(&self.0)
            .env("TMPDIR", &self.0)
            .env("TEMP", &self.0)
            .env("TMP", &self.0)
            .args([
                "extractor",
                "local/catalog.wasm",
                "--source",
                "fixture.catalog",
                "--modules",
                "local/plan.json",
            ])
            .args(chain.then_some("--chain"))
            .output()
            .expect("offline author CLI");
        assert_eq!(
            fs::read_dir(&self.0).expect("scratch").count(),
            1,
            "left a registry"
        );
        let report: Value = serde_json::from_slice(&output.stdout).expect("JSON report");
        for bytes in [&output.stdout, &output.stderr] {
            let text = String::from_utf8_lossy(bytes);
            for private in [
                "https:",
                ".test",
                "Private label",
                "fixture.",
                "private_key",
                "private_title",
                "private.mp4",
                "caption.vtt",
                ".wasm",
                "plan.json",
            ] {
                assert!(!text.contains(private), "CLI leaked a private input");
            }
        }
        assert_eq!(output.status.success(), error.is_none(), "{report}");
        assert_eq!(report["version"], 1);
        assert_eq!(report["offline"], true);
        assert_eq!(report["ok"], error.is_none());
        assert_eq!(report["error"].as_str(), error, "{report}");
        if error.is_some() {
            assert!(report.get("selectedIndex").is_none());
        }
        report
    }
}

#[test]
fn registered_host_and_exact_id_choose_the_same_binaries_as_the_player() {
    let f = Fixture::new("selection");
    let mixed = f.candidate("mixed", MIXED);
    let service = f.candidate("service", DEDICATED);
    let pair = [mixed, service];
    let report = f.run(HOST, &pair, None);
    assert_eq!(report["selectedIndex"], 1);
    assert_eq!(report["selectedVersion"], 1);
    assert_eq!(report["originCount"], 1);
    assert_eq!(report["reviewRequired"], true);
    let exact = f.run("extract/fixture.mixed/private_key", &pair, None);
    assert_eq!(exact["selectedIndex"], 0);
    assert_eq!(exact["reviewRequired"], false);
    let tied = [pair[1].clone(), f.candidate("other", DEDICATED)];
    assert_eq!(
        f.run(HOST, &tied, Some("source.conflict"))["stage"],
        "selection"
    );
}

#[test]
fn packaged_extractor_labels_are_checked_without_becoming_catalog_listings() {
    let fixture = Fixture::new("release-types");
    fixture.candidate("relay", DEDICATED);
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_omnira-source"))
            .current_dir(fixture.0.join("local"))
            .args(args)
            .output()
            .expect("offline CLI")
    };
    let inspect = || {
        let result = run(&["inspect", "relay.wasm"]);
        assert!(result.status.success());
        serde_json::from_slice::<Value>(&result.stdout).expect("module review")
    };
    assert_eq!(
        inspect()["supportedTypes"],
        json!([]),
        "no implicit novel type"
    );
    let module = fixture.0.join("local/relay.wasm");
    let mut bytes = fs::read(&module).expect("extractor fixture");
    let section = b"omnira.types.v1";
    let labels = br#"{"fixture.relay":["anime","series"]}"#;
    let size = 1 + section.len() + labels.len();
    assert!(size < 128);
    bytes.extend_from_slice(&[0, size as u8, section.len() as u8]);
    bytes.extend_from_slice(section);
    bytes.extend_from_slice(labels);
    fs::write(&module, bytes).expect("typed extractor");

    let report = inspect();
    assert_eq!(report["supportedTypes"], json!(["anime", "series"]));
    assert_eq!(report["listings"], json!([]));
    let validate = |types: Value| {
        let index = json!({"repo_version":1,"sources":[{
            "id":"fixture.relay", "name":"Private label", "lang":"en","version":1,
            "abi":1,"origins":[SITE],"sha256":report["sha256"],"supportedTypes":types,
            "wasm_url":"https://repo.example.test/relay.wasm"
        }]});
        fs::write(fixture.0.join("local/index.json"), index.to_string()).expect("catalog");
        run(&[
            "validate",
            "relay.wasm",
            "--index",
            "index.json",
            "--repo-url",
            "https://repo.example.test/index.json",
        ])
    };
    assert!(validate(json!(["anime", "series"])).status.success());
    let reversed = validate(json!(["series", "anime"]));
    assert!(!reversed.status.success());
    assert!(String::from_utf8_lossy(&reversed.stderr).contains("supportedTypes"));
}

#[test]
fn installed_requirements_constrain_the_winner_and_reject_incompatible_bytes() {
    let f = Fixture::new("requirements");
    let pair = [
        f.candidate("other", DEDICATED),
        f.candidate("required", MIXED),
    ];
    f.catalog(json!([{"id":"fixture.required","min_version":1}]));
    assert_eq!(f.run(HOST, &pair, None)["selectedIndex"], 1);
    f.run(HOST, &pair[..1], Some("source.dependency_conflict"));
    // A catalog-only replacement keeps the ID but cannot authorize the
    // unrelated dedicated service registered for exactly the same origin.
    f.write("required", SITE, &["source.content"], json!([]));
    f.run(HOST, &pair, Some("source.unavailable"));
    f.write("required", SITE, MIXED, json!([]));
    f.catalog(json!([{"id":"fixture.required","min_version":2}]));
    assert_eq!(
        f.run(HOST, &pair, Some("source.dependency_conflict"))["stage"],
        "install"
    );
    f.catalog(json!([{"id":"fixture.required","min_version":1,"sha256":"0".repeat(64)}]));
    f.run(HOST, &pair, Some("source.dependency_conflict"));
}

#[test]
fn review_rejects_wrong_role_undeclared_origins_and_malformed_references() {
    let f = Fixture::new("review");
    let wrong = [f.candidate("novideo", &["source.content"])];
    f.run(
        "extract/fixture.novideo/private_key",
        &wrong,
        Some("source.permission"),
    );
    f.run(HOST, &wrong, Some("source.unavailable"));
    let mut service = [f.candidate("service", DEDICATED)];
    f.run(
        "extract/host/video.example.test.evil/private_key",
        &service,
        Some("source.unavailable"),
    );
    f.run(
        "extract/host/video.example.test:443/private_key",
        &service,
        Some("source.invalid_response"),
    );
    service[0]["id"] = json!("fixture.wrong");
    f.run(HOST, &service, Some("source.id_mismatch"));
    service[0]["id"] = json!("fixture.service");
    service[0]["origins"] = json!([CATALOG]);
    let refused = f.run(HOST, &service, Some("source.permission"));
    assert_eq!(refused["stage"], "module");
    assert_eq!(refused["moduleIndex"], 0);
    service[0]["file"] = json!("../catalog.wasm");
    f.run(HOST, &service, Some("source.invalid"));
}

fn route(reference: &str) -> Value {
    json!([{"key":"forward","kind":"video","label":"Private label",
        "deferred_key":reference,"seekable":true,"cast":false,"download":false}])
}

fn film() -> Value {
    json!([
        {"key":"hd","kind":"video","label":"Private label","url":format!("{MEDIA}/private.mp4")},
        {"key":"cc","kind":"subtitle","label":"English","language":"en","url":format!("{MEDIA}/caption.vtt")}
    ])
}

impl Fixture {
    fn work(&self, reference: &str) {
        self.module(
            "catalog",
            &[CATALOG],
            &[
                "source.content",
                "source.metadata",
                "host.extractor_routing",
            ],
            json!([]),
            Some(route(reference)),
        );
    }

    fn offline(&self, name: &str, tracks: Value) -> Value {
        let origin = if name == "end" { MEDIA } else { SITE };
        self.module(
            name,
            &[origin, "https://other.example.test"],
            ROUTING,
            json!([]),
            Some(tracks),
        );
        json!({"file":format!("{name}.wasm"),"id":format!("fixture.{name}"),"origins":[origin]})
    }
}

#[test]
fn chain_binds_the_catalog_reference_and_the_terminal_grant() {
    let f = Fixture::new("chain");
    f.work(HOST);
    let mut pair = [f.offline("end", film()), f.offline("relay", route(END))];
    let report = f.invoke(HOST, &pair, None, true);
    assert_eq!(report["stage"], "terminal");
    assert_eq!(report["selectedIndex"], 1);
    assert_eq!(report["moduleIndex"], 0);
    assert_eq!(report["reviewRequired"], false);
    assert_eq!(report["captions"], 1);
    // The plan cannot substitute a different handle even for the same binary.
    f.invoke(RELAY, &pair, Some("source.stale"), true);
    f.invoke(HOST, &pair[1..], Some("source.unavailable"), true);
    // Keep the exact same bytes, but approve a different primary origin.
    // Installed extractors are trusted with any public HTTPS origin, as in
    // the app, so the media host is still reachable.
    pair[0]["origins"] = json!(["https://other.example.test"]);
    let trusted = f.invoke(HOST, &pair, None, true);
    assert_eq!(trusted["stage"], "terminal");
    f.module(
        "relay",
        &[SITE],
        ROUTING,
        json!([{"id":"fixture.end","min_version":1}]),
        Some(route(END)),
    );
    let missing = f.invoke(HOST, &pair[1..], Some("source.dependency_conflict"), true);
    assert_eq!(missing["stage"], "install");
}

#[test]
fn invalid_route_is_reported_before_install_without_disclosing_the_choice() {
    let f = Fixture::new("route-plan");
    f.work(HOST);
    let modules = [f.offline("end", film())];
    for route in [
        json!([{"module":1,"label":"Private label"}]),
        json!([{"module":0},{"module":0,"label":"Private label"}]),
    ] {
        let report = f.invoke_path(HOST, &modules, Some("source.invalid"), true, Some(route));
        assert_eq!(report["stage"], "plan");
        assert!(report["moduleIndex"].is_null());
    }
}

#[test]
fn one_episode_exposes_a_menu_and_follows_only_the_named_mirror() {
    let f = Fixture::new("choices");
    f.work(HOST);
    let end = f.offline("end", film());
    let mut features = ROUTING.to_vec();
    features.push("host.extractor_choices");
    let tracks = json!([
        {"key":"one","kind":"video","label":"Private label","deferred_key":END},
        {"key":"two","kind":"video","label":"Alternative","deferred_key":END},
        {"key":"file","kind":"video","label":"Direct","url":format!("{SITE}/private.mp4")}
    ]);
    f.module("relay", &[SITE], &features, json!([]), Some(tracks));
    let modules = [
        end,
        json!({"id":"fixture.relay","origins":[SITE],"file":"relay.wasm"}),
    ];
    let menu = f.invoke(HOST, &modules, None, true);
    assert_eq!(menu["stage"], "extractorChoices");
    assert_eq!(menu["extractorChoices"], 2);
    assert_eq!(menu["qualities"], 1);
    f.invoke_path(
        HOST,
        &modules,
        Some("source.conflict"),
        true,
        Some(json!([{"module":0}])),
    );
    let row = f.invoke_path(
        HOST,
        &modules,
        None,
        true,
        Some(json!([{"module":0,"label":"Private label"}])),
    );
    assert_eq!(row["stage"], "terminal");
    assert_eq!(row["captions"], 1);
    assert_eq!(row["moduleIndex"], 0);
    f.invoke_path(
        HOST,
        &modules,
        Some("source.selection_required"),
        true,
        Some(json!([{"module":0,"label":"Absent"}])),
    );
}

#[test]
fn chain_stops_before_the_first_network_operation() {
    let f = Fixture::new("boundary");
    f.work(RELAY);
    let pair = [
        f.offline("relay", route(END)),
        f.candidate("end", DEDICATED),
    ];
    let selected = f.run(RELAY, &pair, None);
    assert_eq!(selected["stage"], "selection");
    assert_eq!(selected["reviewRequired"], false);
    let report = f.invoke(RELAY, &pair, None, true);
    assert_eq!(report["stage"], "networkReview");
    assert_eq!(report["selectedIndex"], 0);
    assert_eq!(report["moduleIndex"], 1);
    assert_eq!(report["reviewRequired"], true);
    assert!(report.get("captions").is_none());
}

#[test]
fn chain_rejects_replaced_roles_expiry_mixed_handoffs_and_wrong_work() {
    let f = Fixture::new("refusals");
    f.work(RELAY);
    let mut pair = [
        f.offline("relay", route(END)),
        f.candidate("end", &["source.content"]),
    ];
    f.invoke(RELAY, &pair, Some("source.permission"), true);
    pair[1] = f.offline("end", film());
    // The selected role still needs the routing opt-in for a second hop.
    f.module("relay", &[SITE], MIXED, json!([]), Some(route(END)));
    f.invoke(RELAY, &pair, Some("source.invalid_response"), true);
    let mut expired = route(END);
    expired[0]["expires_at"] = json!(1);
    pair[0] = f.offline("relay", expired);
    f.invoke(RELAY, &pair, Some("source.expired"), true);
    let mixed = json!([route(END)[0], film()[0]]);
    pair[0] = f.offline("relay", mixed);
    f.invoke(RELAY, &pair, Some("source.permission"), true);
    pair[0] = f.offline("relay", route("extract/fixture.end/another_key"));
    f.invoke(RELAY, &pair, Some("source.invalid_response"), true);
}

#[test]
fn chain_rejects_a_repeated_owner_and_a_hop_past_the_limit() {
    let max = omnira_source_host::dependencies::MAX_EXTRACTORS;
    let f = Fixture::new("bounds");
    f.work(RELAY);
    let hop = |n: usize| format!("extract/fixture.hop{n}/private_key");
    // relay → hop1 → … → hop(max - 1) → end: `max` extractors before the
    // terminal module, one more than a chain may use.
    let mut modules = vec![
        f.offline("relay", route(&hop(1))),
        f.offline("hop1", route("extract/fixture.relay/another_key")),
    ];
    for n in 2..max {
        let next = if n + 1 == max {
            END.to_owned()
        } else {
            hop(n + 1)
        };
        modules.push(f.offline(&format!("hop{n}"), route(&next)));
    }
    modules.push(f.offline("end", film()));
    f.invoke(RELAY, &modules, Some("source.permission"), true);
    modules[1] = f.offline("hop1", route(&hop(2)));
    f.invoke(RELAY, &modules, Some("source.limit"), true);
    modules[max - 2] = f.offline(&format!("hop{}", max - 2), route(END));
    assert_eq!(f.invoke(RELAY, &modules, None, true)["moduleIndex"], max);
}
