// SPDX-License-Identifier: GPL-2.0-or-later
//! Signs a made-up Zereth with a made-up certificate. HENGE_TEST_MACHO: any arm64 Mach-O (StikJIT's), else nothing runs.
use std::ffi::c_void;
use std::io::Write;
use std::path::Path;
use std::process::Command;
use zereth_update::{Report, sign};

extern "C" fn quiet(_: i32, _: f64, _: *mut c_void) {}

fn openssl(dir: &Path, args: &[&str]) {
    let o = Command::new("openssl").args(args).current_dir(dir).output().unwrap();
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
}

fn info(id: &str, exe: &str, tasks: bool) -> Vec<u8> {
    let mut d = plist::Dictionary::new();
    d.insert("CFBundleIdentifier".into(), id.into());
    d.insert("CFBundleExecutable".into(), exe.into());
    if tasks {
        d.insert("BGTaskSchedulerPermittedIdentifiers".into(), plist::Value::Array(vec![format!("{id}.pairing.*").into()]));
    }
    let mut out = Vec::new();
    plist::Value::Dictionary(d).to_writer_binary(&mut out).unwrap();
    out
}

#[test]
fn signs_as_this_iphone() {
    let Ok(macho) = std::env::var("HENGE_TEST_MACHO") else { return };
    let macho = std::fs::read(macho).unwrap();
    let dir = std::env::temp_dir().join(format!("zereth-update-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    openssl(&dir, &["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-subj", "/CN=Test CA", "-days", "9"]);
    openssl(&dir, &["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "me.key", "-out", "me.csr", "-subj", "/CN=Apple Development: Test/OU=TEAM"]);
    openssl(&dir, &["x509", "-req", "-in", "me.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-out", "me.pem", "-days", "9"]);
    openssl(&dir, &["x509", "-in", "me.pem", "-outform", "DER", "-out", "me.der"]);
    openssl(&dir, &["rsa", "-in", "me.key", "-traditional", "-outform", "DER", "-out", "key.der"]);
    let read = |n: &str| std::fs::read(dir.join(n)).unwrap();

    let mut rights = plist::Dictionary::new();
    rights.insert("application-identifier".into(), "TEAM.a.b.TEAM".into());
    rights.insert("get-task-allow".into(), true.into());
    let mut p = plist::Dictionary::new();
    p.insert("TeamIdentifier".into(), plist::Value::Array(vec!["TEAM".into()]));
    p.insert("Entitlements".into(), rights.into());
    p.insert("DeveloperCertificates".into(), plist::Value::Array(vec![plist::Value::Data(read("me.der"))]));
    plist::Value::Dictionary(p).to_file_xml(dir.join("p.plist")).unwrap();
    openssl(&dir, &["cms", "-sign", "-nodetach", "-binary", "-in", "p.plist", "-signer", "ca.pem", "-inkey", "ca.key", "-outform", "DER", "-out", "p.der"]);

    let ipa = dir.join("a.ipa");
    let mut z = zip::ZipWriter::new(std::fs::File::create(&ipa).unwrap());
    let o = zip::write::SimpleFileOptions::default().unix_permissions(0o755);
    let app = "Payload/Henge.app";
    for (name, data) in [
        (format!("{app}/Info.plist"), info("a.b", "Henge", true)),
        (format!("{app}/Henge"), macho.clone()),
        (format!("{app}/fr.lproj/InfoPlist.strings"), b"x".to_vec()),
        (format!("{app}/Frameworks/libone.dylib"), macho.clone()),
        (format!("{app}/Frameworks/S.framework/Info.plist"), info("a.b.S", "S", false)),
        (format!("{app}/Frameworks/S.framework/S"), macho.clone()),
        (format!("{app}/PlugIns/H.appex/Info.plist"), info("a.b.Helper", "H", false)),
        (format!("{app}/PlugIns/H.appex/H"), macho.clone()),
    ] {
        z.start_file(name, o).unwrap();
        z.write_all(&data).unwrap();
    }
    z.finish().unwrap();

    let report = Report::new(quiet, std::ptr::null_mut());
    let out = dir.join("out");
    let made = sign::unpack(&ipa, &out, &report).unwrap();
    // Another certificate's key, or another app's profile, is refused before anything is touched.
    assert!(sign::sign(&made, "a.c", &read("key.der"), &read("me.der"), &read("p.der")).is_err());
    sign::sign(&made, "a.b.TEAM", &read("key.der"), &read("me.der"), &read("p.der")).unwrap();

    let id = |p: &str| plist::Value::from_file(made.join(p)).unwrap().as_dictionary().unwrap()["CFBundleIdentifier"].as_string().unwrap().to_string();
    assert_eq!(id("Info.plist"), "a.b.TEAM");
    assert_eq!(id("PlugIns/H.appex/Info.plist"), "a.b.TEAM.Helper");
    assert_eq!(id("Frameworks/S.framework/Info.plist"), "a.b.S");
    let main = plist::Value::from_file(made.join("Info.plist")).unwrap();
    assert_eq!(main.as_dictionary().unwrap()["BGTaskSchedulerPermittedIdentifiers"].as_array().unwrap()[0].as_string(), Some("a.b.TEAM.pairing.*"));
    for f in ["embedded.mobileprovision", "PlugIns/H.appex/embedded.mobileprovision", "_CodeSignature/CodeResources", "PlugIns/H.appex/_CodeSignature/CodeResources"] {
        assert!(made.join(f).exists(), "{f}");
    }
    assert!(!made.join("Frameworks/S.framework/embedded.mobileprovision").exists());
    for f in ["Henge", "Frameworks/libone.dylib", "Frameworks/S.framework/S", "PlugIns/H.appex/H"] {
        let d = std::fs::read(made.join(f)).unwrap();
        assert!(d.windows(24).any(|w| w == b"Apple Development: Test\0" || w.starts_with(b"Apple Development: Test")), "{f} isn't signed with the certificate");
    }
    let main = std::fs::read(made.join("Henge")).unwrap();
    assert!(main.windows(13).any(|w| w == b"TEAM.a.b.TEAM"));
    std::fs::remove_dir_all(&dir).unwrap();
}
