//! Windows-only launch boundary. The job and LPAC restrictions are set at creation.
//! If the operating system cannot enforce them, no plugin is evaluated.
use crate::staging::{Stage, wide};
use std::{
    fs::File,
    io,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    ptr::{null, null_mut},
};
use windows_sys::Win32::{
    Foundation::{HANDLE, HANDLE_FLAG_INHERIT, SetHandleInformation, WAIT_OBJECT_0},
    Security::{
        AccessCheck,
        Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
        DuplicateToken, EqualSid, GENERIC_MAPPING, GetTokenInformation, SECURITY_ATTRIBUTES,
        SECURITY_CAPABILITIES, SecurityImpersonation, TOKEN_APPCONTAINER_INFORMATION,
        TOKEN_DUPLICATE, TOKEN_INFORMATION_CLASS, TOKEN_QUERY, TokenAppContainerSid,
        TokenCapabilities, TokenIsAppContainer, TokenIsLessPrivilegedAppContainer,
    },
    System::{
        JobObjects::*,
        Pipes::CreatePipe,
        SystemInformation::GetWindowsDirectoryW,
        Threading::*,
        WindowsProgramming::{
            PROCESS_CREATION_ALL_APPLICATION_PACKAGES_OPT_OUT,
            PROCESS_CREATION_CHILD_PROCESS_RESTRICTED,
        },
    },
};

fn check(success: i32, context: &'static str) -> io::Result<()> {
    if success == 0 {
        let error = io::Error::last_os_error();
        return Err(io::Error::new(error.kind(), format!("{context}: {error}")));
    }
    Ok(())
}

fn denied(reason: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::PermissionDenied, reason)
}

fn pipe(child_reads: bool) -> io::Result<(OwnedHandle, File)> {
    let mut read = null_mut();
    let mut write = null_mut();
    let attrs = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        bInheritHandle: 1,
        ..Default::default()
    };

    check(
        // SAFETY: both output handles and security attributes are valid.
        unsafe { CreatePipe(&mut read, &mut write, &attrs, 0) },
        "create pipe",
    )?;
    let (child, parent) = if child_reads {
        (read, write)
    } else {
        (write, read)
    };
    // SAFETY: a successful CreatePipe transfers two distinct handles.
    let (child, parent) = unsafe {
        (
            OwnedHandle::from_raw_handle(child),
            File::from_raw_handle(parent),
        )
    };

    check(
        // SAFETY: parent is open and owned, and its child will receive only the opposite end.
        unsafe { SetHandleInformation(parent.as_raw_handle(), HANDLE_FLAG_INHERIT, 0) },
        "protect host pipe",
    )?;
    Ok((child, parent))
}

fn create_job() -> io::Result<OwnedHandle> {
    // SAFETY: unnamed job with no inheritable security descriptor.
    let raw = unsafe { CreateJobObjectW(null(), null()) };
    if raw.is_null() {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: CreateJobObjectW returned one owned handle.
    let job = unsafe { OwnedHandle::from_raw_handle(raw) };
    let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        | JOB_OBJECT_LIMIT_ACTIVE_PROCESS
        | JOB_OBJECT_LIMIT_PROCESS_MEMORY;
    limits.BasicLimitInformation.ActiveProcessLimit = 1;
    limits.ProcessMemoryLimit = 128 << 20;

    check(
        // SAFETY: class and size match the live limits structure.
        unsafe {
            SetInformationJobObject(
                raw,
                JobObjectExtendedLimitInformation,
                (&limits as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
                size_of_val(&limits) as u32,
            )
        },
        "job limits",
    )?;
    let ui = JOBOBJECT_BASIC_UI_RESTRICTIONS {
        UIRestrictionsClass: JOB_OBJECT_UILIMIT_DESKTOP
            | JOB_OBJECT_UILIMIT_DISPLAYSETTINGS
            | JOB_OBJECT_UILIMIT_EXITWINDOWS
            | JOB_OBJECT_UILIMIT_GLOBALATOMS
            | JOB_OBJECT_UILIMIT_HANDLES
            | JOB_OBJECT_UILIMIT_READCLIPBOARD
            | JOB_OBJECT_UILIMIT_SYSTEMPARAMETERS
            | JOB_OBJECT_UILIMIT_WRITECLIPBOARD,
    };

    check(
        // SAFETY: class and size match the UI restrictions structure.
        unsafe {
            SetInformationJobObject(
                raw,
                JobObjectBasicUIRestrictions,
                (&ui as *const JOBOBJECT_BASIC_UI_RESTRICTIONS).cast(),
                size_of_val(&ui) as u32,
            )
        },
        "job UI limits",
    )?;
    Ok(job)
}

struct Attributes(Vec<usize>);

impl Attributes {
    fn new(count: u32) -> io::Result<Self> {
        let mut bytes = 0;
        // SAFETY: null attribute list requests the required buffer size.
        unsafe {
            InitializeProcThreadAttributeList(null_mut(), count, 0, &mut bytes);
        }
        if bytes == 0 || bytes > 65536 {
            return Err(io::Error::last_os_error());
        }
        let mut data = vec![0usize; bytes.div_ceil(size_of::<usize>())];

        check(
            // SAFETY: data is stable, pointer-aligned and sized by the first call.
            unsafe {
                InitializeProcThreadAttributeList(data.as_mut_ptr().cast(), count, 0, &mut bytes)
            },
            "attribute list",
        )?;
        Ok(Self(data))
    }

    fn raw(&mut self) -> LPPROC_THREAD_ATTRIBUTE_LIST {
        self.0.as_mut_ptr().cast()
    }

    /// SAFETY: values must be the correct type for the key and outlive the attribute list.
    unsafe fn set<T>(&mut self, key: u32, value: &T) -> io::Result<()> {
        check(
            // SAFETY: list owns its storage. The caller upholds value type and lifetime.
            unsafe {
                UpdateProcThreadAttribute(
                    self.raw(),
                    0,
                    key as usize,
                    (value as *const T).cast(),
                    size_of::<T>(),
                    null_mut(),
                    null(),
                )
            },
            "worker attribute",
        )
    }
}

impl Drop for Attributes {
    fn drop(&mut self) {
        // SAFETY: only fully initialized lists are wrapped.
        unsafe {
            DeleteProcThreadAttributeList(self.raw());
        }
    }
}

fn environment() -> io::Result<Vec<u16>> {
    let mut root = [0u16; 512];
    // SAFETY: root is writable for exactly the supplied number of UTF-16 units.
    let len = unsafe { GetWindowsDirectoryW(root.as_mut_ptr(), root.len() as u32) } as usize;
    if len == 0 || len >= root.len() {
        return Err(denied("invalid Windows root"));
    }
    let mut block = wide(format!(
        "LOCALAPPDATA={}",
        crate::staging::local_app_data()?
    ));
    block.extend("SystemRoot=".encode_utf16());
    block.extend_from_slice(&root[..len]);
    block.extend([0, 0]);
    Ok(block)
}

/// Require actual denial of the ambient "ALL APPLICATION PACKAGES" grant.
/// Positive and negative controls use the same access mask and sandbox token.
fn can_read_grant(token: HANDLE, target: &str) -> io::Result<bool> {
    let acl = wide(format!("O:SYG:SYD:P(A;;0x1;;;WD)(A;;0x1;;;{target})"));
    let mut descriptor = null_mut();

    check(
        // SAFETY: generated NUL-terminated descriptor with a live output pointer.
        unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                acl.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                null_mut(),
            )
        },
        "create ACL check",
    )?;
    let _guard = crate::staging::Local(descriptor);
    let mapping = GENERIC_MAPPING {
        GenericRead: 1,
        GenericWrite: 2,
        GenericExecute: 4,
        GenericAll: 7,
    };
    let mut privileges = [0usize; 128];
    let mut size = size_of_val(&privileges) as u32;
    let (mut granted, mut allowed) = (0, 0);

    check(
        // SAFETY: all buffers are aligned, live and sized. Only an in-memory ACL is evaluated.
        unsafe {
            AccessCheck(
                descriptor,
                token,
                1,
                &mapping,
                privileges.as_mut_ptr().cast(),
                &mut size,
                &mut granted,
                &mut allowed,
            )
        },
        "ACL behavior check",
    )?;
    Ok(allowed != 0 && granted == 1)
}

fn verify_restricted_access(token: HANDLE, stage: &Stage) -> io::Result<()> {
    let mut duplicate = null_mut();

    check(
        // SAFETY: token has duplicate access and the result handle is owned on success.
        unsafe { DuplicateToken(token, SecurityImpersonation, &mut duplicate) },
        "copy token for ACL check",
    )?;
    // SAFETY: DuplicateToken returned our unique token. No thread impersonates the child.
    let duplicate = unsafe { OwnedHandle::from_raw_handle(duplicate) };
    if !can_read_grant(duplicate.as_raw_handle(), &stage.sid_text()?)? {
        return Err(denied("worker cannot access its own SID"));
    }
    if !can_read_grant(duplicate.as_raw_handle(), "S-1-15-2-2")? {
        return Err(denied("worker has no restricted application package grant"));
    }
    if can_read_grant(duplicate.as_raw_handle(), "S-1-15-2-1")? {
        return Err(denied("worker retained the ambient AppContainer grant"));
    }
    Ok(())
}

fn verify_token(process: HANDLE, stage: &Stage) -> io::Result<()> {
    let expected = stage.sid();
    let mut token = null_mut();

    check(
        // SAFETY: process is an owned suspended process. The query and access-check token stay private.
        unsafe { OpenProcessToken(process, TOKEN_QUERY | TOKEN_DUPLICATE, &mut token) },
        "open token",
    )?;
    // SAFETY: a successful OpenProcessToken returns an owned token.
    let token = unsafe { OwnedHandle::from_raw_handle(token) };
    let mut data = [0usize; 128];
    let mut query = |class: TOKEN_INFORMATION_CLASS| -> io::Result<u32> {
        let mut size = 0;
        // SAFETY: token is live. The result buffer is pointer-aligned and bounded.
        if unsafe {
            GetTokenInformation(
                token.as_raw_handle(),
                class,
                data.as_mut_ptr().cast(),
                if class == TokenIsLessPrivilegedAppContainer || class == TokenIsAppContainer {
                    4
                } else {
                    size_of_val(&data) as u32
                },
                &mut size,
            )
        } == 0
        {
            return Err(io::Error::last_os_error());
        }
        if size < 4 {
            return Err(denied("short token result"));
        }
        Ok(data[0] as u32)
    };
    // Class 46 is unavailable on some Windows builds (ERROR_INVALID_PARAMETER).
    // Always test the effective permissions, even if class 46 succeeds.
    match query(TokenIsLessPrivilegedAppContainer) {
        Ok(1) => (),
        Err(error) if error.raw_os_error() == Some(87) => (),
        _ => return Err(denied("missing LPAC restrictions")),
    }
    verify_restricted_access(token.as_raw_handle(), stage)?;
    // TokenCapabilities starts with TOKEN_GROUPS.GroupCount.
    if query(TokenIsAppContainer)? != 1 || query(TokenCapabilities)? != 0 {
        return Err(denied("worker isolation or capability mismatch"));
    }
    query(TokenAppContainerSid)?;
    // SAFETY: successful TokenAppContainerSid stores the returned structure in data.
    let actual =
        unsafe { (*data.as_ptr().cast::<TOKEN_APPCONTAINER_INFORMATION>()).TokenAppContainer };
    // SAFETY: the token buffer and the expected SID owned by Stage are both live.
    if actual.is_null() || unsafe { EqualSid(expected, actual) } == 0 {
        return Err(denied("worker SID mismatch"));
    }
    Ok(())
}

pub struct Child {
    job: Option<OwnedHandle>,
    process: OwnedHandle,
    pub input: Option<File>,
    pub output: Option<File>,
}

impl Child {
    #[cfg(debug_assertions)]
    pub fn diagnostic(&self) -> u32 {
        let mut code = 0;
        // SAFETY: we retain the process handle through this diagnostic query.
        unsafe {
            WaitForSingleObject(self.process.as_raw_handle(), 500);
            GetExitCodeProcess(self.process.as_raw_handle(), &mut code);
        }
        code
    }
    pub fn finished(&self) -> bool {
        // SAFETY: process stays owned during the zero-timeout probe.
        unsafe { WaitForSingleObject(self.process.as_raw_handle(), 0) == WAIT_OBJECT_0 }
    }
}

impl Drop for Child {
    fn drop(&mut self) {
        // The sole job handle is private. Closing it can only affect this one worker.
        drop(self.job.take());
        // SAFETY: the process handle is still valid. Wait before removing staged bytes.
        unsafe {
            WaitForSingleObject(self.process.as_raw_handle(), 1500);
        }
    }
}

pub fn launch(stage: &Stage) -> io::Result<Child> {
    let job = create_job()?;
    let (child_input, input) = pipe(true)?;
    let (child_output, output) = pipe(false)?;
    let (child_error, discard) = pipe(false)?;
    drop(discard);
    let handles = [
        child_input.as_raw_handle(),
        child_output.as_raw_handle(),
        child_error.as_raw_handle(),
    ];
    let jobs = [job.as_raw_handle()];
    let security = SECURITY_CAPABILITIES {
        AppContainerSid: stage.sid(),
        ..Default::default()
    };
    let opt_out = PROCESS_CREATION_ALL_APPLICATION_PACKAGES_OPT_OUT;
    let no_children = PROCESS_CREATION_CHILD_PROCESS_RESTRICTED;
    let mut attributes = Attributes::new(5)?;
    // SAFETY: each key matches the type of its corresponding value. Every value
    // outlives attributes and remains in the same storage through CreateProcessW.
    unsafe {
        attributes.set(PROC_THREAD_ATTRIBUTE_HANDLE_LIST, &handles)?;
        attributes.set(PROC_THREAD_ATTRIBUTE_JOB_LIST, &jobs)?;
        attributes.set(PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES, &security)?;
        attributes.set(
            PROC_THREAD_ATTRIBUTE_ALL_APPLICATION_PACKAGES_POLICY,
            &opt_out,
        )?;
        attributes.set(PROC_THREAD_ATTRIBUTE_CHILD_PROCESS_POLICY, &no_children)?;
    }
    let mut startup = STARTUPINFOEXW::default();
    startup.StartupInfo.cb = size_of::<STARTUPINFOEXW>() as u32;
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = handles[0];
    startup.StartupInfo.hStdOutput = handles[1];
    startup.StartupInfo.hStdError = handles[2];
    startup.lpAttributeList = attributes.raw();
    let flags = CREATE_SUSPENDED
        | DETACHED_PROCESS
        | CREATE_UNICODE_ENVIRONMENT
        | EXTENDED_STARTUPINFO_PRESENT;
    let exe = wide(stage.executable());
    let directory = wide(&stage.directory);
    let mut command = wide("worker.exe");
    let block = environment()?;
    let mut info = PROCESS_INFORMATION::default();

    check(
        // SAFETY: all strings are terminated, command writable, environment terminated
        // twice and startup contains a live extended attribute list. No shell is used.
        unsafe {
            CreateProcessW(
                exe.as_ptr(),
                command.as_mut_ptr(),
                null(),
                null(),
                1,
                flags,
                block.as_ptr().cast(),
                directory.as_ptr(),
                &startup.StartupInfo,
                &mut info,
            )
        },
        "create isolated worker",
    )?;
    // SAFETY: CreateProcessW transfers exactly two owned handles on success.
    let (process, thread) = unsafe {
        (
            OwnedHandle::from_raw_handle(info.hProcess),
            OwnedHandle::from_raw_handle(info.hThread),
        )
    };
    let child = Child {
        job: Some(job),
        process,
        input: Some(input),
        output: Some(output),
    };
    verify_token(child.process.as_raw_handle(), stage)?;
    // SAFETY: the new thread is suspended in our restricted process.
    if unsafe { ResumeThread(thread.as_raw_handle()) } != 1 {
        return Err(denied("resume restricted worker"));
    }
    Ok(child)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn environment_is_built_from_os_directories_only() {
        let block = environment().expect("Windows folder");
        let text = String::from_utf16(&block).expect("UTF-16");
        let mut fields = text.split('\0');
        assert!(
            fields
                .next()
                .is_some_and(|s| s.starts_with("LOCALAPPDATA="))
        );
        assert!(fields.next().is_some_and(|s| s.starts_with("SystemRoot=")));
        assert_eq!(fields.collect::<Vec<_>>(), vec!["", ""]);
    }

    #[test]
    fn isolated_process_starts_suspended_verified_then_cancels_by_job() {
        let _lock = crate::INTEGRATION_LOCK.lock().expect("test lock");
        let stage = Stage::create(crate::WORKER).expect("synthetic stage");
        let child = launch(&stage).expect("verified low privilege AppContainer");
        assert!(!child.finished());
        let process = child.process.try_clone().expect("debug observation");
        drop(child);

        assert_eq!(
            // SAFETY: valid duplicate of the isolated child process handle.
            unsafe { WaitForSingleObject(process.as_raw_handle(), 2000) },
            WAIT_OBJECT_0
        );
    }
    fn count_handles() -> u32 {
        let mut count = 0;
        // SAFETY: the current process pseudo-handle is valid for this query.
        let ok = unsafe { GetProcessHandleCount(GetCurrentProcess(), &mut count) };
        assert_ne!(ok, 0);
        count
    }

    #[test]
    fn repeated_launch_and_close_releases_handles_directories_and_profiles() {
        let _lock = crate::INTEGRATION_LOCK.lock().expect("test lock");
        let cycle = || {
            let stage = Stage::create(crate::WORKER).expect("create slot");
            let slot = stage.directory.clone();
            let child = launch(&stage).expect("isolated child");
            drop(child);
            drop(stage);
            assert!(!slot.exists(), "a disposable profile or stage remained");
        };
        cycle();
        let handles = count_handles();
        for _ in 0..4 {
            cycle();
        }
        assert!(count_handles() <= handles + 1, "worker handles leaked");
    }
}
