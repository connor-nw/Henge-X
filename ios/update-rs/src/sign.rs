// SPDX-License-Identifier: GPL-2.0-or-later
//! The IPA unpacked, given this iPhone's identifiers and signed.

use crate::Report;
use apple_codesign_quick::{BundleSigningSettings, MachOSigningConfig, ProvisioningProfile, RustCryptoCmsSigner, sign_bundle, sign_macho_file};
use der::{Decode, referenced::OwnedToRef};
use plist::{Dictionary, Value};
use rsa::pkcs1::DecodeRsaPrivateKey;
use rsa::traits::PublicKeyParts;
use std::fs;
use std::path::{Path, PathBuf};
use x509_cert::Certificate;

fn at(path: &Path, e: impl std::fmt::Display) -> String {
    format!("{}: {e}", path.file_name().unwrap_or_default().to_string_lossy())
}

pub fn unpack(ipa: &Path, folder: &Path, report: &Report) -> Result<PathBuf, String> {
    if folder.exists() {
        fs::remove_dir_all(folder).map_err(|e| at(folder, e))?;
    }
    let mut archive = zip::ZipArchive::new(fs::File::open(ipa).map_err(|e| at(ipa, e))?).map_err(|e| at(ipa, e))?;
    let n = archive.len();
    for i in 0..n {
        let mut entry = archive.by_index(i).map_err(|e| e.to_string())?;
        // enclosed_name refuses anything that would land outside the folder.
        let Some(name) = entry.enclosed_name() else { return Err("the archive has a file outside its folder".into()) };
        if entry.is_symlink() {
            return Err("the archive has a link, which Zereth's never do".into());
        }
        let to = folder.join(name);
        if entry.is_dir() {
            fs::create_dir_all(&to).map_err(|e| at(&to, e))?;
        } else {
            if let Some(parent) = to.parent() {
                fs::create_dir_all(parent).map_err(|e| at(parent, e))?;
            }
            let mut out = fs::File::create(&to).map_err(|e| at(&to, e))?;
            std::io::copy(&mut entry, &mut out).map_err(|e| at(&to, e))?;
            #[cfg(unix)]
            if let Some(mode) = entry.unix_mode() {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&to, fs::Permissions::from_mode((mode & 0o777) | 0o600)).map_err(|e| at(&to, e))?;
            }
        }
        report.say(0, (i + 1) as f64 / n as f64);
    }
    app_in(folder)
}

pub fn app_in(folder: &Path) -> Result<PathBuf, String> {
    let payload = folder.join("Payload");
    fs::read_dir(&payload)
        .map_err(|e| at(&payload, e))?
        .flatten()
        .map(|e| e.path())
        .find(|p| p.extension().is_some_and(|x| x == "app"))
        .ok_or_else(|| "no app in the archive".into())
}

fn info(bundle: &Path) -> Result<Dictionary, String> {
    let p = bundle.join("Info.plist");
    Value::from_file(&p).map_err(|e| at(&p, e))?.into_dictionary().ok_or_else(|| at(&p, "not a dictionary"))
}

fn id(d: &Dictionary) -> Result<String, String> {
    d.get("CFBundleIdentifier").and_then(Value::as_string).map(str::to_string).ok_or_else(|| "a bundle without an identifier".into())
}

/// The profile, and the signer whose certificate it lists.
fn signer(key: &[u8], certificate: &[u8], profile_data: &[u8]) -> Result<(ProvisioningProfile, RustCryptoCmsSigner), String> {
    let profile = ProvisioningProfile::parse(profile_data).map_err(|e| format!("the profile: {e}"))?;
    if let Some(end) = profile.plist().get("ExpirationDate").and_then(Value::as_date) {
        if std::time::SystemTime::from(end) < std::time::SystemTime::now() {
            return Err("the profile has expired".into());
        }
    }
    let key = rsa::RsaPrivateKey::from_pkcs1_der(key).map_err(|_| "the key can't be read".to_string())?;
    let cert = Certificate::from_der(certificate).map_err(|e| format!("the certificate: {e}"))?;
    let listed = profile.plist().get("DeveloperCertificates").and_then(Value::as_array)
        .is_some_and(|l| l.iter().any(|c| c.as_data() == Some(certificate)));
    if !listed {
        return Err("the profile isn't for this certificate".into());
    }
    let public = rsa::RsaPublicKey::try_from(cert.tbs_certificate.subject_public_key_info.owned_to_ref())
        .map_err(|_| "the certificate's key can't be read".to_string())?;
    if public.n() != key.n() {
        return Err("the key isn't the certificate's".into());
    }

    let mut candidates: Vec<Certificate> = profile.certificate_chain_der().iter().filter_map(|c| Certificate::from_der(c).ok()).collect();
    for c in [&include_bytes!("AppleWWDRCAG3.cer")[..], &include_bytes!("apple_root.cer")[..]] {
        candidates.push(Certificate::from_der(c).map_err(|e| e.to_string())?);
    }
    let chain = chain(&cert, &candidates)?;
    Ok((profile, RustCryptoCmsSigner::new(key, cert, chain)))
}

pub fn sign(app: &Path, bundle_id: &str, key: &[u8], certificate: &[u8], profile_data: &[u8]) -> Result<(), String> {
    let (profile, signer) = signer(key, certificate, profile_data)?;
    let team = profile.team_id().to_string();
    // The profile must be this app's: iOS would refuse anything else, after the running app was already stopped.
    let allowed = profile.entitlements().get("application-identifier").and_then(Value::as_string).unwrap_or_default();
    if allowed != format!("{team}.{bundle_id}") {
        return Err(format!("the profile is for {allowed}, not for {bundle_id}"));
    }

    // This iPhone's identifiers, as every install so far gave them: the app's own, and it before the extensions' ends.
    let base = id(&info(app)?)?;
    let mut bundles = vec![app.to_path_buf()];
    if let Ok(list) = fs::read_dir(app.join("PlugIns")) {
        bundles.extend(list.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "appex")));
    }
    let mut ids = Vec::new();
    for b in &bundles {
        let mut d = info(b)?;
        let old = id(&d)?;
        let end = old.strip_prefix(&base).ok_or_else(|| format!("{old} isn't one of {base}'s"))?;
        let new = format!("{bundle_id}{end}");
        d.insert("CFBundleIdentifier".into(), Value::String(new.clone()));
        if let Some(Value::Array(tasks)) = d.get_mut("BGTaskSchedulerPermittedIdentifiers") {
            for t in tasks.iter_mut() {
                if let Some(rest) = t.as_string().and_then(|s| s.strip_prefix(&base)) {
                    *t = Value::String(format!("{bundle_id}{rest}"));
                }
            }
        }
        let p = b.join("Info.plist");
        Value::Dictionary(d).to_file_binary(&p).map_err(|e| at(&p, e))?;
        ids.push(new);
    }

    let mut settings = BundleSigningSettings::new(&team, profile.entitlements().clone(), Some(&signer));
    settings.embedded_mobileprovision = Some(profile_data);
    for i in &ids {
        settings.embedded_mobileprovisions_by_bundle_id.insert(i.clone(), profile_data);
        settings.entitlements_by_bundle_id.insert(i.clone(), profile.entitlements().clone());
    }
    sign_bundle(app, &settings).map_err(|e| format!("signing: {e}"))
}

/// A library signed in place, for the running app to open (iOS asks that it be of the app's own team).
pub fn sign_library(file: &Path, identifier: &str, key: &[u8], certificate: &[u8], profile_data: &[u8]) -> Result<(), String> {
    let (profile, signer) = signer(key, certificate, profile_data)?;
    let none = Dictionary::new();
    let config = MachOSigningConfig::new(identifier, profile.team_id(), &none, Some(&signer));
    let new = file.with_extension("signing");
    fs::copy(file, &new).map_err(|e| at(&new, e))?;
    sign_macho_file(&new, &config).map_err(|e| format!("signing: {e}"))?;
    // A file of its own, never one iOS may already have looked at.
    fs::rename(&new, file).map_err(|e| at(file, e))
}

/// Every library of the signed app shown to iOS as it will be when it opens them: an update it would refuse is stopped
/// here, while the running app is still whole.
#[cfg(target_vendor = "apple")]
pub fn check(app: &Path) -> Result<(), String> {
    fn walk(folder: &Path, out: &mut Vec<PathBuf>) -> std::io::Result<()> {
        for e in fs::read_dir(folder)? {
            let p = e?.path();
            if p.is_dir() {
                walk(&p, out)?;
            } else {
                out.push(p);
            }
        }
        Ok(())
    }
    #[repr(C)]
    struct Signatures {
        file_start: libc::off_t,
        blob_start: *mut std::ffi::c_void,
        blob_size: usize,
        source: [u64; 8], // fs_fsignatures and what later systems add
    }
    const F_ADDFILESIGS_RETURN: i32 = 97;
    let mut files = Vec::new();
    walk(app, &mut files).map_err(|e| at(app, e))?;
    let mut seen = 0;
    for p in files {
        let d = fs::read(&p).map_err(|e| at(&p, e))?;
        // Libraries only: the kernel takes a program's signature from nowhere but its launch (ubc_cs_blob_add's
        // CS_EXECSEG_MAIN_BINARY). The programs' are for iOS's installer to judge, before it replaces anything.
        if d.len() < 32 || d[..4] != [0xcf, 0xfa, 0xed, 0xfe] || d[12] == 2 {
            continue;
        }
        let word = |o: usize| u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]]) as usize;
        let mut o = 32;
        let mut place = None;
        for _ in 0..word(16) {
            if o + 16 > d.len() {
                break;
            }
            if word(o) == 0x1d {
                place = Some((word(o + 8), word(o + 12)));
            }
            o += word(o + 4).max(8);
        }
        let (start, size) = place.ok_or_else(|| at(&p, "it has no signature"))?;
        let f = fs::File::open(&p).map_err(|e| at(&p, e))?;
        use std::os::fd::AsRawFd;
        let mut s = Signatures { file_start: 0, blob_start: start as *mut _, blob_size: size, source: [0; 8] };
        if unsafe { libc::fcntl(f.as_raw_fd(), F_ADDFILESIGS_RETURN, &mut s) } < 0 {
            return Err(at(&p, format!("iOS refuses its signature ({})", std::io::Error::last_os_error())));
        }
        seen += 1;
    }
    if seen == 0 { Err("the app has no library".into()) } else { Ok(()) }
}

/// The certificates from the signer's issuer up to a root.
fn chain(cert: &Certificate, candidates: &[Certificate]) -> Result<Vec<Certificate>, String> {
    let mut out: Vec<Certificate> = Vec::new();
    let mut of = cert.clone();
    while of.tbs_certificate.issuer != of.tbs_certificate.subject {
        let next = candidates.iter().find(|c| c.tbs_certificate.subject == of.tbs_certificate.issuer)
            .ok_or_else(|| format!("no certificate of {}", of.tbs_certificate.issuer))?;
        if out.len() > 5 {
            return Err("the certificate chain has no end".into());
        }
        out.push(next.clone());
        of = next.clone();
    }
    Ok(out)
}
