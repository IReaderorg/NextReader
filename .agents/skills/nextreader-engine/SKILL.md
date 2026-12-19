---
name: nextreader-engine
description: Implement NextReader Rust behavior, imports, SQLite data changes and source policies. Use for engine changes with no UI dependency.
---

# NextReader Engine

Work in engine. Write a failing test against the public operation with synthetic data. Check clean and repeated imports, restart, interruption and malformed input where relevant. Bound all input sizes before allocating. Keep identifiers stable and transactions short. Do not expose filesystem or arbitrary code execution to extensions.

Run cargo test --locked, cargo fmt --check and cargo clippy --locked --all-targets -- -D warnings. For a changed public binding, also use the bridge workflow.

Keep Rust application operations callable from headless clients. For new data, diagnostics, automation or worker behavior, check CLI applicability and add the matching command when useful. Exercise isolated CLI scenarios before UI runs, then verify FFI and HTTP callers. Check read-only diagnostics before opening unfamiliar files. Record repeatable before and after measurements using the engineering guides for performance-sensitive work.
