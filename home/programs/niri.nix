# niri preferences and bindings. Selected by home/features/niri.nix.
#
# Keys and window rules follow home/programs/sway.nix wherever niri has an
# equivalent. The layout is niri's own: columns on a strip that scrolls
# sideways, a few named workspaces for the fixed places and dynamic ones for
# everything else. Sway's split, stacking and scratchpad keys have no
# counterpart and are left unbound.
#
# The OS provides the session entry, systemd units and portals (programs.niri
# on NixOS). This module writes ~/.config/niri/config.kdl and puts niri and
# xwayland-satellite on the PATH.
{ config, lib, ... }:

let
  cfg = config.workstation.niri;
  colors = config.lib.stylix.colors.withHashtag;
  externals = config.workstation.sway.externalOutputs;
  internal = "eDP-1";
  backlight = lib.optionalString (
    config.workstation.dux.backlightDevice != null
  ) " \"${config.workstation.dux.backlightDevice}\"";
  workspace =
    name: output:
    "workspace \"${name}\"" + lib.optionalString (output != null) " { open-on-output \"${output}\"; }";
in
{
  options.workstation.niri.externalOutput = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = if externals == [ ] then null else lib.head externals;
    defaultText = lib.literalExpression "the first of workstation.sway.externalOutputs, or null";
    example = "Some Company CoolMonitor 1234";
    description = ''
      Output for the niri workspaces `ref` and `chat`, by connector or by
      make, model and serial. niri ties a workspace to one output, so there
      is no fallback list as in Sway. While that output is absent the
      workspaces stay on another one and move over when it connects.
    '';
  };

  config.wayland.windowManager.niri = {
    enable = true;
    # Installing the units here as well would let a Home Manager switch
    # restart niri.service, and with it the session.
    systemd.enable = false;
    # A portal directory in the home profile would hide the system's portals
    # from the Sway session too.
    portalPackage = null;

    extraConfig = ''
      input {
          keyboard {
              xkb {
                  // Kanata emits F13-F21; this keymap turns them into German characters.
                  file "${../configs/xkb/keymap.xkb}"
              }
          }
          touchpad {
              tap
              dwt
              tap-button-map "left-right-middle"
          }
          mouse {
              accel-profile "flat"
          }
          trackpoint {
              accel-profile "flat"
          }

          // As in Sway, the pointer selects the window, but never when that
          // would scroll the strip.
          focus-follows-mouse max-scroll-amount="0%"
      }

      layout {
          gaps 6

          // Mod+R steps through these. A third or a quarter suits a column of
          // side terminals, leaving two thirds or three quarters beside it.
          preset-column-widths {
              proportion 0.25
              proportion 0.33333
              proportion 0.5
              proportion 0.66667
              proportion 0.75
          }

          // The width a column returns to when Mod+M takes it out of the
          // maximized state it opens in. See the first window rule.
          default-column-width { proportion 0.66667; }

          focus-ring {
              width 2
              active-color "${colors.base0D}"
              inactive-color "${colors.base03}"
              urgent-color "${colors.base08}"
          }
      }

      // No title bars, as in Sway.
      prefer-no-csd

      // The fixed places. Mod+digit reaches each by name from either
      // display. Anything else lives on the unnamed workspaces below them,
      // which niri creates and removes as needed.
      ${workspace "web" internal}
      ${workspace "work" internal}
      ${workspace "code" internal}
      ${workspace "ref" cfg.externalOutput}
      ${workspace "chat" cfg.externalOutput}

      spawn-at-startup "firefox"
      spawn-at-startup "chromium"
      spawn-at-startup "signal-desktop"
      spawn-at-startup "slack"
      spawn-at-startup "thunderbird"

      // A window opens as a full-width column and never resizes the ones
      // already there. To see two side by side, Mod+M on the wide one brings
      // it back to two thirds, which leaves room for a column of terminals.
      window-rule {
          open-maximized true
      }

      window-rule {
          match app-id=r#"^com\.mitchellh\.ghostty$"#
          match app-id="^kitty$"
          open-maximized false
          default-column-width { proportion 0.33333; }
      }

      // Where applications land. X11 applications report their class as the
      // app-id. Check with `niri msg windows` if one stops landing here.
      window-rule {
          match app-id="^firefox$"
          exclude title="^Picture-in-Picture$"
          exclude title="Sharing Indicator$"
          open-on-workspace "web"
      }
      window-rule {
          match app-id="^jetbrains-pycharm"
          open-on-workspace "code"
      }
      window-rule {
          match app-id="^chromium-browser$"
          open-on-workspace "ref"
      }
      window-rule {
          match app-id="^thunderbird$"
          open-on-workspace "chat"
      }
      // The two messengers fit side by side, one scroll away from the mail.
      window-rule {
          match app-id="^signal$"
          match app-id="^Slack$"
          open-on-workspace "chat"
          open-maximized false
          default-column-width { proportion 0.5; }
      }

      window-rule {
          match app-id="^firefox$"
          match app-id=r#"^org\.gnome\.Nautilus$"#
          opacity 0.98
          // Otherwise the focus ring fills the window and shows through it.
          draw-border-with-background false
      }

      // Dialogs float on their own. These are the ordinary windows that
      // should float as well.
      window-rule {
          match app-id="^firefox$" title="Sharing Indicator$"
          match app-id="blueman-manager"
          match app-id="^mpv$"
          open-floating true
      }
      window-rule {
          match app-id=r#"^(org\.pulseaudio\.)?pavucontrol$"#
          open-floating true
          default-column-width { fixed 800; }
          default-window-height { fixed 600; }
      }
      // niri has no sticky windows, so this one stays on its workspace.
      window-rule {
          match title="^Picture-in-Picture$"
          open-floating true
          default-floating-position x=16 y=16 relative-to="bottom-right"
      }

      binds {
          // Basics
          Mod+Return hotkey-overlay-title="Open a terminal" { spawn "xdg-terminal-exec"; }
          Mod+D hotkey-overlay-title="Open the launcher" { spawn "dms" "ipc" "call" "spotlight" "toggle"; }
          Mod+Shift+V hotkey-overlay-title="Clipboard history" { spawn "dms" "ipc" "call" "clipboard" "toggle"; }
          Mod+Q repeat=false { close-window; }
          Mod+O repeat=false { toggle-overview; }
          Mod+Shift+Slash { show-hotkey-overlay; }
          Mod+Shift+E { quit; }
          Mod+Shift+S hotkey-overlay-title="Suspend" { spawn "systemctl" "suspend"; }
          Mod+Escape allow-inhibiting=false { toggle-keyboard-shortcuts-inhibit; }

          // Capture and annotate. niri captures the focused window itself,
          // to the clipboard and to disk; Shift+Print then opens it in Satty.
          Print { spawn "frkl-screenshot" "region"; }
          Ctrl+Print { spawn "frkl-screenshot" "screen"; }
          Alt+Print { screenshot-window; }
          Shift+Print { spawn "frkl-screenshot" "clipboard"; }

          // Focus, vim keys and arrows. Left and right continue onto the
          // neighbouring display, as in Sway.
          Mod+H { focus-column-or-monitor-left; }
          Mod+J { focus-window-down; }
          Mod+K { focus-window-up; }
          Mod+L { focus-column-or-monitor-right; }
          Mod+Left { focus-column-or-monitor-left; }
          Mod+Down { focus-window-down; }
          Mod+Up { focus-window-up; }
          Mod+Right { focus-column-or-monitor-right; }
          Mod+Home { focus-column-first; }
          Mod+End { focus-column-last; }

          // Move, same keys with Shift: columns sideways, windows within a column.
          Mod+Shift+H { move-column-left-or-to-monitor-left; }
          Mod+Shift+J { move-window-down; }
          Mod+Shift+K { move-window-up; }
          Mod+Shift+L { move-column-right-or-to-monitor-right; }
          Mod+Shift+Left { move-column-left-or-to-monitor-left; }
          Mod+Shift+Down { move-window-down; }
          Mod+Shift+Up { move-window-up; }
          Mod+Shift+Right { move-column-right-or-to-monitor-right; }

          // Displays: focus one, send the column to one, or send the whole
          // workspace. The last also re-homes `ref` and `chat` when the
          // display in use is not the configured one.
          Mod+Ctrl+H { focus-monitor-left; }
          Mod+Ctrl+J { focus-monitor-down; }
          Mod+Ctrl+K { focus-monitor-up; }
          Mod+Ctrl+L { focus-monitor-right; }
          Mod+Shift+Ctrl+H { move-column-to-monitor-left; }
          Mod+Shift+Ctrl+J { move-column-to-monitor-down; }
          Mod+Shift+Ctrl+K { move-column-to-monitor-up; }
          Mod+Shift+Ctrl+L { move-column-to-monitor-right; }
          Mod+Alt+H { move-workspace-to-monitor-left; }
          Mod+Alt+J { move-workspace-to-monitor-down; }
          Mod+Alt+K { move-workspace-to-monitor-up; }
          Mod+Alt+L { move-workspace-to-monitor-right; }

          // Named workspaces, on the digits their applications have in Sway.
          Mod+1 { focus-workspace "web"; }
          Mod+2 { focus-workspace "work"; }
          Mod+3 { focus-workspace "code"; }
          Mod+7 { focus-workspace "ref"; }
          Mod+0 { focus-workspace "chat"; }
          Mod+Shift+1 { move-column-to-workspace "web" focus=false; }
          Mod+Shift+2 { move-column-to-workspace "work" focus=false; }
          Mod+Shift+3 { move-column-to-workspace "code" focus=false; }
          Mod+Shift+7 { move-column-to-workspace "ref" focus=false; }
          Mod+Shift+0 { move-column-to-workspace "chat" focus=false; }

          // Neighbouring workspaces on this display, including the unnamed ones.
          // Mod+Tab and Alt+Tab keep niri's switcher of recent windows.
          Ctrl+Shift+B { focus-workspace-up; }
          Ctrl+Shift+F { focus-workspace-down; }
          Mod+U { focus-workspace-down; }
          Mod+I { focus-workspace-up; }
          Mod+Ctrl+U { move-column-to-workspace-down; }
          Mod+Ctrl+I { move-column-to-workspace-up; }
          Mod+Shift+U { move-workspace-down; }
          Mod+Shift+I { move-workspace-up; }
          Mod+WheelScrollDown cooldown-ms=150 { focus-workspace-down; }
          Mod+WheelScrollUp cooldown-ms=150 { focus-workspace-up; }
          Mod+Shift+WheelScrollDown { focus-column-right; }
          Mod+Shift+WheelScrollUp { focus-column-left; }

          // Columns. The brackets move a window into the neighbouring column
          // or back out of it, which is how two terminals end up stacked.
          Mod+BracketLeft { consume-or-expel-window-left; }
          Mod+BracketRight { consume-or-expel-window-right; }
          Mod+Comma { consume-window-into-column; }
          Mod+W { toggle-column-tabbed-display; }
          Mod+C { center-column; }

          // Sizes
          Mod+R { switch-preset-column-width; }
          Mod+Shift+R { switch-preset-column-width-back; }
          Mod+Ctrl+R { reset-window-height; }
          Mod+M { maximize-column; }
          Mod+Ctrl+F { expand-column-to-available-width; }
          Mod+F { fullscreen-window; }
          Mod+Semicolon { set-column-width "-5%"; }
          Mod+Apostrophe { set-column-width "+5%"; }
          Mod+Period { set-window-height "-5%"; }
          Mod+Slash { set-window-height "+5%"; }

          // Floating
          Mod+Shift+Space { toggle-window-floating; }
          Mod+Space { switch-focus-between-floating-and-tiling; }

          // Audio and brightness use Dux IPC; the mic toggle talks to
          // pipewire-pulse directly.
          XF86AudioRaiseVolume allow-when-locked=true { spawn "dms" "ipc" "call" "audio" "increment" "3"; }
          XF86AudioLowerVolume allow-when-locked=true { spawn "dms" "ipc" "call" "audio" "decrement" "3"; }
          XF86AudioMute allow-when-locked=true { spawn "dms" "ipc" "call" "audio" "mute"; }
          XF86AudioMicMute allow-when-locked=true { spawn "pactl" "set-source-mute" "@DEFAULT_SOURCE@" "toggle"; }
          XF86MonBrightnessUp allow-when-locked=true { spawn "dms" "ipc" "call" "brightness" "increment" "5"${backlight}; }
          XF86MonBrightnessDown allow-when-locked=true { spawn "dms" "ipc" "call" "brightness" "decrement" "5"${backlight}; }

          // Media keys
          XF86AudioPlay allow-when-locked=true { spawn "playerctl" "play-pause"; }
          XF86AudioNext allow-when-locked=true { spawn "playerctl" "next"; }
          XF86AudioPrev allow-when-locked=true { spawn "playerctl" "previous"; }
      }

      // Dux manages the output layout (mode, position and scale) and writes
      // it here from its display settings.
      include optional=true "~/.config/niri/dms/outputs.kdl"

      // Unmanaged overrides. niri reloads this file as it is saved, which
      // makes it the place to try a change before moving it into this module.
      include optional=true "~/.config/niri/local.kdl"
    '';
  };
}
