// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One read-only selector per connection. The response begins with a fixed
//! sample, so rate queries never have to parse or evaluate report text.
use std::io::{self, Read, Write};
#[cfg(target_os = "linux")]
use std::os::linux::net::SocketAddrExt;
use std::os::{
    fd::AsRawFd,
    unix::net::{UnixListener, UnixStream},
};

pub const VERSION: u8 = 1;
pub const LIMIT: usize = 64 * 1024;
pub const COUNTERS: [&str; 4] = ["starts", "dispatches", "collections", "promotions"];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Query {
    Report = 1,
    Threads,
    Memory,
    Counters,
    Recording,
}

impl Query {
    pub fn limit(self) -> usize {
        if self == Self::Recording {
            1024 * 1024
        } else {
            LIMIT
        }
    }

    pub fn read(input: &mut impl Read) -> io::Result<Self> {
        let mut bytes = [0; 2];
        input.read_exact(&mut bytes)?;
        [
            Self::Report,
            Self::Threads,
            Self::Memory,
            Self::Counters,
            Self::Recording,
        ]
        .into_iter()
        .find(|&q| bytes == [VERSION, q as u8])
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "unknown diagnostic request"))
    }
}

/// Linux names the socket in the abstract namespace, which leaves no file
/// and vanishes with the process.
#[cfg(target_os = "linux")]
fn address(uid: u32, pid: u32) -> io::Result<std::os::unix::net::SocketAddr> {
    std::os::unix::net::SocketAddr::from_abstract_name(format!("egcl.{uid}.{pid}").as_bytes())
}

/// macOS has no abstract namespace, so the socket is a file in the
/// user's private temporary directory. It comes from confstr, not
/// TMPDIR, so a client with another environment finds it.
#[cfg(target_os = "macos")]
pub fn path(uid: u32, pid: u32) -> io::Result<std::path::PathBuf> {
    use std::os::unix::ffi::OsStringExt;
    let mut buf = vec![0u8; 1024];
    let n = unsafe { libc::confstr(libc::_CS_DARWIN_USER_TEMP_DIR, buf.as_mut_ptr().cast(), buf.len()) };
    if n == 0 || n > buf.len() {
        return Err(io::Error::last_os_error());
    }
    buf.truncate(n - 1);
    let dir = std::path::PathBuf::from(std::ffi::OsString::from_vec(buf));
    Ok(dir.join(format!("egcl.{uid}.{pid}")))
}

/// Listen for clients of this process, PID, run by UID.
pub fn listen(uid: u32, pid: u32) -> io::Result<UnixListener> {
    #[cfg(target_os = "linux")]
    return UnixListener::bind_addr(&address(uid, pid)?);
    #[cfg(target_os = "macos")]
    {
        // A file left by an earlier process with this PID.
        let path = path(uid, pid)?;
        if std::fs::symlink_metadata(&path)
            .is_ok_and(|m| std::os::unix::fs::FileTypeExt::is_socket(&m.file_type()))
        {
            std::fs::remove_file(&path)?;
        }
        UnixListener::bind(&path)
    }
}

/// Connect to the EGCL process PID run by UID.
pub fn connect(uid: u32, pid: u32) -> io::Result<UnixStream> {
    #[cfg(target_os = "linux")]
    return UnixStream::connect_addr(&address(uid, pid)?);
    #[cfg(target_os = "macos")]
    return UnixStream::connect(path(uid, pid)?);
}

/// The user and process at the other end of STREAM.
pub struct Peer {
    pub uid: u32,
    pub pid: u32,
}

#[cfg(target_os = "linux")]
pub fn peer(stream: &UnixStream) -> io::Result<Peer> {
    let mut cred: libc::ucred = unsafe { std::mem::zeroed() };
    option(stream, libc::SOL_SOCKET, libc::SO_PEERCRED, &mut cred)?;
    Ok(Peer { uid: cred.uid, pid: cred.pid as u32 })
}

#[cfg(target_os = "macos")]
pub fn peer(stream: &UnixStream) -> io::Result<Peer> {
    let mut cred: libc::xucred = unsafe { std::mem::zeroed() };
    option(stream, libc::SOL_LOCAL, libc::LOCAL_PEERCRED, &mut cred)?;
    if cred.cr_version != libc::XUCRED_VERSION {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "unknown peer credentials"));
    }
    let mut pid: libc::pid_t = 0;
    option(stream, libc::SOL_LOCAL, libc::LOCAL_PEERPID, &mut pid)?;
    Ok(Peer { uid: cred.cr_uid, pid: pid as u32 })
}

/// Read the socket option LEVEL, NAME of STREAM into VALUE, which it
/// must fill exactly.
fn option<T>(stream: &UnixStream, level: libc::c_int, name: libc::c_int, value: &mut T) -> io::Result<()> {
    let mut len = size_of::<T>() as libc::socklen_t;
    // SAFETY: VALUE and LEN are writable for the exact size supplied.
    if unsafe { libc::getsockopt(stream.as_raw_fd(), level, name, std::ptr::from_mut(value).cast(), &mut len) } != 0 {
        return Err(io::Error::last_os_error());
    }
    if len as usize != size_of::<T>() {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "missing peer credentials"));
    }
    Ok(())
}

#[derive(Debug, PartialEq, Eq)]
pub struct Sample {
    pub us: u64,
    pub values: [u64; 4],
}

impl Sample {
    pub fn write(&self, mut out: impl Write) -> io::Result<()> {
        out.write_all(&[VERSION])?;
        for n in std::iter::once(self.us).chain(self.values) {
            out.write_all(&n.to_le_bytes())?;
        }
        Ok(())
    }

    pub fn read(mut input: impl Read) -> io::Result<Self> {
        let mut version = [0];
        input.read_exact(&mut version)?;
        if version != [VERSION] {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "incompatible diagnostic protocol",
            ));
        }
        let mut sample = Self {
            us: 0,
            values: [0; 4],
        };
        for value in std::iter::once(&mut sample.us).chain(&mut sample.values) {
            let mut bytes = [0; 8];
            input.read_exact(&mut bytes)?;
            *value = u64::from_le_bytes(bytes);
        }
        Ok(sample)
    }
}

#[test]
fn wire_format() {
    let sample = Sample {
        us: 42,
        values: [0, 256, 1, u64::MAX],
    };
    let mut data = Vec::new();
    sample.write(&mut data).unwrap();
    assert_eq!(Sample::read(&*data).unwrap(), sample);
    assert!(Sample::read(&data[..40]).is_err());
    data[0] = 0;
    assert!(Sample::read(&*data).is_err());
    assert!(Query::read(&mut &[VERSION, 99][..]).is_err());
}
