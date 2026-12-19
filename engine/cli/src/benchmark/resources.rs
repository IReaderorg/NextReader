//! Optional process counters. The kernel peak is a lifetime high water mark.
#[derive(Default)]
pub(super) struct Snapshot {
    pub cpu_us: Option<u64>,
    pub resident_bytes: Option<u64>,
    pub peak_bytes: Option<u64>,
}

#[cfg(windows)]
pub(super) fn snapshot() -> Snapshot {
    use std::mem::{MaybeUninit, size_of};
    use windows_sys::Win32::{
        Foundation::FILETIME,
        System::{
            ProcessStatus::{K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS},
            Threading::{GetCurrentProcess, GetProcessTimes},
        },
    };

    let ticks =
        |value: FILETIME| (u64::from(value.dwHighDateTime) << 32) | u64::from(value.dwLowDateTime);
    let zero = FILETIME {
        dwLowDateTime: 0,
        dwHighDateTime: 0,
    };
    let (mut created, mut exited, mut kernel, mut user) = (zero, zero, zero, zero);
    // SAFETY: this is the current process's borrowed pseudo-handle. The
    // kernel writes four distinct, correctly sized stack values synchronously.
    let process = unsafe { GetCurrentProcess() };
    let timed =
        unsafe { GetProcessTimes(process, &mut created, &mut exited, &mut kernel, &mut user) };
    let cpu_us = (timed != 0).then(|| (ticks(kernel) + ticks(user)) / 10);

    let mut memory = MaybeUninit::<PROCESS_MEMORY_COUNTERS>::uninit();
    let size = size_of::<PROCESS_MEMORY_COUNTERS>() as u32;
    // SAFETY: the size matches the allocation, which is read only after the
    // synchronous API reports success and initializes the full structure.
    if unsafe { K32GetProcessMemoryInfo(process, memory.as_mut_ptr(), size) } != 0 {
        let memory = unsafe { memory.assume_init() };
        Snapshot {
            cpu_us,
            resident_bytes: Some(memory.WorkingSetSize as u64),
            peak_bytes: Some(memory.PeakWorkingSetSize as u64),
        }
    } else {
        Snapshot {
            cpu_us,
            ..Snapshot::default()
        }
    }
}

#[cfg(target_os = "linux")]
fn resident() -> Option<u64> {
    let stat = std::fs::read_to_string("/proc/self/statm").ok()?;
    let pages = stat.split_whitespace().nth(1)?.parse::<u64>().ok()?;
    // SAFETY: sysconf takes a constant query and returns no borrowed memory.
    let page_size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
    pages.checked_mul(u64::try_from(page_size).ok()?)
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(super) fn snapshot() -> Snapshot {
    let mut usage = std::mem::MaybeUninit::<libc::rusage>::uninit();
    // SAFETY: RUSAGE_SELF fills one rusage synchronously. An unsuccessful
    // query returns no counters and never reads the uninitialized storage.
    if unsafe { libc::getrusage(libc::RUSAGE_SELF, usage.as_mut_ptr()) } != 0 {
        return Snapshot::default();
    }
    let usage = unsafe { usage.assume_init() };
    let micros = |value: libc::timeval| (value.tv_sec as u64) * 1_000_000 + value.tv_usec as u64;
    let peak = u64::try_from(usage.ru_maxrss).ok();
    Snapshot {
        cpu_us: Some(micros(usage.ru_utime) + micros(usage.ru_stime)),
        #[cfg(target_os = "linux")]
        peak_bytes: peak.and_then(|n| n.checked_mul(1024)),
        #[cfg(target_os = "macos")]
        peak_bytes: peak,
        #[cfg(target_os = "linux")]
        resident_bytes: resident(),
        #[cfg(target_os = "macos")]
        resident_bytes: None,
    }
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
pub(super) fn snapshot() -> Snapshot {
    Snapshot::default()
}
