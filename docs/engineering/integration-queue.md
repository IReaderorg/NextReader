# Verify a queue of pinned changes

Use a queue when independent workers have committed changes on local branches and the coordinator wants to test their combined effect. Queue checks leave the current branch, user worktrees, index and source files in place. A passing run describes a temporary candidate. The coordinator still reviews and applies changes and verifies the actual integrated revision before committing.

## Describe the work

Start on the clean coordinator revision. Obtain the full commit IDs locally.

```sh
git rev-parse --verify HEAD
git rev-parse --verify codex/shelf-query
git rev-parse --verify codex/shelf-view
```

Save this example as `.local/tasks.json`, replacing each placeholder with its full lowercase commit ID. All revisions must already exist in the coordinator repository.

```json
{
  "schemaVersion": 1,
  "id": "shelf",
  "base": "<coordinator-commit>",
  "tasks": [
    {
      "id": "query",
      "owner": "engine",
      "feature": "shelf",
      "scopes": ["engine/src/data/shelf.rs", "engine/tests/shelf_query.rs"],
      "head": "<query-commit>"
    },
    {
      "id": "view",
      "owner": "flutter",
      "feature": "shelf",
      "scopes": ["app/lib/features/library", "app/test/library"],
      "head": "<view-commit>",
      "dependsOn": ["query"]
    }
  ]
}
```

Each task defaults to the queue base. If the view branch starts from the query commit, also add `"base": "<query-commit>"` to the view task. A different task base must be the head of a direct prerequisite. Declare every change in the task's own diff, including both paths of a rename.

- Use 1–32 tasks, unique lowercase IDs up to 48 characters, a [known feature](smart-tests.md) and 1–32 literal, repository-relative file or directory scopes per task. The [workspace](workspaces.md) naming and path rules apply. IDs and paths are visible in local reports, so use project names and omit personal details.
- Owners are `engine`, `flutter`, `tooling` and `coordinator`. The coordinator owns shared contracts and schema edits. Directory claims include children and compare case-insensitively. Overlapping claims block both tasks, even across dependency levels.
- For an active reservation, set `workspace` to its exact name and match its feature and scopes. A reservation without a `head` appears as `reserved`. Pin its commit when ready. Other workers' claims remain protected.
- The manifest accepts data only. Duplicate keys, arbitrary commands, globs, unknown fields, traversal, missing prerequisites and cycles are rejected. Keep the JSON within 512 KiB and outside `.local/queue`.

## Plan, verify and inspect

The PowerShell equivalents are `./tool/dev.ps1 queue -Plan -Manifest .local/tasks.json`, `-Status` or `-Check`. Only `-Check` accepts `-TrustCode`. Add `-Level milestone` or `-Level release` for broader checks. Use `-DryRun` for a preview and `-Json` for the machine-readable result.

```sh
python -B tool/dev.py queue plan --manifest .local/tasks.json --json
python -B tool/dev.py queue check --manifest .local/tasks.json --dry-run --json
python -B tool/dev.py queue status --manifest .local/tasks.json --json
```

The previews read the manifest, Git metadata and reservations. Inspect `clean`, `pinned`, `ready`, `batches`, task statuses and issues. All prerequisites must pass before a waiting task runs. Previews never launch candidate code or create queue state. A check without `--trust-code` also produces a preview.

Review every selected commit, including build scripts and tests, before enabling execution. A detached checkout isolates files and build outputs. It provides no sandbox against hostile code. Use only trusted local changes.

```sh
python -B tool/dev.py queue check --manifest .local/tasks.json --trust-code --json
python -B tool/dev.py queue check --manifest .local/tasks.json --level milestone --trust-code --json
```

1. The coordinator checkout must be clean at the manifest base. The queue holds a lease in ignored `.local/queue/` and transfers the pinned histories to a private Git store. No remote, linked object store, live index or user worktree registration is required. Each merge uses the task's declared base and a private index. Resolve conflicts in the owning branch, review the new commit and refresh its pin.
2. Ready tasks are combined in manifest order. The standard verification planner selects feature checks from the complete candidate diff and declared features. An actual failed check splits a batch into smaller groups. Each retry includes all previously accepted tasks. This catches interactions and leaves unrelated passing work available. Dependents of a failed task stay blocked.
3. Each attempt starts with a fresh detached checkout, temporary profile and temporary files. The run can reuse its own Cargo artifacts across newer checkouts. Equal or backwards timestamps select an isolated target. Toolchain caches follow normal project settings. No queue option selects a device, Android installation or existing reader profile. Requested broad checks can build and inspect platform packages. Run the integrated Android probe separately with the explicitly selected device. Each attempt reports elapsed wall time, so overlapping checks count once.
4. `--level milestone` and `--level release` add an independent full verification of the final accepted union. Missing, skipped, changed, mismatched or reused broad results cannot establish a pass. A successful feature batch alone never satisfies these levels.

## Read the evidence

JSON schema version 1 includes `integrated` for the accepted feature subset and `attempts` for each combined candidate. Match the candidate commit and tree, level, planned check IDs, timings, failures and evidence. Successful evidence requires a clean unchanged candidate and matching revision, input and environment digests. `elapsedMs` sums check durations, which may overlap. The original source is checked again between attempts. A changed source, manifest or relevant reservation invalidates the run. Unrelated reservations may continue.

| Result | Meaning | Exit |
| --- | --- | --- |
| `planned` | Read-only preview, including any blocked tasks | 0 |
| `passed` | All tasks and the requested level passed | 0 |
| `partial` | A subset passed, with remaining failures or blocked work | 1 |
| `blocked`, `failed` or `stale` | Resolve the reported issue and run again | 1 |
| `error` | Invalid inputs, busy queue, unavailable Git or unsafe local state | 2 |
| `interrupted` error code | Interrupted by the operator | 130 |

The queue removes its temporary Git and build directories on normal exit and handled failures. It keeps only the latest local evidence per ID in `.local/queue/<id>.json`. `status` reports the previous level, outcome and `lastRun.matches` for the current inputs. This is historical information. Each check independently verifies its candidate. Reports omit raw command output, source content and environment values.

The local guardrails allow up to 20,000 tree entries, 512 MiB of checked-out content and a 512 MiB history pack. Symlinks, submodules, case aliases and special paths are refused. Run `python -B tool/test_integration_queue.py` for temporary Git histories and controlled verification outcomes without SDK builds.

## Planning overhead

After a clean input snapshot, discovery compares the two immutable Git trees directly. Dirty checkouts still examine the staged, unstaged and untracked paths separately. Both the coordinator and the inner runner independently check the source before and after each attempt.

On Windows a synthetic 128-file repository with one committed change took 28 Git processes per candidate before this optimization and 16 afterwards. In five alternating warm pairs the median fell from 1,135.67 ms to 700.32 ms. The inner runner went from 14 to eight processes and from 527.25 ms to 323.92 ms. The executor was stubbed to isolate planning and validation. The selected checks, recipe digest and evidence matched. These measurements exclude SDK builds and test time.
