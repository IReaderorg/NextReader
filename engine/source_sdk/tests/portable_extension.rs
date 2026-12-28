//! Native, in-memory example of the requests sent to a variant package.
//! An installed reader still reviews each identity, dependency and origin.
use omnira_source_sdk::{
    ExtendedSource, Source,
    capabilities::{CONTENT, Capability, DEPENDENCIES, Failure, PREFERENCES, RESOLVE},
    content::{Page, Request, Track},
    dependencies::Requirement,
    dispatch_variants, extractor_catalog,
    preferences::{Field, Schema},
    protocol::{
        BookDetails, BookItem, BookPage, ChapterPage, ChapterPageContent, FilterDef, FilterValue,
        Listing, SourceManifest,
    },
    templates::{Variant, Variants, catalog::Select, extractor, media::Edition},
};
use serde_json::{Value, json};

const EN: &str = "test.portable.en";
const ES: &str = "test.portable.es";
const SERVICE: &str = "test.portable.media";

struct Package;

impl Variants for Package {
    fn variants() -> Vec<Variant> {
        vec![
            Variant::extended::<Catalog<false>>(),
            Variant::extended::<Catalog<true>>(),
            Variant::extended::<Extractor>(),
        ]
    }
}

fn manifest(id: &str, lang: &str, version: u32, origin: &str) -> SourceManifest {
    SourceManifest {
        id: id.into(),
        name: format!("Sample {lang}"),
        lang: lang.into(),
        version,
        base_urls: vec![origin.into()],
        nsfw: false,
        supports_latest: false,
        description: String::new(),
    }
}

fn movie(key: &str, lang: &str, track: Track) -> Page {
    let edition = Edition {
        language: Some(lang),
        ..Edition::movie()
    };
    let segment = edition.segment("main", vec![track]);
    let part = edition.part("film", "Film", vec![segment]);
    edition.work(key, "Film", vec![part]).into()
}

#[derive(Default)]
struct Catalog<const SPANISH: bool>;

impl<const SPANISH: bool> Catalog<SPANISH> {
    const LANG: &'static str = if SPANISH { "es" } else { "en" };
    const ASSET: &'static str = if SPANISH { "film.es" } else { "film.en" };
    const LENGTH: Select<'static, bool> = Select {
        id: "length",
        label: if SPANISH { "Duración" } else { "Length" },
        options: if SPANISH {
            &[("Corto", true), ("Largo", false)]
        } else {
            &[("Short", true), ("Long", false)]
        },
    };

    fn key() -> String {
        format!("https://catalog.example.test/{}/film", Self::LANG)
    }
}

impl<const SPANISH: bool> Source for Catalog<SPANISH> {
    fn manifest(&self) -> SourceManifest {
        let id = if SPANISH { ES } else { EN };
        manifest(id, Self::LANG, 1, "https://catalog.example.test")
    }

    fn listings(&self) -> Vec<Listing> {
        vec![Listing::popular()]
    }

    fn filters(&self) -> Vec<FilterDef> {
        vec![Self::LENGTH.definition()]
    }

    fn get_book_list(
        &self,
        listing: &str,
        page: u32,
        filters: &[FilterValue],
    ) -> Result<BookPage, String> {
        let mut books = Vec::new();
        if listing == "popular" && page == 1 && Self::LENGTH.selected(filters)?.unwrap_or(true) {
            books.push(BookItem {
                key: Self::key(),
                title: "Film".into(),
                author: None,
                cover_url: None,
            });
        }
        Ok(BookPage {
            books,
            has_next_page: false,
        })
    }

    fn search(&self, query: &str, page: u32, filters: &[FilterValue]) -> Result<BookPage, String> {
        let mut result = self.get_book_list("popular", page, filters)?;
        result.books.retain(|book| book.title.contains(query));
        Ok(result)
    }

    fn get_book_details(&self, _: &str) -> Result<BookDetails, String> {
        Err(Failure::Unsupported.into())
    }

    fn get_chapters(&self, _: &str, _: Option<u32>) -> Result<ChapterPage, String> {
        Err(Failure::Unsupported.into())
    }

    fn get_chapter_content(&self, _: &str) -> Result<Vec<ChapterPageContent>, String> {
        Err(Failure::Unsupported.into())
    }
}

impl<const SPANISH: bool> ExtendedSource for Catalog<SPANISH> {
    fn capabilities(&self) -> Vec<Capability> {
        vec![
            CONTENT.required(),
            PREFERENCES.optional(),
            DEPENDENCIES.required(),
        ]
    }

    fn preferences(&self) -> Result<Schema, Failure> {
        Ok(Schema {
            version: 1,
            items: vec![Field {
                key: "captions".into(),
                kind: "switch".into(),
                label: (if SPANISH { "Subtítulos" } else { "Captions" }).into(),
                defaults: vec!["true".into()],
                ..Field::default()
            }],
        })
    }

    fn dependencies(&self) -> Result<Vec<Requirement>, Failure> {
        Ok(vec![Requirement {
            id: SERVICE.into(),
            min_version: 2,
            max_version: None,
            sha256: None,
        }])
    }

    fn content(&self, request: &Request) -> Result<Page, Failure> {
        if request.work_key != Self::key()
            || request.cursor.is_some()
            || request.part_key.is_some()
            || request.asset_key.is_some()
        {
            return Err(Failure::Removed);
        }
        let track = Track::extracted("original", "video", "Original", SERVICE, Self::ASSET)
            .map_err(|_| Failure::InvalidResponse)?;
        Ok(movie(&request.work_key, Self::LANG, track))
    }
}

#[derive(Default)]
struct Extractor;

impl Source for Extractor {
    fn manifest(&self) -> SourceManifest {
        manifest(SERVICE, "all", 3, "https://media.example.test")
    }

    extractor_catalog!();
}

impl ExtendedSource for Extractor {
    fn capabilities(&self) -> Vec<Capability> {
        let mut features = extractor::required();
        features.push(RESOLVE.required());
        features
    }

    fn resolve(&self, request: &Request) -> Result<Page, Failure> {
        extractor::respond(request, |key, cursor| {
            let lang = match (key, cursor) {
                ("film.es", None) => "es",
                ("film.en", None) => "en",
                _ => return Err(Failure::Removed),
            };
            let url = format!("https://media.example.test/{key}.mp4");
            let file = Track::file("original", "video", "Original", url);
            Ok(movie(key, lang, file))
        })
    }
}

fn dispatch(command: Value) -> Value {
    let bytes = dispatch_variants::<Package>(command.to_string().as_bytes());
    serde_json::from_slice(&bytes).expect("SDK response")
}

fn call(id: &str, request: Value) -> Value {
    dispatch(json!({"op":"variant", "version":1, "source_id":id, "request":request}))
}

#[test]
fn variants_publish_separate_catalogs_and_declarative_metadata() {
    let directory = dispatch(json!({"op":"variants", "version":1}));
    let sources = directory["sources"].as_array().expect("package directory");
    assert_eq!(sources.len(), 3);
    for (id, lang, short, label) in [
        (EN, "en", "Short", "Captions"),
        (ES, "es", "Corto", "Subtítulos"),
    ] {
        let info = call(id, json!({"op":"manifest"}));
        assert_eq!(info["manifest"]["id"], id);
        assert_eq!(info["manifest"]["lang"], lang);
        assert!(sources.contains(&info["manifest"]));
        let features = info["extensions"]["capabilities"]
            .as_array()
            .expect("features");
        assert!(features.contains(&json!(DEPENDENCIES.required())));
        assert!(features.contains(&json!(PREFERENCES.optional())));
        let filters = call(id, json!({"op":"filters"}));
        assert_eq!(filters["filters"][0]["options"][0], short);
        let prefs = call(id, json!({"op":"preferences", "version":1}));
        let field = &prefs["schema"]["items"][0];
        assert_eq!(field["kind"], "switch");
        assert_eq!(field["label"], label);
        assert_eq!(field["defaults"], json!(["true"]));
        assert!(field["origin"].is_null());
        let deps = call(id, json!({"op":"dependencies", "version":1}));
        assert_eq!(
            deps["requirements"],
            json!([{"id":SERVICE, "min_version":2}])
        );
    }
    let service = call(SERVICE, json!({"op":"manifest"}));
    assert_eq!(service["manifest"]["version"], 3);
    let listings = call(SERVICE, json!({"op":"listings"}));
    assert_eq!(listings["listings"], json!([]));
    let prefs = call(SERVICE, json!({"op":"preferences", "version":1}));
    assert_eq!(prefs["message"], Failure::Unsupported.code());
}

#[test]
fn only_explicit_extractor_selection_returns_a_file() {
    let browse = json!({
        "op":"book_list", "listing_id":"popular", "page":1,
        "filters":[{"id":"length", "value":"Corto"}]
    });
    assert_eq!(call(EN, browse.clone())["kind"], "error");
    let books = call(ES, browse);
    let work = &books["page"]["books"][0]["key"];
    let request = json!({"op":"content", "version":1, "work_key":work});
    assert_eq!(
        call(EN, request.clone())["message"],
        Failure::Removed.code()
    );
    let page = call(ES, request);
    assert_eq!(page["work"]["language"], "es");
    let choice = &page["work"]["parts"][0]["segments"][0]["tracks"][0];
    assert!(choice.get("url").is_none());
    // Simulate the reader's separate selection of this exact test reference.
    let (id, key) = choice["deferred_key"]
        .as_str()
        .and_then(|s| s.strip_prefix("extract/"))
        .and_then(|s| s.split_once('/'))
        .expect("delegated track");
    assert_eq!((id, key), (SERVICE, "film.es"));
    let selected = json!({"op":"resolve", "version":1, "work_key":key});
    let wrong = call(ES, selected.clone());
    assert_eq!(wrong["message"], Failure::Unsupported.code());
    let resolved = call(id, selected);
    assert_eq!(resolved["work"]["key"], key);
    let file = &resolved["work"]["parts"][0]["segments"][0]["tracks"][0];
    assert_eq!(file["url"], "https://media.example.test/film.es.mp4");
    assert!(file.get("deferred_key").is_none());
}
