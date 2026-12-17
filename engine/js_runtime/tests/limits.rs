use nextreader_js_runtime::*;
use std::time::{Duration, Instant};

struct NoNetwork;

impl Broker for NoNetwork {
    fn fetch(&mut self, _: Request, _: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        panic!("no request expected");
    }
}

fn run(script: &str, limits: Limits, stop: &Cancellation) -> Result<Output, RuntimeError> {
    let plugin = Plugin {
        id: "fixture",
        script,
        approved_origins: &[],
    };
    execute(
        &plugin,
        Operation::Chapter { path: "opaque" },
        &limits,
        stop,
        &mut NoNetwork,
    )
}

fn chapter(body: &str, limits: Limits) -> Result<Output, RuntimeError> {
    let script =
        format!("exports.default = {{id:'fixture', async parseChapter(path) {{ {body} }} }}");
    run(&script, limits, &Cancellation::default())
}

#[test]
fn synchronous_and_deferred_loops_are_interruptible() {
    let short = Limits {
        timeout: Duration::from_millis(35),
        ..Limits::default()
    };
    let start = Instant::now();
    assert_eq!(
        run("for (;;) {}", short.clone(), &Cancellation::default()),
        Err(RuntimeError::Deadline)
    );
    assert_eq!(
        chapter("await Promise.resolve(); for (;;) {}", short),
        Err(RuntimeError::Deadline)
    );
    assert!(start.elapsed() < Duration::from_secs(3));
}

#[test]
fn caller_can_cancel_while_a_script_is_spinning() {
    let token = Cancellation::default();
    let stop = token.clone();
    let cancellation = std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(30));
        stop.cancel();
    });
    let limits = Limits {
        timeout: Duration::from_secs(2),
        ..Limits::default()
    };
    assert_eq!(
        run("while (true) {}", limits, &token),
        Err(RuntimeError::Cancelled)
    );
    cancellation.join().expect("cancel thread");
    assert_eq!(
        run("throw Error()", Limits::default(), &token),
        Err(RuntimeError::Cancelled)
    );
}

#[test]
fn pending_promises_have_a_job_cap_and_idle_exit() {
    let limits = Limits {
        jobs: 8,
        ..Limits::default()
    };
    assert_eq!(
        chapter("for (;;) await Promise.resolve();", limits.clone()),
        Err(RuntimeError::JobLimit)
    );
    assert_eq!(
        chapter("return new Promise(() => {});", limits),
        Err(RuntimeError::Stalled)
    );
}

#[test]
fn heap_and_stack_limits_preserve_later_invocations() {
    let limits = Limits {
        heap_bytes: 2 << 20,
        stack_bytes: 128 << 10,
        ..Limits::default()
    };
    assert_eq!(
        chapter(
            "return String(new Uint8Array(8000000).length);",
            limits.clone()
        ),
        Err(RuntimeError::Script)
    );
    assert_eq!(
        chapter(
            "function recurse() { return 1+recurse() } return String(recurse());",
            limits.clone()
        ),
        Err(RuntimeError::Script)
    );
    assert_eq!(
        chapter("return 'ok';", limits),
        Ok(Output::Chapter("ok".into()))
    );
    let limits = Limits {
        heap_bytes: 0,
        ..Limits::default()
    };
    assert_eq!(
        chapter("return 'bad';", limits),
        Err(RuntimeError::InvalidLimits)
    );
}

#[test]
fn input_and_result_limits_count_utf8_bytes() {
    let limits = Limits {
        script_bytes: 4,
        ..Limits::default()
    };
    assert_eq!(
        chapter("return 'x';", limits),
        Err(RuntimeError::ScriptTooLarge)
    );
    let limits = Limits {
        output_bytes: 6,
        ..Limits::default()
    };
    assert_eq!(
        chapter("return '🌲🌲';", limits),
        Err(RuntimeError::OutputTooLarge)
    );
    assert_eq!(
        chapter("return {path:'no'};", Limits::default()),
        Err(RuntimeError::InvalidOutput)
    );
    assert_eq!(
        chapter("throw Error('private');", Limits::default()),
        Err(RuntimeError::Script)
    );
}

#[test]
fn module_must_match_the_approved_id_and_operation() {
    let token = Cancellation::default();
    assert_eq!(
        run("exports.default = {id:'other'}", Limits::default(), &token),
        Err(RuntimeError::InvalidPlugin)
    );
    assert_eq!(
        run(
            "exports.default = {id:'fixture'}",
            Limits::default(),
            &token
        ),
        Err(RuntimeError::UnsupportedOperation)
    );
}

#[test]
fn no_ambient_capabilities_no_dynamic_loader_and_fresh_globals() {
    let code = r#"
      if (globalThis.touched) throw Error('state leak');
      globalThis.touched = true;
      for (const name of ['require','process','Deno','std','os','Worker','XMLHttpRequest',
        'WebSocket','document','WebAssembly','Atomics','SharedArrayBuffer']) {
        if (typeof globalThis[name] !== 'undefined') throw Error(name);
      }
      try { await import('unregistered-test-module'); }
      catch { return 'isolated'; }
      throw Error('unexpected module');
    "#;
    for _ in 0..2 {
        assert_eq!(
            chapter(code, Limits::default()),
            Ok(Output::Chapter("isolated".into()))
        );
    }
}
