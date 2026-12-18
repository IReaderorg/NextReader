use nextreader_server::{ServerConfig, default_data_dir, default_web_root, start};
use std::env;
use std::path::PathBuf;
use std::process::ExitCode;
use std::thread;
use std::time::Duration;

fn usage() {
    eprintln!(
        "Usage: nextreader-server [--bind 127.0.0.1:8787] [--data-dir <dir>] [--web-root <dir>]\n\
         \n\
         Environment: NEXTREADER_BIND, NEXTREADER_DATA_DIR, NEXTREADER_WEB_ROOT\n\
         Default data dir: {}",
        default_data_dir().display()
    );
}

fn run() -> Result<(), String> {
    let mut config = ServerConfig::new(default_data_dir());
    config.bind = env::var("NEXTREADER_BIND").unwrap_or(config.bind);
    config.web_root = default_web_root();

    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--bind" => {
                config.bind = args.next().ok_or("--bind needs a value")?;
            }
            "--data-dir" => {
                config.data_dir = PathBuf::from(args.next().ok_or("--data-dir needs a value")?);
            }
            "--web-root" => {
                config.web_root = Some(PathBuf::from(
                    args.next().ok_or("--web-root needs a value")?,
                ));
            }
            "-h" | "--help" => {
                usage();
                return Ok(());
            }
            other => return Err(format!("unknown argument '{other}'")),
        }
    }

    if let Some(root) = config.web_root.as_ref()
        && !root.join("index.html").is_file()
    {
        return Err(format!(
            "--web-root {} does not contain index.html (run `flutter build web` in app/)",
            root.display()
        ));
    }

    let server = start(config.clone())?;
    println!("NextReader server listening on {}", server.base_url());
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
