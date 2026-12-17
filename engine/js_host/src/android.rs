//! The Android service transfers exactly one owned socket descriptor.
//! No Java references, class loading or runtime callbacks cross this boundary.
use std::{
    ffi::c_void,
    io,
    os::{fd::FromRawFd, unix::net::UnixStream},
};

fn run(stream: UnixStream) -> io::Result<()> {
    // The caller owns the socket policy. An isolated Android UID may transfer
    // bytes over its passed FD without permission to change the creator's
    // socket options. Client and service watchdogs independently bound I/O.
    super::serve(&stream, &stream)
}

/// # Safety
/// The private JNI caller must pass a newly detached, valid socket descriptor.
/// Rust owns it until the stream drops, including error and unwind paths.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_dev_nextreader_app_extensions_NativeWorker_run(
    _env: *mut c_void,
    _receiver: *mut c_void,
    fd: i32,
) -> i32 {
    if fd < 0 {
        return -1;
    }
    // SAFETY: IsolatedSourceService detaches the sole local owner after loading
    // the native library. Binder made a distinct descriptor in this process.
    let stream = unsafe { UnixStream::from_raw_fd(fd) };
    match std::panic::catch_unwind(|| run(stream)) {
        Ok(Ok(())) => 0,
        Ok(Err(error)) => match error.raw_os_error() {
            Some(errno) => -1000 - errno,
            None => match error.kind() {
                io::ErrorKind::InvalidData => -2,
                io::ErrorKind::UnexpectedEof => -3,
                io::ErrorKind::BrokenPipe => -4,
                io::ErrorKind::TimedOut => -5,
                _ => -6,
            },
        },
        Err(_) => -7,
    }
}
