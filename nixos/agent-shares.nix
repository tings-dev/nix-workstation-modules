{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.workstation.agentEnvironment;
  shares = builtins.attrValues cfg.shares;
  schema = import ./vm-shares.nix { inherit lib; definitions = cfg.shares; };
  manifest = pkgs.writeText "agent-shares.json" (builtins.toJSON shares);
  validate = pkgs.writers.writePython3 "agent-share-export" { } (
    builtins.readFile ./agent-share-export.py
  );
  exportRoot = "/run/agent-shares-${config.networking.hostName}";
  backend = pkgs.writeShellScriptBin "virtiofsd" ''
    exec ${validate} ${manifest} ${exportRoot} ${lib.getExe pkgs.virtiofsd} "$@"
  '';
in
{
  options.workstation.agentEnvironment.shares = schema.option;
  config = {
    inherit (schema) assertions;
    microvm = {
      shares = lib.mapAttrsToList (name: share: {
        proto = "virtiofs";
        tag = "share-${name}";
        socket = "share-${name}.sock";
        source = share.source;
        mountPoint = share.destination;
        readOnly = share.access == "read-only";
        # Live host edits must be observable without a guest remount.
        cache = "never";
        posixAcl = false;
        extraArgs = [
          "--sandbox=namespace"
          "--inode-file-handles=never"
          "--translate-uid=squash-guest:0:${toString share.hostUid}:4294967295"
          "--translate-gid=squash-guest:0:${toString share.hostGid}:4294967295"
          "--translate-uid=host:${toString share.hostUid}:${toString share.guestUid}:1"
          "--translate-gid=host:${toString share.hostGid}:${toString share.guestGid}:1"
          "--modcaps=-mknod:-setfcap"
        ];
      }) cfg.shares;
      # Pin each export through an opened directory before the backend starts.
      # A concurrent rename/symlink swap must not redirect a declared grant.
      virtiofsd.package = lib.mkIf (shares != [ ]) backend;
    };
  };
}
