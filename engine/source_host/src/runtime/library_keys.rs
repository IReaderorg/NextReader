use super::{SourceRequest, SourceResponse};

// A linked library requires same-origin HTTPS identities. Only the ABI 1
// guest sees the original relative path. These identities are not image URLs.
const PREFIX: &str = ".omnira/illustrated/v1/";

fn safe_segment(segment: &str) -> bool {
    if matches!(segment, "" | "." | "..") {
        return false;
    }
    let mut bytes = segment.as_bytes();
    while !bytes.is_empty() {
        bytes = match bytes {
            [byte, rest @ ..] if byte.is_ascii_alphanumeric() || b"-._~".contains(byte) => rest,
            // Preserve canonical escapes for spaces and title punctuation:
            // ! ' ( ) , :. Never decode the segment or admit escapes that
            // can introduce a separator, authority, query, or fragment.
            [
                b'%',
                b'2',
                b'0' | b'1' | b'7' | b'8' | b'9' | b'C',
                rest @ ..,
            ]
            | [b'%', b'3', b'A', rest @ ..] => rest,
            _ => return false,
        };
    }
    true
}

fn safe(key: &str) -> bool {
    // Archive readers may include the trailing slash in a chapter's identity.
    // Ignore it only for segment validation, so both directions keep its bytes.
    key.len() <= 256
        && key
            .strip_suffix('/')
            .unwrap_or(key)
            .split('/')
            .all(safe_segment)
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
    use omnira_source_sdk::protocol::{BookItem, BookPage, ChapterItem, ChapterPage};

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

    #[test]
    fn illustrated_chapter_preserves_one_terminal_slash() {
        let origin = "https://elan.school";
        let keys = [
            "elanschool/chapter/rude-awakening/",
            "elanschool/chapter/rude-awakening",
            "elanschool/chapter/rude-awakening//",
            "elanschool//chapter/rude-awakening/",
            "elanschool/../rude-awakening/",
            "elanschool/./rude-awakening/",
            "elanschool/%2e%2e/rude-awakening/",
            "/elanschool/chapter/rude-awakening/",
            "/",
            "https://elan.school/rude-awakening/",
        ];
        let mut response = SourceResponse::ChapterPage {
            page: ChapterPage {
                chapters: keys
                    .iter()
                    .map(|key| ChapterItem {
                        key: (*key).into(),
                        title: "Rude Awakening".into(),
                        number: Some(1.0),
                        date_upload: None,
                    })
                    .collect(),
                has_next_page: false,
            },
        };
        project(&mut response, origin).expect("project chapter keys");
        let SourceResponse::ChapterPage { page } = response else {
            unreachable!()
        };
        for (chapter, key) in page.chapters.iter().zip(keys).take(2) {
            assert_eq!(chapter.key, format!("{origin}/{PREFIX}{key}"));
            assert_eq!(illustrated_path(&chapter.key, origin), Some(key));
            assert_eq!(
                guest(
                    &SourceRequest::ChapterContent {
                        chapter_key: chapter.key.clone(),
                    },
                    origin,
                ),
                Some(SourceRequest::ChapterContent {
                    chapter_key: key.into(),
                }),
            );
        }
        for (chapter, key) in page.chapters.iter().zip(keys).skip(2) {
            assert_eq!(chapter.key, key);
            assert_eq!(
                illustrated_path(&format!("{origin}/{PREFIX}{key}"), origin),
                None,
            );
        }
    }

    #[test]
    fn illustrated_percent_escaped_title_and_chapter_keep_their_guest_keys() {
        let origin = "https://arknights.global";
        let book = "Wandering%20Records%3A%20Generalissimo%2C%20Forward%21";
        let chapter = format!("{book}/chapter/1");
        let mut catalog = SourceResponse::BookPage {
            page: BookPage {
                books: vec![BookItem {
                    key: book.into(),
                    title: "Wandering Records: Generalissimo, Forward!".into(),
                    author: None,
                    cover_url: None,
                }],
                has_next_page: false,
            },
        };
        project(&mut catalog, origin).expect("project escaped book key");
        let SourceResponse::BookPage { page } = catalog else {
            unreachable!();
        };
        let url = &page.books[0].key;
        assert_eq!(url, &format!("{origin}/{PREFIX}{book}"));
        assert_eq!(
            guest(
                &SourceRequest::BookDetails {
                    book_key: url.clone(),
                },
                origin,
            ),
            Some(SourceRequest::BookDetails {
                book_key: book.into()
            }),
        );

        let mut response = SourceResponse::ChapterPage {
            page: ChapterPage {
                chapters: vec![ChapterItem {
                    key: chapter.clone(),
                    title: "Generalissimo, Forward!".into(),
                    number: Some(1.0),
                    date_upload: None,
                }],
                has_next_page: false,
            },
        };
        project(&mut response, origin).expect("project escaped chapter key");
        let SourceResponse::ChapterPage { page } = response else {
            unreachable!();
        };
        let url = &page.chapters[0].key;
        assert_eq!(url, &format!("{origin}/{PREFIX}{chapter}"));
        assert_eq!(
            guest(
                &SourceRequest::ChapterContent {
                    chapter_key: url.clone(),
                },
                origin,
            ),
            Some(SourceRequest::ChapterContent {
                chapter_key: chapter
            }),
        );
    }

    #[test]
    fn illustrated_percent_escapes_do_not_create_new_path_forms() {
        let origin = "https://reader.example.org";
        for key in [
            "a/%2E",
            "a/.%2E/b",
            "a/%2Fb",
            "a/%5Cb",
            "https%3A%2F%2Fother.example.org/a",
            "a%40other.example.org",
            "a%3Fb",
            "a%26b",
            "a%3Db",
            "a%23b",
            "a%25b",
            "a%00b",
            "a%0Ab",
            "a%7Fb",
            "a%41b",
            "a%2cb",
            "a%2",
            "a%XXb",
        ] {
            assert!(!safe(key), "{key} accepted for projection");
            assert_eq!(
                illustrated_path(&format!("{origin}/{PREFIX}{key}"), origin),
                None,
                "{key}"
            );
        }
    }
}
