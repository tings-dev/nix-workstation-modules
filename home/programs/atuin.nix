# Home Manager owns non-secret settings and the shell integration; account
# credentials remain Atuin runtime state.
{ lib, ... }:

{
  programs.atuin = {
    enable = true;
    enableFishIntegration = lib.mkDefault true;
    forceOverwriteSettings = lib.mkDefault true;
  };
}
