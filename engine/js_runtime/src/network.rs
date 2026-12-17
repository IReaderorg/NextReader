use crate::{
    Broker, Cancellation, Error, FetchPolicy, Limits, Method, Request, Response, Result, check,
};
use std::{collections::BTreeMap, time::Instant};
use url::Url;

/// Per-operation request budget. A script cannot grant itself an origin.
pub(crate) struct Network<'a, B> {
    pub(crate) deadline: Instant,
    pub(crate) cancellation: &'a Cancellation,
    pub(crate) limits: &'a Limits,
    origins: &'a [&'a str],
    broker: &'a mut B,
    remaining: usize,
    transferred: usize,
}

impl<'a, B: Broker> Network<'a, B> {
    pub(crate) fn new(
        origins: &'a [&'a str],
        broker: &'a mut B,
        deadline: Instant,
        cancellation: &'a Cancellation,
        limits: &'a Limits,
    ) -> Result<Self> {
        if origins.len() > 32 {
            return Err(Error::InvalidInput);
        }
        for origin in origins {
            let url = endpoint(origin)?;
            if url.origin().ascii_serialization() != *origin {
                return Err(Error::InvalidInput);
            }
        }
        Ok(Self {
            deadline,
            cancellation,
            limits,
            origins,
            broker,
            remaining: limits.requests,
            transferred: 0,
        })
    }

    pub(crate) fn fetch(&mut self, wire: &str) -> Result<(String, Response)> {
        self.remaining = self.remaining.checked_sub(1).ok_or(Error::RequestLimit)?;
        let mut request: Request = serde_json::from_str(wire).map_err(|_| Error::InvalidRequest)?;
        let url = endpoint(&request.url)?;
        let origin = url.origin().ascii_serialization();
        if !self.origins.contains(&origin.as_str()) {
            return Err(Error::OriginRequired(origin));
        }
        if request.method == Method::Get && request.body.is_some() {
            return Err(Error::InvalidRequest);
        }
        request.url = url.to_string();
        request.headers = filter(
            request.headers,
            &[
                "accept",
                "accept-language",
                "content-type",
                "x-requested-with",
            ],
        )?;
        let remaining = self.limits.transfer_bytes.saturating_sub(self.transferred);
        let max_bytes = remaining.min(self.limits.response_bytes);
        if max_bytes == 0 {
            return Err(Error::ResponseTooLarge);
        }
        let policy = FetchPolicy {
            deadline: self.deadline,
            cancellation: self.cancellation,
            max_bytes,
        };
        let target = request.url.clone();
        check(self.deadline, self.cancellation)?;
        let response = self.broker.fetch(request, policy);
        check(self.deadline, self.cancellation)?;
        let mut response = response.map_err(Error::Broker)?;
        if !(200..=599).contains(&response.status) || (300..400).contains(&response.status) {
            return Err(Error::InvalidResponse);
        }
        if response.body.len() > max_bytes {
            return Err(Error::ResponseTooLarge);
        }
        response.headers = filter(
            response.headers,
            &["content-type", "content-language", "retry-after"],
        )
        .map_err(|_| Error::InvalidResponse)?;
        self.transferred += response.body.len();
        Ok((target, response))
    }
}

fn endpoint(raw: &str) -> Result<Url> {
    if raw.len() > 4096
        || !raw.starts_with("https://")
        || raw.contains('\\')
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(Error::InvalidRequest);
    }
    let authority = raw[8..]
        .split(['/', '?', '#'])
        .next()
        .ok_or(Error::InvalidRequest)?;
    if authority.is_empty() || authority.contains(['@', '%']) {
        return Err(Error::InvalidRequest);
    }
    let mut url = Url::parse(raw).map_err(|_| Error::InvalidRequest)?;
    let domain = url.domain().ok_or(Error::InvalidRequest)?;
    if url.scheme() != "https"
        || url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || !domain.contains('.')
        || domain.len() > 253
        || domain.split('.').any(|s| {
            s.is_empty()
                || s.len() > 63
                || s.starts_with('-')
                || s.ends_with('-')
                || !s.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
        || [
            ".localhost",
            ".local",
            ".internal",
            ".lan",
            ".home",
            ".home.arpa",
            ".onion",
        ]
        .iter()
        .any(|s| domain.ends_with(s))
    {
        return Err(Error::InvalidRequest);
    }
    url.set_fragment(None);
    Ok(url)
}

fn filter(input: BTreeMap<String, String>, permitted: &[&str]) -> Result<BTreeMap<String, String>> {
    if input.len() > 64 {
        return Err(Error::InvalidRequest);
    }
    let mut output = BTreeMap::new();
    let mut budget: usize = 16 << 10;
    for (key, value) in input {
        budget = budget
            .checked_sub(key.len() + value.len())
            .ok_or(Error::InvalidRequest)?;
        if key.chars().any(char::is_control) || value.chars().any(char::is_control) {
            return Err(Error::InvalidRequest);
        }
        let key = key.to_ascii_lowercase();
        if permitted.contains(&key.as_str()) {
            output.insert(key, value);
        }
    }
    Ok(output)
}
