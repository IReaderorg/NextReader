# Architecture checks

Run the checker from a development checkout with Git and Python 3.11 or newer.
It compares production sources with one local Git tree and includes the
[application contract audit](application-contracts.md). Use the detailed
report to find the file and line behind a failed check.

```sh
python -B tool/architecture.py
python -B tool/architecture.py check --base HEAD~1 --json
python -B tool/architecture.py report --json
python -B tool/architecture.py dependencies --json
python -B tool/architecture_test.py
```

The Python entry point defaults to `check`. The default base is `HEAD`.
The current side includes staged, unstaged and untracked files outside
ignored paths. For a branch review, pass the fetched merge base to `--base`.
A missing revision stops the check. Fetch that revision and try again. An
unborn branch or the all-zero base used by CI treats the whole tree as new.

## Read the result

- `check` shows new findings and returns 1 for a blocking change.
- `report` lists new, existing and resolved findings and totals per rule.
- `dependencies` shows direct production packages, cross-feature imports
  and strongly connected groups of Dart files or Cargo packages.

Python returns 0 after a successful report or dependency query, including
when `ok` is false. Invalid input, a missing Git base or an incomplete
inspection returns 2. Run `check` for the pass or fail decision.

The version 1 Python JSON contains `operation`, `ok`, `summary`, `rules`,
`findings` and `truncated`. Each finding includes a project-relative
location, rule, severity, status and count. The summary counts `new`,
`existing`, `resolved` and `blocking`. Each new error also counts toward
`blocking`. A `review` requests human attention without blocking CI.

Totals cover all findings. The local report displays at most 200 examples
and 64 rule totals. Dependency output includes at most 200 edges and 20
cycles with up to eight members each. A truncated contract audit contributes
its omitted counts through `contract.omitted`. The report omits source
excerpts, label values, Git arguments, machine paths and artifact names.

## Check a trusted project from the CLI

Pass an absolute path to a checkout you trust. The CLI runs that project's
`tool/dev.py` with an isolated Python interpreter and a restricted Git path.
The commands use the development checkout only. They leave the reader
profile and stored library alone. Use `--dry-run` to validate the request
without starting Python.

```sh
nextreader --json dev architecture check --project "$PWD"
nextreader --json dev architecture report --project "$PWD" --base HEAD~1
nextreader --json dev architecture dependencies --project "$PWD"
```

The CLI accepts local branch, tag and commit names with optional ancestry
selectors. Its explicit base must resolve to an existing tree. The version 1
CLI envelope carries the same summary and a map of per-rule totals.
Contract findings share the `contracts` key. The report and dependency
operations also return production edge counts by ecosystem, distinct
cross-feature file links, cycle counts and edges between recognized
NextReader workspace packages. Source locations, feature names, third-party
package names and example findings stay in the local Python report.

A blocked CLI `check` exits with 9 and returns `architecture_regression`
with counts in `error.details`. Successful report and dependency requests
exit with 0 and use `result.status` to indicate `ok` or `failed`. Invalid
options and missing revisions exit with 2. A malformed checkout response
returns `contract` with exit 9. Use the same base when reviewing a failure
with the local Python report.

## What changes block

| Area | Evidence |
| --- | --- |
| Flutter | A new direct UI literal in a recognized control, a forbidden screen or domain import, a feature data adapter importing presentation, a network client in feature code, or a known parsing or storage call in a screen or shared control |
| Localization | A missing dotted key used by typed NextReader messages, invalid local catalog entry, duplicate JSON key, or inconsistent placeholder or plural shape |
| Rust | A domain reference to application adapters, filesystem, network or database code, or direct database use in the application API, CLI or server |
| Cargo | A production crate cycle, an engine or source library depending on a frontend, or enabling the Flutter or desktop frontend in the CLI |
| Persistence | A lowered or removed schema version, missing registered migration, changed registered SQL without a schema bump, or removed historical backup identifier |
| Contracts | A removed application API file, a missing or stale input stamp, or a current error from the [contract checker](../../tool/contracts.py), including a breaking change against the same base |
| Artifact | A supplied binary exceeds its explicit byte budget |

Use a measured limit for the same target, profile and packaging settings.
The optional Python budget reads the regular file's byte count using the
[build measurement tool](rust-builds.md). Set `BINARY` and `MAX_BYTES` for
a single local artifact before checking it.

```sh
python -B tool/architecture.py check --artifact "$BINARY" --max-bytes "$MAX_BYTES" --json
```

Supplying only one option is an error. Without either option there is no
size comparison. The checkout CLI accepts no file arguments for an artifact.
Review size changes alongside release features, symbols, compressed web
assets and target-specific packages.

## Baselines and exceptions

The checker compares occurrences by rule and internal identity within a file,
following Git renames. Reformatting preserves an existing finding. A duplicate
occurrence counts as new. Both dependency graphs include unchanged callers,
so deleting a catalog key or changing one import can affect another file.
Only changed historical files need a second architecture source read. The
contract audit independently checks its full current inputs and applicable
history. Current contract errors always block. A fresh stamp establishes
the identity of generator inputs. Regenerate through `./tool/dev.ps1 generate`
and check the native and HTTP clients after a signature change.

The tools share bounded regular-file readers. The architecture scan excludes
test trees, dedicated previews, playgrounds, fixture directories, build
output, vendors, generated files and the bridge implementation. It inspects
production screens including backup previews. The contract check inspects
the hand-written HTTP adapter. Neither check opens generated bindings.
Direct bridge imports in screens remain errors. Project controls, Flutter and
small existing UI utility packages are approved at the screen boundary.
Platform implementations and feature composition roots can bind adapters.
Domain code stays independent of those implementations.

A new direct package, a feature adapter using a vendor SDK, cross-feature
presentation or data imports, a Dart cycle or a rewritten historical migration
needs review. Check why the edge exists, who owns it and which supported clients
depend on it. Prefer moving a shared operation to its current owner. Document
any justified exception and add a focused regression before changing a rule.

These checks use project conventions. Pubspec inspection reads the conventional
two-space production dependency block. Cargo inspection reads normal and
target-specific direct dependencies. Macro expansion, transitive feature
selection, arbitrary YAML, indirect UI copy, missing screen behavior and
migration safety still require their dedicated checks. Run the analyzer,
`python -B tool/l10n/import_catalog.py --local-only --check`, the platform
contract tests and historical restore tests as the changed paths require.

## Reviewed Phase 15 findings

The comparison of `f581e24` with `c4bca11` found one new presentation import.
The library's chapter health sheet uses the downloads feature's typed
message translator for repair failures. This keeps queue error codes and
localization in one place. It introduces no storage or network access.

At `f581e24`, 81 existing findings included 54 cross-feature imports, five
Dart import cycles, 12 vendor references, six boundary findings and four
processing calls. The boundary and processing findings include the preference
imports in `app.dart` and `settings.dart`, the chapter view preference codec
and the platform-specific challenge WebView. Keep those locations visible
for review as their owners change. The dependency view counted 74 direct
Cargo edges, 17 Pub edges and 71 feature pairs across 177 file links. No
Cargo cycle was detected.

## Coverage and cost

The previous guard compared imports and direct labels in changed Dart files.
It missed Rust layer violations and processing in a shared Flutter control.
In a Windows copy of the Phase 14 sources at `01ed699`, three untracked
fixtures added a direct label, a shared control calling `jsonDecode` and a
domain import of `rusqlite`. Three alternating local runs on the same input
gave median wall times of 255 ms for the previous guard and 2,864 ms for
the expanded check. The previous guard caught the label. The expanded check
caught all three regressions and identified 80 existing findings separately.
These figures describe that fixture and machine. Changes to package names,
rule identifiers or report fields require corresponding coverage in the
Python tests and the CLI's validated result types.
