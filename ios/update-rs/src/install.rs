// SPDX-License-Identifier: GPL-2.0-or-later
//! The signed app sent to iOS's installer, through the tunnel the phone's own pairing opens (as StikJIT's).

use crate::Report;
use idevice::afc::{AfcClient, opcode::AfcFopenMode};
use idevice::installation_proxy::InstallationProxyClient;
use idevice::remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native};
use idevice::rsd::RsdHandshake;
use idevice::tcp::{adapter::Adapter, handle::AdapterHandle};
use idevice::RsdService;
use std::net::{IpAddr, SocketAddr};
use std::path::{Path, PathBuf};
use std::time::Duration;
use tokio::net::TcpStream;
use tokio::time::timeout;

const HOST: &str = "zereth";
const PATIENCE: Duration = Duration::from_secs(8);

pub fn run(app: Option<&Path>, pairing: &[u8], address: &str, ports: &[u16], report: Report) -> Result<(), String> {
    #[allow(deprecated)]
    let _ = rustls::crypto::ring::default_provider().install_default();
    let address: IpAddr = address.parse().map_err(|_| format!("{address} isn't an address"))?;
    let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).thread_stack_size(crate::STACK).enable_all().build().map_err(|e| e.to_string())?;
    let done = runtime.block_on(async {
        report.say(2, 0.0);
        let mut last = "no port to try".to_string();
        for (i, port) in ports.iter().enumerate() {
            match tunnel(SocketAddr::new(address, *port), pairing).await {
                Ok((mut adapter, mut handshake)) => {
                    report.say(2, 1.0);
                    return match app {
                        Some(app) => send(&mut adapter, &mut handshake, app, &report).await,
                        None => InstallationProxyClient::connect_rsd(&mut adapter, &mut handshake).await.map(|_| ())
                            .map_err(|e| format!("iOS's installer: {e}")),
                    };
                }
                Err(e) => last = format!("port {port}: {e}"),
            }
            report.say(2, (i + 1) as f64 / ports.len() as f64);
        }
        Err(last)
    });
    runtime.shutdown_timeout(Duration::from_millis(500));
    done
}

async fn tunnel(at: SocketAddr, pairing: &[u8]) -> Result<(AdapterHandle, RsdHandshake), String> {
    let mut file = RpPairingFile::from_bytes(pairing).map_err(|e| format!("the pairing: {e}"))?;
    let stream = timeout(PATIENCE, TcpStream::connect(at)).await.map_err(|_| "no answer".to_string())?.map_err(|e| e.to_string())?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), HOST);
    // Verified, never paired anew: that would put a code on the iPhone's screen.
    timeout(PATIENCE, async {
        client.attempt_pair_verify().await?;
        client.validate_pairing(&mut file).await
    }).await.map_err(|_| "the pairing got no answer".to_string())?.map_err(|e| format!("the pairing was refused: {e}"))?;

    timeout(PATIENCE * 2, async {
        let mut to = at;
        to.set_port(client.create_tcp_listener().await.map_err(|e| e.to_string())?);
        let stream = TcpStream::connect(to).await.map_err(|e| format!("the tunnel: {e}"))?;
        let tunnel = connect_tls_psk_tunnel_native(stream, client.encryption_key()).await.map_err(|e| format!("the tunnel: {e}"))?;
        let ours: IpAddr = tunnel.info.client_address.parse().map_err(|_| "the tunnel's address".to_string())?;
        let theirs: IpAddr = tunnel.info.server_address.parse().map_err(|_| "the tunnel's address".to_string())?;
        let (mtu, port) = (tunnel.info.mtu as usize, tunnel.info.server_rsd_port);
        let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), ours, theirs);
        adapter.set_mss(mtu.clamp(1280, 8192) - 60);
        let mut adapter = adapter.to_async_handle();
        let stream = adapter.connect(port).await.map_err(|e| format!("the phone's services: {e}"))?;
        let handshake = RsdHandshake::new(stream).await.map_err(|e| format!("the phone's services: {e}"))?;
        Ok((adapter, handshake))
    }).await.map_err(|_| "the tunnel got no answer".to_string())?
}

fn files(folder: &Path, under: &str, out: &mut Vec<(PathBuf, String, bool, u64)>) -> Result<(), String> {
    for entry in std::fs::read_dir(folder).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        let meta = entry.metadata().map_err(|e| e.to_string())?;
        let name = format!("{under}/{}", entry.file_name().to_string_lossy());
        out.push((entry.path(), name.clone(), meta.is_dir(), meta.len()));
        if meta.is_dir() {
            files(&entry.path(), &name, out)?;
        }
    }
    Ok(())
}

async fn send(adapter: &mut AdapterHandle, handshake: &mut RsdHandshake, app: &Path, report: &Report) -> Result<(), String> {
    let to = "PublicStaging/Zereth.app".to_string();
    let mut list = Vec::new();
    files(app, &to, &mut list)?;
    let total: u64 = list.iter().filter(|f| !f.2).map(|f| f.3).sum::<u64>().max(1);
    let mut afc = AfcClient::connect_rsd(adapter, handshake).await.map_err(|e| format!("the phone's files: {e}"))?;
    let _ = afc.mk_dir("PublicStaging").await;
    // What an update that was cut short left there.
    let _ = afc.remove_all(to.clone()).await;
    afc.mk_dir(to.clone()).await.map_err(|e| format!("the phone's files: {e}"))?;
    let mut sent = 0u64;
    for (path, name, folder, _) in &list {
        if *folder {
            afc.mk_dir(name.clone()).await.map_err(|e| format!("{name}: {e}"))?;
            continue;
        }
        let data = std::fs::read(path).map_err(|e| format!("{name}: {e}"))?;
        let mut file = afc.open(name.clone(), AfcFopenMode::WrOnly).await.map_err(|e| format!("{name}: {e}"))?;
        let mut wrote = Ok(());
        for chunk in data.chunks(1 << 20) {
            wrote = file.write_entire(chunk).await;
            if wrote.is_err() {
                break;
            }
            sent += chunk.len() as u64;
            report.say(3, sent as f64 / total as f64);
        }
        let closed = file.close().await;
        wrote.and(closed).map_err(|e| format!("{name}: {e}"))?;
    }
    report.say(4, 0.0);
    let mut installer = InstallationProxyClient::connect_rsd(adapter, handshake).await.map_err(|e| format!("iOS's installer: {e}"))?;
    let mut options = plist::Dictionary::new();
    options.insert("PackageType".into(), "Developer".into());
    let say = *report;
    installer.install_with_callback(to, Some(plist::Value::Dictionary(options)),
        move |(percent, _): (u64, ())| {
            say.say(4, percent as f64 / 100.0);
            std::future::ready(())
        }, ())
        .await.map_err(|e| format!("iOS refused the update: {e}"))
}
