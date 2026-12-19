//! CLI transport measurements through the real loopback server and SQLite.
//! A session is created lazily outside the timer, scoped to one fixture.
use super::{
    Case, CliError, CliResult, Fixture, LOCAL_BOOK, Measurement, PAGE, Sampler, shelf_query,
    verified,
};
use crate::{
    benchmark::{
        measure::{Wire, duration_us},
        percentile,
    },
    transport,
};
use nextreader_engine::{api, domain::collection_page::MAX_TEXT_BYTES};
use nextreader_server::{
    RunningServer, ServerConfig,
    instance::{self, Endpoint},
};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};

pub(super) struct Session {
    root: PathBuf,
    endpoint: Endpoint,
    _server: RunningServer,
}

impl Session {
    fn start(root: &Path) -> CliResult<Self> {
        let unavailable = |_| CliError::new("unavailable");
        let mut config = ServerConfig::new(root);
        config.bind = "127.0.0.1:0".to_owned();
        let server = nextreader_server::start(config).map_err(unavailable)?;
        let endpoint = instance::discover(root)
            .map_err(unavailable)?
            .filter(|found| found.address == server.addr && found.address.ip().is_loopback())
            .ok_or_else(|| CliError::new("unavailable"))?;
        Ok(Self {
            root: root.to_owned(),
            endpoint,
            _server: server,
        })
    }
}

impl Sampler<'_> {
    pub(super) fn http(
        &self,
        name: Case,
        fixture: &Fixture,
        session: &mut Option<Session>,
    ) -> CliResult<Measurement> {
        let db = fixture.db();
        let books = fixture.spec().books;
        // Establish the typed reference once, before evicting idle handles.
        // Verify every response outside the timer, including page order.
        let (method, params, units, reference) = match name {
            Case::HttpShelf | Case::HttpSearch => {
                let query = shelf_query(name == Case::HttpSearch);
                let page = api::shelf_query(db.clone(), query.clone()).map_err(CliError::engine)?;
                verified(page.library_count == books && !page.items.is_empty())?;
                (
                    "shelf_query",
                    json!({"query":query}),
                    books,
                    serde_json::to_value(page)?,
                )
            }
            Case::HttpShelfPage => {
                let count = books.min(PAGE);
                let ids = (1..=count).collect::<Vec<_>>();
                let rows = api::shelf_page(db.clone(), ids.clone()).map_err(CliError::engine)?;
                verified(rows.len() == ids.len())?;
                (
                    "shelf_page",
                    json!({"ids":ids}),
                    count,
                    serde_json::to_value(rows)?,
                )
            }
            Case::HttpChapterText => {
                let chapter = api::chapter_text(db.clone(), LOCAL_BOOK, 0, 0, MAX_TEXT_BYTES)
                    .map_err(CliError::engine)?;
                verified(!chapter.text.is_empty() && chapter.next_offset.is_none())?;
                (
                    "chapter_text",
                    json!({"bookId":LOCAL_BOOK,"index":0,"offset":0,"limit":MAX_TEXT_BYTES}),
                    1,
                    serde_json::to_value(chapter)?,
                )
            }
            _ => return Err(CliError::new("contract")),
        };
        // For a one-book recipe the local chapter lives in the support fixture.
        if session
            .as_ref()
            .is_none_or(|active| active.root != fixture.root())
        {
            self.ctx.check()?;
            *session = Some(Session::start(fixture.root())?);
        }
        let active = session.as_ref().ok_or_else(|| CliError::new("contract"))?;
        let mut samples = Vec::with_capacity(self.iterations as usize + 1);
        let mut row = self.measure(
            name,
            Some(&db),
            units,
            params.clone(),
            || {
                let (result, stats) = transport::exchange(
                    &active.root,
                    &active.endpoint,
                    method,
                    params.clone(),
                    self.ctx.operation_id.as_deref(),
                    self.ctx.deadline,
                    || self.ctx.check(),
                )?;
                samples.push(stats);
                Ok(result)
            },
            |value: Value| verified(value == reference),
        )?;
        verified(samples.len() == self.iterations as usize + 1)?;
        row.wire = Some(summarize(&samples));
        Ok(row)
    }
}

fn summarize(samples: &[transport::Exchange]) -> Wire {
    let median = |time: fn(&transport::Exchange) -> std::time::Duration| {
        let mut values = samples
            .iter()
            .skip(1)
            .map(|row| duration_us(time(row)))
            .collect::<Vec<_>>();
        values.sort_unstable();
        percentile(&values, 50)
    };
    Wire {
        request_body_bytes: samples
            .iter()
            .map(|row| row.request_bytes)
            .max()
            .unwrap_or_default(),
        response_body_bytes: samples
            .iter()
            .map(|row| row.response_bytes)
            .max()
            .unwrap_or_default(),
        request_encode_median_us: median(|row| row.request_encode),
        response_decode_median_us: median(|row| row.response_decode),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn wire_sizes_include_the_first_exchange_but_codec_medians_are_warm_only() {
        let sample = |size| transport::Exchange {
            request_bytes: size,
            response_bytes: size * 2,
            request_encode: Duration::from_micros(size),
            response_decode: Duration::from_micros(size * 3),
        };
        let report = summarize(&[sample(900), sample(3), sample(1), sample(2)]);
        assert_eq!(report.request_body_bytes, 900);
        assert_eq!(report.response_body_bytes, 1800);
        assert_eq!(report.request_encode_median_us, 2);
        assert_eq!(report.response_decode_median_us, 6);
    }
}
