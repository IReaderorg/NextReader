use nextreader_js_runtime::{
    Broker, BrokerError, Cancellation, FetchPolicy, Limits, Operation, Output, Plugin, Request,
    Response, execute,
};

struct Offline;

impl Broker for Offline {
    fn fetch(&mut self, _: Request, _: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        panic!("Unexpected network access");
    }
}

#[test]
fn search_uses_the_module_default_and_keeps_opaque_keys() {
    let script = r#"
        exports.default = {
            id: "fixture",
            async searchNovels(term, page) {
                return [{ name: term, path: "catalog:id/" + page, cover: "/img" }];
            }
        };
    "#;
    let plugin = Plugin {
        id: "fixture",
        script,
        approved_origins: &[],
    };
    let operation = Operation::Search {
        term: r#"l'été "quoted" 🌲"#,
        page: 2,
    };
    let result = execute(
        &plugin,
        operation,
        &Limits::default(),
        &Cancellation::default(),
        &mut Offline,
    );
    let Output::Books(books) = result.expect("search") else {
        panic!("wrong result")
    };
    assert_eq!(books[0].name, r#"l'été "quoted" 🌲"#);
    assert_eq!(books[0].path, "catalog:id/2");
    assert_eq!(books[0].cover.as_deref(), Some("/img"));
}

const BUNDLE: &str = r#"
(() => {
  const plugin = {
    id: 'fixture',
    site: 'https://books.example.org/path/',
    filters: {type:{value:'ranked'}, genres:{value:''}},
    async popularNovels(page, {filters, showLatestNovels}) {
      const params = new URLSearchParams();
      params.append('sort', showLatestNovels ? 'latest' : filters.type.value);
      params.append('page', page);
      return [{name:'One',path:new URL('../catalog?' + params.toString(), this.site).href}];
    },
    async parseNovel(path) {
      return {
        name:'One', path, author:'Writer', summary:'A story', cover:'/cover',
        chapters:[{name:'First', path:'part:one',chapterNumber:1,releaseTime:null}]
      };
    },
    async parseChapter(path) {
      const key = await Promise.resolve(path);
      return '<p>' + key + '</p>';
    }
  };
  exports.default = plugin;
})();
if (typeof module !== 'undefined' && module.exports) {module.exports = this;}
"#;

#[test]
fn bundled_default_supports_both_listings_details_and_chapter_html() {
    let plugin = Plugin {
        id: "fixture",
        script: BUNDLE,
        approved_origins: &[],
    };
    let run = |op| {
        execute(
            &plugin,
            op,
            &Limits::default(),
            &Cancellation::default(),
            &mut Offline,
        )
    };
    for (latest, sort) in [(false, "ranked"), (true, "latest")] {
        let Output::Books(rows) = run(Operation::Popular { page: 2, latest }).expect("listing")
        else {
            panic!("listing")
        };
        assert_eq!(
            rows[0].path,
            format!("https://books.example.org/catalog?sort={sort}&page=2")
        );
    }
    let Output::Novel(book) = run(Operation::Novel { path: "opaque:id" }).expect("details") else {
        panic!("novel")
    };
    assert_eq!(book.name, "One");
    assert_eq!(book.path, "opaque:id");
    assert_eq!(book.author.as_deref(), Some("Writer"));
    assert_eq!(book.chapters[0].path, "part:one");
    assert_eq!(book.chapters[0].chapter_number, Some(1.0));
    assert_eq!(
        run(Operation::Chapter { path: "part:one" }),
        Ok(Output::Chapter("<p>part:one</p>".into()))
    );
}
