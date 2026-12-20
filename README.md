# CleanSweep

CleanSweep is a modular Linux Bash CLI for the CSE 210 Operating Systems Lab.
It helps users understand disk usage, find large, old, temporary, and duplicate
files, and review cleanup candidates before removing them. Runtime data is kept
in plain files; CleanSweep does not use an external database.

## Architecture

```text
                         +----------------------+
                         |  cleansweep.sh       |
                         |  CLI / argument parse|
                         +----------+-----------+
                                    |
                +-------------------+-------------------+
                |                   |                   |
        +-------v------+    +-------v------+    +-------v------+
        | common.sh    |    | scan.sh      |    | duplicates.sh|
        | config, logs,|    | df, du, find,|    | size groups, |
        | validation  |    | stat, sort    |    | content hash |
        +-------+------+    +-------+------+    +-------+------+
                |                   |                   |
        +-------v------+    +-------v------+    +-------v------+
        | guards.sh    |    | queue.sh     |    | cleanup.sh   |
        | canonical &  |    | flat TSV     |    | preview,     |
        | safety checks|    | candidate list|   | guarded rm   |
        +--------------+    +-------+------+    +-------+------+
                                    |                   |
                                    +----------+--------+
                                               |
                                      +--------v---------+
                                      | report.sh        |
                                      | audit, history,  |
                                      | cleanup reports  |
                                      +--------+---------+
                                               |
               +-------------------------------+-------------------------+
               |                               |                         |
         state/*.tsv                    queues/*.queue             logs/*.log
         scan/snapshots                  pending items              reports/*.md|txt
```

The libraries are sourced by the entrypoint. GNU utilities do the filesystem
inspection and file operations; Bash handles argument parsing, control flow,
and the flat-file workflows. Filenames are traversed with NUL-delimited
interfaces where needed, and rendered in escaped or encoded form for output
formats.

## Live lab demo

Run the demo setup as an unprivileged user:

```bash
bash scripts/demo_sandbox.sh
```

It creates `/tmp/cleansweep_demo` with synthetic fixtures and a sandbox-specific
configuration, then prints copyable scan, duplicate, queue, preview, cleanup,
history, and report commands. It writes a 100 MiB sample file and refuses to
overwrite an existing `/tmp/cleansweep_demo`; inspect or move an existing path
yourself before rerunning. The setup script does not run cleanup.

## Prerequisites

- Linux (the project targets GNU/Linux behavior).
- Bash 4 or newer.
- GNU coreutils, including `df`, `du`, `stat`, `realpath`, `sort`, `numfmt`,
  `sha256sum`, `date`, `rm`, and `rmdir`.
- GNU findutils (`find` with `-print0`).
- `md5sum` is only needed as a fallback if `sha256sum` is unavailable.

`find` is provided by GNU findutils, not GNU coreutils. The test runner also
uses common shell utilities such as `awk`, `grep`, and `head`.

## Quickstart

```bash
git clone <repository-url>
cd CleanSweep
cp config/cleansweep.conf.example config/cleansweep.conf
chmod +x cleansweep.sh tests/run_tests.sh
```

Edit `config/cleansweep.conf` and set `TARGET_PATHS` to directories you own and
want to inspect. Review `PROTECTED_PATHS`, thresholds, filename globs, and
runtime directories as well. The example configuration targets
`$HOME/Downloads` and `$HOME/.cache`; change it to suit your machine.

Configuration files are sourced as Bash code. Only load a configuration file
you trust. If `config/cleansweep.conf` is absent, the CLI uses
`config/cleansweep.conf.example`.

```bash
./cleansweep.sh check-config
./cleansweep.sh scan summary
./cleansweep.sh scan large --min-size 250M
./cleansweep.sh dupes --min-size 1M
./cleansweep.sh queue add --from-scan --type temp
./cleansweep.sh preview
./tests/run_tests.sh
```

CleanSweep refuses to run with effective UID 0 unless `--allow-root` is
explicitly supplied. Prefer an unprivileged account; do not use `sudo` to run
CleanSweep. Cleanup itself never invokes `sudo`.

## CLI reference

General form:

```text
./cleansweep.sh [OPTIONS] COMMAND [ARGS...]
```

Global options can be placed before or after the command:

| Option | Meaning |
| --- | --- |
| `--config FILE` | Load a trusted Bash config file. |
| `--target PATH` | Replace configured target paths; may be repeated. |
| `--protected PATH` | Replace configured protected paths; may be repeated. |
| `--min-size SIZE` | Large-file threshold for `scan large`; minimum candidate size for `dupes`. |
| `--large-size SIZE` | Alias for `--min-size`. |
| `--older-than DAYS` | Override the stale-file age in whole days. |
| `--age DAYS` | Alias for `--older-than`. |
| `--format table\|tsv\|pipe\|json` | Select output format for scans and duplicate results. |
| `--json`, `--tsv` | Shortcuts for `--format json` and `--format tsv`. |
| `--exclude-regex REGEX` | Exclude matching paths from duplicate scans or duplicate queue imports; may be repeated. |
| `--state-dir PATH` | Override the state directory. |
| `--queue-dir PATH` | Override the queue directory. |
| `--log-dir PATH` | Override the log directory. |
| `--report-dir PATH` | Override the report directory. |
| `--allow-root` | Explicitly permit running with effective UID 0. |
| `--help`, `--version` | Display usage or version information. |
| `--banner` | Show the plain ASCII banner when stdout is a terminal and the output format is `table`. |

Sizes accept a positive integer in bytes or a `K`, `M`, or `G` suffix (for
example `250M`, using powers of 1024). Age values are positive whole days.
The default large-file threshold is 100 MiB; the default duplicate minimum is
1 byte.

### Commands

| Command | Behavior |
| --- | --- |
| `scan [MODE]` | Scan candidates; default mode is `all` (also `candidates`). |
| `scan summary` | Show filesystem usage and top target subdirectories by size. |
| `scan large [--min-size SIZE]` | List files at or above the size threshold. |
| `scan old [--older-than DAYS]` | List files at least the specified age. |
| `scan empty` | Find empty directories, excluding protected paths. |
| `scan temp` | Find files matching configured temporary-file globs. |
| `dupes [--min-size SIZE]` | Group same-size files, then hash candidates to identify exact content duplicates. |
| `queue add PATH` | Add a file candidate to the pending queue. |
| `queue add --from-scan [--type TYPE]` | Import candidates from the latest scan snapshot. Types: `large`, `temp`, `old`, `empty`, `dupe`. |
| `queue list` | Display queued items after revalidating their safety. |
| `queue remove ID` | Remove a queue entry by its numeric ID. |
| `queue clear [--yes]` | Clear the queue; asks for confirmation unless `--yes` is given. |
| `preview` | Summarize queued items and show paths failing safety checks without changing files. |
| `clean [--dry-run]` | Capture before/after snapshots and record cleanup results. Actual cleanup requires the exact uppercase token `DELETE` on stdin. |
| `report [--format md\|txt]` | Write a timestamped report for the latest cleanup run; default format is Markdown. |
| `history [--limit N]` | Show recent audit records; default limit is 20. |
| `check-config` | Validate the selected configuration without running a scan. |

Examples:

```bash
./cleansweep.sh --target "$HOME/Downloads" scan large --min-size 500M
./cleansweep.sh --target "$HOME/Downloads" --json scan temp
./cleansweep.sh dupes --min-size 10M --exclude-regex '(^|/)(build|\.git)(/|$)'
./cleansweep.sh queue add --from-scan --type large
./cleansweep.sh queue list
./cleansweep.sh preview
./cleansweep.sh clean --dry-run
printf 'DELETE\n' | ./cleansweep.sh clean
./cleansweep.sh report --format md
./cleansweep.sh history --limit 10
```

Machine-readable output is written to stdout; informational and error messages
are written to stderr. Human-readable tables fit an 80-column terminal;
long paths and duplicate digests are abbreviated there, while TSV/JSON output
retains full values. The ASCII banner is shown for an interactive no-command
invocation or with `--banner`, and is omitted for non-TTY or machine-readable
output. It is uncolored; `NO_COLOR` continues to suppress ANSI colors in logs.
Scan invocations atomically refresh
`state/last_scan.tsv` with a UTC generation timestamp. Queue items are stored
in `queues/pending.queue`; audit records are appended to `logs/audit.log`.
Cleanup snapshots and per-item results are stored under `state/` and `logs/`,
and generated reports go under `reports/`. Relative runtime directory settings
are resolved from the repository root.

## Safety model

CleanSweep is designed around visibility and explicit review, not unattended
deletion:

1. **Least privilege:** root execution is rejected by default. CleanSweep
   never calls `sudo`.
2. **Protected locations:** cleanup rejects `/`, system directories
   (`/bin`, `/boot`, `/dev`, `/etc`, `/lib`, `/lib64`, `/proc`, `/root`,
   `/run`, `/sbin`, `/sys`, `/usr`, `/var`), `$HOME` and its ancestors, and
   configured `PROTECTED_PATHS`.
3. **Canonical-path checks:** candidates are resolved using `realpath -m`.
   Cleanup candidates must remain within a configured target. Symlinks or
   traversals that resolve outside the target root are rejected.
4. **Project protection:** files in or identifying project roots containing
   `.git`, `Makefile`, `go.mod`, or `package.json` are blocked by default.
   `ALLOW_PROJECT_ROOT_CLEANUP=true` disables this project-marker check; use
   that override only when the configuration and target are trusted.
5. **Queue revalidation:** paths are checked when added, listed, previewed, and
   immediately before removal. File metadata and stored hashes are also
   validated where available.
6. **No recursive removal:** files are removed individually with `rm`; queued
   directories are removed with `rmdir`, which succeeds only for empty
   directories. The configured target root itself is not offered or accepted
   for directory removal. No wildcard or recursive tree deletion is used.
7. **Human confirmation:** a real cleanup requires the exact token `DELETE`
   read from stdin. `--dry-run` records a non-removing run.

Safety checks reduce risk but do not eliminate every race with concurrent
filesystem changes, nor do they replace backups or careful review. Inspect
`preview` output and reports before approving a cleanup.

## Sample output

Illustrative duplicate table output. `HASH8` is a digest prefix, and the `KEEP`
row is the suggested canonical copy; paths are abbreviated to fit:

```text
SET HASH8        SIZE FILES   RECLAIM ROLE      PATH
1   4a1b2c3d   4.0KiB     2    4.0KiB KEEP      /data/photos/original.jpg
1   4a1b2c3d   4.0KiB     2    4.0KiB DUPLICATE /data/photos/copy.jpg

Total reclaimable: 4.0KiB
```

Use TSV or JSON when full paths and digests are needed.

Illustrative non-mutating cleanup preview:

```text
Cleanup queue preview
Total queued items: 2
CATEGORY                 ITEMS     QUEUED_BYTES
temp                         2             4096
Valid queued items: 2
Total bytes to reclaim: 4096
Paths failing safety checks: 0
READY item=1 action=delete_file size_bytes=2048 reason=temp path=/data/cache/item.tmp
READY item=2 action=delete_file size_bytes=2048 reason=temp path=/data/cache/old.tmp
```

## Tests

Run the integration suite from the repository:

```bash
./tests/run_tests.sh
```

The runner creates a temporary fixture root, directs its working directory and
`TMPDIR` there, and removes that specific root on exit. It checks Bash syntax,
configuration and validators, scans and duplicate detection, queue behavior,
safety rejection, preview and cleanup confirmation, audit history, and both
report formats.
