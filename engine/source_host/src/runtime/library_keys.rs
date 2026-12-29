use super::{SourceRequest, SourceResponse};

// A linked library requires same-origin HTTPS identities. Only the ABI 1
// guest sees the original relative path. These identities are not image URLs.
const PREFIX: &str = ".omnira/illustrated/v1/";

fn safe(key: &str) -> bool {
    key.len() <= 256
        && key.split('/').all(|part| {
            !matches!(part, "" | "." | "..")
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
        })
}

pub fn illustrated_path<'a>(url: &'a str, origin: &str) -> Option<&'a str> {
    let path = url
        .strip_prefix(origin)?
        .strip_prefix('/')?
        .strip_prefix(PREFIX)?;
    safe(path).then_some(path)
}

pub(super) fn guest(request: &SourceRequest, origin: &str) -> Option<SourceRequest> {
    let key = |url: &str| illustrated_path(url, origin).map(str::to_owned);
    Some(match request {
        SourceRequest::BookDetails { book_key } => SourceRequest::BookDetails {
            book_key: key(book_key)?,
        },
        SourceRequest::Chapters { book_key, page } => SourceRequest::Chapters {
            book_key: key(book_key)?,
            page: *page,
        },
        SourceRequest::ChapterContent { chapter_key } => SourceRequest::ChapterContent {
            chapter_key: key(chapter_key)?,
        },
        _ => return None,
    })
}

pub(super) fn project(response: &mut SourceResponse, origin: &str) -> Result<(), String> {
    // Many small guest rows must not amplify a long origin without a bound.
    let mut remaining = super::MAX_GUEST_PAYLOAD;
    let mut wrap = |key: &mut String| -> Result<(), String> {
        if safe(key) {
            remaining = remaining
                .checked_sub(origin.len() + 1 + PREFIX.len())
                .ok_or("source.limit")?;
            *key = format!("{origin}/{PREFIX}{key}");
        }
        Ok(())
    };
    match response {
        SourceResponse::BookPage { page } => {
            for book in &mut page.books {
                wrap(&mut book.key)?;
            }
        }
        SourceResponse::BookDetails { details } => wrap(&mut details.key)?,
        SourceResponse::ChapterPage { page } => {
            for chapter in &mut page.chapters {
                wrap(&mut chapter.key)?;
            }
        }
        _ => {}
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use omnira_source_sdk::protocol::{BookItem, BookPage};

    #[test]
    fn illustrated_keys_round_trip_without_rewriting_urls_or_accepting_other_origins() {
        let origin = "https://reader.example.org";
        let keys = [
            "demo-series",
            "https://reader.example.org/demo-series",
            "//other.test/a",
            "../a",
            "a/%2f",
            "a?b",
            "a#b",
            "a:b",
        ];
        let mut page = SourceResponse::BookPage {
            page: BookPage {
                books: keys
                    .iter()
                    .map(|key| BookItem {
                        key: key.to_string(),
                        title: "Demo".into(),
                        author: None,
                        cover_url: None,
                    })
                    .collect(),
                has_next_page: false,
            },
        };
        project(&mut page, origin).expect("project illustrated keys");
        let SourceResponse::BookPage { page } = page else {
            unreachable!()
        };
        let book = &page.books[0].key;
        assert_eq!(
            book,
            "https://reader.example.org/.omnira/illustrated/v1/demo-series"
        );
        assert_eq!(illustrated_path(book, "https://other.example.org"), None);
        for (row, key) in page.books.iter().zip(keys).skip(1) {
            assert_eq!(row.key, key);
        }
        assert_eq!(
            guest(
                &SourceRequest::Chapters {
                    book_key: book.clone(),
                    page: Some(2)
                },
                origin
            ),
            Some(SourceRequest::Chapters {
                book_key: keys[0].into(),
                page: Some(2)
            })
        );
        assert_eq!(
            guest(
                &SourceRequest::ChapterContent {
                    chapter_key: format!("{book}/chapter/1")
                },
                origin
            ),
            Some(SourceRequest::ChapterContent {
                chapter_key: "demo-series/chapter/1".into()
            })
        );
    }
}
