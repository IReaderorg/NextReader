//! Test-only vectors for direct SDK authors. No URL in a descriptor is fetched.
use super::FixtureNovel;
use nextreader_source_sdk::ExtendedSource;
use nextreader_source_sdk::media::{
    Advertisement, Direction, Item, Part, Request, Subtitle, VERSION, VideoChoice,
};
use nextreader_source_sdk::page::Action;
use nextreader_source_sdk::protocol::{BookDetails, ChapterPage, HostHttpResponse};

impl ExtendedSource for FixtureNovel {
    fn page_actions(&self) -> Vec<Action> {
        vec![Action::BookDetails, Action::Chapters]
    }

    fn page_details(&self, key: &str, response: &HostHttpResponse) -> Result<BookDetails, String> {
        super::details(&self.base_url(), key, &response.body)
    }

    fn page_chapters(&self, _: &str, response: &HostHttpResponse) -> Result<ChapterPage, String> {
        // Unlike a partial listing, a supplied page must account for every
        // chapter row, including rows that lost a private link on review.
        let doc = super::Node::parse(&response.body)?;
        let selected = doc.select("ul.chapters li")?.len();
        let result = super::extract_chapters(
            &doc,
            &self.base_url(),
            "ul.chapters li a",
            Some("a.next-chapters"),
            false,
        )?;
        if selected != result.chapters.len() {
            return Err("page.incomplete".into());
        }
        Ok(result)
    }

    fn media_advertisement(&self) -> Option<Advertisement> {
        Some(Advertisement {
            version: VERSION,
            kinds: ["novel", "manga", "manhua", "movie", "serial"]
                .map(String::from)
                .to_vec(),
            capabilities: ["text", "images", "video"].map(String::from).to_vec(),
            required: false,
        })
    }

    fn media(&self, request: &Request) -> Result<Vec<Item>, String> {
        let base = self.base_url();
        let image = |n: u32| Part::Image {
            key: format!("p{n}"),
            url: format!("{base}/{n}.png"),
            alt: None,
        };
        let text = |n: u32| Part::Text {
            key: format!("t{n}"),
            text: format!("Part {n}"),
        };
        let kind = request.media_kind.as_str();
        let serial = kind == "serial";
        let count = if serial { 2 } else { 1 };
        (1..=count)
            .map(|n| {
                let (direction, parts) = match kind {
                    "novel" => (None, vec![text(1), image(1), text(2)]),
                    "manga" => (Some(Direction::Rtl), vec![image(1), image(2)]),
                    "manhua" => (Some(Direction::Vertical), vec![image(1), image(2)]),
                    "movie" | "serial" => (
                        None,
                        vec![Part::Video {
                            key: "video".into(),
                            choices: vec![VideoChoice {
                                quality: "720p".into(),
                                url: format!("{base}/{n}.mp4"),
                                expires_at: None,
                                subtitles: vec![Subtitle {
                                    language: "en".into(),
                                    url: format!("{base}/{n}.vtt"),
                                }],
                            }],
                        }],
                    ),
                    _ => return Err("media.unsupported".into()),
                };
                Ok(Item {
                    key: format!("item{n}"),
                    title: format!("Item {n}"),
                    season: serial.then_some(1),
                    episode: serial.then_some(n),
                    direction,
                    parts,
                })
            })
            .collect()
    }
}
