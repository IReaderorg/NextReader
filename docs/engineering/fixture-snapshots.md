# Reuse a synthetic database

Create one snapshot from a [fixture recipe](fixtures.md), then copy it into a new developer profile for each worker. The original database is seeded in a disposable directory. This command accepts no existing database, source profile, backup or file path.

```sh
nextreader dev fixture snapshot create baseline --books 100 --chapters 1000 --seed 42
nextreader dev fixture snapshot create scale --preset large
nextreader dev fixture snapshot list --json
nextreader dev fixture snapshot inspect baseline
nextreader --profile worker-a dev fixture snapshot restore baseline --dry-run
nextreader --profile worker-a dev fixture snapshot restore baseline
nextreader --profile worker-b dev fixture snapshot restore baseline
nextreader --profile worker-a database verify
nextreader dev fixture snapshot remove baseline --dry-run
nextreader dev fixture snapshot remove baseline --yes
```

Use short, nonprivate names. The snapshot and profile names follow the same rules and occupy separate namespaces. Creation refuses to replace an existing snapshot. Restoration requires a fresh `--profile` name, even with `--yes`. For an existing profile, choose a new destination or use the separate [profile reset workflow](fixtures.md) to reseed it.

The default recipe is `small`. The `large` preset holds 10,000 books and 100,000 chapters. Use `--books 100` for a 100-book library, or choose `empty`, `offline`, `downloads`, `migration`, `corrupted`, `rtl` or `accessibility`. Downloads preserve a previous session's interrupted job and a second retryable failure. The RTL and large-text presets retain their own reading preferences.

## What the checks mean

- `list` reads bounded headers only. A result with `verified: false` has not passed the full checksum check.
- `inspect` verifies the format, name, recipe, engine schema, fixture version, length and SHA-256 checksum. It never opens the sealed package as a SQLite database.
- `restore` checks the same fields while streaming the database into private staging. It verifies the staged library with the existing read-only diagnostics before publishing the profile. A normal fixture must be healthy and match the recipe counts. The historical fixture must still need its v5 upgrade. The recovery fixture must contain the exact synthetic damaged-file marker.
- `restore --dry-run` validates the package and destination without creating a database. The staged SQLite check occurs only on the real restore.
- `remove` requires `--yes` to delete one verified package. It preserves restored profiles. No automatic pruning or recursive directory cleanup runs against the snapshot catalog.

Each restored database is a writable byte copy. Generation leases, logs, temporary files, source state, credentials and service settings from other profiles are never copied. The owner manifest and working directories are created anew. Changes to one profile cannot modify the package or a sibling copy.

## Limits and recovery

The catalog lives in `.snapshots-v1` under the [developer home](fixtures.md). A catalog lease serializes changes. Another process can restore a different package while a copy is running. An active package returns `busy`. Wait for the owner and retry. A nonempty WAL or rollback journal prevents sealing.

Each read-only `.nrs` package has an 8-byte magic and version marker, a little-endian 32-bit header length, up to 1 KiB of typed JSON metadata, up to 128 MiB of database bytes and a 32-byte SHA-256 digest covering all preceding bytes. Transfers check cancellation between 64 KiB chunks. The directory permits 64 entries besides its lease. There is no executable payload or archive expansion step.

The checksum detects corruption. It does not authenticate a package from another machine. Keep the catalog private and use only entries created by this command. Writable files, links, aliases, unrecognized metadata, unsupported versions and mismatched checksums prevent restoration and deletion. An incompatible schema or fixture version requires a fresh snapshot. If an interruption leaves an unexpected file or unsealed package, close all developer commands and inspect it manually. Preserve any unknown data.
