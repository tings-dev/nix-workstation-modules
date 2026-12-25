# The closing steps of a builder run: collect garbage, then trim the filesystem
# that holds the store, so the freed blocks go back to the storage below it.
# Usage: return-store-space.sh METRICS STORE [COLLECTION-OPTION...]
# A failing collection does not prevent the trim. Exit status 1 means that one
# of the two failed. METRICS gets, as Prometheus text, whether both succeeded.
set -uo pipefail

metrics=$1
store=$2
shift 2
status=0
finished=0

# Written however the steps end, also when they are stopped half-way: only steps
# that both ran and succeeded count as a success.
report() {
  local succeeded=0 new
  if [ "$finished" = 1 ] && [ "$status" = 0 ]; then succeeded=1; fi
  new=$(mktemp "$metrics.XXXXXX") || return
  printf '%s\n' \
    "# HELP workstation_builder_cleanup_success Whether the closing steps of the last run collected garbage and trimmed the store's filesystem." \
    "# TYPE workstation_builder_cleanup_success gauge" \
    "workstation_builder_cleanup_success $succeeded" > "$new"
  chmod 0644 "$new"
  mv "$new" "$metrics"
}
trap report EXIT
trap 'exit 143' TERM

if ! nix-collect-garbage "$@"; then
  echo "The garbage collection failed; what the run released may still be in $store." >&2
  status=1
fi
# The trim covers the whole filesystem of the directory it is given, which need
# not be the mount point.
if ! fstrim --verbose "$store"; then
  echo "Trimming the filesystem of $store failed; its freed blocks were not returned." >&2
  status=1
fi
finished=1
exit "$status"
