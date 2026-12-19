//! One short directory lease serializes catalog changes. Each opened package
//! has its own exclusive lock, so independent profiles can copy in parallel.
use crate::{
    CliError, CliResult, files,
    fixture::profile::{self, refused},
};
use nextreader_engine::data::{dev_fixture::snapshot::Info, ownership};
use std::{
    fs::{self, File, OpenOptions},
    io::ErrorKind,
    path::PathBuf,
};

const ENTRIES: usize = 64;

pub(super) struct Catalog {
    root: PathBuf,
    _lease: File,
}

impl Catalog {
    pub fn acquire(create: bool) -> CliResult<Option<Self>> {
        let root = profile::home(create)?.join(".snapshots-v1");
        let new = match root.symlink_metadata() {
            Ok(meta) if meta.is_dir() && !ownership::link(&meta) => false,
            Ok(_) => return Err(refused()),
            Err(error) if error.kind() == ErrorKind::NotFound && !create => return Ok(None),
            Err(error) if error.kind() == ErrorKind::NotFound => {
                profile::create_private(&root)?;
                true
            }
            Err(error) => return Err(error.into()),
        };
        let lease = profile::lock(&root, new)?;
        if lease.metadata()?.len() != 0 {
            return Err(refused());
        }
        Ok(Some(Self {
            root,
            _lease: lease,
        }))
    }

    pub fn existing() -> CliResult<Self> {
        Self::acquire(false)?.ok_or_else(|| CliError::new("not_found"))
    }

    fn path(&self, name: &str) -> CliResult<PathBuf> {
        profile::name(name)?;
        Ok(self.root.join(format!("{name}.nrs")))
    }

    fn entries(&self) -> CliResult<Vec<PathBuf>> {
        let mut paths = Vec::new();
        for entry in self.root.read_dir()? {
            let path = entry?.path();
            if path.file_name().and_then(|s| s.to_str()) == Some(profile::LEASE) {
                continue;
            }
            if paths.len() >= ENTRIES {
                return Err(CliError::new("limit"));
            }
            paths.push(path);
        }
        Ok(paths)
    }

    pub fn names(&self) -> CliResult<Vec<String>> {
        let mut names = Vec::new();
        for path in self.entries()? {
            if let Some(name) = path
                .file_name()
                .and_then(|v| v.to_str())
                .and_then(|v| v.strip_suffix(".nrs"))
            {
                profile::name(name).map_err(|_| refused())?;
                names.push(name.to_owned());
            }
        }
        names.sort_unstable();
        Ok(names)
    }

    pub fn available(&self, name: &str) -> CliResult<()> {
        match self.path(name)?.symlink_metadata() {
            Ok(_) => return Err(CliError::new("conflict")),
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        if self.entries()?.len() >= ENTRIES {
            return Err(CliError::new("limit"));
        }
        Ok(())
    }

    pub fn open(&self, name: &str) -> CliResult<File> {
        let file = ownership::open_single(&self.path(name)?, OpenOptions::new().read(true))?;
        file.try_lock().map_err(|_| CliError::new("busy"))?;
        if !file.metadata()?.permissions().readonly() {
            return Err(refused());
        }
        Ok(file)
    }

    pub fn publish(
        &self,
        name: &str,
        write: impl FnOnce(&mut File) -> CliResult<Info>,
    ) -> CliResult<Info> {
        self.available(name)?;
        let mut prepared = None;
        files::publish(&self.path(name)?, |output| {
            let info = write(output)?;
            prepared = Some((output.try_clone()?, info));
            Ok(())
        })?;
        // Keep the original descriptor through atomic publication. Applying
        // read-only after rename also handles Windows temporary attributes.
        let (file, info) = prepared.ok_or_else(|| CliError::new("contract"))?;
        let mut permissions = file.metadata()?.permissions();
        permissions.set_readonly(true);
        file.set_permissions(permissions)?;
        file.sync_all()?;
        Ok(info)
    }

    pub fn remove(&self, name: &str, _locked: &File) -> CliResult<()> {
        let path = self.path(name)?;
        #[cfg(windows)]
        {
            // Clear only the DOS read-only attribute on this checked package.
            // Unix unlink needs no permission changes.
            let sealed = _locked.metadata()?.permissions();
            let mut writable = sealed.clone();
            #[expect(
                clippy::permissions_set_readonly_false,
                reason = "Windows requires clearing the DOS attribute for deletion. Unix unlinks directly."
            )]
            writable.set_readonly(false);
            fs::set_permissions(&path, writable)?;
            if let Err(error) = fs::remove_file(&path) {
                let _ = fs::set_permissions(&path, sealed);
                return Err(error.into());
            }
        }
        #[cfg(not(windows))]
        fs::remove_file(path)?;
        Ok(())
    }
}
