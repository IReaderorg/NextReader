//! One private, framed stream per disposable worker. Never share a VM or connection.
use nextreader_js_runtime::{
    Broker, BrokerError, Cancellation, FetchPolicy, Limits, Operation, Output, Plugin, Request,
    Response, RuntimeError, execute, execute_ireader,
};
pub use nextreader_js_wire::MAX_FRAME;
use nextreader_js_wire::{Call, MAX_INBOUND, Reply, Start, VERSION, invalid, receive, send};
use std::{
    io::{self, Read, Write},
    time::Instant,
};

#[cfg(target_os = "android")]
#[allow(unsafe_code)]
mod android;

type Event = nextreader_js_wire::Event<Request, Output, RuntimeError>;

fn operation(call: &Call) -> Operation<'_> {
    match call {
        Call::Search { term, page } => Operation::Search { term, page: *page },
        Call::Popular { page, latest } => Operation::Popular {
            page: *page,
            latest: *latest,
        },
        Call::Novel { path } => Operation::Novel { path },
        Call::Chapter { path } => Operation::Chapter { path },
    }
}

struct Channel<R, W> {
    input: R,
    output: W,
    serial: u32,
}

impl<R: Read, W: Write> Broker for Channel<R, W> {
    fn fetch(
        &mut self,
        request: Request,
        policy: FetchPolicy<'_>,
    ) -> Result<Response, BrokerError> {
        self.serial += 1;
        let remaining_ms = policy
            .deadline
            .saturating_duration_since(Instant::now())
            .as_millis() as u64;
        if remaining_ms == 0 {
            return Err(BrokerError::Timeout);
        }
        send(
            &mut self.output,
            Event::Fetch {
                v: VERSION,
                serial: self.serial,
                request,
                max_bytes: policy.max_bytes,
                remaining_ms,
            },
        )
        .map_err(|_| BrokerError::Offline)?;
        match receive(&mut self.input).map_err(|_| BrokerError::Denied)? {
            Reply::Response {
                v: VERSION,
                serial,
                status,
                headers,
                body,
            } if serial == self.serial => {
                if body.len() > policy.max_bytes {
                    return Err(BrokerError::TooLarge);
                }
                Ok(Response {
                    status,
                    headers,
                    body,
                })
            }
            Reply::Cancel { v: VERSION, serial } if serial == self.serial => {
                policy.cancellation.cancel();
                Err(BrokerError::Cancelled)
            }
            Reply::Denied { v, serial } if v == VERSION && serial == self.serial => {
                Err(BrokerError::Denied)
            }
            _ => Err(BrokerError::Denied),
        }
    }
}

/// Runs exactly one operation. The enclosing process supervisor must impose a
/// wall-clock deadline on blocking transport I/O and abort on disconnection.
pub fn serve(input: impl Read, output: impl Write) -> io::Result<()> {
    let mut channel = Channel {
        input: input.take(MAX_INBOUND),
        output,
        serial: 0,
    };
    let start: Start = receive(&mut channel.input)?;
    if start.v != VERSION || start.kind != "run" || start.origins.len() > 32 {
        return Err(invalid());
    }
    let origins: Vec<&str> = start.origins.iter().map(String::as_str).collect();
    let plugin = Plugin {
        id: &start.id,
        script: &start.script,
        approved_origins: &origins,
    };
    let operation = operation(&start.operation);
    let limits = Limits::default();
    let cancellation = Cancellation::default();
    let result = match start.init_function.as_deref() {
        Some(name) => execute_ireader(
            &plugin,
            name,
            operation,
            &limits,
            &cancellation,
            &mut channel,
        ),
        None => execute(&plugin, operation, &limits, &cancellation, &mut channel),
    };
    let event = match result {
        Ok(output) => Event::Result { v: VERSION, output },
        Err(error) => Event::Error { v: VERSION, error },
    };
    send(&mut channel.output, event)
}
