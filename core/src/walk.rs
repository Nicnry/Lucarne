//! Lecture de dossiers par `getattrlistbulk` : noms, types et dates d'un coup, sans un `stat` par fichier.
use std::ffi::CString;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

pub struct Found<'a> {
    pub name: &'a str,
    pub is_dir: bool,
    pub hidden: bool,
    pub modified: u32,
}

const NAME: u32 = 0x0000_0001;
const OBJTYPE: u32 = 0x0000_0008;
const MODTIME: u32 = 0x0000_0400;
const FLAGS: u32 = 0x0004_0000;
const ERROR: u32 = 0x2000_0000;
const RETURNED: u32 = 0x8000_0000;
const VDIR: u32 = 2;
const UF_HIDDEN: u32 = 0x8000;

#[repr(C, align(8))]
pub struct Buffer([u8; 128 * 1024]);

impl Buffer {
    pub fn new() -> Box<Self> {
        Box::new(Buffer([0; 128 * 1024]))
    }
}

struct Cursor<'a>(&'a [u8], usize);

impl Cursor<'_> {
    fn u32(&mut self) -> Option<u32> {
        let v = self.0.get(self.1..self.1 + 4)?;
        self.1 += 4;
        Some(u32::from_ne_bytes(v.try_into().ok()?))
    }
    fn i64(&mut self) -> Option<i64> {
        let v = self.0.get(self.1..self.1 + 8)?;
        self.1 += 8;
        Some(i64::from_ne_bytes(v.try_into().ok()?))
    }
}

fn parse(entry: &[u8]) -> Option<Found<'_>> {
    let mut c = Cursor(entry, 4);
    let common = c.u32()?;
    c.1 += 16; // autres groupes d'attributs, non demandés
    if common & ERROR != 0 && c.u32()? != 0 {
        return None;
    }
    if common & NAME == 0 {
        return None;
    }
    let at = c.1;
    let (offset, len) = (c.u32()? as i32, c.u32()? as usize);
    let start = at.checked_add_signed(offset as isize)?;
    let name = std::str::from_utf8(entry.get(start..start.checked_add(len.checked_sub(1)?)?)?).ok()?;
    let kind = if common & OBJTYPE != 0 { c.u32()? } else { 0 };
    let modified = if common & MODTIME != 0 {
        let s = c.i64()?;
        c.i64()?;
        s.clamp(0, u32::MAX as i64) as u32
    } else {
        0
    };
    let flags = if common & FLAGS != 0 { c.u32()? } else { 0 };
    Some(Found { name, is_dir: kind == VDIR, hidden: name.starts_with('.') || flags & UF_HIDDEN != 0, modified })
}

/// `false` si le dossier est illisible. Les liens symboliques ne sont jamais suivis.
pub fn read_dir(path: &str, buf: &mut Buffer, mut each: impl FnMut(Found)) -> bool {
    let Ok(c) = CString::new(path) else { return false };
    let raw = unsafe { libc::open(c.as_ptr(), libc::O_RDONLY | libc::O_DIRECTORY | libc::O_CLOEXEC | libc::O_NOFOLLOW) };
    if raw < 0 {
        return false;
    }
    let fd = unsafe { OwnedFd::from_raw_fd(raw) };
    let mut attrs: libc::attrlist = unsafe { std::mem::zeroed() };
    attrs.bitmapcount = libc::ATTR_BIT_MAP_COUNT;
    attrs.commonattr = RETURNED | ERROR | NAME | OBJTYPE | MODTIME | FLAGS;
    let mut any = false;
    loop {
        let n = unsafe { libc::getattrlistbulk(fd.as_raw_fd(), (&raw mut attrs).cast(), buf.0.as_mut_ptr().cast(), buf.0.len(), 0) };
        if n == 0 {
            return true;
        }
        if n < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            // Système de fichiers sans appel groupé (certains volumes réseau).
            return !any && fallback(path, &mut each);
        }
        any = true;
        let mut at = 0;
        for _ in 0..n {
            let Some(head) = buf.0.get(at..at + 4) else { break };
            let len = u32::from_ne_bytes(head.try_into().unwrap()) as usize;
            let Some(entry) = buf.0.get(at..at + len).filter(|e| e.len() >= 24) else { break };
            if let Some(f) = parse(entry) {
                each(f);
            }
            at += len;
        }
    }
}

fn fallback(path: &str, each: &mut impl FnMut(Found)) -> bool {
    let Ok(dir) = std::fs::read_dir(path) else { return false };
    for e in dir.flatten() {
        let (name, Ok(meta)) = (e.file_name(), e.metadata()) else { continue };
        let Some(name) = name.to_str() else { continue };
        let modified = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as u32);
        each(Found { name, is_dir: meta.is_dir(), hidden: name.starts_with('.'), modified });
    }
    true
}
