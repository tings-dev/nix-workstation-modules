# Start the packaged app against a fake CLI: a QML module or Qt plugin missing
# from the wrapper only shows when the windows load, not when the build links.
# Then open a window in a Sway without screen or input devices, where the
# window rule has to float it against the right edge of the workspace.
{ workstation, pkgs }:
let
  lib = pkgs.lib;
  home =
    enabled:
    (workstation.lib.mkHome {
      imports = [
        ./home.nix
        { workstation.features.codexbar.enable = enabled; }
      ];
      workstation.management.switchCommand = [ "true" ];
    }).config;
  service = (home true).systemd.user.services.codexbar;
  app = lib.findFirst (p: p.pname or "" == "codexbar-linux") null (home true).home.packages;
  rule = lib.findFirst (
    rule: rule.criteria.app_id or null == "com.steipete.CodexBar"
  ) null (home true).wayland.windowManager.sway.config.window.commands;
  fakeCli = pkgs.writeShellScript "fake-codexbar" ''
    case "$1" in
      config) echo '[{"provider":"codex","displayName":"Codex"}]' ;;
      cost) echo '[]' ;;
      *) echo '[{"provider":"codex","usage":{"primary":{"usedPercent":40,"windowMinutes":300,"resetsAt":"2030-01-01T00:00:00Z"}}}]' ;;
    esac
  '';
  swayConfig = pkgs.writeText "codexbar-test-sway.conf" ''
    output HEADLESS-1 resolution 1920x1080
    gaps inner 6
    for_window [app_id="${rule.criteria.app_id}"] ${rule.command}
  '';
in
assert !((home false).systemd.user.services ? codexbar);
assert service.Service.ExecStart == [ "${app}/bin/codexbar-linux --background" ];
assert service.Install.WantedBy == [ "sway-session.target" ];
assert builtins.elem "dms.service" service.Unit.After;
assert builtins.elem app.cli (home true).home.packages;
assert lib.hasPrefix "floating enable, exec " rule.command;
pkgs.runCommand "codexbar-test"
  {
    nativeBuildInputs = [
      pkgs.jq
      # The wrapper around pkgs.sway starts a session bus first.
      pkgs.sway-unwrapped
    ];
  }
  ''
    export HOME=$PWD/home XDG_RUNTIME_DIR=$PWD/runtime
    export QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software LC_ALL=C.UTF-8
    export FONTCONFIG_FILE=${pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; }}
    mkdir -p "$HOME"
    mkdir -m 700 "$XDG_RUNTIME_DIR"

    test "$(${app}/bin/codexbar-linux --version)" = "codexbar-linux ${app.version}"

    # A later --cli replaces the one the wrapper adds.
    ${app}/bin/codexbar-linux --background --no-tray --cli ${fakeCli} > app.log 2>&1 &
    remaining=
    for _ in $(seq 60); do
      remaining=$(${app}/bin/codexbar-linux --snapshot 2>/dev/null | jq -r '.barEntries[0].text // empty' || true)
      [ -n "$remaining" ] && break
      sleep 0.5
    done
    if [ "$remaining" != "60%" ]; then
      cat app.log
      echo "expected 60% remaining from the fake CLI, got '$remaining'" >&2
      exit 1
    fi
    ${app}/bin/codexbar-linux --usage > /dev/null
    ${app}/bin/codexbar-linux --settings > /dev/null
    ${app}/bin/codexbar-linux --quit > /dev/null
    wait
    if grep -E 'is not installed|failed to load|ReferenceError|TypeError' app.log; then
      exit 1
    fi

    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
      sway -c ${swayConfig} > sway.log 2>&1 &
    for _ in $(seq 60); do
      SWAYSOCK=$(echo "$XDG_RUNTIME_DIR"/sway-ipc.*.sock)
      [ -S "$SWAYSOCK" ] && break
      sleep 0.5
    done
    export SWAYSOCK
    WAYLAND_DISPLAY=$(basename "$(echo "$XDG_RUNTIME_DIR"/wayland-*.lock)" .lock)
    export WAYLAND_DISPLAY

    QT_QPA_PLATFORM=wayland ${app}/bin/codexbar-linux --usage --no-tray --cli ${fakeCli} > window.log 2>&1 &
    placed=
    for _ in $(seq 60); do
      placed=$(swaymsg -t get_tree | jq -r '
        [ .. | objects | select(.type? == "workspace") | . as $workspace
          | .floating_nodes[]? | select(.app_id? == "${rule.criteria.app_id}")
          | .rect.x + .rect.width == $workspace.rect.x + $workspace.rect.width
            # Sway reports the rectangle below a title bar, when there is one.
            and .rect.y - .deco_rect.height == $workspace.rect.y
        ] | first // empty' || true)
      [ "$placed" = true ] && break
      sleep 0.5
    done
    if [ "$placed" != true ]; then
      swaymsg -t get_tree | jq '[.. | objects | select(.app_id? != null) | { app_id, type, rect }]' || true
      cat sway.log window.log
      echo "the window did not float at the top right of the workspace" >&2
      exit 1
    fi
    ${app}/bin/codexbar-linux --quit > /dev/null
    # Sway closes the connection before it answers.
    swaymsg exit > /dev/null 2>&1 || true
    wait
    touch "$out"
  ''
