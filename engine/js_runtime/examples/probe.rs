//! Offline link and latency check. Generates only trusted source text.
use nextreader_js_runtime::*;
use std::{collections::BTreeMap, fmt::Write, time::Instant};

struct Local;
impl Broker for Local {
    fn fetch(&mut self, request: Request, _: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        assert_eq!(request.url, "https://reader.example.org/novels?q=lamp");
        Ok(Response {
            status: 200,
            headers: BTreeMap::new(),
            body: r#"[{"name":"Lantern","path":"item/17"}]"#.to_owned(),
        })
    }
}

fn main() {
    for size in [0, 1 << 20] {
        let mut script = String::from("const records = [");
        let mut n = 0;
        while script.len() < size {
            write!(script, "{{name:'A synthetic book',path:'item/{n}'}},").expect("string");
            n += 1;
        }
        script.push_str(r#"];
          exports.default = {
            id: 'probe',
            async searchNovels(q, page) {
              const response = await fetch('https://reader.example.org/novels?q=' + encodeURIComponent(q));
              return await response.json();
            }
          };
        "#);
        let plugin = Plugin {
            id: "probe",
            script: &script,
            approved_origins: &["https://reader.example.org"],
        };
        let mut elapsed = Vec::new();
        for _ in 0..9 {
            let start = Instant::now();
            let result = execute(
                &plugin,
                Operation::Search {
                    term: "lamp",
                    page: 1,
                },
                &Limits::default(),
                &Cancellation::default(),
                &mut Local,
            );
            elapsed.push(start.elapsed().as_micros());
            let Output::Books(rows) = result.expect("synthetic search") else {
                panic!("unexpected result")
            };
            assert_eq!(rows[0].path, "item/17");
        }
        elapsed.sort_unstable();
        println!(
            "{} script bytes, median {} us over {} fresh VMs",
            script.len(),
            elapsed[4],
            elapsed.len()
        );
    }
}
