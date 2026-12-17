//! No user-selected executable, shared profile, or shared writable plugin directory.
use std::{
    ffi::{OsStr, c_void},
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    os::windows::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
    },
    path::{Path, PathBuf},
    ptr::null_mut,
};
use windows_sys::{
    Win32::{
        Foundation::LocalFree,
        Security::{
            Authorization::{
                ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
                SDDL_REVISION_1,
            },
            EqualSid, FreeSid,
            Isolation::{
                CreateAppContainerProfile, DeleteAppContainerProfile,
                DeriveAppContainerSidFromAppContainerName,
            },
            PSID, SECURITY_ATTRIBUTES,
        },
        Storage::FileSystem::{
            CreateDirectoryW, FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_OPEN_REPARSE_POINT,
            FILE_SHARE_READ, GetDriveTypeW,
        },
        System::{
            Com::{CoCreateGuid, CoTaskMemFree},
            WindowsProgramming::DRIVE_FIXED,
        },
        UI::Shell::{FOLDERID_LocalAppData, SHGetKnownFolderPath},
    },
    core::GUID,
};

const EXE: &str = "worker.exe";
const LEASE: &str = "nextreader.lease";
const MARKER: &[u8] = b"NextReader isolated worker v1";

pub fn wide(text: impl AsRef<OsStr>) -> Vec<u16> {
    text.as_ref().encode_wide().chain([0]).collect()
}

fn denied() -> io::Error {
    io::ErrorKind::PermissionDenied.into()
}

fn safe_path(path: &Path) -> bool {
    let Some(value) = path.to_str() else {
        return false;
    };
    let bytes = value.as_bytes();
    if bytes.len() < 4
        || bytes.len() > 224
        || !bytes[0].is_ascii_alphabetic()
        || &bytes[1..3] != b":\\"
    {
        return false;
    }
    value[3..].trim_end_matches('\\').split('\\').all(|part| {
        let stem = part.split('.').next().unwrap_or("").trim().to_uppercase();
        let numbered = stem
            .strip_prefix("COM")
            .or_else(|| stem.strip_prefix("LPT"));
        !part.is_empty()
            && !part.ends_with(['.', ' '])
            && !part.contains(['/', ':', '*', '?', '"', '<', '>', '|'])
            && !part.chars().any(char::is_control)
            && !matches!(
                stem.as_str(),
                "CON" | "NUL" | "AUX" | "PRN" | "CONIN$" | "CONOUT$"
            )
            && !numbered.is_some_and(|n| n.chars().count() == 1 && "0123456789¹²³".contains(n))
    })
}

fn checked_folder(path: &Path) -> bool {
    path.symlink_metadata()
        .is_ok_and(|m| m.is_dir() && m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0)
}

pub fn local_app_data() -> io::Result<String> {
    let mut text = null_mut();
    // SAFETY: the Windows known-folder identifier and the output pointer are valid.
    let status = unsafe { SHGetKnownFolderPath(&FOLDERID_LocalAppData, 0, null_mut(), &mut text) };
    if status < 0 || text.is_null() {
        return Err(denied());
    }
    let mut length = 0;
    // SAFETY: the shell allocated a NUL-terminated string with CoTaskMemAlloc.
    let result = unsafe {
        while *text.add(length) != 0 {
            length += 1;
        }
        let value = String::from_utf16(std::slice::from_raw_parts(text, length));
        CoTaskMemFree(text.cast());
        value.map_err(|_| denied())?
    };
    if !safe_path(Path::new(&result)) {
        return Err(denied());
    }
    Ok(result)
}

fn staging_root() -> io::Result<PathBuf> {
    let base = PathBuf::from(local_app_data()?).join("NextReader.SourceWorkers");
    if !safe_path(&base) {
        return Err(denied());
    }
    let drive = wide(&base.to_str().ok_or_else(denied)?[..3]);
    // SAFETY: drive is a NUL-terminated drive root.
    if unsafe { GetDriveTypeW(drive.as_ptr()) } != DRIVE_FIXED
        || !base.ancestors().skip(1).all(checked_folder)
    {
        return Err(denied());
    }
    match fs::create_dir(&base) {
        Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
        _ => (),
    }
    if !checked_folder(&base) {
        return Err(denied());
    }
    Ok(base)
}

pub(crate) struct Local(pub(crate) *mut c_void);
impl Drop for Local {
    fn drop(&mut self) {
        // SAFETY: owns a unique buffer from the Win32 conversion functions.
        unsafe {
            LocalFree(self.0);
        }
    }
}

struct Sid(PSID);
impl Drop for Sid {
    fn drop(&mut self) {
        // SAFETY: DeriveAppContainerSidFromAppContainerName returned this SID.
        unsafe {
            FreeSid(self.0);
        }
    }
}

impl Sid {
    fn derive(id: &str) -> io::Result<Self> {
        let name = profile_name(id);
        let mut sid = null_mut();
        // SAFETY: name is NUL-terminated and sid is a valid out pointer.
        let status = unsafe { DeriveAppContainerSidFromAppContainerName(name.as_ptr(), &mut sid) };
        if status < 0 || sid.is_null() {
            return Err(denied());
        }
        Ok(Self(sid))
    }

    fn text(&self) -> io::Result<String> {
        let mut text = null_mut();
        // SAFETY: self owns the valid SID and text receives a LocalFree string.
        if unsafe { ConvertSidToStringSidW(self.0, &mut text) } == 0 {
            return Err(io::Error::last_os_error());
        }
        let _text = Local(text.cast());
        let mut length = 0;
        // SAFETY: successful ConvertSidToStringSidW returns a NUL-terminated string.
        let sid = unsafe {
            while *text.add(length) != 0 {
                length += 1;
            }
            String::from_utf16(std::slice::from_raw_parts(text, length)).map_err(|_| denied())?
        };
        Ok(sid)
    }

    fn create_directory(&self, path: &Path) -> io::Result<()> {
        let sid = self.text()?;
        // Protected DACL. The ephemeral AppContainer can read and execute only.
        let acl = wide(format!(
            "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;OW)(A;OICI;GRGX;;;{sid})"
        ));
        let mut descriptor = null_mut();
        // SAFETY: ACL text is terminated and the output descriptor is owned on success.
        if unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                acl.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                null_mut(),
            )
        } == 0
        {
            return Err(io::Error::last_os_error());
        }
        let _guard = Local(descriptor);
        let security = SECURITY_ATTRIBUTES {
            nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: descriptor,
            bInheritHandle: 0,
        };
        let directory = wide(path);
        // SAFETY: path and descriptor remain valid until CreateDirectoryW returns.
        if unsafe { CreateDirectoryW(directory.as_ptr(), &security) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }
}

fn nonce() -> io::Result<String> {
    let mut id = GUID::default();
    // SAFETY: id is a properly aligned output GUID.
    if unsafe { CoCreateGuid(&mut id) } < 0 {
        return Err(denied());
    }
    Ok(format!(
        "{:08x}{:04x}{:04x}{:016x}",
        id.data1,
        id.data2,
        id.data3,
        u64::from_be_bytes(id.data4)
    ))
}

fn profile_name(id: &str) -> Vec<u16> {
    wide(format!("NextReader.Worker.{id}"))
}

fn delete_profile(id: &str) -> bool {
    let name = profile_name(id);
    // SAFETY: a NUL-terminated generated profile name, confined to our own namespace.
    unsafe { DeleteAppContainerProfile(name.as_ptr()) >= 0 }
}

pub struct Stage {
    profile: Option<String>,
    pub directory: PathBuf,
    sid: Sid,
    lease: Option<File>,
    pinned: Option<File>,
}

impl Stage {
    pub fn create(worker: &[u8]) -> io::Result<Self> {
        let root = staging_root()?;
        reclaim(&root, worker);
        let id = nonce()?;
        let sid = Sid::derive(&id)?;
        let directory = root.join(&id);
        if !safe_path(&directory) {
            return Err(denied());
        }
        sid.create_directory(&directory)?;
        let mut stage = Self {
            profile: None,
            directory,
            sid,
            lease: None,
            pinned: None,
        };
        let mut lease = OpenOptions::new()
            .create_new(true)
            .write(true)
            .share_mode(0)
            .open(stage.directory.join(LEASE))?;
        lease.write_all(MARKER)?;
        stage.lease = Some(lease);
        let path = stage.executable();
        let mut output = OpenOptions::new()
            .create_new(true)
            .write(true)
            .share_mode(0)
            .open(&path)?;
        output.write_all(worker)?;
        drop(output);
        let mut pinned = open_regular(&path, FILE_SHARE_READ)?;
        if !identical(&mut pinned, worker)? {
            return Err(denied());
        }
        stage.pinned = Some(pinned);
        let name = profile_name(&id);
        let description = wide("NextReader temporary isolated source");
        let mut created = null_mut();
        // SAFETY: strings are terminated, no capabilities are requested, output is live.
        let status = unsafe {
            CreateAppContainerProfile(
                name.as_ptr(),
                description.as_ptr(),
                description.as_ptr(),
                std::ptr::null(),
                0,
                &mut created,
            )
        };
        if status < 0 {
            return Err(io::Error::other(format!(
                "profile creation failed: {status:#x}"
            )));
        }
        stage.profile = Some(id);
        let returned = Sid(created);
        // SAFETY: the returned profile must have exactly the previously derived SID.
        if returned.0.is_null() || unsafe { EqualSid(stage.sid(), returned.0) } == 0 {
            return Err(denied());
        }
        Ok(stage)
    }

    pub fn sid_text(&self) -> io::Result<String> {
        self.sid.text()
    }

    pub fn sid(&self) -> PSID {
        self.sid.0
    }

    pub fn executable(&self) -> PathBuf {
        self.directory.join(EXE)
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        drop(self.pinned.take());
        drop(self.lease.take());
        if self.profile.as_ref().is_none_or(|id| delete_profile(id)) {
            remove_stage(&self.directory);
        }
    }
}

fn open_regular(path: &Path, sharing: u32) -> io::Result<File> {
    let file = OpenOptions::new()
        .read(true)
        .share_mode(sharing)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
        return Err(denied());
    }
    Ok(file)
}

fn identical(file: &mut File, expected: &[u8]) -> io::Result<bool> {
    if file.metadata()?.len() != expected.len() as u64 {
        return Ok(false);
    }
    let mut buffer = [0u8; 8192];
    for chunk in expected.chunks(buffer.len()) {
        file.read_exact(&mut buffer[..chunk.len()])?;
        if &buffer[..chunk.len()] != chunk {
            return Ok(false);
        }
    }
    Ok(true)
}

fn remove_stage(directory: &Path) {
    // Never recurse. Unknown files belong to the user.
    if !checked_folder(directory) {
        return;
    }
    let _ = fs::remove_file(directory.join(EXE));
    let _ = fs::remove_file(directory.join(LEASE));
    let _ = fs::remove_dir(directory);
}

/// Abrupt supervisor exit closes the job and lease. Only reclaim expired slots
/// with our exact lease marker and pinned binary. An unregistered profile is safe to delete.
fn reclaim(root: &Path, worker: &[u8]) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten().take(64) {
        let name = entry.file_name();
        let Some(id) = name.to_str() else { continue };
        let dir = entry.path();
        if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) || !checked_folder(&dir) {
            continue;
        }
        let Ok(mut lease) = open_regular(&dir.join(LEASE), 0) else {
            continue;
        };
        if identical(&mut lease, MARKER).unwrap_or(false)
            && open_regular(&dir.join(EXE), 0)
                .and_then(|mut f| identical(&mut f, worker))
                .unwrap_or(false)
        {
            drop(lease);
            if delete_profile(id) {
                remove_stage(&dir);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_only_local_non_device_paths_without_alternate_streams() {
        assert!(safe_path(Path::new(r"C:\Reader Work\stage")));
        for bad in [
            r"C:\stage:fork",
            r"C:\stage\worker.exe:payload",
            r"\\?\C:\stage",
            r"\\.\pipe\worker",
            r"\\host\share\stage",
            r"C:\one\..\two",
            r"D:worker",
            r"C:\NUL.txt",
            r"C:\stage. ",
            r"C:\AUX",
            r"C:\com1",
            r"C:\file*name",
            r"C:\nested\.\dir",
            r"C:\LPT2\dir",
        ] {
            assert!(!safe_path(Path::new(bad)), "{bad}");
        }
    }

    #[test]
    fn only_expired_owned_staging_files_are_reclaimed() {
        let _lock = crate::INTEGRATION_LOCK.lock().expect("test lock");
        let stage = Stage::create(crate::WORKER).expect("one stage");
        let root = stage.directory.clone();
        let parent = root.parent().expect("parent").to_owned();
        reclaim(&parent, crate::WORKER);
        assert!(
            stage.executable().exists(),
            "active lease must prevent reclamation"
        );
        drop(stage);
        assert!(!root.exists(), "normal cleanup");
        let mut stale = Stage::create(crate::WORKER).expect("another stage");
        let stale_path = stale.directory.clone();
        drop(stale.pinned.take());
        drop(stale.lease.take());
        reclaim(&parent, crate::WORKER);
        assert!(!stale_path.exists(), "orphaned pinned worker was reclaimed");
        drop(stale);
    }
}
