//! Loopback discovery is scoped to an explicitly selected storage directory.
//! The registration identifies a running instance. It grants no permissions.
use nextreader_engine::data::{library_access, ownership};
use serde::{Deserialize, Serialize};
use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Write},
    net::SocketAddr,
    path::Path,
    sync::Arc,
};

const LEASE: &str = ".nextreader-server.lock";
const RECORD: &str = ".nextreader-server.v1.json";
const UNAVAILABLE: &str = "server.unavailable";
const BUSY: &str = "profile.busy";

#[derive(Serialize, Deserialize, PartialEq, Eq, Clone)]
#[serde(deny_unknown_fields)]
pub struct Endpoint {
    pub address: SocketAddr,
    pub instance: String,
}

pub(crate) struct Registration {
    _profile: Arc<File>,
    _lease: File,
    pub(crate) endpoint: Option<Endpoint>,
}

fn lease(root: &Path, create: bool) -> io::Result<File> {
    ownership::open_single(
        &root.join(LEASE),
        OpenOptions::new().read(true).write(true).create(create),
    )
}

impl Registration {
    pub(crate) fn new(root: &Path, address: SocketAddr, secure: bool) -> Result<Self, String> {
        let profile = library_access::server_lease(root)?;
        let lease = lease(root, true).map_err(|_| UNAVAILABLE)?;
        lease.try_lock().map_err(|_| BUSY)?;
        // Do not publish a LAN address. Keep discovery independent of
        // registry data, preferences, browser sessions and credentials.
        let endpoint = if secure || !address.ip().is_loopback() {
            None
        } else {
            let mut bytes = [0u8; 16];
            getrandom::fill(&mut bytes).map_err(|_| UNAVAILABLE)?;
            let random = u128::from_le_bytes(bytes);
            let endpoint = Endpoint {
                address,
                instance: format!("{random:032x}"),
            };
            Some(endpoint)
        };
        let mut file = tempfile::NamedTempFile::new_in(root).map_err(|_| UNAVAILABLE)?;
        file.write_all(&serde_json::to_vec(&endpoint).map_err(|_| UNAVAILABLE)?)
            .map_err(|_| UNAVAILABLE)?;
        file.as_file().sync_all().map_err(|_| UNAVAILABLE)?;
        let record = root.join(RECORD);
        match record.symlink_metadata() {
            Ok(_) => {
                // A stale local or LAN registration can be replaced while
                // holding the lease. Preserve unrelated or damaged files.
                read_record(&record)?;
                file.persist(&record).map_err(|_| UNAVAILABLE)?;
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                file.persist_noclobber(&record).map_err(|_| UNAVAILABLE)?;
            }
            Err(_) => return Err(UNAVAILABLE.into()),
        }
        Ok(Self {
            _profile: profile,
            _lease: lease,
            endpoint,
        })
    }
}

/// A stale record from a crashed process is ignored. Refuse an inconsistent
/// active record rather than trying another port or a different library.
pub fn discover(root: &Path) -> Result<Option<Endpoint>, String> {
    let guard = match lease(root, false) {
        Ok(file) => file,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(UNAVAILABLE.into()),
    };
    match guard.try_lock() {
        Ok(()) => return Ok(None),
        Err(std::fs::TryLockError::WouldBlock) => (),
        Err(_) => return Err(UNAVAILABLE.into()),
    }
    read_record(&root.join(RECORD))?
        .map(Some)
        .ok_or_else(|| UNAVAILABLE.to_owned())
}

// A LAN-only instance writes null. It blocks local ownership but must
// never be returned as a CLI endpoint.
fn read_record(path: &Path) -> Result<Option<Endpoint>, String> {
    let file =
        ownership::open_single(path, OpenOptions::new().read(true)).map_err(|_| UNAVAILABLE)?;
    let mut bytes = Vec::new();
    file.take(1025)
        .read_to_end(&mut bytes)
        .map_err(|_| UNAVAILABLE)?;
    if bytes.len() > 1024 {
        return Err(UNAVAILABLE.into());
    }
    let Some(endpoint) =
        serde_json::from_slice::<Option<Endpoint>>(&bytes).map_err(|_| UNAVAILABLE)?
    else {
        return Ok(None);
    };
    if !endpoint.address.ip().is_loopback()
        || endpoint.address.port() == 0
        || endpoint.instance.len() != 32
        || !endpoint.instance.bytes().all(|c| c.is_ascii_hexdigit())
    {
        return Err(UNAVAILABLE.into());
    }
    Ok(Some(endpoint))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn leave_unrecognized_and_oversized_registration_data_untouched() {
        let dir = tempfile::tempdir().expect("profile");
        let root = dir.path();
        let address = "127.0.0.1:5366".parse().expect("addr");
        for bytes in [b"private-data".to_vec(), b"{}".to_vec(), vec![b' '; 2048]] {
            std::fs::write(root.join(RECORD), &bytes).expect("data");
            assert!(Registration::new(root, address, false).is_err());
            assert_eq!(std::fs::read(root.join(RECORD)).expect("preserved"), bytes);
        }
    }

    #[test]
    fn active_records_never_redirect_to_unregistered_endpoints() {
        let dir = tempfile::tempdir().expect("profile");
        let root = dir.path();
        let address = "127.0.0.1:5366".parse().expect("addr");
        let _active = Registration::new(root, address, false).expect("register");
        for (addr, id) in [
            ("192.0.2.1:42", "0".repeat(32)),
            ("127.0.0.1:0", "0".repeat(32)),
            ("127.0.0.1:55", "x".into()),
        ] {
            let record = serde_json::json!({"address":addr,"instance":id});
            std::fs::write(root.join(RECORD), record.to_string()).expect("tamper");
            assert!(discover(root).is_err());
        }
    }

    #[test]
    fn only_a_live_local_registration_is_discovered() {
        let dir = tempfile::tempdir().expect("profile");
        let root = dir.path();
        let address = "127.0.0.1:5366".parse().expect("addr");
        assert!(discover(root).expect("empty").is_none());
        let registration = Registration::new(root, address, false).expect("register");
        assert!(matches!(Registration::new(root,address,false),Err(e) if e==BUSY));
        assert!(discover(root).expect("active") == registration.endpoint);
        drop(registration);
        assert!(discover(root).expect("stale").is_none());
        let _lan = Registration::new(root, address, true).expect("lan");
        assert!(discover(root).is_err());
    }
}
