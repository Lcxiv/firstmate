#!/usr/bin/env bash
# Push the declared inherited-material allowlist to one remote secondmate route.
# Usage: fm-remote-inherit-push.sh <secondmate-id> <generation>
#
# The item set is derived from the ONE declared owner
# (fm_config_inherit_items in bin/fm-config-inherit-lib.sh), the same declaration
# the receiving bin/fm-remote-inherit.sh enforces, so the two implementations in
# one code revision cannot drift silently.
# FM_CONFIG_INHERIT_LIVE=1 marks a live convergence push into an already-running
# home and skips session-scoped items, exactly as the local propagation path does.
#
# Output, item by item in declaration order, for bin/fm-config-push.sh,
# bin/fm-bootstrap.sh, and bin/fm-spawn.sh:
#   stdout  one result line per item the receiver settled, relayed from it:
#           "pushed: <rel>", "removed: <rel>", or "unchanged: <rel>"; a live
#           push prints "unchanged: <rel>" itself for a session-scoped item.
#   stderr  the receiver's "quarantined: <path> (<reason>)" lines and, on
#           failure, its "error: <reason>" line; plus exactly one line,
#           "skipped: <rel> (<reason>)", for each shared data file this sender
#           skipped as below, which bin/fm-bootstrap.sh relays as a
#           SECONDMATE_SYNC diagnostic.
# Exit status is 0 once every item is settled, skipped, or tolerated as below.
# Otherwise the transfer stops at the first failure with that failure's status,
# where 255 is unknown completion over SSH (bin/fm-on.sh); usage errors exit 2.
#
# Remote code root from another revision. One that refuses a config item fails
# the transfer until the ordinary remote sync/update path reconciles the two
# roots. A shared data file its own declaration predates is the one tolerated
# gap: that receiver refuses it before touching anything, with exit status 1 and
# exactly the stderr line "error: " followed by fm_inherit_undeclared_refusal's
# text, and this sender matches that existing wire text narrowly, for a shared
# data file only; there is no allowlist negotiation. An absence probe so refused
# is a silent no-op, because that home never managed the file. A put so refused
# prints the "skipped:" line above, and the rest of the transfer continues, so
# callers still nudge for what landed and still launch. Every other failure,
# including unsafe paths, digest, generation, quarantine, and transport, keeps
# its exit status.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"

# shellcheck source=bin/fm-secondmate-registry-lib.sh
. "$SCRIPT_DIR/fm-secondmate-registry-lib.sh"
# shellcheck source=bin/fm-config-inherit-lib.sh
. "$SCRIPT_DIR/fm-config-inherit-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
sha256_file() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi
}
file_link_count() {
  if [ "$(uname)" = Darwin ]; then stat -f %l "$1" 2>/dev/null; else stat -c %h "$1" 2>/dev/null; fi
}
[ "$#" -eq 2 ] || { echo "usage: fm-remote-inherit-push.sh <secondmate-id> <generation>" >&2; exit 2; }
ID=$1
GENERATION=$2
case "$ID" in ''|*[!A-Za-z0-9._-]*) die "invalid secondmate id: $ID" ;; esac
case "$GENERATION" in ''|*[!0-9]*) die "generation must be a positive integer" ;; esac
[ "${#GENERATION}" -le 18 ] && [ "$GENERATION" -ge 1 ] || die "generation is outside the supported range"
REMOTE=$(secondmate_registry_field "$DATA/secondmates.md" "$ID" remote 2>/dev/null || true)
[ "$REMOTE" = 1 ] || die "secondmate $ID is not a remote route"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fm-remote-inherit-push.XXXXXX") || die "cannot create inheritance staging directory"
trap 'rm -rf -- "$TMP"' EXIT
EMPTY="$TMP/empty"
: > "$EMPTY"
EMPTY_HASH=$(sha256_file "$EMPTY") || die "cannot hash empty inheritance payload"

# apply <put|absent> <rel> <bytes> <sha256> <payload-file>
# Run one receiver command, tolerating only the older-receiver refusal of a
# shared data file that the header describes.
apply() {
  local command=$1 rel=$2 bytes=$3 hash=$4 payload=$5 rc=0
  if [ "$command" = put ]; then
    "$SCRIPT_DIR/fm-on.sh" --stdin "$ID" fm-remote-inherit.sh put "$rel" "$bytes" "$hash" "$GENERATION" \
      < "$payload" 2> "$TMP/stderr" || rc=$?
  else
    "$SCRIPT_DIR/fm-on.sh" "$ID" fm-remote-inherit.sh absent "$rel" "$bytes" "$hash" "$GENERATION" \
      < "$payload" 2> "$TMP/stderr" || rc=$?
  fi
  if [ "$rc" -eq 1 ] && fm_config_inherit_shared_data_rel "$rel" \
    && grep -Fqx -- "error: $(fm_inherit_undeclared_refusal "$rel")" "$TMP/stderr"; then
    [ "$command" = absent ] \
      || printf 'skipped: %s (the remote code root does not declare it yet; /updatefirstmate updates that code root)\n' "$rel" >&2
    return 0
  fi
  cat -- "$TMP/stderr" >&2
  return "$rc"
}

ITEMS=$(fm_config_inherit_items)
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  if [ "${FM_CONFIG_INHERIT_LIVE:-0}" = 1 ]; then
    case "$rel" in
      config/*)
        if fm_config_inherit_item_session_scoped "${rel#config/}"; then
          printf 'unchanged: %s\n' "$rel"
          continue
        fi
        ;;
    esac
  fi
  case "$rel" in
    config/*) source="$CONFIG/${rel#config/}" ;;
    data/*) source="$DATA/${rel#data/}" ;;
  esac
  if [ -e "$source" ] || [ -L "$source" ]; then
    [ -f "$source" ] && [ ! -L "$source" ] || die "inherited source is unsafe: $source"
    [ "$(file_link_count "$source")" = 1 ] || die "inherited source is hardlinked: $source"
    case "$rel" in
      data/*)
        fm_shared_data_header_ok "${rel#data/}" "$source" \
          || die "shared data file $rel has no valid primary-authoritative header"
        ;;
    esac
    snapshot="$TMP/$(printf '%s' "$rel" | tr '/' '_')"
    cp -p -- "$source" "$snapshot" || die "cannot snapshot inherited source: $source"
    [ -f "$snapshot" ] && [ ! -L "$snapshot" ] || die "inherited source snapshot is unsafe: $source"
    bytes=$(LC_ALL=C wc -c < "$snapshot" | tr -d ' ')
    hash=$(sha256_file "$snapshot") || die "cannot hash inherited source: $source"
    apply put "$rel" "$bytes" "$hash" "$snapshot" || exit "$?"
  else
    # This loop's heredoc is its control stream, not remote command input.
    apply absent "$rel" 0 "$EMPTY_HASH" /dev/null || exit "$?"
  fi
done <<EOF
$ITEMS
EOF
