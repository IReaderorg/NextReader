# Omnira engineering roadmap

[Architecture](../ARCHITECTURE.md) identifies owners. [Migration](../MIGRATION.md) tracks product parity. This roadmap records longer-term priorities and how to verify them. A planned capability belongs in [parity](../PARITY.md) only after testing its actual workflow.

## Priorities

The [30 December release order](engineering/productivity-roadmap.md#current-release-work) takes precedence over the older priorities below. Keep the Windows release moving during native iOS and playback work. Source expansion follows the app fixes.

Follow the [current execution order](engineering/productivity-roadmap.md#execution-order) on two parallel tracks. Finish active data and privacy checks first. Then prioritize [complete IReader feature coverage and smooth navigation on older hardware](engineering/ireader-screen-coverage.md) alongside [backward-compatible universal sources and the shared factory](engineering/universal-sources.md). The source list stays unchanged. Keep all phases 0–32, a [client capability matrix](engineering/capability-matrix.md) and a separate [release decision](engineering/production-readiness.md) per platform. Record externally blocked evidence and continue independent verification.

The [developer productivity plan](engineering/productivity-roadmap.md) uses existing verification and CLI infrastructure to advance the v1 reader, downloads, speech, offline use and data recovery. See the [progress log](engineering/progress.md) for verified milestones, measurements and the next integration step. The [CLI design and initial baseline](cli-roadmap.md) identifies reusable operations and missing application APIs.

Carry automated architecture checks, data recovery tests and privacy-safe diagnostics into each migration where they apply. Preserve the reading experience on low-memory and E-Ink devices. Keep the core reader usable offline without accounts, external sources or model providers.

| Area | Focus | Evidence of progress |
| --- | --- | --- |
| 1 | Finish the Rust application engine | One callable Rust operation serves native Flutter and the headless server. Adapters own vendor types. Shared fixtures exercise version changes, cancellation, errors and older clients. |
| 2 | Establish performance baselines | Record startup, open chapter, a 10,000-book shelf, search, backup, sync and large chapter filtering. Capture latency distributions, peak memory, database work and bytes per bridge call on named build profiles. Gate stable budgets in CI and investigate sustained timing changes on comparable hardware. |
| 3 | Enforce boundaries in CI | Test dependency direction, vendor imports, generated types, localization, wire agreement and historical upgrades. Add representative golden screens, unused dependency audits and secret scanning. Keep known gaps visible and shrink them over time. |
| 4 | Share scheduling and cache policy | A foreground chapter can open during a backlog. Exercise priority, cancellation, restart, backoff, quotas and invalidation. Apply common policies for standard, low-memory, E-Ink, battery saver, desktop and web configurations. |
| 5 | Protect personal history | Verify portable, documented backups, rotation with a known-good copy, corrupt database recovery, transactional restores and recoverable deletion. Migrate between sources and check progress, bookmarks, annotations, history and offline chapters. |
| 6 | Make synchronization resilient | Reopen with no network, resume a persistent queue, retry interrupted batches, resolve concurrent edits and disconnect an account without losing local changes. Exercise incremental transfers and prevent duplicate writes. |
| 7 | Complete shared design and accessibility | Use semantic tokens, primitives, composed controls and feature sections. Test loading, empty and error states, focus, shortcuts, large text, contrast, RTL, reduced motion and E-Ink redraws on representative screens. |
| 8 | Diagnose end-to-end delays | Trace a chapter open from interaction to visible text with one opaque operation ID. Measure bridge, storage, processing and rendering separately. Surface slow queries, worker backlog and cache statistics in developer diagnostics. Test redaction before any optional report export. |
| 9 | Harden source compatibility | Run a shared compatibility suite before updates. Verify declared permissions, trust and signing policy, bounded execution, per-source rate limits, health checks and rollback. Broken sources must leave reading and library management available. |
| 10 | Extend the engine on demand | Reuse the headless API for a CLI, self-hosted or E-Ink clients, and optional integrations when there is a concrete workflow. Offer local or explicitly approved remote providers for translation, speech, dictionaries, summaries, glossary assistance and search. Keep credentials in the vault. |

Complete [cleanup and performance improvements](engineering/productivity-roadmap.md#cleanup-and-performance) after the current implementation and before final Omnira 1.0 verification.

## Reviewing a migration

- Name the operation, its data owner, the affected clients and how a mixed-version upgrade behaves.
- Capture the current result and representative cost. Test the failure path first. Compare the replacement on the same fixtures.
- Exercise restart and rollback with an isolated copy. Retain originals whenever a conversion is incomplete. Verify that a preview accurately describes the subsequent write.
- Document the observed result and untested combinations. Use aggregate timings and synthetic data in reports. Keep credential values, account details, user text and personal paths out of fixtures and logs.
- Remove the superseded path once verified. Expire any temporary rollout switch after compatibility and recovery checks pass.
