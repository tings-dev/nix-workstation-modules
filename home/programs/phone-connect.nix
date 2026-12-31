# Phone Connect: the KDE Connect panel of Dux, in the bar and control center.
# Its settings remain mutable state, edited in the settings window of Dux.
{ inputs, ... }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The id in the plugin's manifest, which its settings and widget go by.
  id = "dankKDEConnect";
  source = "${inputs.dux-plugins}/DankKDEConnect";

  # Dux loads a plugin only once it is enabled in a file that Dux also writes
  # to. Managing that file would make every plugin's settings read-only, so
  # enable this one where no choice has been recorded yet.
  enablePlugin = pkgs.writeShellApplication {
    name = "enable-dux-plugin";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      settings=$1 id=$2
      mkdir -p "$(dirname "$settings")"
      [ -s "$settings" ] || echo '{}' > "$settings"
      if ! jq -e --arg id "$id" '.[$id] | has("enabled")?' "$settings" > /dev/null; then
        updated=$(mktemp "$settings.XXXXXX")
        trap 'rm -f "$updated"' EXIT
        jq --arg id "$id" '.[$id].enabled = true' "$settings" > "$updated"
        mv "$updated" "$settings"
      fi
    '';
  };
in
{
  config =
    lib.mkIf
      (config.workstation.features.kdeconnect.enable && !config.workstation.features.kdeconnect.headless)
      {
        programs.dank-material-shell.plugins.${id}.src = source;

        # Load a new version of the plugin on activation.
        systemd.user.services.dms.Unit.X-Restart-Triggers = [ source ];

        home.activation.enablePhoneConnect =
          lib.mkIf (!config.programs.dank-material-shell.managePluginSettings)
            (
              lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                run ${lib.getExe enablePlugin} "${config.xdg.configHome}/dms/plugin_settings.json" ${id} \
                  || warnEcho "Could not enable Phone Connect. Enable it in the plugin settings of Dux."
              ''
            );
      };
}
