{ lib, definitions }:
let
  shares = builtins.attrValues definitions;
  # Strings deliberately remain host runtime paths, never Nix path literals
  # (which could copy the shared data into the public Nix store).
  canonical =
    path:
    lib.hasPrefix "/" path
    && builtins.all (part: part != "" && part != "." && part != "..") (
      lib.tail (lib.splitString "/" path)
    )
    && builtins.match ".*[[:cntrl:]].*" path == null;
  pathType = (lib.types.addCheck lib.types.str canonical) // {
    description = "canonical absolute path without dot/empty components, trailing slash or control characters";
  };
  within = parent: path: parent == path || lib.hasPrefix "${parent}/" path;
  overlap = a: b: within a b || within b a;
  distinct =
    field:
    lib.imap0 (
      i: a: builtins.all (b: !(overlap a.${field} b.${field})) (lib.drop (i + 1) shares)
    ) shares;
  reservedDestinations = [
    "/bin"
    "/boot"
    "/dev"
    "/etc"
    "/lib"
    "/lib64"
    "/nix"
    "/proc"
    "/run"
    "/sbin"
    "/sys"
    "/usr"
    "/var"
    "/root"
  ];
in
{
  option = lib.mkOption {
    default = { };
    description = "Explicit live host directory grants; no folders are shared by default.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          source = lib.mkOption {
            type = pathType;
            description = "Existing absolute host directory without symlink components; nested mounts are excluded.";
          };
          destination = lib.mkOption {
            type = pathType;
            description = "Absolute guest mount point, outside system and baseline SSH paths.";
          };
          access = lib.mkOption {
            type = lib.types.enum [
              "read-only"
              "read-write"
            ];
            description = "Access enforced by the host virtiofsd export.";
          };
          guestUid = lib.mkOption {
            type = lib.types.ints.positive;
            default = 1000;
            description = "Guest UID shown as owner of files owned by hostUid.";
          };
          guestGid = lib.mkOption {
            type = lib.types.ints.positive;
            default = 1000;
            description = "Guest GID shown as owner of files owned by hostGid.";
          };
          hostUid = lib.mkOption {
            type = lib.types.ints.between 1 4294967294;
            description = "Host owner UID; all guest identities write as this unprivileged UID.";
          };
          hostGid = lib.mkOption {
            type = lib.types.ints.between 1 4294967294;
            description = "Host owner GID; all guest identities write as this GID.";
          };
        };
      }
    );
  };
  assertions = [
    {
      assertion = builtins.all (name: builtins.match "[a-z][a-z0-9-]{0,23}" name != null) (
        builtins.attrNames definitions
      );
      message = "Agent share names must be 1–24 lowercase letters, digits or hyphens, starting with a letter.";
    }
    {
      assertion = builtins.all (valid: valid) (distinct "source" ++ distinct "destination");
      message = "Agent shares must not have duplicate or nested sources or destinations; overlapping exports can bypass read-only grants.";
    }
    {
      assertion = builtins.all (
        share:
        !(builtins.any (path: overlap path share.destination) reservedDestinations)
        && builtins.match "/home/[^/]+(/(\\.ssh|\\.config/sops)(/.*)?)?" share.destination == null
        && !(builtins.elem share.destination [
          "/home"
        ])
        && !(builtins.any (path: overlap path share.source) [
          "/dev"
          "/proc"
          "/sys"
          "/run"
          "/nix"
          "/var/lib/microvms"
          "/var/lib/workstation-vms"
        ])
      ) shares;
      message = "Agent shares must not expose host runtime/control/private VM state or shadow guest system and SSH paths.";
    }
  ];
}
