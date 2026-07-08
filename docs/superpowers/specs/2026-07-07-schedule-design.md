# `ccs schedule` — Design Spec

## Context

`ccs` lets you switch between isolated Claude Code account profiles, and `ccs run [args]` runs `claude` under the active profile. There's currently no way to fire off a Claude Code prompt at a future time or on a recurring basis without a terminal open and babysitting it. This spec adds `ccs schedule`, a subcommand group that schedules one-off or recurring prompts to run unattended, under a specific profile, via cron.

## Goals

- Schedule a single prompt to run once at a future time.
- Schedule a prompt to run repeatedly on a cron-style recurrence.
- Jobs run under a specific profile's isolated config, independent of whatever profile happens to be active later.
- Jobs run unattended (no TTY), so they must not block on interactive permission prompts.
- Users can list, inspect logs for, and remove scheduled jobs.

## Non-goals

- No GUI/notification integration (log file only, per earlier decision).
- No free-form natural language time parsing (e.g. "next monday morning") — only the fixed formats below.
- No job editing — removing and re-creating a job is good enough.
- No dependency on `at`/atrun or `launchd`; cron only.

## Storage layout

```
~/.claude-profiles/schedules/
├── <id>.meta        # key=value lines: type, profile, claude_bin, spec, created
├── <id>.prompt      # raw prompt text, verbatim
└── logs/
    └── <id>.log     # appended on every run, each run prefixed with a timestamp
```

`<id>` is generated as `date +%s`_`$RANDOM` (e.g. `1783670400_14231`) — no external dependency like `uuidgen`.

`.meta` example for a recurring job:
```
type=cron
profile=work
claude_bin=/opt/homebrew/bin/claude
spec=0 9 * * *
created=1783670400
```

For a `once` job, `spec` holds the resolved 5-field cron line computed from `<when>` (e.g. `30 14 8 7 *`).

## Crontab integration

Every job ccs manages appears as exactly one line in the user's crontab, tagged with a trailing comment so ccs can find and remove only its own lines without disturbing any pre-existing crontab entries:

```
<min> <hour> <dom> <mon> <dow> <abs-path-to-ccs> schedule _run-job <id> >> <abs-path-to-log> 2>&1 # ccs-schedule:<id>
```

- `<abs-path-to-ccs>` is resolved at schedule-creation time (`command -v ccs`, falling back to the invoking script's own resolved path) and embedded literally, since cron's PATH is minimal.
- Reading/writing the crontab is done via `crontab -l` (ignore "no crontab for user" error) piped through a filter, then `crontab -` to reinstall. All ccs-authored lines are identified by the `# ccs-schedule:<id>` suffix; add appends, remove filters out the matching line.

## Commands

### `ccs schedule once <when> "<prompt>" [--profile <name>]`

Schedules a one-shot job. `<when>` supports exactly these formats (checked in order):

1. Explicit: `"YYYY-MM-DD HH:MM"`
2. `"today HH:MM"` / `"tomorrow HH:MM"`
3. Relative: `"in N minutes"`, `"in N hours"`, `"in N days"`

Resolution: convert `<when>` to epoch seconds using a portable helper that tries GNU `date -d` first, then falls back to BSD `date -j -f` / `date -v` (covers both Linux and macOS). Reject if the resulting epoch is in the past. Extract `minute hour day-of-month month` from the epoch (`date +"%M %H %d %m"` on the resolved epoch) and use `*` for day-of-week, giving the 5-field cron spec stored in `.meta`.

### `ccs schedule cron "<min hour dom mon dow>" "<prompt>" [--profile <name>]`

Schedules a recurring job. The cron spec is taken as-is after validating it splits into exactly 5 whitespace-separated fields (no semantic validation of ranges — cron itself will reject garbage when installed, which is caught and surfaced as an error).

### `ccs schedule list`

Iterates `<id>.meta` files, printing for each: id, type, resolved schedule, profile, and the first line of the prompt (truncated), matching the visual style of `cmd_list`.

### `ccs schedule remove <id>`

Removes the crontab line tagged `ccs-schedule:<id>`, then deletes `<id>.meta`, `<id>.prompt`, and `logs/<id>.log`. Dies if no `.meta` exists for `<id>`.

### `ccs schedule logs <id>`

`cat`s `logs/<id>.log`. Dies with a clear message if the id doesn't exist or has no log yet.

### `ccs schedule _run-job <id>` (internal)

Not documented in `usage()` — this is the command cron actually invokes, not meant for interactive use. Behavior:

1. Read `<id>.meta` and `<id>.prompt`.
2. Append a `--- run at <timestamp> ---` header to the log.
3. Execute: `CLAUDE_CONFIG_DIR="<profile-dir>" "<claude_bin>" -p --permission-mode auto "<prompt text>"`, redirecting stdout/stderr to the log (this happens naturally since cron's own redirect in the crontab line already sends both streams to the log file; `_run-job` doesn't need to redirect again).
4. If `type=once`, remove the crontab line for this id and delete `.meta`/`.prompt` (log file is kept for later inspection via `ccs schedule logs`, even after the job itself is gone from `list`).

## Error handling

- Any subcommand: die immediately if `crontab` is not on PATH, before touching any state.
- `once`/`cron`: die if `claude` can't be resolved via `command -v claude` — a scheduled job with no resolvable binary would silently fail hours or days later, so this is checked at creation time instead.
- `once`: die on unparseable `<when>`, or on a resolved time that's already in the past.
- `cron`: die if the spec isn't exactly 5 fields.
- `remove`/`logs`: die if `<id>.meta` doesn't exist.
- `_run-job`: if `.meta`/`.prompt` are missing (e.g. job was removed but crontab line lingered), log an error line and exit non-zero rather than crashing cron in a confusing way.

## Limitations (call out in README)

- **No catch-up on missed runs.** Cron does not queue or retry jobs missed while the machine was asleep or powered off — a `once` job due at 2am on a closed laptop simply never fires, silently. Recurring jobs just skip that occurrence.
- **Unattended permission mode.** Jobs run with `--permission-mode auto`, which auto-approves per Claude Code's normal heuristics rather than requiring a human — appropriate for trusted prompts/profiles, not arbitrary untrusted input.
- Removing a profile (`ccs remove`) does **not** automatically remove schedules that reference it; a dangling job will fail at `_run-job` time with a clear error in its log (config dir won't exist). This is acceptable for v1 — cross-cleanup between `remove` and `schedule` is a possible future enhancement, not required now.
- **macOS Full Disk Access gates script execution under protected folders.** Discovered during implementation testing: `cron` cannot execute a script living under `~/Documents`, `~/Desktop`, or `~/Downloads` unless it has been granted Full Disk Access — it fails with `Operation not permitted`, logged to the job's log file. `install.sh` copies `ccs` to `~/.local/bin`, which isn't gated, so this only affects scheduling directly from a repo checkout under one of those folders.
- **macOS can also block a cron-spawned process from writing its own crontab**, even when interactive crontab writes (e.g. `ccs schedule remove` run by hand) work fine — observed during implementation testing. This affects `_run-job`'s own `once`-job self-cleanup. Mitigation implemented: `crontab_remove_id`'s failure is no longer masked, and `_run-job` only deletes a job's `.meta`/`.prompt` files if the crontab removal actually succeeded. If it fails, the job stays visible in `ccs schedule list` and can be cleaned up later via `ccs schedule remove <id>` (an interactive call, which does succeed) — turning a silent permanently-orphaned crontab line into a recoverable, visible state instead.

## Testing / verification plan

- Unit-style manual checks of the time-parsing helper across all 4 `<when>` formats, on macOS (BSD date).
- `ccs schedule once "in 2 minutes" "say hello"` end-to-end: confirm crontab line appears, wait for it to fire, confirm log content, confirm crontab line and `.meta`/`.prompt` are gone afterward, confirm `ccs schedule logs <id>` still shows the log.
- `ccs schedule cron "* * * * *" "say hello"` for a minute or two, confirm it fires repeatedly and log accumulates, then `ccs schedule remove <id>` and confirm no further runs.
- `ccs schedule list` / `remove` / `logs` against nonexistent ids produce clear errors, not stack traces.
- Confirm a pre-existing, unrelated crontab entry (added manually, not via ccs) survives `ccs schedule add`/`remove` cycles untouched.
