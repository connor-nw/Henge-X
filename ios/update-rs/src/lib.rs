// SPDX-License-Identifier: GPL-2.0-or-later
//! See Cargo.toml. The C interface is ios/Henge/Native/ZerethUpdate.h's; nothing of the key is ever logged or written.

pub mod install;
pub mod sign;

use std::ffi::{CStr, CString, c_char, c_void};
use std::path::Path;
use std::ptr::null_mut;

/// What is being done (0 unpacking, 1 signing, 2 connecting, 3 sending, 4 installing) and how far it is, from 0 to 1.
pub type Progress = extern "C" fn(step: i32, fraction: f64, context: *mut c_void);

#[derive(Clone, Copy)]
pub struct Report {
    call: Progress,
    context: *mut c_void,
}
// The Swift side's callback only hands the numbers to the main queue.
unsafe impl Send for Report {}
unsafe impl Sync for Report {}

impl Report {
    pub fn new(call: Progress, context: *mut c_void) -> Self {
        Self { call, context }
    }
    pub fn say(&self, step: i32, fraction: f64) {
        (self.call)(step, fraction.clamp(0.0, 1.0), self.context)
    }
}

unsafe fn bytes<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if p.is_null() || n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n) } }
}

unsafe fn text(p: *const c_char) -> Result<String, String> {
    if p.is_null() {
        return Err("a missing argument".into());
    }
    unsafe { CStr::from_ptr(p) }.to_str().map(str::to_string).map_err(|e| e.to_string())
}

fn answer(r: Result<(), String>) -> *mut c_char {
    match r {
        Ok(()) => null_mut(),
        Err(e) => CString::new(e.replace('\0', " ")).unwrap_or_default().into_raw(),
    }
}

/// Runs `f` on a thread with a stack of its own size, whatever the caller's: an iOS thread has 512 KB by default, which
/// the pairing's and the tunnel's key exchanges can outgrow. A panic becomes the message of the failure.
fn caught(f: impl FnOnce() -> Result<(), String> + Send) -> *mut c_char {
    answer(std::thread::scope(|s| {
        match std::thread::Builder::new().name("zereth-update".into()).stack_size(STACK).spawn_scoped(s, f) {
            Ok(t) => t.join().unwrap_or_else(|p| {
                let why = p.downcast_ref::<String>().map(String::as_str).or_else(|| p.downcast_ref::<&str>().copied()).unwrap_or("no reason given");
                Err(format!("the updater stopped: {why}"))
            }),
            Err(e) => Err(e.to_string()),
        }
    }))
}

pub(crate) const STACK: usize = 16 << 20;

/// Unpacks the IPA into `folder` (made anew) and signs it as this iPhone's Zereth: `bundle_id` is the running app's own.
/// `key` is the RSA private key (PKCS#1 DER), `certificate` its certificate (DER), `profile` the app's
/// embedded.mobileprovision. Returns NULL, or what went wrong (zereth_update_string_free).
///
/// # Safety
/// Pointers must be valid for their lengths; strings NUL-terminated.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zereth_update_sign(
    ipa: *const c_char, folder: *const c_char, bundle_id: *const c_char,
    key: *const u8, key_len: usize, certificate: *const u8, certificate_len: usize, profile: *const u8, profile_len: usize,
    progress: Progress, context: *mut c_void,
) -> *mut c_char {
    let report = Report::new(progress, context);
    let texts = unsafe { (text(ipa), text(folder), text(bundle_id)) };
    let (key, certificate, profile) = unsafe { (bytes(key, key_len), bytes(certificate, certificate_len), bytes(profile, profile_len)) };
    caught(move || {
        let (ipa, folder, bundle_id) = (texts.0?, texts.1?, texts.2?);
        let app = sign::unpack(Path::new(&ipa), Path::new(&folder), &report)?;
        report.say(1, 0.0);
        sign::sign(&app, &bundle_id, key, certificate, profile)?;
        #[cfg(target_vendor = "apple")]
        sign::check(&app)?;
        report.say(1, 1.0);
        Ok(())
    })
}

/// Signs one library in place, for the running app to open. As zereth_update_sign otherwise.
///
/// # Safety
/// As zereth_update_sign.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zereth_update_sign_library(
    file: *const c_char, identifier: *const c_char,
    key: *const u8, key_len: usize, certificate: *const u8, certificate_len: usize, profile: *const u8, profile_len: usize,
) -> *mut c_char {
    let texts = unsafe { (text(file), text(identifier)) };
    let (key, certificate, profile) = unsafe { (bytes(key, key_len), bytes(certificate, certificate_len), bytes(profile, profile_len)) };
    caught(move || sign::sign_library(Path::new(&texts.0?), &texts.1?, key, certificate, profile))
}

/// Installs the app signed in `folder` over the pairing (`pairing`, an RPPairing plist), the phone answering at
/// `address` on one of `ports`. iOS stops Zereth while it installs, so a success may never return. NULL, or what went
/// wrong. With `check` set, only connects and says whether iOS's installer answers.
///
/// # Safety
/// As zereth_update_sign.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zereth_update_install(
    folder: *const c_char, pairing: *const u8, pairing_len: usize, address: *const c_char, ports: *const u16, port_count: usize,
    check: bool, progress: Progress, context: *mut c_void,
) -> *mut c_char {
    let report = Report::new(progress, context);
    let (address, folder) = unsafe { (text(address), if check { Ok(String::new()) } else { text(folder) }) };
    let pairing = unsafe { bytes(pairing, pairing_len) };
    let ports = if ports.is_null() { &[][..] } else { unsafe { std::slice::from_raw_parts(ports, port_count) } };
    caught(move || {
        let (address, folder) = (address?, folder?);
        let app = if check { None } else { Some(sign::app_in(Path::new(&folder))?) };
        install::run(app.as_deref(), pairing, &address, ports, report)
    })
}

/// # Safety
/// `s` comes from this library, or is NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn zereth_update_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}
