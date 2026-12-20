# Translation engine

The native bridge and the Windows server use the same Rust operations. The
[translation guide](translation.md) covers settings, language choices and
reading rules. SQLite schema 20 adds a device-local queue. Completed chapter
translations keep their existing format and backup behavior.

## Approval and delivery

1. Show the user the current server, language pair, chapter selection and
   glossary choice. Pass the approved reading settings revision and
   `approved=true` to `translation_start`. Saving settings alone sends nothing.
2. Supply one book ID and the selected chapter indices for the background
   queue. For a foreground reader request, also supply the original text so
   the engine can reject a changed chapter. For speech, supply text and no
   indices. Speech results stay in memory.
3. Keep the opaque IDs returned in `submitted`. Read `translation_state` for
   status, progress and stable error codes. Its task list contains no
   chapter bodies, translated fragments, prompts, addresses or API keys.
   Only a task with `saved=true` wrote a saved translation.
4. Read a completed foreground result through `translation_result`. If a
   reader result could not be saved, it can still be displayed and the task
   reports the save failure. Use `dismiss` when the sheet closes. Abandoned
   foreground results expire on the next access after 15 minutes. A process
   restart discards the in-memory results. A foreground request interrupted
   by a crash may reserve that chapter for up to 15 minutes after its last
   checkpoint, preventing duplicate requests from another process.

The engine reads settings and scoped rules from one snapshot. A replacement
approval binds the provider fingerprint to the prior saved text, timestamp,
title, languages and original fingerprint. The worker checks the approved
revision, provider, original chapter and prior saved values before sending
each batch and again inside the publication transaction. A change requires
new approval even if two edits used the same millisecond.

Earlier queue entries recorded only the provider fingerprint and timestamp.
For an older replacement, retry returns `translation.stale` before dispatch.
Dismiss the old attempt after checking that no other process is working on
it, then review the current text and start a new request. An older task
without a prior translation can still resume if the slot remains empty.

LibreTranslate receives an array of fragments and an optional API key in
the JSON body. DeepL and OpenAI-compatible servers receive optional
authorization headers. OpenAI-compatible servers also receive the chosen
model and instructions. The shared HTTP adapter enforces the destination
policy, timeout and decoded response limit. It does not follow redirects
or automatically replay requests. A loopback address refers to the device
running the engine, which is the Windows host for a browser session.

## Queue controls and recovery

The engine runs one foreground task and one background task at a time per
library. Approval of a group is atomic. Repeating an active background
selection with the same settings and content returns the existing task ID.

| `translation_control` action | Effect |
| --- | --- |
| `pause` | Stops the background queue at a batch boundary. An already dispatched response can still be validated and checkpointed. |
| `resume` | Continues the background queue. Foreground translation runs independently. |
| `cancel` | Aborts the selected request. An attempt that finishes late cannot publish its response or overwrite a retry. |
| `retry` | Requires the same approved settings and original. Supply a fresh API key if needed. The first unconfirmed batch runs next. |
| `dismiss` | Deletes a foreground task or a finished background task and its checkpoints. |
| `clear` | Removes inactive background tasks. Saved translations remain available. |

Background checkpoints and cursor updates commit in one transaction per
validated batch. The last checkpoint survives a failed save, so retry can
finish that write without contacting the provider. Publication updates the
saved translation and task together and removes the checkpoints. Removing
a book removes its associated tasks. Background checkpoints are local
unencrypted text, as are saved translations. Queue data is excluded from
portable backups.

After a restart, the new session shows unfinished background tasks as
`failed` with issue `interrupted`. The same applies if a second engine
process opens the library. Reading the queue or clearing finished tasks
leaves the other process's work intact. Check that the other process has
stopped before explicitly retrying or dismissing an interrupted task.
Retry takes ownership and ignores late replies from the previous worker.
Keys are held only for the active request group and never persisted. If a provider accepted a
request before a connection failed or the process exited, its billing
outcome can be unknown. Retrying that unconfirmed batch may incur a charge.
Completed checkpoints are never sent again.

## Bounds and verification

- At most 256 tasks per library, including history, and four retained
  foreground tasks. Clear finished tasks to make space. A group can contain
  at most 32 MiB of UTF-8 text across originals and translations being replaced.
- Each chapter is limited to 500,000 UTF-16 units before and after preparation.
  Batches contain at most 32 fragments and 2,000 UTF-16 units. Each chapter
  can use at most 256 batches.
- A provider response is limited to 256 KiB and 40 seconds. Wrong fragment
  counts, invalid JSON, empty fragments and malformed text fail the batch.
  The output limit is 2,000,000 UTF-16 units. Saved records also have a
  2 MiB UTF-8 limit.
- `translation_bilingual` interleaves nonempty paragraphs and keeps unmatched
  paragraphs from the longer side. One empty side leaves the other unchanged.

From `engine`, run `cargo test --locked -p nextreader_engine --lib translation_service`
and `cargo test --locked -p nextreader_engine --test translation_service`.
Tests use synthetic libraries and loopback HTTP fixtures. They require no
live account, user book or external provider.
