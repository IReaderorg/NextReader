use std::{env, process::Command};

fn main() {
    let compiler = env::var_os("RUSTC").expect("Cargo provides RUSTC");
    let version = Command::new(compiler)
        .arg("-V")
        .output()
        .expect("query rustc");
    assert!(version.status.success(), "rustc -V failed");
    println!(
        "cargo:rustc-env=NEXTREADER_RUSTC={}",
        String::from_utf8_lossy(&version.stdout).trim()
    );
    for name in ["TARGET", "PROFILE"] {
        println!(
            "cargo:rustc-env=NEXTREADER_{name}={}",
            env::var(name).expect("Cargo build environment")
        );
    }
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rustc-env=NEXTREADER_REVISION={}", revision());
}

// The executable carries only a validated commit ID, never a checkout path,
// branch name or external command output. An unpacked source archive can
// supply the same field explicitly when it has no repository metadata.
fn git(args: &[&str]) -> Option<String> {
    let output = Command::new("git")
        .arg("--no-optional-locks")
        .args(args)
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8(output.stdout).ok()?;
    let value = text.trim_end_matches(['\r', '\n']);
    (!value.contains(['\r', '\n'])).then(|| value.to_owned())
}

fn watch_git_path(name: &str) {
    if let Some(path) = git(&["rev-parse", "--git-path", name])
        && std::path::Path::new(&path).is_file()
    {
        println!("cargo:rerun-if-changed={path}");
    }
}

fn revision() -> String {
    println!("cargo:rerun-if-env-changed=NEXTREADER_REVISION");
    let commit = if git(&["rev-parse", "--show-prefix"]).as_deref() == Some("engine/cli/") {
        watch_git_path("HEAD");
        if let Some(name) = git(&["symbolic-ref", "-q", "HEAD"]) {
            watch_git_path(&name);
            watch_git_path("packed-refs");
        }
        git(&["rev-parse", "--verify", "HEAD^{commit}"])
    } else {
        env::var("NEXTREADER_REVISION").ok()
    };
    commit
        .filter(|id| {
            matches!(id.len(), 40 | 64)
                && id
                    .bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        })
        .unwrap_or_default()
}
