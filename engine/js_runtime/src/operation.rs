use crate::{Book, Error, Novel, Operation, Output, Result};
use serde_json::json;

impl Operation<'_> {
    pub(crate) fn arguments(&self) -> Result<(&'static str, String)> {
        let (method, args) = match *self {
            Self::Search { term, page } if term.len() <= 4096 && page > 0 => {
                ("searchNovels", json!([term, page]))
            }
            Self::Popular { page, latest } if page > 0 => {
                ("popularNovels", json!([page,{"showLatestNovels":latest}]))
            }
            Self::Novel { path } if key(path) => ("parseNovel", json!([path])),
            Self::Chapter { path } if key(path) => ("parseChapter", json!([path])),
            _ => return Err(Error::InvalidInput),
        };
        Ok((method, args.to_string()))
    }

    pub(crate) fn parse(self, data: &str) -> Result<Output> {
        match data {
            "!" => return Err(Error::InvalidPlugin),
            "?" => return Err(Error::UnsupportedOperation),
            "#" => return Err(Error::OutputTooLarge),
            _ => {}
        }
        match self {
            Self::Search { .. } | Self::Popular { .. } => {
                let books: Vec<Book> =
                    serde_json::from_str(data).map_err(|_| Error::InvalidOutput)?;
                if books.len() > 500 || books.iter().any(|b| !key(&b.name) || !key(&b.path)) {
                    return Err(Error::InvalidOutput);
                }
                Ok(Output::Books(books))
            }
            Self::Novel { path } => {
                let mut novel: Novel =
                    serde_json::from_str(data).map_err(|_| Error::InvalidOutput)?;
                if novel.path.is_empty() {
                    novel.path = path.to_owned();
                }
                if !key(&novel.name)
                    || !key(&novel.path)
                    || novel.chapters.len() > 10_000
                    || novel
                        .chapters
                        .iter()
                        .any(|c| !key(&c.name) || !key(&c.path))
                {
                    return Err(Error::InvalidOutput);
                }
                Ok(Output::Novel(novel))
            }
            Self::Chapter { .. } => {
                let html: String = serde_json::from_str(data).map_err(|_| Error::InvalidOutput)?;
                if html.trim().is_empty() {
                    return Err(Error::InvalidOutput);
                }
                Ok(Output::Chapter(html))
            }
        }
    }
}

fn key(value: &str) -> bool {
    value.len() <= 4096 && !value.trim().is_empty() && !value.contains('\0')
}
