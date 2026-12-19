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
}
