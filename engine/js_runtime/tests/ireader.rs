use nextreader_js_runtime::*;

const ID: &str = "7700123456789012345";
const INIT: &str = "initHarbour";
const BUNDLE: &str = r#"
(function(root){
  const bridge = {};
  root.IReaderSources = {
    SourceBridge:bridge,
    initHarbour(){
      bridge.search=async function(id,term,page){
        if(this!==bridge || id!=='7700123456789012345') throw Error('registration');
        return JSON.stringify({mangas:[{key:'key/'+page,title:term,cover:'/img'}], hasNextPage:false});
      };
      return {id:'7700123456789012345',name:'Harbour',lang:'en',registered:true};
    }
  };
})(globalThis);
"#;

struct Offline;
impl Broker for Offline {
    fn fetch(&mut self, _: Request, _: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        panic!("no network expected")
    }
}

fn call(script: &str, operation: Operation<'_>) -> Result<Output, RuntimeError> {
    execute_ireader(
        &Plugin {
            id: ID,
            script,
            approved_origins: &[],
        },
        INIT,
        operation,
        &Limits::default(),
        &Cancellation::default(),
        &mut Offline,
    )
}

#[test]
fn explicit_initializer_returns_exact_string_identity_and_binds_bridge_search() {
    let term = r#"雪 ' " );throw Error() //"#;
    let result = call(BUNDLE, Operation::Search { term, page: 3 }).expect("search");
    assert_eq!(
        result,
        Output::Books(vec![Book {
            name: term.into(),
            path: "key/3".into(),
            cover: Some("/img".into())
        }])
    );
}
const BOOK: &str = r#"
  // Same final namespace shape as a generated Kotlin/JS UMD bundle.
  module.exports={ireader:{harbour:{js:{initHarbour(){
    return {id:'7700123456789012345',name:'Harbour',lang:'en',registered:true};
  }}}}};
  globalThis.initHarbour=module.exports.ireader.harbour.js.initHarbour;
  globalThis.SourceBridge={
    async getPopular(id,page){return JSON.stringify({mangas:[{key:'popular-'+page,title:id}],hasNextPage:true});},
    async getLatest(id,page){return JSON.stringify({mangas:[{key:'latest-'+page,title:id}],hasNextPage:false});},
    async getBookDetails(id,data){
      const book=JSON.parse(data);
      if(typeof book.title!=='string' || !book.key || id!=='7700123456789012345') throw Error();
      return JSON.stringify({...book,title:'Sea',author:'A. Tide',description:'Waves',cover:'/cover'});
    },
    async getChapters(id,data){
      const book=JSON.parse(data);
      if(book.title!=='Sea' || !book.key || id!=='7700123456789012345') throw Error();
      return JSON.stringify([{key:book.key+'/two',name:'Two',number:2},{key:'last',name:'End',number:-1}]);
    },
    async getContentText(id,data){
      const chapter=JSON.parse(data);
      if(typeof chapter.name!=='string' || id!=='7700123456789012345') throw Error();
      return JSON.stringify([chapter.key,"雪 & <span>hello</span>","two\nlines"]);
    },
  };
"#;

#[test]
fn generated_exports_cover_browse_details_and_separate_ordered_chapter_queries() {
    for (latest, kind) in [(true, "latest"), (false, "popular")] {
        let value = call(BOOK, Operation::Popular { page: 4, latest }).expect("listing");
        assert_eq!(
            value,
            Output::Books(vec![Book {
                name: ID.into(),
                path: format!("{kind}-4"),
                cover: None
            }])
        );
    }
    let path = r#"/book?x="leaf"&p=2"#;
    let result = call(BOOK, Operation::Novel { path }).expect("details");
    assert_eq!(
        result,
        Output::Novel(Novel {
            name: "Sea".into(),
            path: path.into(),
            author: Some("A. Tide".into()),
            summary: Some("Waves".into()),
            cover: Some("/cover".into()),
            chapters: vec![
                Chapter {
                    name: "Two".into(),
                    path: format!("{path}/two"),
                    chapter_number: Some(2.0)
                },
                Chapter {
                    name: "End".into(),
                    path: "last".into(),
                    chapter_number: None
                }
            ]
        })
    );
    let content = call(BOOK, Operation::Chapter { path: "one<two" }).expect("pages");
    assert_eq!(
        content,
        Output::Chapter(
            "<p>one&lt;two</p><p>雪 &amp; &lt;span&gt;hello&lt;/span&gt;</p><p>two<br>lines</p>"
                .into()
        )
    );
}

const KTOR: &str = r#"
  globalThis.initHarbour=()=>({id:'7700123456789012345',registered:true});
  globalThis.SourceBridge={
    async getContentText(id,chapter){
      const url=JSON.parse(chapter).key;
      const controller=new AbortController();
      const options=Object.assign(Object.create(null),{
        method:'POST',headers:{Accept:'text/html','Cookie':'hidden','User-Agent':'ignored'},
        signal:controller.signal,body:new TextEncoder().encode('مرحبا')
      });
      const reply=await fetch(url,options);
      const received=[];
      reply.headers.forEach((value,key)=>received.push(key+'='+value));
      if(reply.status!==200 || reply.statusText!=='OK' ||
          received.join(',')!=='content-type=text/html') throw Error('headers');
      const reader=reply.body.getReader();
      const chunks=[];
      let size=0;
      for (;;) {
        const {done,value}=await reader.read();
        if(done) break;
        if(!(value instanceof Uint8Array) || value.length>32768) throw Error('bytes');
        chunks.push(value);size+=value.length;
      }
      await reader.cancel();
      controller.abort();
      const raw=new Int8Array(size+2);
      let offset=1;
      for(const chunk of chunks){raw.set(chunk,offset);offset+=chunk.length;}
      const view=new Int8Array(raw.buffer,1,size);
      const result=new TextDecoder('UTF-8',{fatal:true}).decode(view);
      return JSON.stringify([String(chunks.length),result.slice(-6)]);
    }
  };
"#;

struct KtorBroker;
impl Broker for KtorBroker {
    fn fetch(&mut self, request: Request, _: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        assert_eq!(request.url, "https://catalog.example.org/part");
        assert_eq!(request.method, Method::Post);
        assert_eq!(request.body.as_deref(), Some("مرحبا"));
        assert_eq!(request.headers.len(), 1);
        assert_eq!(request.headers["accept"], "text/html");
        Ok(Response {
            status: 200,
            headers: [
                ("Content-Type".into(), "text/html".into()),
                ("Set-Cookie".into(), "hidden".into()),
            ]
            .into(),
            body: format!("{}💧雨end", "x".repeat(32767)),
        })
    }
}

#[test]
fn ktor_reads_utf8_chunks_and_sanitized_headers_through_the_approved_broker() {
    let result = execute_ireader(
        &Plugin {
            id: ID,
            script: KTOR,
            approved_origins: &["https://catalog.example.org"],
        },
        INIT,
        Operation::Chapter {
            path: "https://catalog.example.org/part",
        },
        &Limits::default(),
        &Cancellation::default(),
        &mut KtorBroker,
    );
    assert_eq!(result, Ok(Output::Chapter("<p>2</p><p>💧雨end</p>".into())));
}

fn callbacks(body: &str, limits: Limits) -> Result<Output, RuntimeError> {
    let script = format!(
        r#"
        globalThis.initHarbour=()=>({{id:'{ID}',registered:true}});
        globalThis.SourceBridge={{async getContentText(){{ {body} }} }};
    "#
    );
    execute_ireader(
        &Plugin {
            id: ID,
            script: &script,
            approved_origins: &[],
        },
        INIT,
        Operation::Chapter { path: "chapter" },
        &limits,
        &Cancellation::default(),
        &mut Offline,
    )
}
#[test]
fn coroutine_dispatch_is_bounded_by_cancellation_jobs_and_deadline() {
    use std::time::Duration;
    let body = r#"
        return new Promise(resolve=>{
            const old=setTimeout(()=>resolve('["old"]'),0);
            clearTimeout(old);
            const late=setTimeout(()=>resolve('["late"]'),30000);
            setTimeout(term=>{clearTimeout(late);resolve(JSON.stringify([term]));},2,'ok');
        });
    "#;
    assert_eq!(
        callbacks(body, Limits::default()),
        Ok(Output::Chapter("<p>ok</p>".into()))
    );
    assert_eq!(
        callbacks(
            "return new Promise(()=>{function again(){setTimeout(again,0)} again()});",
            Limits {
                jobs: 16,
                ..Default::default()
            }
        ),
        Err(RuntimeError::JobLimit)
    );
    assert_eq!(
        callbacks(
            "return new Promise(resolve=>setTimeout(resolve,30000,'[]'));",
            Limits {
                timeout: Duration::from_millis(40),
                ..Default::default()
            }
        ),
        Err(RuntimeError::Deadline)
    );
    assert_eq!(
        callbacks(
            "for(let i=0;i<129;i++) setTimeout(()=>{},30000); return '[]';",
            Limits::default()
        ),
        Err(RuntimeError::Script)
    );
}

#[test]
fn initializer_and_long_id_are_checked_before_broker_access() {
    let cancellation = Cancellation::default();
    let run = |id: &str, init: &str, script: &str| {
        execute_ireader(
            &Plugin {
                id,
                script,
                approved_origins: &["https://catalog.example.org"],
            },
            init,
            Operation::Chapter { path: "key" },
            &Limits::default(),
            &cancellation,
            &mut Offline,
        )
    };
    for name in [
        "init",
        "init0bad",
        "initSea()",
        "init.field",
        "initX;eval",
        "constructor",
        "__proto__",
        "init世界",
    ] {
        assert_eq!(
            run(ID, name, "throw Error()"),
            Err(RuntimeError::InvalidInput)
        );
    }
    for id in ["-1", "+1", "01", "0", "1.0", "a", "9223372036854775808"] {
        assert_eq!(
            run(id, INIT, "throw Error()"),
            Err(RuntimeError::InvalidInput)
        );
    }
    let mismatch = r#"
        globalThis.initHarbour=()=>{
            fetch('https://catalog.example.org/');
            return {id:'7700123456789012346',registered:true};
        };
    "#;
    assert_eq!(run(ID, INIT, mismatch), Err(RuntimeError::InvalidPlugin));
    for script in [
        "globalThis.initHarbour=()=>({id:7700123456789012345,registered:true})",
        "globalThis.initHarbour=()=>({id:'7700123456789012345',registered:false})",
        "globalThis.initHarbour=()=>({id:'7700123456789012345',registered:true})",
        "exports.default={id:'7700123456789012345',parseChapter(){return 'ignored'}}",
    ] {
        assert_eq!(run(ID, INIT, script), Err(RuntimeError::InvalidPlugin));
    }
}

#[test]
fn malformed_results_missing_methods_and_non_text_pages_fail_closed() {
    let limits = Limits::default();
    for code in [
        "return '[]';",
        "return '[null]';",
        "return '[{}]';",
        "return 'not-json';",
        "return ['not serialized'];",
        "return JSON.stringify([' ','']);",
    ] {
        assert_eq!(
            callbacks(code, limits.clone()),
            Err(RuntimeError::InvalidOutput)
        );
    }
    assert_eq!(
        callbacks(
            "return JSON.stringify(['abcdefghijklmnopqrst']);",
            Limits {
                output_bytes: 16,
                ..Default::default()
            }
        ),
        Err(RuntimeError::OutputTooLarge)
    );
    assert_eq!(
        call(BUNDLE, Operation::Chapter { path: "1" }),
        Err(RuntimeError::UnsupportedOperation)
    );
    let broken = BOOK.replace(
        "return JSON.stringify({...book,title:'Sea'",
        "return JSON.stringify({...book,title:''",
    );
    assert_eq!(
        call(&broken, Operation::Novel { path: "1" }),
        Err(RuntimeError::InvalidOutput)
    );
    let many=BOOK.replace("return JSON.stringify([{key:book.key+'/two',name:'Two',number:2},{key:'last',name:'End',number:-1}]);",
        "return JSON.stringify(Array(10001).fill({key:'url',name:'x'}));");
    assert_eq!(
        call(&many, Operation::Novel { path: "1" }),
        Err(RuntimeError::InvalidOutput)
    );
}

#[test]
fn permission_denial_overrides_even_a_kotlin_bridge_that_swallows_network_errors() {
    let guarded = KTOR.replace(
        "const reply=await fetch(url,options);",
        "let reply;try{reply=await fetch(url,options);}catch{return '[\"fallback\"]';}",
    );
    assert_eq!(
        call(
            &guarded,
            Operation::Chapter {
                path: "https://missing.example.org/book"
            }
        ),
        Err(RuntimeError::OriginRequired(
            "https://missing.example.org".into()
        ))
    );
    for path in [
        "file:///tmp/data",
        "http://catalog.example.org/book",
        "https://127.0.0.1/",
        "https://u@catalog.example.org/",
    ] {
        assert_eq!(
            call(&guarded, Operation::Chapter { path }),
            Err(RuntimeError::InvalidRequest)
        );
    }
    let sandbox = callbacks(
        "return JSON.stringify([typeof process,typeof require,typeof WebSocket,typeof XMLHttpRequest,typeof document,typeof Atomics]);",
        Limits::default(),
    );
    assert_eq!(sandbox, Ok(Output::Chapter("<p>undefined</p>".repeat(6))));
}

#[test]
fn a_large_generated_bundle_stays_inside_the_existing_limits() {
    use std::fmt::Write;
    let mut script = String::from("globalThis.bundle={};");
    // Exercise compilation pressure without bundling or running external code.
    for n in 0..10_800 {
        write!(&mut script,
            "bundle.f{n}=function(id,key,query){{const text=String(query);return {{id,key,title:text.toUpperCase(),cover:'/fixture-{n}'}};}};").expect("fixture");
    }
    assert!(script.len() > 1_250_000 && script.len() < 1_600_000);
    script.push_str(BUNDLE);
    let result = call(
        &script,
        Operation::Search {
            term: "Sea",
            page: 1,
        },
    )
    .expect("large UMD bundle");
    assert!(matches!(result,Output::Books(items) if items.len()==1));
}

#[test]
fn waiting_for_a_kotlin_timeout_can_be_cancelled() {
    use std::time::Duration;
    let stop = Cancellation::default();
    let token = stop.clone();
    let worker = std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(50));
        token.cancel();
    });
    let script = r#"
        globalThis.initHarbour=()=>({id:'7700123456789012345',registered:true});
        globalThis.SourceBridge={search:()=>new Promise(resolve=>setTimeout(resolve,30000,'{}'))};
    "#;
    let result = execute_ireader(
        &Plugin {
            id: ID,
            script,
            approved_origins: &[],
        },
        INIT,
        Operation::Search {
            term: "query",
            page: 1,
        },
        &Limits {
            timeout: Duration::from_secs(2),
            ..Default::default()
        },
        &stop,
        &mut Offline,
    );
    worker.join().expect("cancellation");
    assert_eq!(result, Err(RuntimeError::Cancelled));
}
