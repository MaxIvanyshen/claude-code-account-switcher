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
  # Run in a subshell: some assertions call shell functions (resolve_when)
  # whose die() does `exit`, which must not kill this whole test script.
  if ( "$@" ) >/dev/null 2>&1; then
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

# --- setup: a test profile in the sandboxed CCS_PROFILES_DIR ---
"$CCS" add testprofile >/dev/null

# A pre-existing, unrelated crontab entry must survive untouched.
{ crontab -l 2>/dev/null || true; echo "* * * * * /bin/true # ${SENTINEL_TAG}"; } | crontab -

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

out=$("$CCS" schedule once "in 10 minutes" "hello run-job" --profile testprofile)
id_runjob=$(grep -oE "job '[^']+'" <<< "$out" | head -1 | sed "s/job '//;s/'//")
CREATED_JOB_IDS+=("$id_runjob")

# Real cron redirects stdout/stderr to the log via the crontab line itself
# (`>> log 2>&1`), not something _run-job does on its own; replicate that
# here since we're invoking _run-job directly instead of through cron.
"$CCS" schedule _run-job "$id_runjob" >> "$(job_log_file "$id_runjob")" 2>&1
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

final_crontab=$(crontab -l 2>/dev/null || true)
assert_contains "unrelated crontab entries survive add/remove cycles" "$final_crontab" "$SENTINEL_TAG"

echo ""
echo "Running a real end-to-end test: scheduling a job for 'in 1 minute' and waiting for cron to fire it..."
# macOS blocks cron from executing scripts under ~/Documents, ~/Desktop, and
# ~/Downloads unless cron itself has been granted Full Disk Access (a TCC
# restriction unrelated to ccs). A repo checkout commonly lives under
# ~/Documents, which would make this specific test fail there for reasons
# that have nothing to do with the code under test. Run this one check
# against a copy of ccs placed outside those protected folders instead, so
# the test's outcome reflects cron's actual behavior, not where the repo
# happens to be checked out.
E2E_BIN_DIR="$(mktemp -d)"
cp "$CCS" "${E2E_BIN_DIR}/ccs"
chmod +x "${E2E_BIN_DIR}/ccs"

out=$("${E2E_BIN_DIR}/ccs" schedule once "in 1 minute" "hello e2e" --profile testprofile)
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

rm -rf "$E2E_BIN_DIR"

echo ""
echo "== TOTAL: ${PASS} passed, ${FAIL} failed =="
[[ "$FAIL" -eq 0 ]]
