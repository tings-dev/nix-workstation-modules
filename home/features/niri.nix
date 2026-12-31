# A niri session beside the seat's Sway session. Both share Dux, the keyboard
# remapping and the applications. On NixOS, select the system feature too.
modules: {
  imports = [
    (modules.load ./seat.nix)
    ../programs/niri.nix
  ];
}
