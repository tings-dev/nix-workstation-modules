{
  config,
  lib,
  pkgs,
  ...
}:
let
  users = config.workstation.generatedKeys.users;
in
{
  options.workstation.generatedKeys.users = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Local accounts that generate a software SSH client identity and SOPS age identity on first boot.";
  };
  config = lib.mkIf (users != [ ]) {
    assertions = map (name: {
      assertion = config.users.users.${name}.isNormalUser or false;
      message = "Generated identities require a declared normal user: ${name}";
    }) users;
    systemd.services = lib.genAttrs (map (name: "workstation-keys-${name}") users) (
      unit:
      let
        name = lib.removePrefix "workstation-keys-" unit;
      in
      {
        description = "Provision local SSH and age identities for ${name}";
        wantedBy = [ "multi-user.target" ];
        before = [ "sshd.service" ];
        unitConfig.RequiresMountsFor = config.users.users.${name}.home;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = name;
          WorkingDirectory = config.users.users.${name}.home;
          UMask = "0077";
        };
        path = [
          pkgs.openssh
          pkgs.age
          pkgs.coreutils
        ];
        script = ''
          set -eu
          install -d -m 0700 .ssh .config/sops/age
          if [[ ! -e .ssh/id_ed25519 && ! -L .ssh/id_ed25519 ]]; then
            if [[ -e .ssh/id_ed25519.pub ]]; then
              echo "Missing SSH private key for ${name}, preserving existing public identity" >&2
              exit 1
            fi
            (
              tmp=$(mktemp -d .ssh/.key.XXXXXXXX)
              trap 'rm -rf "$tmp"' EXIT
              ssh-keygen -q -t ed25519 -N "" -C "${name}@${config.networking.hostName}" -f "$tmp/key"
              mv "$tmp/key" .ssh/id_ed25519
              mv "$tmp/key.pub" .ssh/id_ed25519.pub
            )
          elif [[ ! -s .ssh/id_ed25519.pub ]]; then
            public=$(mktemp .ssh/.public.XXXXXXXX)
            trap 'rm -f "$public"' EXIT
            ssh-keygen -y -P "" -f .ssh/id_ed25519 > "$public"
            mv "$public" .ssh/id_ed25519.pub
          fi
          key=.config/sops/age/keys.txt
          if [[ ! -e $key && ! -L $key ]]; then
            tempkey=$(mktemp .config/sops/age/.key.XXXXXXXX)
            trap 'rm -f "$tempkey"' EXIT
            age-keygen > "$tempkey"
            mv "$tempkey" "$key"
          fi
          age-keygen -y "$key" > /dev/null
        '';
      }
    );
    environment.systemPackages = [ pkgs.age ];
  };
}
