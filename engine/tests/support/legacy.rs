//! Synthetic records shared by legacy import and source migration tests.
use prost::Message;

#[derive(Message)]
struct Backup {
    #[prost(message, repeated, tag = "3")]
    books: Vec<Book>,
    #[prost(message, repeated, tag = "4")]
    categories: Vec<Category>,
    #[prost(message, repeated, tag = "6")]
    histories: Vec<History>,
}

#[derive(Message)]
pub struct Book {
    #[prost(int64, tag = "1")]
    pub source_id: i64,
    #[prost(string, tag = "2")]
    pub key: String,
    #[prost(string, tag = "3")]
    pub title: String,
    #[prost(string, tag = "4")]
    author: String,
    #[prost(int64, tag = "7")]
    pub status: i64,
    #[prost(string, tag = "8")]
    cover: String,
    #[prost(int64, tag = "10")]
    pub last_update: i64,
    #[prost(message, repeated, tag = "15")]
    pub chapters: Vec<Chapter>,
    #[prost(int64, repeated, packed = "false", tag = "16")]
    categories: Vec<i64>,
}

#[derive(Message)]
pub struct Chapter {
    #[prost(string, tag = "1")]
    pub key: String,
    #[prost(string, tag = "2")]
    pub title: String,
    #[prost(bool, tag = "4")]
    read: bool,
    #[prost(bool, tag = "5")]
    bookmark: bool,
    #[prost(int64, tag = "6")]
    pub date_fetch: i64,
    #[prost(string, tag = "10")]
    pub(crate) content: String,
    #[prost(int64, tag = "12")]
    page: i64,
}

#[derive(Message)]
struct Category {
    #[prost(string, tag = "1")]
    name: String,
    #[prost(int64, tag = "2")]
    order: i64,
}

#[derive(Message)]
struct History {
    #[prost(string, tag = "1")]
    pub key: String,
    #[prost(int64, tag = "2")]
    source: i64,
    #[prost(string, tag = "3")]
    chapter_key: String,
    #[prost(int64, tag = "4")]
    last_read: i64,
    #[prost(float, tag = "6")]
    progress: f32,
}

pub fn book(key: &str) -> Book {
    Book {
        source_id: -21,
        key: key.into(),
        title: "The Harbour".into(),
        author: "E. Rivers".into(),
        status: 0,
        cover: "https://example.invalid/art.png".into(),
        last_update: 0,
        chapters: vec![
            Chapter {
                key: "/one".into(),
                title: "One".into(),
                read: true,
                ..Default::default()
            },
            Chapter {
                key: "/two".into(),
                title: "Two".into(),
                content: r#"[{"type":"ireader.core.source.model.Text","text":"From the sea."}]"#
                    .into(),
                bookmark: true,
                page: 4,
                ..Default::default()
            },
        ],
        categories: vec![17],
    }
}

pub fn fixture(books: Vec<Book>) -> (tempfile::TempDir, String, String) {
    let tmp = tempfile::tempdir().expect("app directory");
    let db = tmp.path().join("library.db").display().to_string();
    let path = tmp.path().join("backup.gz").display().to_string();
    let backup = Backup {
        books,
        categories: vec![Category {
            name: "Adventure".into(),
            order: 17,
        }],
        histories: vec![History {
            source: -21,
            key: "/harbour".into(),
            chapter_key: "/two".into(),
            last_read: 1_700_000_000_000,
            progress: 0.625,
        }],
    };
    std::fs::write(&path, backup.encode_to_vec()).expect("synthetic import file");
    (tmp, db, path)
}
