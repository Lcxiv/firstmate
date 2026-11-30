#!/usr/bin/env bash
# Manual drive: fm-config-push.sh (local second mate) and both receiver revisions.
set -u
ROOT=$1
W=$(mktemp -d "${TMPDIR:-/tmp}/fm-manual-drive.XXXXXX")
trap 'chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"' EXIT
BASE_PATH=/usr/bin:/bin:/usr/sbin:/sbin
mode() { if [ "$(uname)" = Darwin ]; then stat -f %Lp "$1"; else stat -c %a "$1"; fi; }
say() { printf '\n### %s\n' "$*"; }
run() { local rc; printf '$ %s\n' "$*" | sed "s|$W|<tmp>|g"; "$@"; rc=$?; printf '[exit %s]\n' "$rc"; }

root="$W/root"; home="$W/home"; sm="$W/sm"
mkdir -p "$home/state" "$home/data" "$home/config" "$home/projects"
touch "$home/state/.last-watcher-beat"
git init -q -b main "$root"
printf '%s\n' .fm-secondmate-home data/ state/ config/ projects/ > "$root/.gitignore"
echo instructions > "$root/AGENTS.md"
mkdir -p "$root/bin"; echo "echo spawn" > "$root/bin/fm-spawn.sh"
git -C "$root" add -A
git -C "$root" -c user.name=fmtest -c user.email=fmtest@example.invalid commit -qm initial
git -C "$root" worktree add -q --detach "$sm" HEAD
echo sm > "$sm/.fm-secondmate-home"
mkdir -p "$sm/data" "$sm/state" "$sm/config" "$sm/projects"
printf 'window=firstmate:fm-sm\nkind=secondmate\nhome=%s\n' "$sm" > "$home/state/sm.meta"
push() { local out rc; out=$(cd "$W" && PATH="$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" "$ROOT/bin/fm-config-push.sh" 2>&1); rc=$?; printf '$ fm-config-push.sh\n%s\n[exit %s]\n' "$out" "$rc" | sed "s|$W|<tmp>|g"; }
recv() { local out rc; out=$(env -i PATH="$BASE_PATH" FM_HOME="$rh" "$bin/fm-remote-inherit.sh" put "$1" "$bytes" "$hash" 1 < "$payload" 2>&1); rc=$?; printf '%s\n[exit %s]\n' "$out" "$rc" | sed "s|$W|<tmp>|g"; }

say "1. Home with neither shared data file: push is a no-op for shared data"
push
ls -la "$sm/data" | sed "s|$W|<tmp>|g"

say "2. Primary gains data/standards.md: byte-exact read-only copy downstream"
printf '%s\n' "Fixture rule one: prefer small functions." > "$home/data/standards.md"
push
run cmp "$home/data/standards.md" "$sm/data/standards.md"
echo "downstream mode: $(mode "$sm/data/standards.md")"
if ( printf 'edit\n' >> "$sm/data/standards.md" ) 2>/dev/null; then echo "append to downstream copy: SUCCEEDED (bad)"; else echo "append to downstream copy: refused (read-only)"; fi

say "3. Unchanged primary: second push reports unchanged"
push

say "4. Primary changes standards: downstream follows"
printf '%s\n' "Fixture rule two: name things plainly." >> "$home/data/standards.md"
push
run cmp "$home/data/standards.md" "$sm/data/standards.md"

say "5. Divergent local edit in the second mate home is quarantined, not lost"
chmod u+w "$sm/data/standards.md"; printf '%s\n' "Fixture local edit: hand-placed downstream." > "$sm/data/standards.md"; chmod 444 "$sm/data/standards.md"
push
run cmp "$home/data/standards.md" "$sm/data/standards.md"
echo "downstream mode: $(mode "$sm/data/standards.md")"
echo "files holding the local edit:"; grep -rl "Fixture local edit" "$sm" | sed "s|$W|<tmp>|g"

say "6. Primary removes standards: absence mirrored, bytes kept in quarantine"
rm "$home/data/standards.md"
push
[ -e "$sm/data/standards.md" ] && echo "STILL PRESENT" || echo "downstream data/standards.md: absent"
echo "files holding the last primary bytes:"; grep -rl "Fixture rule two" "$sm" | sed "s|$W|<tmp>|g"

say "7. Config change + standards change: reread artifacts never carry standards"
printf '%s\n' "Fixture rule one: prefer small functions." > "$home/data/standards.md"
echo codex > "$home/config/crew-harness"
push
echo "reread instruction files:"; ls -A "$sm/state" | sed 's/^/  /'
if grep -rF -e "Fixture rule" -e "standards.md" "$sm/state" "$home/state" >/dev/null 2>&1; then echo "LEAK: standards in reread/state artifacts"; else echo "no standards path or text in any state/reread artifact"; fi
grep -rl "crew-harness" "$sm/state" | sed "s|$W|<tmp>|g; s/^/carries crew-harness: /"

say "8. Receiver wire agreement: this revision vs older code root 278570e"
legacy="$W/legacy"; mkdir -p "$legacy"
git -C "$ROOT" archive 278570e68d2f27036fe1c696e2892c11a75a7d67 bin | tar -x -C "$legacy"
payload="$W/payload"; printf '%s\n' "Fixture rule one: prefer small functions." > "$payload"
bytes=$(wc -c < "$payload" | tr -d ' '); hash=$(shasum -a 256 "$payload" | awk '{print $1}')
for rev in new legacy; do
  rh="$W/remote-$rev"; mkdir -p "$rh/data" "$rh/config"
  [ "$rev" = new ] && bin="$ROOT/bin" || bin="$legacy/bin"
  echo "-- $rev receiver: put data/standards.md"
  recv data/standards.md
  [ -e "$rh/data/standards.md" ] && echo "   landed, mode $(mode "$rh/data/standards.md"), $(cmp -s "$payload" "$rh/data/standards.md" && echo byte-exact)" || echo "   nothing written"
  echo "-- $rev receiver: put data/undeclared.md"
  recv data/undeclared.md
  [ -e "$rh/data/undeclared.md" ] && echo "   WRITTEN" || echo "   nothing written"
done
