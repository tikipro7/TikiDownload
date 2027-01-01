use std::ffi::{c_char, c_int, c_void, CStr};
use std::fs::{File, OpenOptions};
use std::io::{Read, Write, Seek, SeekFrom};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use sha2::{Digest, Sha256};
use sha1::Sha1;
type Progress = Option<extern "C" fn(*mut c_void, u64, c_int) -> c_int>;
const OK: c_int = 0;
const FAIL: c_int = -1;
const PANIC: c_int = -2;
const EOF: c_int = 1;
fn guard(f: impl FnOnce() -> c_int) -> c_int {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(PANIC)
}
unsafe fn path<'a>(p: *const c_char) -> Option<&'a Path> {
    if p.is_null() { None } else { Some(Path::new(std::ffi::OsStr::from_bytes(CStr::from_ptr(p).to_bytes()))) }
}
unsafe fn message(out: *mut c_char, size: usize, text: &[u8]) {
    if !out.is_null() && size > 0 {
        let n = text.len().min(size-1);
        ptr::copy_nonoverlapping(text.as_ptr(), out.cast(), n);
        *out.add(n) = 0;
    }
}
fn report(cb: Progress, ctx: *mut c_void, bytes: u64, count: c_int) -> bool {
    cb.map_or(true, |f| f(ctx, bytes, count) != 0)
}

#[cfg(not(test))]
extern "C" {
    fn td_archive_prepare(paths: *const *const c_char, root: *const c_char, password: *const c_char,
        reader: *mut *mut c_void, writer: *mut *mut c_void, canonical: *mut *mut c_char,
        error: *mut c_char, size: usize) -> c_int;
    fn td_archive_entry_prepare(entry: *mut c_void, root: *const c_char, password: *const c_char,
        declared: *mut u64, error: *mut c_char, size: usize) -> c_int;
    fn td_archive_space(root: *const c_char, remaining: u64) -> c_int;
    fn archive_read_next_header(a: *mut c_void, entry: *mut *mut c_void) -> c_int;
    fn archive_read_data_block(a: *mut c_void, buf: *mut *const c_void, size: *mut usize, offset: *mut i64) -> c_int;
    fn archive_write_header(a: *mut c_void, entry: *mut c_void) -> c_int;
    fn archive_write_data_block(a: *mut c_void, buf: *const c_void, size: usize, offset: i64) -> isize;
    fn archive_write_finish_entry(a: *mut c_void) -> c_int;
    fn archive_read_close(a: *mut c_void) -> c_int;
    fn archive_write_close(a: *mut c_void) -> c_int;
    fn archive_read_free(a: *mut c_void) -> c_int;
    fn archive_write_free(a: *mut c_void) -> c_int;
    fn archive_error_string(a: *mut c_void) -> *const c_char;
    fn free(p: *mut c_void);

}
#[cfg(not(test))]
struct Archive { reader: *mut c_void, writer: *mut c_void, root: *mut c_char }
#[cfg(not(test))]
impl Drop for Archive {
    fn drop(&mut self) { unsafe {
        if !self.reader.is_null() { archive_read_free(self.reader); }
        if !self.writer.is_null() { archive_write_free(self.writer); }
        free(self.root.cast());
    } }
}
#[cfg(not(test))]
#[no_mangle]
pub unsafe extern "C" fn td_rust_extract(paths: *const *const c_char, root: *const c_char,
    password: *const c_char, cb: Progress, ctx: *mut c_void, error: *mut c_char, size: usize) -> c_int {
    guard(|| {
        let mut a=Archive{reader:ptr::null_mut(),writer:ptr::null_mut(),root:ptr::null_mut()};
        let fail = |s: &[u8]| { message(error,size,s); FAIL };
        let native_error = |p| {
            let s=archive_error_string(p);
            if s.is_null() { fail(b"Archive error") } else { fail(CStr::from_ptr(s).to_bytes()) }
        };
        if td_archive_prepare(paths,root,password,&mut a.reader,&mut a.writer,&mut a.root,error,size)!=OK { return FAIL; }
        let mut written=0u64;
        let mut declared=0u64;
        let mut last_check=0u64;
        let mut count=0i32;
        loop {
            let mut entry=ptr::null_mut();
            let status=archive_read_next_header(a.reader,&mut entry);
            if status==EOF { break; }
            if status!=OK { return native_error(a.reader); }
            if !report(cb,ctx,written,count) { return fail(b"Cancelled"); }
            let mut len=0u64;
            if td_archive_entry_prepare(entry,a.root,password,&mut len,error,size)!=OK { return FAIL; }
            if len>0 {
                declared=match declared.checked_add(len) { Some(v)=>v,None=>return fail(b"Archive output size overflow") };
                if td_archive_space(a.root,declared.saturating_sub(written))==0 { return fail(b"Insufficient free disk space"); }
            }
            if archive_write_header(a.writer,entry)!=OK { return native_error(a.writer); }
            loop {
                let mut buf=ptr::null();
                let mut len=0usize;
                let mut offset=0i64;
                let status=archive_read_data_block(a.reader,&mut buf,&mut len,&mut offset);
                if status==EOF { break; }
                if status!=OK { return native_error(a.reader); }
                if archive_write_data_block(a.writer,buf,len,offset)!=0 { return native_error(a.writer); }
                written=match written.checked_add(len as u64) {Some(v)=>v,None=>return fail(b"Archive output size overflow")};
                if written-last_check>=256*1024*1024 {
                    last_check=written;
                    if td_archive_space(a.root,0)==0 { return fail(b"Storage Guard stopped extraction"); }
                }
                if !report(cb,ctx,written,count) { return fail(b"Cancelled"); }
            }
            if archive_write_finish_entry(a.writer)!=OK { return native_error(a.writer); }
            count=match count.checked_add(1) {Some(v)=>v,None=>return fail(b"Too many archive entries")};
        }
        if count==0 { return fail(b"Empty or unreadable archive"); }
        if archive_read_close(a.reader)!=OK { return native_error(a.reader); }
        if archive_write_close(a.writer)!=OK { return native_error(a.writer); }
        OK
    })
}

// Sequential append preserves the existing progressive checkpoint and low disk footprint.
// Reader and writer overlap with at most two 1 MiB buffers. No concurrent output offsets.
#[no_mangle]
pub unsafe extern "C" fn td_rust_append(input: *const c_char, output: *const c_char,
    offset: u64, length: u64, cb: Progress, ctx: *mut c_void) -> c_int {
    guard(|| {
        let work = || -> std::io::Result<()> {
            let src=path(input).ok_or(std::io::ErrorKind::InvalidInput)?;
            let dst=path(output).ok_or(std::io::ErrorKind::InvalidInput)?;
            let mut source=File::open(src)?;
            if source.metadata()?.len()!=length { return Err(std::io::ErrorKind::InvalidData.into()); }
            let mut target=OpenOptions::new().write(true).open(dst)?;
            if target.metadata()?.len()!=offset { return Err(std::io::ErrorKind::InvalidData.into()); }
            target.seek(SeekFrom::Start(offset))?;
            let mut copied=0u64;
            // Scoped worker reads while the caller writes. Bounded buffer recycling.
            std::thread::scope(|scope| -> std::io::Result<()> {
                let (tx,rx)=std::sync::mpsc::sync_channel::<Vec<u8>>(1);
                let (recycle_tx,recycle_rx)=std::sync::mpsc::sync_channel::<Vec<u8>>(2);
                recycle_tx.send(vec![0;1024*1024]).map_err(|_|std::io::ErrorKind::BrokenPipe)?;
                recycle_tx.send(vec![0;1024*1024]).map_err(|_|std::io::ErrorKind::BrokenPipe)?;
                let reader=scope.spawn(move || -> std::io::Result<()> {
                    let mut left=length;
                    while left>0 {
                        let mut buf=recycle_rx.recv().map_err(|_|std::io::ErrorKind::BrokenPipe)?;
                        let n=(left.min(1024*1024)) as usize;
                        source.read_exact(&mut buf[..n])?;
                        buf.truncate(n);
                        tx.send(buf).map_err(|_|std::io::ErrorKind::BrokenPipe)?;
                        left-=n as u64;
                    }
                    let mut extra=[0u8;1];
                    if source.read(&mut extra)?!=0 { return Err(std::io::ErrorKind::InvalidData.into()); }
                    Ok(())
                });
                let mut result=Ok(());
                for mut buf in rx.iter() {
                    if let Err(e)=target.write_all(&buf) { result=Err(e); break; }
                    copied+=buf.len() as u64;
                    if !report(cb,ctx,copied,0) { result=Err(std::io::ErrorKind::Interrupted.into()); break; }
                    buf.resize(1024*1024,0);
                    if recycle_tx.send(buf).is_err() { /* reader already finished */ }
                }
                drop(rx); drop(recycle_tx);
                let read_result=reader.join().map_err(|_|std::io::ErrorKind::Other)?;
                result?; read_result?;
                Ok(())
            })?;
            if copied!=length { return Err(std::io::ErrorKind::UnexpectedEof.into()); }
            target.sync_all()
        };
        match work() { Ok(())=>OK,Err(_)=>FAIL }
    })
}

// RustCrypto implements the digest itself, independent of OpenSSL/libtorrent.
enum Hash { Sha1(Sha1), Sha256(Sha256) }
impl Hash {
    unsafe fn new(bits: c_int) -> Option<Self> {
        match bits {160=>Some(Self::Sha1(Sha1::new())),256=>Some(Self::Sha256(Sha256::new())),_=>None}
    }
    unsafe fn update(&mut self, data: *const c_void, len: usize) -> bool {
        if len==0 { return true; }
        if data.is_null() || len>isize::MAX as usize { return false; }
        let bytes=std::slice::from_raw_parts(data.cast::<u8>(),len);
        match self {Self::Sha1(h)=>h.update(bytes),Self::Sha256(h)=>h.update(bytes)}
        true
    }
    unsafe fn finish(&mut self, out:*mut u8) -> bool {
        if out.is_null() { return false; }
        match self {
            Self::Sha1(h)=>{let d=h.clone().finalize();ptr::copy_nonoverlapping(d.as_ptr(),out,20);}
            Self::Sha256(h)=>{let d=h.clone().finalize();ptr::copy_nonoverlapping(d.as_ptr(),out,32);}
        }
        true
    }
}
#[no_mangle]
pub unsafe extern "C" fn td_rust_hash_new(bits:c_int)->*mut c_void {
    catch_unwind(AssertUnwindSafe(|| Hash::new(bits).map_or(ptr::null_mut(),|h|Box::into_raw(Box::new(h)).cast()))).unwrap_or(ptr::null_mut())
}
#[no_mangle]
pub unsafe extern "C" fn td_rust_hash_update(state:*mut c_void,data:*const c_void,len:usize)->c_int {
    guard(|| if !state.is_null() && (*state.cast::<Hash>()).update(data,len) {OK}else{FAIL})
}
#[no_mangle]
pub unsafe extern "C" fn td_rust_hash_finish(state:*mut c_void,out:*mut u8)->c_int {
    guard(|| if !state.is_null() && (*state.cast::<Hash>()).finish(out) {OK}else{FAIL})
}
#[no_mangle]
pub unsafe extern "C" fn td_rust_hash_free(state:*mut c_void) {
    let _=catch_unwind(AssertUnwindSafe(|| if !state.is_null(){drop(Box::from_raw(state.cast::<Hash>()));}));
}
#[no_mangle]
pub unsafe extern "C" fn td_rust_sha256(data:*const c_void,len:usize,out:*mut u8)->c_int {
    guard(|| match Hash::new(256) {
        Some(mut h) => if h.update(data,len) && h.finish(out) {OK} else {FAIL},
        _=>FAIL
    })
}
#[no_mangle]
pub unsafe extern "C" fn td_rust_sha256_file(p:*const c_char,out:*mut u8)->c_int {
    guard(|| {
        let work=||->Option<()> {
            let mut h=Hash::new(256)?;
            let mut f=File::open(path(p)?).ok()?;
            let mut b=vec![0u8;1024*1024];
            loop { let n=f.read(&mut b).ok()?; if n==0{break} if !h.update(b.as_ptr().cast(),n){return None} }
            h.finish(out).then_some(())
        };
        if work().is_some(){OK}else{FAIL}
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;
    fn hex(b:&[u8])->String { b.iter().map(|x|format!("{x:02x}")).collect() }
    #[test]
    fn catches_rust_unwind() { assert_eq!(guard(|| panic!("test panic")),PANIC); }
    #[test]
    fn hash_vectors_and_incremental() { unsafe {
        let mut out=[0u8;32];
        assert_eq!(td_rust_sha256(b"abc".as_ptr().cast(),3,out.as_mut_ptr()),0);
        assert_eq!(hex(&out),"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        let h=td_rust_hash_new(160);
        assert!(!h.is_null());
        assert_eq!(td_rust_hash_update(h,b"a".as_ptr().cast(),1),0);
        assert_eq!(td_rust_hash_update(h,b"bc".as_ptr().cast(),2),0);
        assert_eq!(td_rust_hash_finish(h,out.as_mut_ptr()),0);
        td_rust_hash_free(h);
        assert_eq!(hex(&out[..20]),"a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(td_rust_sha256(ptr::null(),0,out.as_mut_ptr()),0);
        assert_eq!(hex(&out),"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
    }}
    #[test]
    fn append_exact_bytes_and_reject_bad_offset() {
        let dir=std::env::temp_dir().join(format!("tiki-core-test-{}",std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let src=dir.join("src"); let dst=dir.join("dst");
        let data:Vec<u8>=(0..2_300_000).map(|x|(x%251) as u8).collect();
        std::fs::write(&src,&data).unwrap();
        std::fs::write(&dst,b"prefix").unwrap();
        let s=CString::new(src.as_os_str().as_bytes()).unwrap();
        let d=CString::new(dst.as_os_str().as_bytes()).unwrap();
        unsafe {
            assert_eq!(td_rust_append(s.as_ptr(),d.as_ptr(),5,data.len() as u64,None,ptr::null_mut()),-1);
            assert_eq!(td_rust_append(s.as_ptr(),d.as_ptr(),6,data.len() as u64,None,ptr::null_mut()),0);
            let mut actual=[0u8;32];
            assert_eq!(td_rust_sha256_file(s.as_ptr(),actual.as_mut_ptr()),0);
            assert_eq!(&actual[..],Sha256::digest(&data).as_slice());
        }
        let output=std::fs::read(&dst).unwrap();
        assert_eq!(&output[..6],b"prefix"); assert_eq!(&output[6..],&data[..]);
        assert_eq!(std::fs::read(&src).unwrap(),data);
        extern "C" fn cancel(_: *mut c_void, _: u64, _: c_int) -> c_int { 0 }
        // Caller can roll back exactly to the original committed prefix after failure.
        std::fs::write(&dst,b"prefix").unwrap();
        unsafe { assert_eq!(td_rust_append(s.as_ptr(),d.as_ptr(),6,data.len() as u64,Some(cancel),ptr::null_mut()),FAIL); }
        OpenOptions::new().write(true).open(&dst).unwrap().set_len(6).unwrap();
        assert_eq!(std::fs::read(&dst).unwrap(),b"prefix");
        assert_eq!(std::fs::read(&src).unwrap(),data);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
