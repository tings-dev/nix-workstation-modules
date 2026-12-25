# The closing steps of a builder run: collect garbage, then trim the filesystem
# that holds the store, so the freed blocks go back to the storage below it.
# Usage: return-store-space.sh STORE [COLLECTION-OPTION...]
# A failing collection does not prevent the trim. Exit status 1 means that one
# of the two failed.
set -uo pipefail

store=$1
shift
status=0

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
exit "$status"
