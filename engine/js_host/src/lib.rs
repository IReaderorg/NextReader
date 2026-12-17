//! One private, framed stream per disposable worker. Never share a VM or connection.
use nextreader_js_runtime::{
    Broker, BrokerError, Cancellation, FetchPolicy, Limits, Operation, Output, Plugin, Request,
    Response, RuntimeError, execute,
};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::{
    collections::BTreeMap,
    io::{self, Read, Write},
    time::Instant,
};

#[cfg(target_os = "android")]
#[allow(unsafe_code)]
mod android;

const VERSION: u8 = 1;
pub const MAX_FRAME: usize = 4 << 20;
const MAX_INBOUND: u64 = 20 << 20;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {
    v: u8,
    #[serde(rename = "type")]
    kind: String,
    id: String,
    script: String,
    origins: Vec<String>,
    operation: Call,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase", deny_unknown_fields)]
enum Call {
    Search { term: String, page: u32 },
    Popular { page: u32, latest: bool },
    Novel { path: String },
    Chapter { path: String },
}

impl Call {
    fn operation(&self) -> Operation<'_> {
        match self {
            Self::Search { term, page } => Operation::Search { term, page: *page },
            Self::Popular { page, latest } => Operation::Popular { page: *page, latest: *latest },
            Self::Novel { path } => Operation::Novel { path },
            Self::Chapter { path } => Operation::Chapter { path },
        }
    }
}

#[derive(Serialize)]
#[serde(tag = "type", rename_all = "lowercase")]
enum Event {
    Fetch {
        v: u8,
        serial: u32,
        request: Request,
        #[serde(rename = "maxBytes")]
        max_bytes: usize,
        #[serde(rename = "remainingMs")]
        remaining_ms: u128,
    },
    Result { v: u8, output: Output },
    Error { v: u8, error: RuntimeError },
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "lowercase", deny_unknown_fields)]
enum Reply {
    Response { v: u8, serial: u32, status: u16, headers: BTreeMap<String, String>, body: String },
    Denied { v: u8, serial: u32 },
    Cancel { v: u8, serial: u32 },
}

struct Channel<R, W> {
    input: R,
    output: W,
    serial: u32,
}

fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

fn receive<T: DeserializeOwned>(source: &mut impl Read) -> io::Result<T> {
    let mut len = [0; 4];
    source.read_exact(&mut len)?;
    let len = u32::from_be_bytes(len) as usize;
    if !(1..=MAX_FRAME).contains(&len) {
        return Err(invalid());
    }
    let mut payload = vec![0; len];
    source.read_exact(&mut payload)?;
    serde_json::from_slice(&payload).map_err(|_| invalid())
}

fn send(destination: &mut impl Write, event: Event) -> io::Result<()> {
    let data = serde_json::to_vec(&event)?;
    if data.len() > MAX_FRAME {
        return Err(invalid());
    }
    destination.write_all(&(data.len() as u32).to_be_bytes())?;
    destination.write_all(&data)?;
    destination.flush()
}

impl<R: Read, W: Write> Broker for Channel<R, W> {
    fn fetch(&mut self, request: Request, policy: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        self.serial += 1;
        let remaining_ms = policy.deadline.saturating_duration_since(Instant::now()).as_millis();
        if remaining_ms == 0 {
            return Err(BrokerError::Timeout);
        }
        send(&mut self.output, Event::Fetch {
            v: VERSION, serial: self.serial, request, max_bytes: policy.max_bytes, remaining_ms,
        }).map_err(|_| BrokerError::Offline)?;
        match receive(&mut self.input).map_err(|_| BrokerError::Denied)? {
            Reply::Response { v: VERSION, serial, status, headers, body } if serial == self.serial => {
                if body.len() > policy.max_bytes {
                    return Err(BrokerError::TooLarge);
                }
                Ok(Response { status, headers, body })
            }
            Reply::Cancel { v: VERSION, serial } if serial == self.serial => {
                policy.cancellation.cancel();
                Err(BrokerError::Cancelled)
            }
            Reply::Denied { v, serial } if v == VERSION && serial == self.serial => Err(BrokerError::Denied),
            _ => Err(BrokerError::Denied),
        }
    }
}

/// Runs exactly one operation. The enclosing process supervisor must impose a
/// wall-clock deadline on blocking transport I/O and abort on disconnection.
pub fn serve(input: impl Read, output: impl Write) -> io::Result<()> {
    let mut channel = Channel { input: input.take(MAX_INBOUND), output, serial: 0 };
    let start: Start = receive(&mut channel.input)?;
    if start.v != VERSION || start.kind != "run" || start.origins.len() > 32 {
        return Err(invalid());
    }
    let origins: Vec<&str> = start.origins.iter().map(String::as_str).collect();
    let plugin = Plugin { id: &start.id, script: &start.script, approved_origins: &origins };
    let result = execute(&plugin, start.operation.operation(), &Limits::default(), &Cancellation::default(), &mut channel);
    let event = match result {
        Ok(output) => Event::Result { v: VERSION, output },
        Err(error) => Event::Error { v: VERSION, error },
    };
    send(&mut channel.output, event)
}
