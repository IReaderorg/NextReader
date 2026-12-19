//! Configuration is separate from application preferences, credentials and database.
use crate::{CliError, CliResult, Context, files};
use clap::Subcommand;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::path::Path;

#[derive(Subcommand)]
pub(crate) enum ConfigCommand {
    /// List this terminal client's non-sensitive settings.
    List,
    /// Read locale, page-size or timeout.
    Get { key: String },
    /// Set locale (en or es), page-size (1..128) or timeout (e.g. 30s).
    Set { key: String, value: String },
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub(crate) struct Config {
    version: u8,
    pub(crate) locale: String,
    pub(crate) page_size: u32,
    pub(crate) timeout_ms: u64,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            version: 1,
            locale: "en".into(),
            page_size: 64,
            timeout_ms: 300_000,
        }
    }
}

const NAME: &str = "nextreader-cli.v1.json";

impl Config {
    pub(crate) fn load(root: &Path) -> CliResult<Self> {
        let path = root.join(NAME);
        let bytes = match files::read(&path, 4096) {
            Ok(bytes) => bytes,
            Err(e) if e.code == "not_found" => return Ok(Self::default()),
            Err(e) => return Err(e),
        };
        let config: Self = serde_json::from_slice(&bytes).map_err(|_| CliError::new("damaged"))?;
        if config.version != 1 {
            return Err(CliError::new("incompatible"));
        }
        if !matches!(config.locale.as_str(), "en" | "es")
            || !(1..=128).contains(&config.page_size)
            || !(1..=86_400_000).contains(&config.timeout_ms)
        {
            return Err(CliError::new("damaged"));
        }
        Ok(config)
    }
    fn entries(&self) -> Value {
        json!({"locale":self.locale,"page-size":self.page_size,"timeout":format!("{}ms",self.timeout_ms)})
    }
    fn get(&self, key: &str) -> CliResult<Value> {
        self.entries()
            .get(key)
            .cloned()
            .ok_or_else(|| CliError::new("invalid_input"))
    }
    fn set(&mut self, key: &str, value: String) -> CliResult<()> {
        match key {
            "locale" if matches!(value.as_str(), "en" | "es") => self.locale = value,
            "page-size" => {
                self.page_size = value
                    .parse()
                    .ok()
                    .filter(|n| (1..=128).contains(n))
                    .ok_or_else(|| CliError::new("invalid_input"))?
            }
            "timeout" => {
                self.timeout_ms =
                    crate::args::timeout(&value).map_err(|_| CliError::new("invalid_input"))?
            }
            _ => return Err(CliError::new("invalid_input")),
        }
        Ok(())
    }
}

pub(crate) fn run(ctx: &Context, command: ConfigCommand) -> CliResult<Value> {
    let mut config = Config::load(ctx.root())?;
    match command {
        ConfigCommand::List => Ok(config.entries()),
        ConfigCommand::Get { key } => Ok(json!({"value":config.get(&key)?,"key":key})),
        ConfigCommand::Set { key, value } => {
            config.set(&key, value.clone())?;
            if !ctx.dry_run {
                let _guard = ctx.metadata_guard()?;
                config = Config::load(ctx.root())?;
                config.set(&key, value)?;
                ctx.check()?;
                files::replace_owned(&ctx.root().join(NAME), &serde_json::to_vec_pretty(&config)?)?;
            }
            Ok(json!({"value":config.get(&key)?,"key":key,"dryRun":ctx.dry_run}))
        }
    }
}
