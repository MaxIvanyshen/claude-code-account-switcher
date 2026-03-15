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
| `ccs shell-init` | Print shell wrapper for `~/.zshrc` |

## What's isolated per profile

Each profile is a complete, independent Claude Code environment:

- OAuth credentials & auth tokens
- `settings.json` & `CLAUDE.md`
- Session history & conversations
- MCP server configuration
- File history & plans

Switching profiles has zero side effects.

## Requirements

- Bash 4+ (macOS ships with zsh, but bash is available)
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) installed

## Contributing

PRs welcome! This is a simple shell script — easy to hack on.

## License

[MIT](LICENSE)
