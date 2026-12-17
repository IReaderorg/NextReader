#[derive(Clone, Debug, PartialEq)]
pub struct Chapter {
    pub title: String,
    pub text: String,
}

#[derive(Debug)]
pub struct Manuscript {
    pub title: String,
    pub author: String,
    pub chapters: Vec<Chapter>,
    pub cover: Option<Vec<u8>>,
}

#[derive(Debug)]
pub struct BookSummary {
    pub id: u32,
    pub title: String,
    pub author: String,
    pub chapter_count: u32,
    pub chapter: u32,
    pub progress: f64,
    pub has_cover: bool,
    pub favorite: bool,
    pub last_read: f64,
}

#[derive(Debug)]
pub struct ChapterInfo {
    pub title: String,
    pub bookmarked: bool,
}

pub trait LibraryRepository {
    fn contents(&self, id: u32) -> Result<Vec<ChapterInfo>, String>;
    fn set_favorite(&self, id: u32, value: bool) -> Result<(), String>;
    fn bookmark(&self, id: u32, index: u32, value: bool) -> Result<(), String>;
    fn cover(&self, id: u32) -> Result<Option<Vec<u8>>, String>;
    fn remove(&self, id: u32) -> Result<(), String>;
    fn manuscript(&mut self, id: u32) -> Result<Manuscript, String>;
    fn insert(&mut self, digest: &[u8], book: &Manuscript) -> Result<BookSummary, String>;
    fn list(&self) -> Result<Vec<BookSummary>, String>;
    fn chapter(&self, id: u32, index: u32) -> Result<Chapter, String>;
    fn position(&self, id: u32, index: u32, progress: f64) -> Result<(), String>;
}

pub fn import_book(
    repo: &mut impl LibraryRepository,
    book: Manuscript,
) -> Result<BookSummary, String> {
    use sha2::{Digest, Sha256};
    if book.title.trim().is_empty() || book.chapters.is_empty() || book.chapters.len() > 10000 {
        return Err("A book needs a title and between 1 and 10,000 chapters.".into());
    }
    let mut hash = Sha256::new();
    let mut bytes = 0usize;
    for value in [&book.title, &book.author]
        .into_iter()
        .chain(book.chapters.iter().flat_map(|c| [&c.title, &c.text]))
    {
        bytes = bytes.saturating_add(value.len());
        if bytes > 96 * 1024 * 1024 {
            return Err("The expanded book exceeds 96 MiB.".into());
        }
        hash.update((value.len() as u64).to_be_bytes());
        hash.update(value.as_bytes());
    }
    if book.chapters.iter().any(|c| c.text.trim().is_empty()) {
        return Err("The book contains an empty chapter.".into());
    }
    repo.insert(&hash.finalize(), &book)
}

pub fn save_position(
    repo: &impl LibraryRepository,
    id: u32,
    index: u32,
    progress: f64,
) -> Result<(), String> {
    if !(0.0..=1.0).contains(&progress) {
        return Err("Invalid reading progress.".into());
    }
    repo.position(id, index, progress)
}
