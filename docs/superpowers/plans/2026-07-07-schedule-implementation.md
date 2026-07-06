# ccs schedule Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `ccs schedule` — schedule one-off and recurring Claude Code prompts, backed by cron, per `docs/superpowers/specs/2026-07-07-schedule-design.md`.

**Architecture:** New functions appended to the single `ccs` script (following its existing single-file, zero-dependency style): a crontab-backed job store under `~/.claude-profiles/schedules/`, portable GNU/BSD `date` time parsing for `once` jobs, and a `_run-job` internal subcommand that cron itself invokes.

**Tech Stack:** bash, cron/crontab, `date` (GNU or BSD), no new dependencies.

---

## File Structure

- Modify: `ccs` — add schedule constants, helpers, `cmd_schedule_*` functions, `cmd_schedule` dispatcher, `schedule)` case in `main()`, `usage()` entry. Add a source-guard around the final `main "$@"` call so the script can be sourced for unit-testing its functions without executing.
- Create: `tests/schedule_test.sh` — bash test script (unit tests via sourcing + integration tests via subprocess), sandboxes profile storage via a `CCS_PROFILES_DIR` env override, uses a fake `claude` stub (never calls the real Claude API), and cleans up all crontab lines and temp dirs it creates via an `EXIT` trap regardless of pass/fail.
- Modify: `README.md` — document the new commands and the "no catch-up on missed runs" limitation.

---

### Task 1: Groundwork — sandboxable profiles dir, schedules dir, sourceable script

**Files:**
- Modify: `ccs:1-9` (top constants)
- Modify: `ccs:323-326` (final `main "$@"` invocation)

- [ ] **Step 1: Make `PROFILES_DIR` overridable and add schedule directory constants**

In `ccs`, replace:
```bash
VERSION="1.0.0"
PROFILES_DIR="${HOME}/.claude-profiles"
ACTIVE_FILE="${PROFILES_DIR}/.active"
```
with:
```bash
VERSION="1.0.0"
PROFILES_DIR="${CCS_PROFILES_DIR:-${HOME}/.claude-profiles}"
ACTIVE_FILE="${PROFILES_DIR}/.active"
SCHEDULES_DIR="${PROFILES_DIR}/schedules"
SCHEDULES_LOG_DIR="${SCHEDULES_DIR}/logs"
```
`CCS_PROFILES_DIR` defaults to the existing behavior when unset — this only exists so tests can sandbox storage instead of touching the user's real `~/.claude-profiles`.

- [ ] **Step 2: Guard the final `main "$@"` call so the script is sourceable**

Replace the last line of `ccs`:
```bash
main "$@"
```
with:
```bash
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
```
When run directly (`./ccs ...` or installed `ccs ...`), `BASH_SOURCE[0]` equals `$0` and `main` runs as before. When `source`d from a test script, it doesn't — this lets tests load ccs's functions (e.g. `resolve_when`) without triggering a full CLI invocation.

- [ ] **Step 3: Commit**

```bash
git add ccs
git commit -m "feat(schedule): add sandboxable profiles dir and sourceable guard"
```

---

### Task 2: Crontab and job-storage helpers

**Files:**
- Modify: `ccs` — add new helpers after the existing `die()` helper (around `ccs:46`), before the `# ─── Commands ───` section.

- [ ] **Step 1: Add job-storage helpers**

```bash
ensure_schedules_dir() {
  mkdir -p "$SCHEDULES_DIR" "$SCHEDULES_LOG_DIR"
}

new_job_id() {
  echo "$(date +%s)_${RANDOM}"
}

job_meta_file() { echo "${SCHEDULES_DIR}/$1.meta"; }
job_prompt_file() { echo "${SCHEDULES_DIR}/$1.prompt"; }
job_log_file() { echo "${SCHEDULES_LOG_DIR}/$1.log"; }
job_exists() { [[ -f "$(job_meta_file "$1")" ]]; }
```

- [ ] **Step 2: Add crontab helpers**

```bash
require_crontab() {
  command -v crontab >/dev/null 2>&1 || die "crontab command not found on this system"
}

resolve_claude_bin() {
  command -v claude 2>/dev/null || die "claude command not found. Install Claude Code first."
}

resolve_ccs_bin() {
  local self="$0"
  if [[ "$self" != */* ]]; then
    self=$(command -v "$self" 2>/dev/null) || die "Could not resolve ccs's own path"
  fi
  local dir
  dir=$(cd "$(dirname "$self")" && pwd -P) || die "Could not resolve ccs's own path"
  echo "${dir}/$(basename "$self")"
}

resolve_schedule_profile() {
  local given="$1"
  local profile="${given:-$(get_active)}"
  [[ -n "$profile" ]] || die "No active profile and no --profile given"
  profile_exists "$profile" || die "Profile '${profile}' does not exist"
  echo "$profile"
}

crontab_add_line() {
  local line="$1"
  { crontab -l 2>/dev/null || true; printf '%s\n' "$line"; } | crontab -
}

crontab_remove_id() {
  local id="$1"
  local existing filtered
  existing=$(crontab -l 2>/dev/null || true)
  filtered=$(printf '%s\n' "$existing" | grep -v "# ccs-schedule:${id}\$" || true)
  if [[ -n "$filtered" ]]; then
    printf '%s\n' "$filtered" | crontab -
  else
    crontab -r 2>/dev/null || true
  fi
}

register_job() {
  local id="$1" type="$2" profile="$3" claude_bin="$4" spec="$5" prompt="$6" ccs_bin="$7"

  {
    echo "type=${type}"
    echo "profile=${profile}"
    echo "claude_bin=${claude_bin}"
    echo "spec=${spec}"
    echo "created=$(date +%s)"
  } > "$(job_meta_file "$id")"

  printf '%s' "$prompt" > "$(job_prompt_file "$id")"

  local log
  log=$(job_log_file "$id")
  touch "$log"

  crontab_add_line "${spec} ${ccs_bin} schedule _run-job ${id} >> ${log} 2>&1 # ccs-schedule:${id}"
}
```

`crontab_remove_id` is deliberately written to avoid `set -e`/`pipefail` tripping on `grep -v` finding zero matches (which would otherwise abort the script) — it captures grep's output into a variable with `|| true` instead of piping it directly into `crontab -`.

- [ ] **Step 3: Commit**

```bash
git add ccs
git commit -m "feat(schedule): add crontab and job-storage helpers"
```

---

### Task 3: Time parsing for `once` jobs

**Files:**
- Modify: `ccs` — add after the helpers from Task 2.
- Create: `tests/schedule_test.sh` (started here, extended in later tasks)

- [ ] **Step 1: Add portable time-parsing helpers**

```bash
to_epoch_explicit() {
  local when="$1"
  if date -d "$when" +%s >/dev/null 2>&1; then
    date -d "$when" +%s
  else
    date -j -f "%Y-%m-%d %H:%M" "$when" +%s 2>/dev/null
  fi
}

to_epoch_today_tomorrow() {
  local day="$1" hhmm="$2" base_date
  if [[ "$day" == "today" ]]; then
    base_date=$(date +%Y-%m-%d)
  else
    if date -d "tomorrow" +%s >/dev/null 2>&1; then
      base_date=$(date -d "tomorrow" +%Y-%m-%d)
    else
      base_date=$(date -v+1d +%Y-%m-%d)
    fi
  fi
  to_epoch_explicit "${base_date} ${hhmm}"
}

to_epoch_relative() {
  local n="$1" unit="$2" flag
  case "$unit" in
    minute|minutes) flag="M" ;;
    hour|hours) flag="H" ;;
    day|days) flag="d" ;;
  esac
  if date -d "+${n} ${unit}" +%s >/dev/null 2>&1; then
    date -d "+${n} ${unit}" +%s
  else
    date -v+"${n}${flag}" +%s
  fi
}

epoch_to_cron_spec() {
  local epoch="$1"
  if date -d "@${epoch}" +%s >/dev/null 2>&1; then
    date -d "@${epoch}" "+%M %H %d %m *"
  else
    date -r "${epoch}" "+%M %H %d %m *"
  fi
}

resolve_when() {
  local when="$1" epoch=""

  if [[ "$when" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})[[:space:]]+([0-9]{1,2}:[0-9]{2})$ ]]; then
    epoch=$(to_epoch_explicit "$when") || true
  elif [[ "$when" =~ ^(today|tomorrow)[[:space:]]+([0-9]{1,2}:[0-9]{2})$ ]]; then
    epoch=$(to_epoch_today_tomorrow "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}") || true
  elif [[ "$when" =~ ^in[[:space:]]+([0-9]+)[[:space:]]+(minute|minutes|hour|hours|day|days)$ ]]; then
    epoch=$(to_epoch_relative "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}") || true
  fi

  if [[ -z "$epoch" ]]; then
    die "Could not parse time '${when}'. Use 'YYYY-MM-DD HH:MM', 'today HH:MM', 'tomorrow HH:MM', or 'in N minutes|hours|days'"
  fi

  local now
  now=$(date +%s)
  if (( epoch <= now )); then
    die "Scheduled time '${when}' is in the past"
  fi

  epoch_to_cron_spec "$epoch"
}
```

- [ ] **Step 2: Create `tests/schedule_test.sh` with unit tests for time parsing**

```bash
#!/usr/bin/env bash
# Tests for ccs schedule.
# Sandboxes profile storage; touches the REAL crontab only via uniquely
# ccs-schedule:<id>-tagged lines, and cleans everything up on exit.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CCS="${SCRIPT_DIR}/ccs"

export CCS_PROFILES_DIR
CCS_PROFILES_DIR="$(mktemp -d)"

FAKE_BIN_DIR="$(mktemp -d)"
cat > "${FAKE_BIN_DIR}/claude" <<'EOF'
#!/usr/bin/env bash
echo "FAKE_CLAUDE_CALLED args=$*"
EOF
chmod +x "${FAKE_BIN_DIR}/claude"
export PATH="${FAKE_BIN_DIR}:${PATH}"

PASS=0
FAIL=0
CREATED_JOB_IDS=()
SENTINEL_TAG="ccs-test-sentinel-$$"

cleanup() {
  for id in "${CREATED_JOB_IDS[@]:-}"; do
    [[ -n "$id" ]] && "$CCS" schedule remove "$id" >/dev/null 2>&1 || true
  done
  local existing filtered
  existing=$(crontab -l 2>/dev/null || true)
  filtered=$(printf '%s\n' "$existing" | grep -v "$SENTINEL_TAG" || true)
  if [[ -n "$filtered" ]]; then
    printf '%s\n' "$filtered" | crontab - 2>/dev/null || true
  else
    crontab -r 2>/dev/null || true
  fi
  rm -rf "$CCS_PROFILES_DIR" "$FAKE_BIN_DIR"
}
trap cleanup EXIT

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "ok - $desc"; PASS=$((PASS+1))
  else
    echo "FAIL - $desc: expected [$expected] got [$actual]"; FAIL=$((FAIL+1))
  fi
}

assert_contains() {
  local desc="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "ok - $desc"; PASS=$((PASS+1))
  else
    echo "FAIL - $desc: expected to find [$needle]"; FAIL=$((FAIL+1))
  fi
}

assert_fails() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    echo "FAIL - $desc: expected non-zero exit"; FAIL=$((FAIL+1))
  else
    echo "ok - $desc"; PASS=$((PASS+1))
  fi
}

# --- unit tests: time parsing (function-level, via sourcing) ---
source "$CCS"

spec=$(resolve_when "in 5 minutes")
assert_eq "resolve_when('in 5 minutes') has 5 cron fields" "5" "$(awk '{print NF}' <<< "$spec")"

assert_fails "resolve_when rejects a past date" resolve_when "2020-01-01 00:00"
assert_fails "resolve_when rejects unparseable input" resolve_when "not a real time"

echo ""
echo "== Task 3 checkpoint: ${PASS} passed, ${FAIL} failed =="
```

- [ ] **Step 3: Run the tests**

```bash
chmod +x tests/schedule_test.sh
bash tests/schedule_test.sh
```
Expected: all `resolve_when` assertions print `ok`, checkpoint shows `0 failed`.

- [ ] **Step 4: Commit**

```bash
git add ccs tests/schedule_test.sh
git commit -m "feat(schedule): add portable time parsing for once jobs"
```

---

### Task 4: `ccs schedule once` and `ccs schedule cron`

**Files:**
- Modify: `ccs` — add `cmd_schedule_once`, `cmd_schedule_cron`, and a `cmd_schedule` dispatcher (extended further in later tasks) in the `# ─── Commands ───` section, after `cmd_import`.
- Modify: `ccs:main()` — add `schedule) cmd_schedule "$@" ;;` case.
- Modify: `ccs:usage()` — add a line documenting `ccs schedule`.
- Modify: `tests/schedule_test.sh` — add integration tests.

- [ ] **Step 1: Add `cmd_schedule_once` and `cmd_schedule_cron`**

```bash
cmd_schedule_once() {
  local when="$1" prompt="$2" profile_arg="${3:-}"
  ensure_profiles_dir; ensure_schedules_dir; require_crontab

  local profile claude_bin ccs_bin id spec
  profile=$(resolve_schedule_profile "$profile_arg")
  spec=$(resolve_when "$when")
  claude_bin=$(resolve_claude_bin)
  ccs_bin=$(resolve_ccs_bin)
  id=$(new_job_id)

  register_job "$id" "once" "$profile" "$claude_bin" "$spec" "$prompt" "$ccs_bin"

  echo -e "${GREEN}Scheduled one-off job '${id}'${NC} for profile '${profile}'"
  echo -e "${DIM}Runs at cron fields: ${spec}${NC}"
}

cmd_schedule_cron() {
  local spec="$1" prompt="$2" profile_arg="${3:-}"
  ensure_profiles_dir; ensure_schedules_dir; require_crontab

  local field_count
  field_count=$(awk '{print NF}' <<< "$spec")
  [[ "$field_count" == "5" ]] || die "Cron spec must have exactly 5 fields (min hour dom mon dow), got: '${spec}'"

  local profile claude_bin ccs_bin id
  profile=$(resolve_schedule_profile "$profile_arg")
  claude_bin=$(resolve_claude_bin)
  ccs_bin=$(resolve_ccs_bin)
  id=$(new_job_id)

  register_job "$id" "cron" "$profile" "$claude_bin" "$spec" "$prompt" "$ccs_bin"

  echo -e "${GREEN}Scheduled recurring job '${id}'${NC} for profile '${profile}'"
  echo -e "${DIM}Cron: ${spec}${NC}"
}
```

- [ ] **Step 2: Add the `cmd_schedule` dispatcher (once/cron/help only for now)**

```bash
cmd_schedule() {
  local sub="${1:-help}"
  shift || true
  case "$sub" in
    once)
      [[ $# -ge 2 ]] || die "Usage: ccs schedule once <when> <prompt> [--profile <name>]"
      local when="$1" prompt="$2" profile=""
      shift 2
      if [[ "${1:-}" == "--profile" ]]; then
        profile="${2:-}"
        [[ -n "$profile" ]] || die "Usage: ccs schedule once <when> <prompt> --profile <name>"
      fi
      cmd_schedule_once "$when" "$prompt" "$profile"
      ;;
    cron)
      [[ $# -ge 2 ]] || die "Usage: ccs schedule cron <spec> <prompt> [--profile <name>]"
      local spec="$1" prompt="$2" profile=""
      shift 2
      if [[ "${1:-}" == "--profile" ]]; then
        profile="${2:-}"
        [[ -n "$profile" ]] || die "Usage: ccs schedule cron <spec> <prompt> --profile <name>"
      fi
      cmd_schedule_cron "$spec" "$prompt" "$profile"
      ;;
    ""|help)
      echo -e "${BOLD}ccs schedule${NC} - schedule Claude Code prompts"
      echo ""
      echo -e "  ${CYAN}once${NC} <when> <prompt> [--profile name]   Run once at a future time"
      echo -e "  ${CYAN}cron${NC} <spec> <prompt> [--profile name]   Run on a recurring cron schedule"
      echo ""
      echo -e "${DIM}<when>: \"YYYY-MM-DD HH:MM\", \"today HH:MM\", \"tomorrow HH:MM\", \"in N minutes|hours|days\"${NC}"
      ;;
    *) die "Unknown schedule subcommand: ${sub}. Run 'ccs schedule help' for usage." ;;
  esac
}
```

- [ ] **Step 3: Wire into `main()` and `usage()`**

In `main()`, add before the `help|--help|-h)` case:
```bash
    schedule)       cmd_schedule "$@" ;;
```

In `usage()`, add after the `run` line:
```bash
  echo -e "  ${CYAN}schedule${NC} <sub>    Schedule prompts to run later (see 'ccs schedule help')"
```

- [ ] **Step 4: Add integration tests to `tests/schedule_test.sh`**

Insert before the final `echo "== Task 3 checkpoint...` line (and update that line's label as shown):

```bash
# --- setup: a test profile in the sandboxed CCS_PROFILES_DIR ---
"$CCS" add testprofile >/dev/null

# --- integration tests: schedule once / cron ---
out=$("$CCS" schedule once "in 10 minutes" "hello once" --profile testprofile)
id_once=$(grep -oE "job '[^']+'" <<< "$out" | head -1 | sed "s/job '//;s/'//")
CREATED_JOB_IDS+=("$id_once")
assert_contains "schedule once reports success" "$out" "Scheduled one-off job"

crontab_out=$(crontab -l 2>/dev/null || true)
assert_contains "crontab contains tagged line for once job" "$crontab_out" "ccs-schedule:${id_once}"

out=$("$CCS" schedule cron "0 9 * * *" "hello cron" --profile testprofile)
id_cron=$(grep -oE "job '[^']+'" <<< "$out" | head -1 | sed "s/job '//;s/'//")
CREATED_JOB_IDS+=("$id_cron")
assert_contains "schedule cron reports success" "$out" "Scheduled recurring job"

assert_fails "schedule cron rejects a bad spec" "$CCS" schedule cron "* * *" "bad spec" --profile testprofile

echo ""
echo "== Task 4 checkpoint: ${PASS} passed, ${FAIL} failed =="
```

- [ ] **Step 5: Run the tests**

```bash
bash tests/schedule_test.sh
```
Expected: all prior assertions still `ok`, new ones `ok`, `0 failed`. Confirm no leftover crontab lines afterward: `crontab -l | grep ccs-schedule` should print nothing.

- [ ] **Step 6: Commit**

```bash
git add ccs tests/schedule_test.sh
git commit -m "feat(schedule): add 'ccs schedule once' and 'ccs schedule cron'"
```

---

### Task 5: `list`, `remove`, `logs`

**Files:**
- Modify: `ccs` — add `cmd_schedule_list`, `cmd_schedule_remove`, `cmd_schedule_logs`; extend `cmd_schedule` dispatcher.
- Modify: `tests/schedule_test.sh` — add tests.

- [ ] **Step 1: Add the three commands**

```bash
cmd_schedule_list() {
  ensure_schedules_dir
  local metas
  metas=$(find "$SCHEDULES_DIR" -mindepth 1 -maxdepth 1 -name '*.meta' 2>/dev/null | sort)

  if [[ -z "$metas" ]]; then
    echo -e "${DIM}No scheduled jobs. Create one with:${NC}"
    echo -e "  ${CYAN}ccs schedule once \"in 30 minutes\" \"your prompt\"${NC}"
    return
  fi

  echo -e "${BOLD}Scheduled jobs${NC}"
  echo ""
  while IFS= read -r meta_file; do
    local id type profile spec prompt_preview
    id=$(basename "$meta_file" .meta)
    type=$(grep '^type=' "$meta_file" | cut -d= -f2-)
    profile=$(grep '^profile=' "$meta_file" | cut -d= -f2-)
    spec=$(grep '^spec=' "$meta_file" | cut -d= -f2-)
    prompt_preview=$(head -c 60 "$(job_prompt_file "$id")" 2>/dev/null)
    echo -e "  ${GREEN}${id}${NC} ${DIM}(${type})${NC} profile=${profile} spec=[${spec}]"
    echo -e "    ${DIM}${prompt_preview}${NC}"
  done <<< "$metas"
  echo ""
}

cmd_schedule_remove() {
  local id="$1"
  job_exists "$id" || die "No scheduled job with id '${id}'"

  crontab_remove_id "$id"
  rm -f "$(job_meta_file "$id")" "$(job_prompt_file "$id")" "$(job_log_file "$id")"

  echo -e "${GREEN}Removed scheduled job '${id}'${NC}"
}

cmd_schedule_logs() {
  local id="$1" log
  log=$(job_log_file "$id")
  [[ -f "$log" ]] || die "No log for job '${id}'"
  cat "$log"
}
```

- [ ] **Step 2: Extend the dispatcher**

In `cmd_schedule`'s `case "$sub" in`, add before the `""|help)` case:
```bash
    list|ls)     cmd_schedule_list ;;
    remove|rm)   [[ $# -ge 1 ]] || die "Usage: ccs schedule remove <id>"; cmd_schedule_remove "$1" ;;
    logs)        [[ $# -ge 1 ]] || die "Usage: ccs schedule logs <id>"; cmd_schedule_logs "$1" ;;
```
And extend the `help` text block with:
```bash
      echo -e "  ${CYAN}list${NC}                                    List scheduled jobs"
      echo -e "  ${CYAN}remove${NC} <id>                             Cancel a scheduled job"
      echo -e "  ${CYAN}logs${NC} <id>                                Show a job's log"
```

- [ ] **Step 3: Add tests**

Insert before the `echo "== Task 4 checkpoint...` line, updating the label:

```bash
list_out=$("$CCS" schedule list)
assert_contains "list shows once job" "$list_out" "$id_once"
assert_contains "list shows cron job" "$list_out" "$id_cron"

assert_fails "logs fails for a nonexistent id" "$CCS" schedule logs "nonexistent-id-xyz"
assert_fails "remove fails for a nonexistent id" "$CCS" schedule remove "nonexistent-id-xyz"

"$CCS" schedule remove "$id_cron"
crontab_out=$(crontab -l 2>/dev/null || true)
if [[ "$crontab_out" == *"ccs-schedule:${id_cron}"* ]]; then
  echo "FAIL - remove deletes the crontab line"; FAIL=$((FAIL+1))
else
  echo "ok - remove deletes the crontab line"; PASS=$((PASS+1))
fi
list_out=$("$CCS" schedule list)
if [[ "$list_out" == *"$id_cron"* ]]; then
  echo "FAIL - removed job no longer appears in list"; FAIL=$((FAIL+1))
else
  echo "ok - removed job no longer appears in list"; PASS=$((PASS+1))
fi

echo ""
echo "== Task 5 checkpoint: ${PASS} passed, ${FAIL} failed =="
```

- [ ] **Step 4: Run the tests**

```bash
bash tests/schedule_test.sh
```
Expected: `0 failed`.

- [ ] **Step 5: Commit**

```bash
git add ccs tests/schedule_test.sh
git commit -m "feat(schedule): add 'list', 'remove', 'logs' subcommands"
```

---

### Task 6: `_run-job` (cron's actual entry point)

**Files:**
- Modify: `ccs` — add `cmd_schedule_run_job`; extend dispatcher.
- Modify: `tests/schedule_test.sh` — add tests, including verifying self-removal.

- [ ] **Step 1: Add `cmd_schedule_run_job`**

```bash
cmd_schedule_run_job() {
  local id="$1" meta
  meta=$(job_meta_file "$id")

  if [[ ! -f "$meta" ]]; then
    echo "[ccs schedule] job '${id}' has no meta file, skipping" >&2
    exit 1
  fi

  local type profile claude_bin prompt dir status
  type=$(grep '^type=' "$meta" | cut -d= -f2-)
  profile=$(grep '^profile=' "$meta" | cut -d= -f2-)
  claude_bin=$(grep '^claude_bin=' "$meta" | cut -d= -f2-)
  prompt=$(cat "$(job_prompt_file "$id")" 2>/dev/null || echo "")
  dir=$(profile_dir "$profile")

  echo "--- run at $(date '+%Y-%m-%d %H:%M:%S') ---"

  status=0
  CLAUDE_CONFIG_DIR="$dir" "$claude_bin" -p --permission-mode auto "$prompt" || status=$?
  if [[ "$status" -ne 0 ]]; then
    echo "[ccs schedule] claude exited with status ${status}" >&2
  fi

  # Always clean up a 'once' job's crontab line, even on failure: cron specs
  # have no year field, so a lingering 'once' entry would otherwise fire
  # again on the same day/time next year.
  if [[ "$type" == "once" ]]; then
    crontab_remove_id "$id"
    rm -f "$(job_meta_file "$id")" "$(job_prompt_file "$id")"
  fi
}
```

- [ ] **Step 2: Extend the dispatcher**

Add to `cmd_schedule`'s case statement, before `""|help)`:
```bash
    _run-job)    [[ $# -ge 1 ]] || die "Usage: ccs schedule _run-job <id>"; cmd_schedule_run_job "$1" ;;
```
(No help text entry — this is an internal command invoked by cron, not meant for interactive use.)

- [ ] **Step 3: Add tests**

Insert before the `echo "== Task 5 checkpoint...` line, updating the label:

```bash
out=$("$CCS" schedule once "in 10 minutes" "hello run-job" --profile testprofile)
id_runjob=$(grep -oE "job '[^']+'" <<< "$out" | head -1 | sed "s/job '//;s/'//")
CREATED_JOB_IDS+=("$id_runjob")

"$CCS" schedule _run-job "$id_runjob"
log_out=$("$CCS" schedule logs "$id_runjob")
assert_contains "run-job invoked the fake claude binary" "$log_out" "FAKE_CLAUDE_CALLED"
assert_contains "run-job passed --permission-mode auto" "$log_out" "--permission-mode auto"
assert_contains "run-job passed the prompt" "$log_out" "hello run-job"

crontab_out=$(crontab -l 2>/dev/null || true)
if [[ "$crontab_out" == *"ccs-schedule:${id_runjob}"* ]]; then
  echo "FAIL - once job removes itself from crontab after running"; FAIL=$((FAIL+1))
else
  echo "ok - once job removes itself from crontab after running"; PASS=$((PASS+1))
fi
if [[ -f "$(job_meta_file "$id_runjob")" ]]; then
  echo "FAIL - once job's meta file is deleted after running"; FAIL=$((FAIL+1))
else
  echo "ok - once job's meta file is deleted after running"; PASS=$((PASS+1))
fi
# log itself must survive so 'ccs schedule logs' still works post-run
"$CCS" schedule logs "$id_runjob" >/dev/null
echo "ok - log file survives after a once job completes"; PASS=$((PASS+1))

echo ""
echo "== Task 6 checkpoint: ${PASS} passed, ${FAIL} failed =="
```

- [ ] **Step 4: Run the tests**

```bash
bash tests/schedule_test.sh
```
Expected: `0 failed`.

- [ ] **Step 5: Commit**

```bash
git add ccs tests/schedule_test.sh
git commit -m "feat(schedule): add '_run-job', cron's actual entry point"
```

---

### Task 7: Unrelated-crontab-preservation test, README, real end-to-end firing check

**Files:**
- Modify: `tests/schedule_test.sh` — add a sentinel-preservation test near the top (after setup, before the destructive tests) and a real end-to-end cron-firing test at the end.
- Modify: `README.md` — document `ccs schedule`.

- [ ] **Step 1: Add a sentinel line and verify it survives, in `tests/schedule_test.sh`**

Insert right after the `"$CCS" add testprofile >/dev/null` line:
```bash
# A pre-existing, unrelated crontab entry must survive untouched.
{ crontab -l 2>/dev/null || true; echo "* * * * * /bin/true # ${SENTINEL_TAG}"; } | crontab -
```

Insert near the very end, before the final checkpoint echo (which becomes the overall summary — see Step 3):
```bash
final_crontab=$(crontab -l 2>/dev/null || true)
assert_contains "unrelated crontab entries survive add/remove cycles" "$final_crontab" "$SENTINEL_TAG"
```

- [ ] **Step 2: Add a real end-to-end cron-firing test at the very end of the file**

This is slower (polls for up to ~90s) but is the only test that exercises the actual crontab line syntax and `resolve_ccs_bin` path resolution the way real cron would, rather than us calling `_run-job` directly.

```bash
echo ""
echo "Running a real end-to-end test: scheduling a job for 'in 1 minute' and waiting for cron to fire it..."
out=$("$CCS" schedule once "in 1 minute" "hello e2e" --profile testprofile)
id_e2e=$(grep -oE "job '[^']+'" <<< "$out" | head -1 | sed "s/job '//;s/'//")
CREATED_JOB_IDS+=("$id_e2e")

fired=0
for _ in $(seq 1 18); do
  sleep 5
  log_out=$("$CCS" schedule logs "$id_e2e" 2>/dev/null || echo "")
  if [[ "$log_out" == *"FAKE_CLAUDE_CALLED"* ]]; then
    fired=1
    break
  fi
done

if [[ "$fired" -eq 1 ]]; then
  echo "ok - real cron fired the scheduled job within 90s"; PASS=$((PASS+1))
else
  echo "FAIL - real cron did not fire the scheduled job within 90s"; FAIL=$((FAIL+1))
fi
```

- [ ] **Step 3: Update the final summary label**

Replace the last checkpoint block (`echo "== Task 6 checkpoint...`) with:
```bash
echo ""
echo "== TOTAL: ${PASS} passed, ${FAIL} failed =="
[[ "$FAIL" -eq 0 ]]
```

- [ ] **Step 4: Run the full test suite**

```bash
bash tests/schedule_test.sh
```
Expected: `== TOTAL: N passed, 0 failed ==`, exit code 0. This run takes ~90s+ due to the real cron wait. Confirm afterward with `crontab -l | grep ccs-schedule` that nothing is left behind, and `crontab -l | grep ccs-test-sentinel` also prints nothing (cleanup removed it too).

- [ ] **Step 5: Update `README.md`**

After the existing `## Commands` table row for `ccs run [args]`, add:
```markdown
| `ccs schedule once <when> <prompt>` | Run a prompt once at a future time |
| `ccs schedule cron <spec> <prompt>` | Run a prompt on a recurring cron schedule |
| `ccs schedule list` | List scheduled jobs |
| `ccs schedule remove <id>` | Cancel a scheduled job |
| `ccs schedule logs <id>` | Show a scheduled job's output log |
```

After the `## Requirements` section, add:
```markdown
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

**Limitation:** cron does not catch up on missed runs. If your machine is asleep or off at the scheduled moment, that run is silently skipped — it does not queue or retry.
```

- [ ] **Step 6: Commit**

```bash
git add tests/schedule_test.sh README.md
git commit -m "test(schedule): add crontab-preservation and real end-to-end tests; docs"
```

---

### Task 8: Independent code review

- [ ] **Step 1: Dispatch a fresh (no shared context) Agent to review the feature**

Use the `Agent` tool with `model: "opus"` and a fresh/general-purpose agent (no prior context from this session) to review the diff introduced by Tasks 1–7. Prompt it with: the location of the spec (`docs/superpowers/specs/2026-07-07-schedule-design.md`), the location of the plan (this file), and ask it to review `git diff` against the commit before Task 1 started, specifically for: correctness bugs (especially around `set -e`/`pipefail` interacting with crontab manipulation and the `_run-job` cleanup-on-failure path), crontab line safety (never touching non-ccs-authored lines), and shell quoting/escaping issues (prompts containing quotes, `%`, newlines, or `#`).

- [ ] **Step 2: Address findings**

Fix any confirmed issues, re-run `bash tests/schedule_test.sh` after each fix, and commit each fix separately with a message describing what was found and fixed.

---

## Verification Summary

- `bash tests/schedule_test.sh` exits 0 with `TOTAL: N passed, 0 failed`.
- No `ccs-schedule:` or `ccs-test-sentinel-` lines remain in `crontab -l` after the test run.
- `ccs schedule help` prints usage; `ccs help` mentions `schedule`.
- Manual smoke test: `ccs schedule once "in 2 minutes" "say hi"` on the real (non-sandboxed) profile, confirm it appears in `crontab -l` and `ccs schedule list`, wait for it to fire, confirm `ccs schedule logs <id>` shows real Claude output, confirm it's gone from `crontab -l` and `ccs schedule list` afterward, but `ccs schedule logs <id>` still works.
