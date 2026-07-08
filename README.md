# ccs — Claude Code Account Switcher

> Switch between multiple Claude Code accounts in seconds. Zero dependencies, single file.

Claude Code doesn't support multiple accounts. If you have personal and work accounts, switching means `/logout`, restart, re-login every time. **ccs** fixes that.

## How it works

Claude Code respects the `CLAUDE_CONFIG_DIR` environment variable. **ccs** creates isolated config directories per profile and routes Claude Code to the active one — each account gets its own credentials, settings, and session history.

```
~/.claude-profiles/
├── personal/     ← full isolated config
├── work/         ← full isolated config
└── .active       ← tracks which profile is current
```

## Install

```bash
git clone https://github.com/MaxIvanyshen/claude-code-account-switcher.git
cd claude-code-account-switcher
bash install.sh
```

This copies `ccs` to `~/.local/bin`. Or just drop the `ccs` file anywhere in your `$PATH`.

## Quick start

```bash
# Import your current logged-in account
ccs import personal

# Add your work account
ccs add work
ccs login work    # opens browser — log in with work credentials

# Switch between them
ccs use personal
ccs use work
```

## Shell integration (recommended)

Add this to your `~/.zshrc` so `claude` automatically uses the active profile:

```bash
eval "$(ccs shell-init)"
```

Now plain `claude` commands use whichever profile is active. No `ccs run` needed.

## Commands

| Command | Description |
|---------|-------------|
| `ccs list` | List all profiles |
| `ccs add <name>` | Create a new empty profile |
| `ccs import <name>` | Import current `~/.claude` config as a profile |
| `ccs login <name>` | Log in to a profile (opens browser) |
| `ccs use <name>` | Switch active profile |
| `ccs remove <name>` | Delete a profile |
| `ccs status` | Show active profile info |
| `ccs run [args]` | Run claude with active profile |
| `ccs schedule once <when> <prompt>` | Run a prompt once at a future time |
| `ccs schedule cron <spec> <prompt>` | Run a prompt on a recurring cron schedule |
| `ccs schedule list` | List scheduled jobs |
| `ccs schedule remove <id>` | Cancel a scheduled job |
| `ccs schedule logs <id>` | Show a scheduled job's output log |
| `ccs shell-init` | Print shell wrapper for `~/.zshrc` |

## What's isolated per profile

Each profile is a complete, independent Claude Code environment:

- OAuth credentials & auth tokens
- `settings.json` & `CLAUDE.md`
- Session history & conversations
- MCP server configuration
- File history & plans

Switching profiles has zero side effects.

## Scheduling prompts

`ccs schedule` runs a Claude Code prompt unattended, later, under a specific profile — backed by your system's `cron`.

```bash
# One-off: run a prompt once, in the future
ccs schedule once "in 30 minutes" "summarize today's commits" --profile work
ccs schedule once "tomorrow 09:00" "check for flaky CI" --profile work

# Recurring: standard 5-field cron syntax
ccs schedule cron "0 9 * * 1-5" "morning standup notes" --profile work

ccs schedule list
ccs schedule logs <id>
ccs schedule remove <id>
```

`<when>` for `once` accepts: `"YYYY-MM-DD HH:MM"`, `"today HH:MM"`, `"tomorrow HH:MM"`, or `"in N minutes|hours|days"`.

A job's profile is fixed at creation time (defaults to whatever's active when you schedule it) — switching your active profile later doesn't change which account an already-scheduled job runs under. Jobs run with `--permission-mode auto`, so only schedule prompts/profiles you trust to run unattended.

**Limitations:**

- Cron does not catch up on missed runs. If your machine is asleep or off at the scheduled moment, that run is silently skipped — it does not queue or retry.
- On macOS, `cron` needs Full Disk Access to execute scripts that live under `~/Documents`, `~/Desktop`, or `~/Downloads` — otherwise scheduled jobs fail with `Operation not permitted`. Installing via `install.sh` (which copies `ccs` to `~/.local/bin`) avoids this entirely; it only bites if you schedule directly from a repo checkout sitting in one of those protected folders. Fix: grant Full Disk Access to `cron`/your terminal in System Settings > Privacy & Security, or install `ccs` outside those folders.
- Also on macOS, some environments block a process from writing its own crontab when that process was itself spawned by `cron` (as opposed to run interactively) — even though `ccs schedule remove` run by hand always works. If a `once` job hits this, its crontab line lingers, but `ccs schedule` handles it gracefully: the job's metadata is kept (rather than silently deleted), so it stays visible in `ccs schedule list` and can be cleaned up manually with `ccs schedule remove <id>`.

## Requirements

- Bash 4+ (macOS ships with zsh, but bash is available)
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) installed

## Contributing

PRs welcome! This is a simple shell script — easy to hack on.

## License

[MIT](LICENSE)
