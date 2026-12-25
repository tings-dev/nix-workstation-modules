# Activate the system a builder run just built for its own host, by store path:
# nothing is evaluated or built again. It keeps the generation, boot loader and
# rollback handling of a normal switch. Needs root.
# Usage: activate-built-system.sh LINK NIXOS-REBUILD
# LINK is the garbage-collector root that holds the system.
set -euo pipefail

if ! system=$(readlink --canonicalize-existing "$1"); then
  echo "$1 does not lead to a built system; nothing was activated." >&2
  exit 1
fi
exec "$2" switch --no-reexec --store-path "$system"
