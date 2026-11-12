#!/usr/bin/env bash
# Behavior tests for primary-authoritative shared captain-preference inheritance.
#
# The shared surface is the declared shared data files, data/captain-shared.md
# and data/standards.md; data/captain.md and data/learnings.md remain
# domain-local in every home.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-config-inherit-lib.sh"

BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
TMP_ROOT=$(fm_test_tmproot fm-shared-captain)

fm_git_identity fmtest fmtest@example.invalid

file_mode() {
  if [ "$(uname)" = Darwin ]; then
    stat -f %Lp "$1" 2>/dev/null
  else
    stat -c %a "$1" 2>/dev/null
  fi
}

shared_header() {
  cat <<'EOF'
# Shared captain preferences

This file is main-authoritative in the main firstmate home.
In secondmate homes it is read-only in secondmate homes and must not be edited there.
Route new captain-preference discoveries to the main firstmate through marked status or a document pointer.
EOF
}

write_shared() {
  local path=$1 body=$2
  shared_header > "$path"
  printf '%s\n' "$body" >> "$path"
}

new_home_pair() {
  local name=$1 base primary second
  base="$TMP_ROOT/$name"
  primary="$base/primary"
  second="$base/second"
  mkdir -p "$primary/data" "$primary/config" "$second/data" "$second/config"
  printf '%s\n' "primary local captain" > "$primary/data/captain.md"
  printf '%s\n' "second local captain" > "$second/data/captain.md"
  printf '%s\n' "primary local learning" > "$primary/data/learnings.md"
  printf '%s\n' "second local learning" > "$second/data/learnings.md"
  printf '%s\n' "$primary|$second"
}

assert_shared_readonly() {
  local path=$1
  [ "$(file_mode "$path")" = "$FM_SHARED_CAPTAIN_MODE" ] \
    || fail "$path mode should be $FM_SHARED_CAPTAIN_MODE, got $(file_mode "$path")"
}

assert_secondmate_write_fails() {
  local path=$1
  if ( printf '%s\n' "secondmate edit" >> "$path" ) 2>/dev/null; then
    fail "ordinary write unexpectedly succeeded for read-only shared captain file"
  fi
}

test_first_copy_readonly_and_local_files_preserved() {
  local rec primary second report out
  rec=$(new_home_pair first-copy)
  primary=${rec%%|*}
  second=${rec#*|}
  write_shared "$primary/data/captain-shared.md" "shared v1"
  report="$TMP_ROOT/first-copy.report"

  out=$(FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second")

  [ -z "$out" ] || fail "first copy should not emit a quarantine diagnostic: $out"
  cmp -s "$primary/data/captain-shared.md" "$second/data/captain-shared.md" \
    || fail "first copy did not converge secondmate shared preferences"
  assert_shared_readonly "$second/data/captain-shared.md"
  assert_secondmate_write_fails "$second/data/captain-shared.md"
  assert_grep $'data/captain-shared.md\tpushed\t' "$report" "first copy should report pushed"
  assert_grep "second local captain" "$second/data/captain.md" "domain-local captain.md was changed"
  assert_grep "second local learning" "$second/data/learnings.md" "domain-local learnings.md was changed"

  : > "$report"
  out=$(FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second")
  [ -z "$out" ] || fail "unchanged convergence should stay quiet: $out"
  assert_grep $'data/captain-shared.md\tunchanged\t' "$report" "unchanged bytes should report unchanged"
  assert_shared_readonly "$second/data/captain-shared.md"
  pass "shared captain first copy converges, is read-only, and preserves local captain/learnings files"
}

test_drift_quarantine_collision_and_repeated_convergence() {
  local rec primary second fakebin hash collision report out diag qpath qcount
  rec=$(new_home_pair drift)
  primary=${rec%%|*}
  second=${rec#*|}
  write_shared "$primary/data/captain-shared.md" "shared v2"
  write_shared "$second/data/captain-shared.md" "local drift"
  chmod "$FM_SHARED_CAPTAIN_MODE" "$second/data/captain-shared.md"
  hash=$(fm_inherit_sha256 "$second/data/captain-shared.md")
  collision="$second/data/.captain-shared.md.quarantine.20260102T030405Z.$hash"
  printf '%s\n' "preexisting different artifact" > "$collision"
  chmod 0600 "$collision"

  fakebin="$TMP_ROOT/fake-date"
  mkdir -p "$fakebin"
  cat > "$fakebin/date" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 20260102T030405Z
SH
  chmod +x "$fakebin/date"
  report="$TMP_ROOT/drift.report"

  out=$(PATH="$fakebin:$BASE_PATH" FM_CONFIG_INHERIT_REPORT="$report" \
    propagate_secondmate_inheritance "$primary" "$second")

  diag=$(printf '%s\n' "$out" | grep '^SECONDMATE_SYNC: secondmate home ' || true)
  [ -n "$diag" ] || fail "drift quarantine should emit a SECONDMATE_SYNC diagnostic"
  qpath=${diag##* at }
  [ "$qpath" = "$collision.1" ] || fail "collision-safe quarantine name should use .1, got $qpath"
  assert_grep "local drift" "$qpath" "quarantine artifact lost the secondmate-local bytes"
  assert_grep $'data/captain-shared.md\tpushed\tquarantined local drift at '"$qpath" "$report" \
    "drift push should name the quarantine artifact in the report"
  cmp -s "$primary/data/captain-shared.md" "$second/data/captain-shared.md" \
    || fail "drift convergence did not install primary bytes"
  assert_shared_readonly "$second/data/captain-shared.md"

  : > "$report"
  out=$(PATH="$fakebin:$BASE_PATH" FM_CONFIG_INHERIT_REPORT="$report" \
    propagate_secondmate_inheritance "$primary" "$second")
  [ -z "$out" ] || fail "repeated convergence should not quarantine again: $out"
  qcount=$(find "$second/data" -name '.captain-shared.md.quarantine.*' | wc -l | tr -d ' ')
  [ "$qcount" -eq 2 ] || fail "repeated convergence created extra quarantine artifacts"
  assert_grep $'data/captain-shared.md\tunchanged\t' "$report" "repeated convergence should report unchanged"
  pass "shared captain drift is quarantined collision-safely and repeated convergence is idempotent"
}

test_missing_source_mirrors_absence_without_losing_local_bytes() {
  local rec primary second out diag qpath
  rec=$(new_home_pair missing-source)
  primary=${rec%%|*}
  second=${rec#*|}
  write_shared "$second/data/captain-shared.md" "orphaned local shared file"
  chmod "$FM_SHARED_CAPTAIN_MODE" "$second/data/captain-shared.md"

  out=$(propagate_secondmate_inheritance "$primary" "$second")

  diag=$(printf '%s\n' "$out" | grep '^SECONDMATE_SYNC: secondmate home ' || true)
  [ -n "$diag" ] || fail "primary absence with a local copy should quarantine before removal"
  qpath=${diag##* at }
  assert_absent "$second/data/captain-shared.md" "primary absence should converge destination to absence"
  assert_grep "orphaned local shared file" "$qpath" "missing-source quarantine lost local bytes"
  assert_grep "second local captain" "$second/data/captain.md" "missing-source changed local captain.md"
  assert_grep "second local learning" "$second/data/learnings.md" "missing-source changed local learnings.md"
  pass "missing primary shared file mirrors absence only after quarantining a local copy"
}

test_unsafe_artifacts_and_failure_restore_readonly_mode() {
  local rec primary second other err before_mode rc
  rec=$(new_home_pair unsafe)
  primary=${rec%%|*}
  second=${rec#*|}

  ln -s "$primary/data/captain.md" "$primary/data/captain-shared.md"
  err="$TMP_ROOT/unsafe-source.err"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "symlinked primary source should be rejected"
  assert_grep "unsafe primary source" "$err" "unsafe source error should be explicit"
  rm -f "$primary/data/captain-shared.md"
  write_shared "$primary/data/captain-shared.md" "safe source"

  ln -s "$second/data/captain.md" "$second/data/captain-shared.md"
  err="$TMP_ROOT/unsafe-dest-symlink.err"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "symlinked destination should be rejected"
  assert_grep "unsafe destination" "$err" "unsafe destination symlink error should be explicit"
  rm -f "$second/data/captain-shared.md"

  write_shared "$second/data/captain-shared.md" "hardlinked local drift"
  other="$second/data/hardlink-copy"
  ln "$second/data/captain-shared.md" "$other"
  err="$TMP_ROOT/unsafe-dest-hardlink.err"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "hardlinked destination should be rejected"
  assert_grep "unsafe destination" "$err" "unsafe destination hardlink error should be explicit"
  rm -f "$second/data/captain-shared.md" "$other"

  write_shared "$second/data/captain-shared.md" "permission drift"
  chmod "$FM_SHARED_CAPTAIN_MODE" "$second/data/captain-shared.md"
  before_mode=$(file_mode "$second/data/captain-shared.md")
  chmod 500 "$second/data"
  err="$TMP_ROOT/restore-readonly.err"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?
  chmod 700 "$second/data"
  [ "$rc" -ne 0 ] || fail "unwritable destination directory should make quarantine fail"
  [ "$(file_mode "$second/data/captain-shared.md")" = "$before_mode" ] \
    || fail "failed quarantine did not restore read-only mode"
  assert_grep "failed to quarantine divergent destination" "$err" \
    "recoverable failure should explain quarantine failure"
  pass "unsafe shared captain artifacts are rejected and failure restores read-only mode"
}

make_fake_spawn_toolchain() {
  local dir=$1 fakebin
  fakebin="$dir/fakebin"
  mkdir -p "$fakebin"
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fakebin/tmux"
  printf '%s\n' "$fakebin"
}

# Version-aware stubs so bootstrap's tool floors stay quiet in fixture PATH.
add_bootstrap_compatible_tools() {
  local fakebin=$1
  fm_fake_exit0 "$fakebin" node chrome-devtools-axi gh treehouse
  fm_fake_version_tool "$fakebin" lavish-axi FM_FAKE_LAVISH_AXI_VERSION 0.1.46
  cat > "$fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' '0.1.29'
  exit 0
fi
exit 0
SH
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' 'no-mistakes version v1.46.0 (fake)'
  exit 0
fi
exit 0
SH
  cat > "$fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "--version ") printf '%s\n' '0.2.4' ;;
  "update --help") printf '%s\n' 'usage: tasks-axi update <id> [flags]' '  --archive-body' ;;
  "mv --help") printf '%s\n' 'usage: tasks-axi mv <id> [<id>...] --to <path-or-dir>' ;;
esac
exit 0
SH
  cat > "$fakebin/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' '0.1.29'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh-axi" "$fakebin/no-mistakes" "$fakebin/tasks-axi" "$fakebin/quota-axi"
}

new_git_world() {
  local name=$1 w root home c1
  w="$TMP_ROOT/$name"
  root="$w/root"
  home="$w/home"
  mkdir -p "$home/state" "$home/data" "$home/config" "$home/projects"
  touch "$home/state/.last-watcher-beat"
  git init -q -b main "$root"
  {
    printf '%s\n' '.fm-secondmate-home'
    printf '%s\n' 'data/'
    printf '%s\n' 'state/'
    printf '%s\n' 'config/'
    printf '%s\n' 'projects/'
  } > "$root/.gitignore"
  printf '%s\n' "instructions" > "$root/AGENTS.md"
  mkdir -p "$root/bin" "$root/.agents/skills"
  printf '%s\n' "echo spawn" > "$root/bin/fm-spawn.sh"
  printf '%s\n' "skill" > "$root/.agents/skills/example.md"
  git -C "$root" add -A
  git -C "$root" commit -qm initial
  c1=$(git -C "$root" rev-parse HEAD)
  git -C "$root" worktree add -q --detach "$w/sm" "$c1"
  printf '%s\n' sm > "$w/sm/.fm-secondmate-home"
  mkdir -p "$w/sm/data" "$w/sm/state" "$w/sm/config" "$w/sm/projects"
  printf '%s\n' "charter" > "$w/sm/data/charter.md"
  write_shared "$home/data/captain-shared.md" "shared from primary"
  printf '%s|%s|%s|%s\n' "$w" "$root" "$home" "$w/sm"
}

test_spawn_convergence_point_copies_shared_file() {
  local rec w root home sm fakebin data_override
  rec=$(new_git_world spawn-point)
  IFS='|' read -r w root home sm <<EOF
$rec
EOF
  data_override="$w/primary-data-override"
  mkdir -p "$data_override"
  write_shared "$data_override/captain-shared.md" "shared from override"
  fakebin=$(make_fake_spawn_toolchain "$w")

  PATH="$fakebin:$BASE_PATH" TMUX='' \
    FM_ROOT_OVERRIDE="$root" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$data_override" \
    FM_PROJECTS_OVERRIDE="$home/projects" FM_CONFIG_OVERRIDE="$home/config" \
    FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" sm "$sm" codex --secondmate >/dev/null 2>&1 || true

  cmp -s "$data_override/captain-shared.md" "$sm/data/captain-shared.md" \
    || fail "spawn convergence point did not copy shared captain preferences from FM_DATA_OVERRIDE"
  assert_shared_readonly "$sm/data/captain-shared.md"
  pass "spawn convergence point propagates data/captain-shared.md from FM_DATA_OVERRIDE"
}

test_bootstrap_convergence_point_copies_shared_file() {
  local rec w root home sm fakebin data_override out
  rec=$(new_git_world bootstrap-point)
  IFS='|' read -r w root home sm <<EOF
$rec
EOF
  data_override="$w/primary-data-override"
  mkdir -p "$data_override"
  write_shared "$data_override/captain-shared.md" "shared from bootstrap override"
  {
    printf 'window=firstmate:fm-sm\n'
    printf 'kind=secondmate\n'
  } > "$home/state/sm.meta"
  printf -- '- sm - fixture secondmate (home: %s; scope: fixture; projects: sample; added 2026-07-16)\n' "$sm" \
    > "$data_override/secondmates.md"
  fakebin=$(make_fake_spawn_toolchain "$w")
  add_bootstrap_compatible_tools "$fakebin"

  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    FM_DATA_OVERRIDE="$data_override" \
    "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)

  assert_not_contains "$out" "SECONDMATE_SYNC: secondmate sm: skipped: inheritance failed" \
    "bootstrap inheritance should succeed"
  cmp -s "$data_override/captain-shared.md" "$sm/data/captain-shared.md" \
    || fail "bootstrap convergence point did not copy shared captain preferences from FM_DATA_OVERRIDE"
  assert_shared_readonly "$sm/data/captain-shared.md"
  pass "bootstrap convergence point propagates data/captain-shared.md from FM_DATA_OVERRIDE"
}

test_config_push_convergence_point_updates_changed_source() {
  local rec w root home sm data_override out
  rec=$(new_git_world config-push-point)
  IFS='|' read -r w root home sm <<EOF
$rec
EOF
  data_override="$w/primary-data-override"
  mkdir -p "$data_override"
  {
    printf 'window=firstmate:fm-sm\n'
    printf 'kind=secondmate\n'
    printf 'home=%s\n' "$sm"
  } > "$home/state/sm.meta"
  write_shared "$sm/data/captain-shared.md" "old shared bytes"
  chmod "$FM_SHARED_CAPTAIN_MODE" "$sm/data/captain-shared.md"
  write_shared "$data_override/captain-shared.md" "changed override shared bytes"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    FM_DATA_OVERRIDE="$data_override" \
    "$ROOT/bin/fm-config-push.sh" 2>/dev/null)

  assert_contains "$out" "data/captain-shared.md: pushed - quarantined local drift at" \
    "config-push should report the shared file update and quarantine"
  cmp -s "$data_override/captain-shared.md" "$sm/data/captain-shared.md" \
    || fail "config-push convergence point did not update shared captain preferences from FM_DATA_OVERRIDE"
  assert_shared_readonly "$sm/data/captain-shared.md"
  pass "fm-config-push convergence point updates changed shared captain source bytes from FM_DATA_OVERRIDE"
}

test_session_start_digest_labels_shared_file_and_read_once_rule() {
  local rec w root home _sm fakebin out contract
  rec=$(new_git_world session-start-label)
  IFS='|' read -r w root home _sm <<EOF
$rec
EOF
  fakebin=$(make_fake_spawn_toolchain "$w")
  add_bootstrap_compatible_tools "$fakebin"
  fm_fake_exit0 "$fakebin" pgrep

  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    "$ROOT/bin/fm-session-start.sh")

  assert_contains "$out" "data/captain-shared.md (shared, main-authoritative, read-only in secondmate homes)" \
    "session-start digest should label the shared captain file unmistakably"
  assert_contains "$out" "shared from primary" "session-start digest should render the shared file"
  contract=$(printf '%s\n' "$out" | awk '/^READ-ONCE CONTRACT$/ { f = 1 } /^FLEET STATE$/ { f = 0 } f')
  assert_contains "$contract" "data/captain-shared.md" \
    "read-once contract should name captain-shared.md among the files it covers"
  pass "session-start digest renders data/captain-shared.md with the shared read-only label"
}

# --- shared coding standards: the second declared shared data file ----------

STANDARDS_V1="Fixture rule one: prefer small functions."
STANDARDS_V2="Fixture rule two: name things plainly."

home_listing() {
  local dir=$1
  (
    cd "$dir" || exit 1
    find . -print | LC_ALL=C sort
    find . -type f -exec cksum {} \; | LC_ALL=C sort
  )
}

test_standards_copy_is_byte_exact_readonly_and_tracks_primary() {
  local rec primary second report err out
  rec=$(new_home_pair standards-copy)
  primary=${rec%%|*}
  second=${rec#*|}
  printf '%s\n' "$STANDARDS_V1" > "$primary/data/standards.md"
  report="$TMP_ROOT/standards-copy.report"
  err="$TMP_ROOT/standards-copy.err"

  out=$(FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second" 2>"$err") \
    || fail "standards first copy should succeed: $(cat "$err")"
  [ -z "$out" ] || fail "standards first copy should not emit a diagnostic: $out"
  [ ! -s "$err" ] || fail "standards first copy wrote stderr: $(cat "$err")"
  cmp -s "$primary/data/standards.md" "$second/data/standards.md" \
    || fail "standards first copy is not byte-exact"
  assert_shared_readonly "$second/data/standards.md"
  assert_secondmate_write_fails "$second/data/standards.md"
  assert_grep $'data/standards.md\tpushed\t' "$report" "standards first copy should report pushed"
  assert_absent "$second/data/captain-shared.md" "standards copy created an absent captain-shared.md"

  : > "$report"
  out=$(FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second" 2>"$err")
  [ -z "$out" ] || fail "unchanged standards convergence should stay quiet: $out"
  [ ! -s "$err" ] || fail "unchanged standards convergence wrote stderr: $(cat "$err")"
  assert_grep $'data/standards.md\tunchanged\t' "$report" "unchanged standards should report unchanged"
  assert_shared_readonly "$second/data/standards.md"

  printf '%s\n' "$STANDARDS_V2" > "$primary/data/standards.md"
  : > "$report"
  FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err" \
    || fail "changed primary standards should converge: $(cat "$err")"
  cmp -s "$primary/data/standards.md" "$second/data/standards.md" \
    || fail "changed primary standards did not update the secondmate copy"
  assert_shared_readonly "$second/data/standards.md"
  assert_grep $'data/standards.md\tpushed\t' "$report" "changed primary standards should report pushed"
  pass "standards copy is byte-exact, read-only, quiet when unchanged, and follows primary changes"
}

test_standards_local_edit_is_quarantined_not_lost() {
  local rec primary second out diag qpath
  rec=$(new_home_pair standards-drift)
  primary=${rec%%|*}
  second=${rec#*|}
  printf '%s\n' "$STANDARDS_V1" > "$primary/data/standards.md"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>&1 \
    || fail "could not seed the secondmate standards copy"
  chmod u+w "$second/data/standards.md"
  printf '%s\n' "Fixture local edit: keep me." >> "$second/data/standards.md"
  chmod "$FM_SHARED_CAPTAIN_MODE" "$second/data/standards.md"

  out=$(propagate_secondmate_inheritance "$primary" "$second" 2>/dev/null)

  diag=$(printf '%s\n' "$out" | grep '^SECONDMATE_SYNC: secondmate home .*: quarantined data/standards.md drift at ' || true)
  [ -n "$diag" ] || fail "a divergent standards copy should be quarantined with a diagnostic: $out"
  qpath=${diag##* at }
  case "$qpath" in
    "$second/data/.standards.md.quarantine."*) ;;
    *) fail "standards quarantine landed outside the secondmate data dir: $qpath" ;;
  esac
  assert_grep "Fixture local edit: keep me." "$qpath" "standards quarantine lost the local edit"
  cmp -s "$primary/data/standards.md" "$second/data/standards.md" \
    || fail "standards drift convergence did not install primary bytes"
  assert_shared_readonly "$second/data/standards.md"
  pass "a divergent local standards edit is quarantined, not lost, and the primary bytes win"
}

test_standards_primary_absence_is_mirrored() {
  local rec primary second report out diag qpath
  rec=$(new_home_pair standards-absent)
  primary=${rec%%|*}
  second=${rec#*|}
  printf '%s\n' "$STANDARDS_V1" > "$second/data/standards.md"
  chmod "$FM_SHARED_CAPTAIN_MODE" "$second/data/standards.md"
  report="$TMP_ROOT/standards-absent.report"

  out=$(FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second" 2>/dev/null)

  diag=$(printf '%s\n' "$out" | grep '^SECONDMATE_SYNC: secondmate home .*: quarantined data/standards.md drift at ' || true)
  [ -n "$diag" ] || fail "primary standards absence should quarantine the downstream copy first"
  qpath=${diag##* at }
  assert_absent "$second/data/standards.md" "primary standards absence was not mirrored downstream"
  assert_grep "$STANDARDS_V1" "$qpath" "standards absence quarantine lost the downstream bytes"
  assert_grep $'data/standards.md\tpushed\tmirrored primary absence' "$report" \
    "standards absence should report the mirrored absence"
  pass "removing the primary standards file mirrors absence after quarantining the downstream copy"
}

test_home_without_shared_files_sees_no_change_and_no_output() {
  local rec primary second report err out before after
  rec=$(new_home_pair no-shared-files)
  primary=${rec%%|*}
  second=${rec#*|}
  report="$TMP_ROOT/no-shared-files.report"
  err="$TMP_ROOT/no-shared-files.err"
  before=$(home_listing "$second")

  out=$(FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second" 2>"$err") \
    || fail "a home pair with no shared data files should converge cleanly"

  [ -z "$out" ] || fail "no shared data files should produce no output: $out"
  [ ! -s "$err" ] || fail "no shared data files should produce no stderr: $(cat "$err")"
  after=$(home_listing "$second")
  [ "$before" = "$after" ] || fail "no shared data files changed the secondmate home"
  assert_grep $'data/standards.md\tunchanged\t' "$report" "absent standards should report unchanged"
  assert_grep $'data/captain-shared.md\tunchanged\t' "$report" "absent captain-shared should report unchanged"
  pass "a home pair with neither shared data file sees no change and no output"
}

test_standards_needs_no_captain_header_and_converges_independently() {
  local rec primary second report err rc
  rec=$(new_home_pair standards-independent)
  primary=${rec%%|*}
  second=${rec#*|}
  printf '%s\n' "no main-authoritative header here" > "$primary/data/captain-shared.md"
  printf '%s\n' "$STANDARDS_V1" > "$primary/data/standards.md"
  report="$TMP_ROOT/standards-independent.report"
  err="$TMP_ROOT/standards-independent.err"

  FM_CONFIG_INHERIT_REPORT="$report" propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?

  [ "$rc" -ne 0 ] || fail "a captain-shared file without its header should still be refused"
  assert_grep $'data/captain-shared.md\terror\tprimary source header missing' "$report" \
    "captain-shared header refusal should stay explicit"
  assert_absent "$second/data/captain-shared.md" "refused captain-shared file reached the secondmate"
  cmp -s "$primary/data/standards.md" "$second/data/standards.md" \
    || fail "standards did not converge alongside a refused captain-shared file"
  assert_shared_readonly "$second/data/standards.md"
  assert_grep $'data/standards.md\tpushed\t' "$report" "headerless standards should report pushed"
  pass "the captain header rule stays captain-only and one refused file does not block the other"
}

test_unsafe_standards_artifacts_are_rejected() {
  local rec primary second outside err rc
  rec=$(new_home_pair standards-unsafe)
  primary=${rec%%|*}
  second=${rec#*|}
  outside="$TMP_ROOT/standards-unsafe-outside.md"
  printf '%s\n' "$STANDARDS_V1" > "$outside"

  ln -s "$outside" "$primary/data/standards.md"
  err="$TMP_ROOT/standards-unsafe-source.err"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "a symlinked primary standards file should be rejected"
  assert_grep "unsafe primary source data/standards.md" "$err" "unsafe standards source error should be explicit"
  assert_absent "$second/data/standards.md" "a rejected standards source reached the secondmate"
  rm -f "$primary/data/standards.md"
  printf '%s\n' "$STANDARDS_V2" > "$primary/data/standards.md"

  ln -s "$outside" "$second/data/standards.md"
  err="$TMP_ROOT/standards-unsafe-dest.err"
  propagate_secondmate_inheritance "$primary" "$second" >/dev/null 2>"$err"; rc=$?
  [ "$rc" -ne 0 ] || fail "a symlinked standards destination should be rejected"
  assert_grep "unsafe destination data/standards.md" "$err" "unsafe standards destination error should be explicit"
  [ -L "$second/data/standards.md" ] || fail "a rejected standards destination symlink was replaced"
  assert_grep "$STANDARDS_V1" "$outside" "a rejected standards destination wrote through its symlink"
  pass "symlinked standards sources and destinations are refused without writing through them"
}

test_config_push_reread_never_carries_standards() {
  local rec w root home sm data_override out found instr needle
  rec=$(new_git_world standards-reread)
  IFS='|' read -r w root home sm <<REC
$rec
REC
  data_override="$w/primary-data-override"
  mkdir -p "$data_override"
  {
    printf 'window=firstmate:fm-sm\n'
    printf 'kind=secondmate\n'
    printf 'home=%s\n' "$sm"
  } > "$home/state/sm.meta"
  write_shared "$data_override/captain-shared.md" "shared from override"
  printf '%s\n' "$STANDARDS_V1" > "$data_override/standards.md"
  printf '%s\n' codex > "$home/config/crew-harness"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    FM_DATA_OVERRIDE="$data_override" \
    "$ROOT/bin/fm-config-push.sh" 2>&1)

  assert_contains "$out" "data/standards.md: pushed" "config-push should report the standards copy"
  assert_contains "$out" "crew-harness: pushed" "config-push should push the changed config item"
  cmp -s "$data_override/standards.md" "$sm/data/standards.md" \
    || fail "config-push convergence point did not copy standards"
  assert_shared_readonly "$sm/data/standards.md"
  found=0
  for instr in "$sm"/state/.fm-inherited-config-reread.*; do
    case "$instr" in *.pending) continue ;; esac
    [ -f "$instr" ] || continue
    found=1
    assert_grep "config/crew-harness" "$instr" "reread instruction should carry the changed config item"
  done
  [ "$found" -eq 1 ] || fail "a config change should produce a reread instruction"$'\n'"$out"

  printf '%s\n' "$STANDARDS_V2" > "$data_override/standards.md"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    FM_DATA_OVERRIDE="$data_override" \
    "$ROOT/bin/fm-config-push.sh" 2>&1)
  assert_contains "$out" "data/standards.md: pushed" "config-push should report the changed standards copy"
  cmp -s "$data_override/standards.md" "$sm/data/standards.md" \
    || fail "config-push did not follow the changed primary standards"

  for needle in "$STANDARDS_V1" "$STANDARDS_V2" "standards.md"; do
    if grep -rF -- "$needle" "$sm/state" "$home/state" >/dev/null 2>&1; then
      fail "a config reread artifact carried standards content or its path: $needle"
    fi
  done
  assert_not_contains "$out" "$STANDARDS_V2" "config-push output must not echo standards content"
  pass "config reread instructions and messages never carry the standards file or its text"
}

test_standards_stays_out_of_session_digest_and_memory_budget() {
  local rec w root home _sm fakebin out before_total after_total
  rec=$(new_git_world standards-digest)
  IFS='|' read -r w root home _sm <<REC
$rec
REC
  printf '%s\n' 7500 > "$home/config/startup-memory-budget"
  before_total=$(FM_HOME="$home" "$ROOT/bin/fm-startup-memory-budget.sh" report | sed -n 's/^total_estimated_tokens=//p')
  [ -n "$before_total" ] || fail "startup-memory budget report produced no total"
  printf '%s\n' "$STANDARDS_V1" > "$home/data/standards.md"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-startup-memory-budget.sh" report)
  after_total=$(printf '%s\n' "$out" | sed -n 's/^total_estimated_tokens=//p')
  [ "$before_total" = "$after_total" ] \
    || fail "standards changed the startup-memory total from $before_total to $after_total"
  assert_not_contains "$out" "standards" "startup-memory report should not account for standards"

  fakebin=$(make_fake_spawn_toolchain "$w")
  add_bootstrap_compatible_tools "$fakebin"
  fm_fake_exit0 "$fakebin" pgrep
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    "$ROOT/bin/fm-session-start.sh")
  assert_contains "$out" "shared from primary" "session-start digest should still render captain-shared"
  assert_not_contains "$out" "$STANDARDS_V1" "session-start digest must not render standards content"
  pass "standards joins neither the session-start digest nor the startup-memory budget"
}

test_first_copy_readonly_and_local_files_preserved
test_drift_quarantine_collision_and_repeated_convergence
test_missing_source_mirrors_absence_without_losing_local_bytes
test_unsafe_artifacts_and_failure_restore_readonly_mode
test_spawn_convergence_point_copies_shared_file
test_bootstrap_convergence_point_copies_shared_file
test_config_push_convergence_point_updates_changed_source
test_session_start_digest_labels_shared_file_and_read_once_rule
test_standards_copy_is_byte_exact_readonly_and_tracks_primary
test_standards_local_edit_is_quarantined_not_lost
test_standards_primary_absence_is_mirrored
test_home_without_shared_files_sees_no_change_and_no_output
test_standards_needs_no_captain_header_and_converges_independently
test_unsafe_standards_artifacts_are_rejected
test_config_push_reread_never_carries_standards
test_standards_stays_out_of_session_digest_and_memory_budget

echo "# all fm-shared-captain-inheritance tests passed"
