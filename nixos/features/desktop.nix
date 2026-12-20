# Shared graphical system services; compositor and session selection are separate.
{ inputs, ... }:
{ lib, pkgs, ... }:

{
  imports = [ inputs.stylix.nixosModules.stylix ];
  stylix = import ../../theme.nix { inherit pkgs; };

  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };
  security.rtkit.enable = true;

  # File-manager mounts/trash and the GTK settings backend belong to the OS.
  services.gvfs.enable = true;
  programs.dconf.enable = true;

  # Fractal and Element keep their keys in the Secret Service. GNOME Keyring
  # provides it and unlocks with the login password. A host that uses another
  # provider, such as KeePassXC, can turn this off.
  services.gnome.gnome-keyring.enable = lib.mkDefault true;

  fonts.packages = with pkgs; [
    dejavu_fonts
    noto-fonts
    noto-fonts-color-emoji
  ];

  services.printing.enable = lib.mkDefault false;
}
