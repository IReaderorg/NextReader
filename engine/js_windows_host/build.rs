//! Build and pin the reviewed worker during the opt-in supervisor build.
//! A running application never chooses an interpreter by path or command line.
use std::{env, path::PathBuf, process::Command};

fn main() {
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    for path in [
        "../js_host/src",
        "../js_host/wire/src",
        "../js_host/wire/Cargo.toml",
        "../js_host/Cargo.toml",
        "../js_host/Cargo.lock",
        "../js_runtime/src",
        "../js_runtime/Cargo.toml",
    ] {
        println!("cargo:rerun-if-changed={path}");
    }
    let target = env::var("TARGET").expect("Cargo build target");
    let host =
        PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").expect("crate root")).join("../js_host");
    let folder = host.join("target");
    let status = Command::new(env::var_os("CARGO").expect("cargo executable"))
        .current_dir(&host)
        .env("CARGO_ENCODED_RUSTFLAGS", "-Ctarget-feature=+crt-static")
        .args([
            "build",
            "--locked",
            "--bin",
            "nextreader-js-worker",
            "--release",
            "--target",
            &target,
            "--target-dir",
        ])
        .arg(&folder)
        .status()
        .expect("build the isolated source worker");
    assert!(status.success(), "worker compilation failed");
    let binary = folder.join(target).join("release/nextreader-js-worker.exe");
    println!("cargo:rustc-env=PINNED_SOURCE_WORKER={}", binary.display());
}
