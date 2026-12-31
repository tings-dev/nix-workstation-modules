# System half of the desktop-dev profile: a laptop or desktop used for
# graphical development. Users on it import the home half.
#
# The host supplies its platform, accounts, hardware-specific kernel modules
# and anything personal, such as printer drivers.
modules:
{
  lib,
  ...
}:
{
  imports = [
    ../common.nix
    ../features/dev.nix
    ../features/hardware.nix
    ../features/kdeconnect.nix
    (modules.load ../features/seat.nix)
  ];

  # Keep GtkSourceView at its stock derivation so Papers can use the binary cache.
  stylix.targets.gtksourceview.enable = false;

  home-manager.backupFileExtension = "hm-bak";

  networking.networkmanager.enable = true;

  hardware = {
    enableRedistributableFirmware = true;
    bluetooth.enable = true;
  };

  services = {
    printing.enable = true;
    # Avahi discovers printers on the local network and resolves their .local hostnames.
    avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
    };

    # Offer Sway/Dux and the separate COSMIC desktop through ReGreet.
    # Its greetd command overrides the seat's console fallback.
    #
    # COSMIC Greeter cannot start Sway reliably (upstream issue #289).
    # ReGreet is the independent Wayland greeter used for both sessions.
    desktopManager.cosmic.enable = true;
    displayManager.regreet.enable = true;

    # The host travels, so it follows the clock rather than pinning one. The
    # module sets `time.timeZone = null` itself, which overrides the mkDefault
    # in common.nix without needing mkForce here. Location comes from geoclue2,
    # which resolves nearby wireless networks against beacondb.net; geoclue2's
    # submitData stays false, so nothing is contributed back.
    automatic-timezoned.enable = true;

    # The applications allowed to ask geoclue2 for a fix. automatic-timezoned
    # adds its own entry above; DMS is named here because it asks under the
    # desktop id "dms", which geoclue ships no rule for. An entry with
    # allowed=true also means geoclue never consults the agent about it.
    #
    # epiphany and firefox are the two nixpkgs allows unconditionally, so
    # denying them takes mkForce. That denial is real — geoclue refuses them
    # with "disallowed by configuration" even while the agent is running — and
    # it costs Firefox its geolocation, which is the intended trade.
    #
    # The demo agent stays on, and it is load-bearing rather than decorative:
    # geoclue hands out no client at all to a user with no agent registered,
    # so turning it off does not restrict DMS, it hangs it.
    geoclue2 = {
      # COSMIC provides its own per-session GeoClue agent, but DMS needs the
      # generic one in the Sway session. It is stopped below whenever the
      # COSMIC session starts, avoiding the two agents' D-Bus conflict.
      enableDemoAgent = lib.mkForce true;

      # gnome-shell and the elementary agent are the module's defaults, and
      # neither exists here. Emptying the list leaves geoclue-demo-agent, which
      # the module appends itself while enableDemoAgent is on, as the only id
      # that may register — geoclue refuses AddAgent for anything unlisted.
      whitelistedAgents = [ ];

      appConfig = {
        dms = {
          isAllowed = true;
          isSystem = false;
        };
        epiphany.isAllowed = lib.mkForce false;
        firefox.isAllowed = lib.mkForce false;
      };
    };

    fwupd.enable = true;
    power-profiles-daemon.enable = true;
    upower.enable = true;
  };

  # `services.desktopManager.cosmic` disables the generic GeoClue agent
  # because COSMIC supplies one. The Sway session has no COSMIC agent, so
  # retain the generic one outside COSMIC and let systemd stop it for the
  # COSMIC session. This is the upstream coexistence arrangement from
  # nixos-cosmic.
  systemd.user.services.geoclue-agent.conflicts = [ "cosmic-session.target" ];

  # Treat the physical power controls consistently, including when external
  # power or a dock is attached. DMS locks the graphical session when logind
  # announces the ensuing suspend.
  services.logind.settings.Login = {
    # VM test state can exceed logind's default 10% of RAM. A full runtime
    # directory prevents Dux from creating the scopes used to launch apps.
    RuntimeDirectorySize = "4G";
    HandleLidSwitch = "suspend";
    HandleLidSwitchExternalPower = "suspend";
    HandleLidSwitchDocked = "suspend";
    HandlePowerKey = "suspend";
  };
}
