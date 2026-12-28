//! Exercise the author command in a source checkout with no app or sibling SDK.
use serde_json::Value;
use std::{
    fs,
    path::PathBuf,
    process::{Command, Output},
};

struct Checkout(PathBuf);

impl Checkout {
    fn new(case: &str) -> Self {
        let root =
            std::env::temp_dir().join(format!("omnira-source-new-{}-{case}", std::process::id()));
        fs::create_dir(&root).expect("exclusive temporary checkout");
        let checkout = Self(root);
        for directory in ["sources", "sdk", "tools/templates", "templates/simple_html"] {
            fs::create_dir_all(checkout.0.join(directory)).expect("layout");
        }
        fs::write(
            checkout.0.join("Cargo.toml"),
            "[workspace]\nresolver = \"3\"\n[workspace.dependencies]\nomnira_source_sdk = { path = \"sdk\" }\n",
        )
        .expect("workspace");
        for path in ["sdk/Cargo.toml", "templates/simple_html/Cargo.toml"] {
            fs::write(checkout.0.join(path), "[package]\n").expect("local manifest");
        }
        for kind in ["direct", "simple_html"] {
            fs::write(
                checkout.0.join(format!("tools/templates/{kind}.rs.in")),
                "const ITEM: (&str, &str, &str, &str, bool) = (@ID@, @NAME@, @LANG@, @ORIGIN@, @NSFW@);\n",
            )
            .expect("template");
        }
        checkout
    }

    fn new_source(&self, slug: &str, flags: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_omnira-source"))
            .current_dir(&self.0)
            .args(["new", "EN", slug, "Fixture", "https://catalog.example.org"])
            .args(flags)
            .output()
            .expect("native scaffold")
    }
}

impl Drop for Checkout {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn registry_sdk_checkout_needs_no_sibling_or_local_sdk() {
    let checkout = Checkout::new("registry");
    let root = &checkout.0;
    fs::remove_file(root.join("sdk/Cargo.toml")).expect("test SDK");
    fs::remove_dir(root.join("sdk")).expect("empty test SDK directory");
    fs::write(
        root.join("Cargo.toml"),
        "[workspace]\nresolver = \"3\"\n[workspace.dependencies]\nomnira_source_sdk = \"=0.1.1\"\n",
    )
    .expect("pinned workspace");
    fs::write(root.join("Cargo.lock"), "version = 4\n").expect("lock");
    assert!(!checkout.new_source("incomplete", &[]).status.success());
    fs::write(
        root.join("tools/cli.toml"),
        "version = \"0.1.0\"\nprotocol = 1\nabi = 1\n[sha256]\n",
    )
    .expect("checkout CLI policy");
    let run = checkout.new_source("pinned", &["--template", "direct"]);
    assert!(run.status.success());
    let crate_file = root.join("sources/novels/en/pinned/Cargo.toml");
    let manifest = fs::read_to_string(crate_file).expect("new guest");
    assert!(manifest.contains("omnira_source_sdk.workspace = true"));
    assert!(!root.join("sdk").exists());
    assert!(!root.join("sources/novels/en/incomplete").exists());
    fs::create_dir(root.join("sdk")).expect("incomplete embedded SDK");
    assert!(!checkout.new_source("ambiguous", &[]).status.success());
    assert!(!root.join("sources/novels/en/ambiguous").exists());
}

#[test]
fn legacy_new_keeps_the_id_package_and_abi_under_novels() {
    let checkout = Checkout::new("default");
    let run = checkout.new_source("Demo", &[]);
    assert!(run.status.success());
    let report: Value = serde_json::from_slice(&run.stdout).expect("new source report");
    assert_eq!(report["id"], "org.omnira.en.demo");
    assert_eq!(report["package"], "source_en_demo");
    assert_eq!(report["template"], "simple_html");
    let root = checkout.0.join("sources/novels/en/demo");
    let manifest = fs::read_to_string(root.join("source.toml")).expect("source");
    assert!(manifest.contains("abi = 1\n"));
    assert!(!manifest.contains("supported_types"));
    let cargo = fs::read_to_string(root.join("Cargo.toml")).expect("crate");
    assert!(cargo.contains("omnira_source_sdk.workspace = true"));
    assert!(cargo.contains(r#"path = "../../../../templates/simple_html""#));
    assert!(
        root.join("../../../../templates/simple_html/Cargo.toml")
            .is_file()
    );
    assert!(!checkout.0.join("sources/en/demo").exists());
    assert!(
        !checkout
            .new_source("demo", &["--category", "manga"])
            .status
            .success()
    );
    assert_eq!(
        fs::read_to_string(root.join("source.toml")).expect("original"),
        manifest
    );
}

#[test]
fn typed_paths_resolve_the_checkout_template_and_keep_explicit_types() {
    let checkout = Checkout::new("layouts");
    let workspace = fs::read(checkout.0.join("Cargo.toml")).expect("workspace");
    for (category, slug, types) in [
        ("novels", "hybrid", "novel,audio"),
        ("manga", "illustrated", "manga,manhwa,manhua"),
        ("video/movies", "films", "movie"),
        ("video/series", "shows", "series"),
        ("video/anime", "animated", "anime"),
        ("video/multi", "both", "series,movie"),
        ("audio", "spoken", "audio"),
        ("universal", "mixed", "audio,series,manhwa"),
    ] {
        let run = checkout.new_source(slug, &["--category", category, "--supported-types", types]);
        assert!(run.status.success(), "{category}");
        let instructions = String::from_utf8(run.stderr).expect("workspace instructions");
        assert!(instructions.contains(&format!("\"sources/{category}/en/{slug}\"")));
        assert!(instructions.contains("cargo metadata --offline --format-version 1"));
        let root = checkout
            .0
            .join("sources")
            .join(category)
            .join("en")
            .join(slug);
        let cargo = fs::read_to_string(root.join("Cargo.toml")).expect("crate");
        let path = cargo
            .lines()
            .find(|row| row.starts_with("omnira_template_simple_html = "))
            .and_then(|row| row.split('"').nth(1))
            .expect("template dependency");
        assert_eq!(
            root.join(path).canonicalize().expect("resolved dependency"),
            checkout
                .0
                .join("templates/simple_html")
                .canonicalize()
                .expect("template")
        );
        let metadata = fs::read_to_string(root.join("source.toml")).expect("metadata");
        let list = metadata
            .lines()
            .find_map(|row| row.strip_prefix("supported_types = "))
            .expect("explicit types");
        let declared: Vec<String> = serde_json::from_str(list).expect("string list");
        assert_eq!(declared, types.split(',').collect::<Vec<_>>());
        assert!(metadata.contains("abi = 1\n"));
    }
    let run = checkout.new_source(
        "custom",
        &[
            "--category",
            "video/multi",
            "--template",
            "direct",
            "--nsfw",
        ],
    );
    assert!(run.status.success());
    let root = checkout.0.join("sources/video/multi/en/custom");
    let cargo = fs::read_to_string(root.join("Cargo.toml")).expect("direct");
    assert!(cargo.contains("omnira_source_sdk.workspace = true"));
    assert!(!cargo.contains("simple_html"));
    let metadata = fs::read_to_string(root.join("source.toml")).expect("direct metadata");
    assert!(metadata.contains("nsfw = true\n"));
    assert!(!metadata.contains("supported_types"));
    assert_eq!(
        fs::read(checkout.0.join("Cargo.toml")).expect("untouched workspace"),
        workspace
    );
    assert!(!checkout.0.join("Cargo.lock").exists());
}

#[test]
fn author_help_shows_the_category_and_independent_type_list() {
    let run = Command::new(env!("CARGO_BIN_EXE_omnira-source"))
        .arg("--help")
        .output()
        .expect("author help");
    assert!(run.status.success());
    let help = String::from_utf8(run.stderr).expect("help");
    assert!(help.contains("--category video/multi --supported-types movie,series"));
    assert!(help.contains("CATEGORY defaults to novels"));
}

#[test]
fn invalid_categories_types_and_existing_legacy_packages_are_refused() {
    let checkout = Checkout::new("rejected");
    for category in [
        "../sdk",
        "/video",
        "video",
        "video/../audio",
        "video\\movies",
        "trial",
    ] {
        assert!(
            !checkout
                .new_source("bad", &["--category", category])
                .status
                .success()
        );
    }
    for types in [
        "audio,audio",
        "novel,",
        "anime,movies",
        "video",
        "audio\nabi=2",
    ] {
        assert!(
            !checkout
                .new_source("bad", &["--supported-types", types])
                .status
                .success()
        );
    }
    assert_eq!(
        fs::read_dir(checkout.0.join("sources"))
            .expect("sources")
            .count(),
        0
    );
    fs::create_dir_all(checkout.0.join("sources/en/existing")).expect("legacy source");
    assert!(!checkout.new_source("existing", &[]).status.success());
    assert!(!checkout.0.join("sources/novels/en/existing").exists());
}

#[cfg(unix)]
#[test]
fn a_redirected_category_must_not_receive_a_scaffold() {
    let checkout = Checkout::new("redirect");
    let target = checkout.0.join("sdk");
    std::os::unix::fs::symlink(&target, checkout.0.join("sources/video")).expect("symlink");
    let run = checkout.new_source("unsafe_path", &["--category", "video/movies"]);
    assert!(!run.status.success());
    assert!(!target.join("movies").exists());
}
