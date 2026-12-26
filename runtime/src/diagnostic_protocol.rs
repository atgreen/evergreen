// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

//! One read-only selector per connection. The response begins with a fixed
//! sample, so rate queries never have to parse or evaluate report text.
use std::io::{self, Read, Write};
use std::os::{
    fd::AsRawFd,
    linux::net::SocketAddrExt,
    unix::net::{SocketAddr, UnixStream},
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

pub fn address(uid: u32, pid: u32) -> io::Result<SocketAddr> {
    SocketAddr::from_abstract_name(format!("egcl.{uid}.{pid}").as_bytes())
}

pub fn peer(stream: &UnixStream) -> io::Result<libc::ucred> {
    let mut cred: libc::ucred = unsafe { std::mem::zeroed() };
    let mut len = size_of::<libc::ucred>() as libc::socklen_t;
    // SAFETY: CRED and LEN are writable for the exact size supplied.
    if unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            std::ptr::from_mut(&mut cred).cast(),
            &mut len,
        )
    } != 0
    {
        return Err(io::Error::last_os_error());
    }
    if len as usize != size_of::<libc::ucred>() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "missing peer credentials",
        ));
    }
    Ok(cred)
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
