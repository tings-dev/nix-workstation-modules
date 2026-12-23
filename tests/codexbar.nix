# Start the packaged app against a fake CLI: a QML module or Qt plugin missing
# from the wrapper only shows when the windows load, not when the build links.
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
  fakeCli = pkgs.writeShellScript "fake-codexbar" ''
    case "$1" in
      config) echo '[{"provider":"codex","displayName":"Codex"}]' ;;
      cost) echo '[]' ;;
      *) echo '[{"provider":"codex","usage":{"primary":{"usedPercent":40,"windowMinutes":300,"resetsAt":"2030-01-01T00:00:00Z"}}}]' ;;
    esac
  '';
in
assert !((home false).systemd.user.services ? codexbar);
assert service.Service.ExecStart == [ "${app}/bin/codexbar-linux --background" ];
assert service.Install.WantedBy == [ "sway-session.target" ];
assert builtins.elem "dms.service" service.Unit.After;
assert builtins.elem app.cli (home true).home.packages;
pkgs.runCommand "codexbar-test" { nativeBuildInputs = [ pkgs.jq ]; } ''
  export HOME=$PWD/home XDG_RUNTIME_DIR=$PWD/runtime
  export QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software LC_ALL=C.UTF-8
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
  touch "$out"
''
