//! One invitation, one receiver. Discovery only echoes a random query.
//! The invitation is a fresh 128-bit key shared out of band. The listener
//! accepts a proof of possession before sending the sealed snapshot.
use super::peer::{DENIED, INVALID, IO, LIMIT, Result};
use crate::domain::peer_sync::{PeerOffer, PeerReceiveProgress};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ring::aead::{AES_128_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
use std::collections::BTreeSet;
use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, Shutdown, SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

const MAGIC: &[u8; 8] = b"NR-POS01";
const QUERY: &[u8; 8] = b"NR-ASK01";
const HERE: &[u8; 8] = b"NR-LAN01";
const TIMEOUT: Duration = Duration::from_secs(4);
const TTL: Duration = Duration::from_secs(120);
const MAX_FRAME: usize = 256 * 1024;
type Bytes = Zeroizing<Vec<u8>>;

pub(super) fn random<const N: usize>() -> Result<[u8; N]> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|_| IO)?;
    Ok(bytes)
}

pub(super) fn private(text: &str) -> Result<Ipv4Addr> {
    text.parse::<Ipv4Addr>()
        .ok()
        .filter(Ipv4Addr::is_private)
        .filter(|ip| ip.to_string() == text)
        .ok_or_else(|| INVALID.into())
}

fn key(secret: &[u8]) -> Result<LessSafeKey> {
    UnboundKey::new(&AES_128_GCM, secret)
        .map(LessSafeKey::new)
        .map_err(|_| INVALID.into())
}

fn receive_exact(socket: &mut TcpStream, buf: &mut [u8]) -> Result<()> {
    receive_counted(socket, buf, |_| {})
}

fn receive_counted(
    socket: &mut TcpStream,
    mut buf: &mut [u8],
    mut received: impl FnMut(usize),
) -> Result<()> {
    let end = Instant::now() + TIMEOUT;
    while !buf.is_empty() {
        let remaining = end.checked_duration_since(Instant::now()).ok_or(IO)?;
        socket.set_read_timeout(Some(remaining)).map_err(|_| IO)?;
        let n = socket.read(buf).map_err(|_| IO)?;
        if n == 0 {
            return Err(IO.into());
        }
        received(n);
        buf = &mut buf[n..];
    }
    Ok(())
}

fn context(server: &[u8; 16], client: &[u8; 12]) -> Vec<u8> {
    [MAGIC.as_slice(), server.as_slice(), client.as_slice()].concat()
}

fn serve(socket: &mut TcpStream, secret: &LessSafeKey, payload: &[u8], live: &Live) -> Result<()> {
    socket.set_write_timeout(Some(TIMEOUT)).map_err(|_| IO)?;
    let server = random::<16>()?;
    socket
        .write_all(&[MAGIC.as_slice(), &server].concat())
        .map_err(|_| IO)?;
    let mut proof = [0u8; 28];
    receive_exact(socket, &mut proof)?;
    let (client, tag) = proof.split_first_chunk_mut::<12>().ok_or(DENIED)?;
    if client[0] != 0 {
        return Err(DENIED.into());
    }
    let aad = context(&server, client);
    secret
        .open_in_place(
            Nonce::assume_unique_for_key(*client),
            Aad::from(aad.as_slice()),
            tag,
        )
        .map_err(|_| DENIED)?;
    if !live.ready() {
        return Err(DENIED.into());
    }
    // Disjoint nonce spaces for the empty proof and the one snapshot.
    let mut nonce = random::<12>()?;
    nonce[0] = 1;
    let mut frame = Zeroizing::new(payload.to_vec());
    secret
        .seal_in_place_append_tag(
            Nonce::assume_unique_for_key(nonce),
            Aad::from(aad.as_slice()),
            &mut *frame,
        )
        .map_err(|_| IO)?;
    if !live.ready() {
        return Err(DENIED.into());
    }
    socket
        .write_all(&(frame.len() as u32).to_be_bytes())
        .map_err(|_| IO)?;
    socket.write_all(&nonce).map_err(|_| IO)?;
    socket.write_all(&frame).map_err(|_| IO)?;
    Ok(())
}

/// The receiving worker owns the stream. Its only shared handle is used to
/// interrupt a blocked read, and is released before local review matching.
#[derive(Default)]
pub(super) struct Receiver {
    stopped: AtomicBool,
    socket: Mutex<Option<TcpStream>>,
    received: AtomicU32,
    total: AtomicU32,
}

impl Receiver {
    pub(super) fn stopped(&self) -> bool {
        self.stopped.load(Ordering::Acquire)
    }

    pub(super) fn progress(&self) -> PeerReceiveProgress {
        PeerReceiveProgress {
            received: self.received.load(Ordering::Acquire),
            total: self.total.load(Ordering::Acquire),
        }
    }

    fn attach(&self, stream: &TcpStream) -> Result<()> {
        let mut slot = self.socket.lock().map_err(|_| IO)?;
        if self.stopped() {
            return Err(IO.into());
        }
        *slot = Some(stream.try_clone().map_err(|_| IO)?);
        Ok(())
    }

    pub(super) fn stop(&self) {
        self.stopped.store(true, Ordering::Release);
        if let Ok(mut slot) = self.socket.lock()
            && let Some(socket) = slot.take()
        {
            let _ = socket.shutdown(Shutdown::Both);
        }
    }
}

pub(super) fn receive(
    ip: Ipv4Addr,
    port: u16,
    code: String,
    receiver: &Receiver,
) -> Result<Bytes> {
    let code = Zeroizing::new(code);
    if code.len() != 22 {
        return Err(INVALID.into());
    }
    let raw = Zeroizing::new(
        URL_SAFE_NO_PAD
            .decode(code.as_bytes())
            .map_err(|_| INVALID)?,
    );
    let secret = key(&raw)?;
    if receiver.stopped() {
        return Err(IO.into());
    }
    let mut socket =
        TcpStream::connect_timeout(&SocketAddr::new(ip.into(), port), TIMEOUT).map_err(|_| IO)?;
    receiver.attach(&socket)?;
    socket.set_write_timeout(Some(TIMEOUT)).map_err(|_| IO)?;
    let mut hello = [0u8; 24];
    receive_exact(&mut socket, &mut hello)?;
    let server: &[u8; 16] = hello
        .strip_prefix(MAGIC)
        .and_then(|b| b.try_into().ok())
        .ok_or(DENIED)?;
    let mut client = random::<12>()?;
    client[0] = 0;
    let aad = context(server, &client);
    let mut proof = Vec::new();
    secret
        .seal_in_place_append_tag(
            Nonce::assume_unique_for_key(client),
            Aad::from(aad.as_slice()),
            &mut proof,
        )
        .map_err(|_| IO)?;
    socket
        .write_all(&[client.as_slice(), &proof].concat())
        .map_err(|_| IO)?;
    let mut size = [0; 4];
    receive_exact(&mut socket, &mut size).map_err(|_| DENIED)?;
    let n = u32::from_be_bytes(size) as usize;
    if !(16..=MAX_FRAME).contains(&n) {
        return Err(INVALID.into());
    }
    receiver.total.store(n as u32, Ordering::Release);
    let mut nonce = [0u8; 12];
    receive_exact(&mut socket, &mut nonce)?;
    if nonce[0] != 1 {
        return Err(DENIED.into());
    }
    let mut bytes = Zeroizing::new(vec![0u8; n]);
    receive_counted(&mut socket, &mut bytes, |count| {
        receiver.received.fetch_add(count as u32, Ordering::Release);
    })?;
    drop(receiver.socket.lock().map_err(|_| IO)?.take());
    let len = secret
        .open_in_place(
            Nonce::assume_unique_for_key(nonce),
            Aad::from(aad.as_slice()),
            &mut bytes,
        )
        .map_err(|_| DENIED)?
        .len();
    bytes.truncate(len);
    Ok(bytes)
}

struct Live {
    db: String,
    id: String,
    until: Instant,
    stopped: std::sync::atomic::AtomicBool,
    socket: Mutex<Option<TcpStream>>,
}

impl Live {
    fn ready(&self) -> bool {
        !self.stopped.load(std::sync::atomic::Ordering::Acquire) && Instant::now() < self.until
    }

    fn stop(&self) {
        self.stopped
            .store(true, std::sync::atomic::Ordering::Release);
        if let Ok(mut slot) = self.socket.lock()
            && let Some(socket) = slot.take()
        {
            let _ = socket.shutdown(Shutdown::Both);
        }
    }
}

static ACTIVE: Mutex<Option<Arc<Live>>> = Mutex::new(None);

pub(super) fn status(db: &str, id: &str, stop: bool) -> Result<bool> {
    let mut slot = ACTIVE.lock().map_err(|_| IO)?;
    let Some(live) = slot.as_ref().filter(|v| v.db == db && v.id == id) else {
        return Ok(false);
    };
    if stop || !live.ready() {
        live.stop();
        *slot = None;
        return Ok(false);
    }
    Ok(true)
}

pub(crate) fn close(db: &str) {
    if let Ok(mut slot) = ACTIVE.lock()
        && let Some(live) = slot.as_ref().filter(|v| v.db == db)
    {
        live.stop();
        *slot = None;
    }
}

fn local_route(port: u16) -> Option<String> {
    // Ask the OS which local interface it would use. No datagram is sent.
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    socket.set_broadcast(true).ok()?;
    socket.connect((Ipv4Addr::BROADCAST, port)).ok()?;
    match socket.local_addr().ok()?.ip() {
        IpAddr::V4(ip) if ip.is_private() => Some(ip.to_string()),
        _ => None,
    }
}

pub(super) fn discover(port: u16) -> Result<Vec<String>> {
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).map_err(|_| IO)?;
    socket.set_broadcast(true).map_err(|_| IO)?;
    socket.set_ttl(1).map_err(|_| IO)?;
    socket
        .set_read_timeout(Some(Duration::from_millis(220)))
        .map_err(|_| IO)?;
    let query = random::<16>()?;
    let request = [QUERY.as_slice(), &query].concat();
    let reply = [HERE.as_slice(), &query].concat();
    let mut found = BTreeSet::new();
    let mut bytes = [0u8; 25];
    // Single broadcast per explicit refresh. No subnet scanning or polling.
    socket
        .send_to(&request, (Ipv4Addr::BROADCAST, port))
        .map_err(|_| IO)?;
    let end = Instant::now() + Duration::from_secs(2);
    for _ in 0..96 {
        if Instant::now() >= end || found.len() >= 16 {
            break;
        }
        if let Ok((size, SocketAddr::V4(addr))) = socket.recv_from(&mut bytes)
            && bytes[..size] == reply
            && addr.ip().is_private()
            && addr.port() == port
        {
            found.insert(addr.ip().to_string());
        }
    }
    Ok(found.into_iter().collect())
}

fn answer(socket: &UdpSocket) {
    let mut query = [0u8; 25];
    if let Ok((24, SocketAddr::V4(from))) = socket.recv_from(&mut query)
        && from.ip().is_private()
        && query.starts_with(QUERY)
        && from.port() >= 1024
    {
        query[..8].copy_from_slice(HERE);
        let _ = socket.send_to(&query[..24], from);
    }
}

fn listen(
    live: Arc<Live>,
    listener: TcpListener,
    udp: Option<UdpSocket>,
    secret: LessSafeKey,
    payload: Bytes,
) {
    let mut failures = 0;
    while live.ready() && failures < 8 {
        if let Some(socket) = udp.as_ref() {
            answer(socket);
        }
        match listener.accept() {
            Ok((mut socket, SocketAddr::V4(peer))) if peer.ip().is_private() => {
                let Ok(copy) = socket.try_clone() else {
                    break;
                };
                if let Ok(mut slot) = live.socket.lock() {
                    if !live.ready() {
                        break;
                    }
                    *slot = Some(copy);
                } else {
                    break;
                }
                let sent = serve(&mut socket, &secret, &payload, &live).is_ok();
                if let Ok(mut slot) = live.socket.lock() {
                    *slot = None;
                }
                if sent {
                    break;
                }
                failures += 1;
            }
            Err(err) if err.kind() != std::io::ErrorKind::WouldBlock => break,
            _ => {}
        }
        thread::sleep(Duration::from_millis(150));
    }
    live.stop();
    let _ = status(&live.db, &live.id, true);
}

pub(super) fn start(db: &str, port: u16, count: u32, payload: Bytes) -> Result<PeerOffer> {
    if payload.len() + 16 > MAX_FRAME {
        return Err(LIMIT.into());
    }
    let mut slot = ACTIVE.lock().map_err(|_| IO)?;
    if slot.as_ref().is_some_and(|s| s.ready()) {
        return Err("cloud.peerBusy".into());
    }
    let listener =
        TcpListener::bind((Ipv4Addr::UNSPECIFIED, port)).map_err(|_| "cloud.peerBusy")?;
    listener.set_nonblocking(true).map_err(|_| IO)?;
    // Some networks block discovery. Pairing by private address still works.
    let udp = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, port))
        .ok()
        .filter(|s| s.set_nonblocking(true).is_ok());
    let raw = Zeroizing::new(random::<16>()?);
    let secret = key(&*raw)?;
    let live = Arc::new(Live {
        db: db.to_owned(),
        id: URL_SAFE_NO_PAD.encode(random::<16>()?),
        until: Instant::now() + TTL,
        stopped: std::sync::atomic::AtomicBool::new(false),
        socket: Mutex::new(None),
    });
    let offer = PeerOffer {
        id: live.id.clone(),
        code: URL_SAFE_NO_PAD.encode(raw.as_slice()),
        address: local_route(port),
        count,
    };
    let owner = live.clone();
    thread::Builder::new()
        .name("reader-transfer".into())
        .spawn(move || listen(owner, listener, udp, secret, payload))
        .map_err(|_| IO)?;
    *slot = Some(live);
    Ok(offer)
}
