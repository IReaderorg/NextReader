//! An exclusive lease survives publication of a new, opaque worker identity.
//! Stop never trusts a process ID or accepts a host from disk.
use super::{MAX_TTL, Preset, VERSION};
use crate::{CliError, CliResult, files, fixture::profile};
use nextreader_engine::data::ownership;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs::{self, File},
    io::{self, ErrorKind, Read, Write},
    net::{Ipv4Addr, SocketAddr, TcpStream},
    path::PathBuf,
    time::{Duration, Instant},
};

const LIMIT: u64 = 1024;
const CONTROL_TIMEOUT: Duration = Duration::from_millis(500);

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Launch {
    version: u8,
    pub preset: Preset,
    pub ttl_seconds: u32,
    proof: [u8; 16],
    key: [u8; 32],
}

impl Launch {
    pub fn new(preset: Preset, ttl_seconds: u32) -> CliResult<Self> {
        let mut launch = Self {
            version: VERSION,
            preset,
            ttl_seconds,
            proof: [0; 16],
            key: [0; 32],
        };
        getrandom::fill(&mut launch.proof).map_err(|_| CliError::new("unavailable"))?;
        getrandom::fill(&mut launch.key).map_err(|_| CliError::new("unavailable"))?;
        Ok(launch)
    }

    fn valid(&self) -> bool {
        self.version == VERSION
            && (1..=MAX_TTL).contains(&self.ttl_seconds)
            && self.proof != [0; 16]
            && self.key != [0; 32]
    }

    pub fn receive(reader: impl Read) -> CliResult<Self> {
        let mut bytes = Vec::new();
        reader.take(LIMIT + 1).read_to_end(&mut bytes)?;
        let launch: Self = serde_json::from_slice(&bytes).map_err(|_| profile::refused())?;
        if bytes.len() as u64 > LIMIT || !launch.valid() {
            return Err(profile::refused());
        }
        Ok(launch)
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Record {
    pub launch: Launch,
    pub port: u16,
    pub control_port: u16,
}

pub(super) struct Directory(PathBuf);

impl Directory {
    pub fn open(scope: &str, create: bool) -> CliResult<Option<Self>> {
        let folder = profile::home(create)?.join(format!(".services-{scope}"));
        let marker = folder.join(".owner");
        let owner = format!("nextreader-dev-services-v{VERSION}:{scope}");
        if create {
            match profile::create_private(&folder) {
                Ok(()) => {
                    let _lease = profile::lock(&folder, true)?;
                    files::save(&marker, owner.as_bytes())?;
                }
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error.into()),
            }
        }
        let info = match folder.symlink_metadata() {
            Ok(meta) if meta.is_dir() && !ownership::link(&meta) => meta,
            Err(error) if !create && error.kind() == ErrorKind::NotFound => return Ok(None),
            _ => return Err(profile::refused()),
        };
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if info.permissions().mode() & 0o077 != 0 {
                return Err(profile::refused());
            }
        }
        #[cfg(not(unix))]
        let _ = info;
        if files::read(&marker, 128).map_err(|_| profile::refused())? != owner.as_bytes() {
            return Err(profile::refused());
        }
        Ok(Some(Self(folder)))
    }

    pub fn check_available(&self) -> CliResult<()> {
        let _lease = self.lock()?;
        self.read()?;
        Ok(())
    }

    pub fn lock(&self) -> CliResult<File> {
        profile::lock(&self.0, false)
    }

    pub fn active(&self) -> CliResult<Option<Record>> {
        match self.lock() {
            Ok(_) => Ok(None), // Never dial an expired port from an abandoned record.
            Err(error) if error.code == "busy" => self.read(),
            Err(error) => Err(error),
        }
    }

    // After a Stop acknowledgement, publication drops before the lease.
    // While busy, a missing or delete-pending marker proves nothing. Only
    // a valid replacement can end the wait early. Recheck under the free lease.
    pub fn stop_complete(&self, launch: Launch) -> CliResult<bool> {
        match self.check_available() {
            Ok(()) => Ok(true),
            Err(error) if error.code == "busy" => {
                Ok(matches!(self.read(), Ok(Some(next)) if next.launch != launch))
            }
            Err(error) => Err(error),
        }
    }

    fn path(&self) -> PathBuf {
        self.0.join("active.json")
    }

    pub fn read(&self) -> CliResult<Option<Record>> {
        let bytes = match files::read(&self.path(), LIMIT) {
            Ok(bytes) => bytes,
            Err(error) if error.code == "not_found" => return Ok(None),
            Err(_) => return Err(profile::refused()),
        };
        let record: Record = serde_json::from_slice(&bytes).map_err(|_| profile::refused())?;
        if !record.launch.valid()
            || record.port == 0
            || record.control_port == 0
            || record.port == record.control_port
        {
            return Err(profile::refused());
        }
        Ok(Some(record))
    }

    pub fn publish(&self, record: Record, _lease: &File) -> CliResult<Publication<'_>> {
        let bytes = serde_json::to_vec(&record)?;
        if self.read()?.is_some() {
            // The previous worker crashed. Only replace a valid service record
            // while holding the same permanent lease.
            files::replace_owned(&self.path(), &bytes)?;
        } else {
            files::save(&self.path(), &bytes)?;
        }
        Ok(Publication {
            directory: self,
            record,
        })
    }
}

pub(super) struct Publication<'a> {
    directory: &'a Directory,
    record: Record,
}

impl Drop for Publication<'_> {
    fn drop(&mut self) {
        if let Ok(Some(current)) = self.directory.read()
            && current == self.record
        {
            let _ = fs::remove_file(self.directory.path());
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub(super) enum Operation {
    Activate = 1,
    Status = 2,
    Stop = 3,
}

impl Record {
    pub fn report(&self) -> Value {
        json!({
            "apiVersion":VERSION,"running":true,"host":Ipv4Addr::LOCALHOST.to_string(),
            "port":self.port,"preset":self.launch.preset,"ttlSeconds":self.launch.ttl_seconds
        })
    }

    pub fn send(&self, operation: Operation) -> CliResult<()> {
        let address = SocketAddr::from((Ipv4Addr::LOCALHOST, self.control_port));
        let result = || -> io::Result<bool> {
            let mut stream = TcpStream::connect_timeout(&address, CONTROL_TIMEOUT)?;
            let deadline = Instant::now() + CONTROL_TIMEOUT;
            stream.set_write_timeout(Some(CONTROL_TIMEOUT))?;
            // Check the instance first. An unrelated listener reusing a stale
            // port must never receive the capability.
            if read_until::<16>(&mut stream, deadline)? != self.launch.proof {
                return Ok(false);
            }
            let mut frame = [operation as u8; 33];
            frame[1..].copy_from_slice(&self.launch.key);
            stream.write_all(&frame)?;
            Ok(read_until::<1>(&mut stream, deadline)? == [operation as u8])
        };
        if !result().map_err(|_| CliError::new("unavailable"))? {
            return Err(profile::refused());
        }
        Ok(())
    }

    pub fn accept(&self, mut stream: TcpStream, active: bool) -> io::Result<Option<Operation>> {
        let deadline = Instant::now() + CONTROL_TIMEOUT;
        stream.set_write_timeout(Some(CONTROL_TIMEOUT))?;
        stream.write_all(&self.launch.proof)?;
        let frame = read_until::<33>(&mut stream, deadline)?;
        if frame[1..] != self.launch.key {
            return Ok(None);
        }
        let operation = match (frame[0], active) {
            (1, false) => Operation::Activate,
            (2, true) => Operation::Status,
            (3, true) => Operation::Stop,
            _ => return Ok(None),
        };
        stream.write_all(&[operation as u8])?;
        Ok(Some(operation))
    }
}

fn read_until<const N: usize>(stream: &mut TcpStream, deadline: Instant) -> io::Result<[u8; N]> {
    let mut buffer = [0; N];
    let mut read = 0;
    while read < N {
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .ok_or(ErrorKind::TimedOut)?;
        stream.set_read_timeout(Some(remaining))?;
        let count = stream.read(&mut buffer[read..])?;
        if count == 0 {
            return Err(ErrorKind::UnexpectedEof.into());
        }
        read += count;
    }
    Ok(buffer)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn acknowledged_stop_waits_for_lease_or_valid_replacement() {
        let home = tempfile::tempdir().expect("home");
        let directory = Directory(home.path().to_path_buf());
        let lease = profile::lock(&directory.0, true).expect("lease");
        let launch = Launch::new(Preset::Success, 15).expect("launch");
        let record = Record {
            launch,
            port: 1234,
            control_port: 1235,
        };
        let publication = directory.publish(record, &lease).expect("publish");
        assert!(!directory.stop_complete(launch).expect("running"));
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            let _guard = fs::OpenOptions::new()
                .read(true)
                .share_mode(0)
                .open(directory.path())
                .expect("block marker reads");
            assert!(!directory.stop_complete(launch).expect("unreadable marker"));
        }
        drop(publication);
        assert!(directory.read().expect("unpublished").is_none());
        assert!(!directory.stop_complete(launch).expect("still leased"));
        drop(lease);
        assert!(directory.stop_complete(launch).expect("released"));

        let lease = directory.lock().expect("reacquire");
        let next = Record {
            launch: Launch::new(Preset::Failure, 15).expect("replacement"),
            ..record
        };
        let replacement = directory
            .publish(next, &lease)
            .expect("publish replacement");
        assert!(directory.stop_complete(launch).expect("replaced"));
        drop(replacement);
        drop(lease);
        fs::write(directory.path(), b"invalid").expect("foreign marker");
        assert_eq!(
            directory.stop_complete(launch).expect_err("foreign").code,
            "permission"
        );
    }
}
