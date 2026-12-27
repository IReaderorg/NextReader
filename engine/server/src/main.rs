#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]

use nextreader_server::window::{DesktopOptions, run_desktop};
use nextreader_server::{LanIdentity, ServerConfig, default_data_dir, default_web_root, start};
use std::env;
use std::path::PathBuf;
use std::process::ExitCode;
use std::thread;
use std::time::Duration;

fn usage() {
    eprintln!(
        "Usage: nextreader-server [--headless | --window] [--no-webview] [--lan] [--bind 127.0.0.1:8787] [--allow-origin <origin>] [--data-dir <dir>] [--web-root <dir>] [--web-gzip-dir <dir>]\n\
         \n\
         By default, Windows opens Omnira in a desktop window with an embedded WebView2\n\
         browser. Other platforms serve the web UI only.\n\
         --headless    serve the web UI on the loopback HTTP port (on Windows, still opens\n\
                       a native WebView2 verification window on demand for WASM sources)\n\
         --no-webview  disable the native WebView2 verification window in --headless mode\n\
         --window      force the native desktop window (Windows only)\n\
         --bind        loopback address and port, or a private LAN listener with --lan\n\
         --lan         headless HTTPS with mandatory client certificates. Set PEM paths in\n\
                       NEXTREADER_LAN_CERT, NEXTREADER_LAN_KEY and NEXTREADER_LAN_CLIENT_CA\n\
         --web-gzip-dir  optional precompressed variants prepared by the build tool\n\
         --allow-origin  exact development UI origin, for example http://localhost:8080\n\
         \n\
         Environment: NEXTREADER_BIND, NEXTREADER_ALLOWED_ORIGIN, NEXTREADER_DATA_DIR, NEXTREADER_WEB_ROOT, NEXTREADER_HEADLESS, NEXTREADER_NO_WEBVIEW\n\
         Default data dir: {}",
        default_data_dir().display()
    );
}

fn run() -> Result<(), String> {
    let mut config = ServerConfig::new(default_data_dir());
    config.bind = env::var("NEXTREADER_BIND").unwrap_or(config.bind);
    config.allowed_origin = env::var("NEXTREADER_ALLOWED_ORIGIN").ok();
    config.web_root = default_web_root();
    let mut window: Option<bool> = None;
    let mut lan = false;
    let mut no_webview = env::var("NEXTREADER_NO_WEBVIEW")
        .map(|value| {
            matches!(
                value.trim().to_ascii_lowercase().as_str(),
                "1" | "true" | "yes"
            )
        })
        .unwrap_or(false);

    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--bind" => {
                config.bind = args.next().ok_or("--bind needs a value")?;
            }
            "--allow-origin" => {
                config.allowed_origin = Some(args.next().ok_or("--allow-origin needs a value")?);
            }
            "--data-dir" => {
                config.data_dir = PathBuf::from(args.next().ok_or("--data-dir needs a value")?);
            }
            "--web-root" => {
                config.web_root = Some(PathBuf::from(
                    args.next().ok_or("--web-root needs a value")?,
                ));
            }
            "--web-gzip-dir" => {
                config.web_gzip_dir = Some(PathBuf::from(
                    args.next().ok_or("--web-gzip-dir needs a value")?,
                ));
            }
            "--headless" => window = Some(false),
            "--lan" => lan = true,
            "--no-webview" => no_webview = true,
            "--window" => window = Some(true),
            "-h" | "--help" => {
                usage();
                return Ok(());
            }
            other => return Err(format!("unknown argument '{other}'")),
        }
    }

    let headless = match window {
        Some(force_window) => !force_window,
        None => {
            let env_headless = env::var("NEXTREADER_HEADLESS")
                .map(|value| {
                    matches!(
                        value.trim().to_ascii_lowercase().as_str(),
                        "1" | "true" | "yes"
                    )
                })
                .unwrap_or(false);
            !cfg!(all(windows, feature = "desktop")) || env_headless
        }
    };

    if lan {
        if !headless {
            return Err("--lan requires --headless.".into());
        }
        let required = |key| {
            env::var_os(key)
                .filter(|v| !v.is_empty())
                .map(PathBuf::from)
                .ok_or_else(|| format!("Set {key} to a PEM file for --lan."))
        };
        config.lan = Some(LanIdentity {
            certificate: required("NEXTREADER_LAN_CERT")?,
            private_key: required("NEXTREADER_LAN_KEY")?,
            client_ca: required("NEXTREADER_LAN_CLIENT_CA")?,
        });
    }

    if let Some(root) = config.web_root.as_deref() {
        validate_web_root(root)?;
    }

    if headless {
        if cfg!(all(target_os = "windows", feature = "desktop")) && !no_webview {
            return run_desktop(config.clone(), DesktopOptions::headless(config.data_dir));
        }
        return serve(config);
    }
    run_desktop(config.clone(), DesktopOptions::new(config.data_dir))
}

fn validate_web_root(root: &std::path::Path) -> Result<(), String> {
    if root.as_os_str().to_string_lossy().trim().is_empty() {
        return Err("--web-root needs a nonempty directory".into());
    }
    if !root.join("index.html").is_file() {
        return Err(format!(
            "--web-root {} does not contain index.html (run `flutter build web` in app/)",
            root.display()
        ));
    }
    Ok(())
}

fn serve(config: ServerConfig) -> Result<(), String> {
    let server = start(config.clone())?;
    println!("Omnira server listening on {}", server.base_url());
    println!("  data dir: {}", config.data_dir.display());
    match config.web_root.as_ref() {
        Some(root) => println!("  web root: {}", root.display()),
        None => println!(
            "  web root: not found (build the web UI with `flutter build web` in app/ or pass --web-root)"
        ),
    }
    loop {
        thread::sleep(Duration::from_secs(3600));
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {error}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn web_root_rejects_empty_blank_and_missing_entries() {
        for blank in ["", " \t "] {
            assert_eq!(
                validate_web_root(Path::new(blank)).expect_err("blank directory"),
                "--web-root needs a nonempty directory"
            );
        }
        let home = tempfile::tempdir().expect("private folder");
        assert!(validate_web_root(&home.path().join("missing")).is_err());
        assert!(validate_web_root(home.path()).is_err());
        std::fs::write(home.path().join("index.html"), "fixture").expect("entry");
        validate_web_root(home.path()).expect("explicit root");
    }
}
