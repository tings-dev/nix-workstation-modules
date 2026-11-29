# Called by agent-env with a name selected from the host declaration.
set -euo pipefail
action=$1
name=$2
[[ $name =~ ^[a-z][a-z0-9-]{0,11}$ ]] || exit 2
state=/var/lib/workstation-vms/$name
disk=$state/system.qcow2
[[ -d $state && ! -L $state ]] || { echo "Undeclared workstation disk: $state" >&2; exit 1; }
exec 9<"$state/disk.lock"
case "$action" in
  create)
    flock --exclusive --nonblock 9 || { echo "$name is in use" >&2; exit 1; }
    if [[ -e $disk || -L $disk ]]; then
      echo "Disk already exists for $name" >&2
      exit 1
    fi
    # The caller builds and roots the immutable image as their ordinary user.
    image=$(realpath -e -- "$3")
    [[ $image =~ ^/nix/store/[a-z0-9]{32}-[^/]+/nixos\.qcow2$ && -f $image ]] || exit 2
    temporary=$(mktemp "$state/.install.XXXXXXXX")
    trap 'rm -f -- "$temporary"' EXIT
    cp --reflink=auto --sparse=always -- "$image" "$temporary"
    chown "wvm-$name:wvm-$name" "$temporary"
    chmod 0600 "$temporary"
    ln -- "$temporary" "$disk"
    ;;
  delete)
    systemctl stop "workstation-vm-$name.service"
    flock --exclusive --nonblock 9 || { echo "$name is in use" >&2; exit 1; }
    rm -f -- "$disk"
    ;;
  *) exit 2 ;;
esac
