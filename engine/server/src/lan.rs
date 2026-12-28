//! Explicit private-network mode. Every request, including static files and
//! health checks, authenticates the client before any HTTP bytes are handled.
use crate::{ServerState, http};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject};
use rustls::server::WebPkiClientVerifier;
use rustls::{RootCertStore, ServerConfig, ServerConnection, StreamOwned};
use std::fs::File;
use std::io::{self, Read, Write};
use std::net::{IpAddr, Shutdown, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;
use zeroize::Zeroizing;

const MAX_PEM_BYTES: u64 = 256 * 1024;

#[derive(Clone, Debug)]
pub struct LanIdentity {
    pub certificate: PathBuf,
    pub private_key: PathBuf,
    pub client_ca: PathBuf,
}

pub(super) fn local_ip(ip: IpAddr) -> bool {
    ip.is_loopback()
        || match ip {
            IpAddr::V4(ip) => ip.is_private(),
            IpAddr::V6(ip) => ip.is_unique_local(),
        }
}

pub(super) fn bind_address(value: &str) -> Result<SocketAddr, String> {
    value
        .parse::<SocketAddr>()
        .ok()
        .filter(|addr| {
            (addr.ip().is_unspecified() || local_ip(addr.ip())) && addr.to_string() == value
        })
        .ok_or_else(|| "--lan requires a private IP address, loopback or wildcard and port.".into())
}

fn read_pem(path: &Path) -> Result<Zeroizing<Vec<u8>>, String> {
    let file = File::open(path).map_err(|_| "Cannot open a LAN identity file.")?;
    if !file.metadata().is_ok_and(|info| info.is_file()) {
        return Err("Expected a regular LAN identity file.".into());
    }
    let mut bytes = Zeroizing::new(Vec::new());
    file.take(MAX_PEM_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "Cannot read a LAN identity file.")?;
    if bytes.is_empty() || bytes.len() as u64 > MAX_PEM_BYTES {
        return Err("Invalid LAN identity file size.".into());
    }
    Ok(bytes)
}

fn certificates(path: &Path) -> Result<Vec<CertificateDer<'static>>, String> {
    let bytes = read_pem(path)?;
    CertificateDer::pem_slice_iter(&bytes)
        .collect::<Result<Vec<_>, _>>()
        .ok()
        .filter(|chain| !chain.is_empty())
        .ok_or_else(|| "Invalid LAN certificate file.".into())
}

pub(super) struct LanTls(Arc<ServerConfig>);

impl LanTls {
    pub(super) fn new(identity: &LanIdentity, web_root: Option<&Path>) -> Result<Self, String> {
        if let Some(root) = web_root {
            let root = root.canonicalize().map_err(|_| "Invalid web root.")?;
            let key = identity
                .private_key
                .canonicalize()
                .map_err(|_| "Invalid LAN private key path.")?;
            if key.starts_with(root) {
                return Err("Store the LAN private key outside the web root.".into());
            }
        }
        let mut roots = RootCertStore::empty();
        for certificate in certificates(&identity.client_ca)? {
            roots
                .add(certificate)
                .map_err(|_| "Invalid LAN client authority.")?;
        }
        let provider = Arc::new(omnira_source_host::http::tls_provider());
        let clients = WebPkiClientVerifier::builder_with_provider(roots.into(), provider.clone())
            .build()
            .map_err(|_| "Cannot verify LAN clients.")?;
        let chain = certificates(&identity.certificate)?;
        let key = PrivateKeyDer::from_pem_slice(&read_pem(&identity.private_key)?)
            .map_err(|_| "Invalid LAN private key.")?;
        let tls = ServerConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .map_err(|_| "Cannot initialize LAN protocols.")?
            .with_client_cert_verifier(clients)
            .with_single_cert(chain, key)
            .map_err(|_| "Invalid LAN server identity.")?;
        Ok(Self(Arc::new(tls)))
    }

    pub(super) fn serve(&self, mut socket: &TcpStream, state: &ServerState) -> io::Result<()> {
        let session = ServerConnection::new(self.0.clone()).map_err(io::Error::other)?;
        let mut stream = StreamOwned::new(session, socket);
        http::exchange(&mut stream, socket, state)?;
        stream.conn.send_close_notify();
        stream.flush()?;
        // A 403 can leave a body in flight. On Windows an immediate close
        // can reset the connection and lose the reply (RFC 9112 §9.6).
        // Half-close first, then discard a bounded transport tail. No more
        // TLS or HTTP input is processed, even if a peer keeps sending.
        if socket.shutdown(Shutdown::Write).is_ok()
            && socket
                .set_read_timeout(Some(Duration::from_millis(50)))
                .is_ok()
        {
            let mut tail = [0; 8192];
            for _ in 0..4 {
                if !matches!(socket.read(&mut tail), Ok(1..)) {
                    break;
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remote_player_redirects_are_denied_before_reading_ticket_or_decision() {
        use crate::{ServerConfig as AppConfig, rpc};
        use serde_json::json;

        let temp = tempfile::tempdir().expect("isolated profile");
        let mut state = ServerState::new(AppConfig::new(temp.path())).expect("state");
        // Exercise the real dispatch guard. No socket or certificate is needed,
        // and this empty resolver cannot complete a TLS handshake.
        let tls =
            ServerConfig::builder_with_provider(Arc::new(omnira_source_host::http::tls_provider()))
                .with_safe_default_protocol_versions()
                .expect("protocols")
                .with_no_client_auth()
                .with_cert_resolver(Arc::new(rustls::server::ResolvesServerCertUsingSni::new()));
        state.lan_tls = Some(LanTls(Arc::new(tls)));
        for method in ["video_redirect_origin", "video_redirect_decision"] {
            for params in [
                json!({}),
                json!({"ticket":false}),
                json!({"ticket":"forged","origin":"https://cdn.example.test","approved":true}),
            ] {
                assert_eq!(
                    rpc::envelope(&state, method, &params),
                    json!({"ok":false,"error":"video.unsupported"}),
                    "{method}"
                );
            }
        }
    }

    #[test]
    fn restricts_listeners_and_peers_to_local_networks() {
        for value in [
            "127.0.0.1:0",
            "[::1]:8000",
            "192.168.1.1:5",
            "172.20.1.2:90",
            "10.1.0.2:80",
            "[fd00::1]:404",
        ] {
            assert!(local_ip(bind_address(value).expect("private").ip()));
        }
        for value in ["0.0.0.0:8787", "[::]:8744"] {
            assert!(!local_ip(bind_address(value).expect("wildcard").ip()));
        }
        for value in [
            "service.example:443",
            "198.51.100.1:80",
            "[2001:db8::1]:8080",
            "[::ffff:10.1.2.3]:80",
            "169.254.1.2:90",
        ] {
            assert!(bind_address(value).is_err());
        }
    }
}
