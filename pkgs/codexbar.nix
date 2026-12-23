# CodexBar for Linux: the Qt tray app, with the CLI that fetches usage for it
# as passthru.cli. nixpkgs packages only the macOS app under this name.
#
# Bump version and both hashes together: the app reads the CLI's JSON, and
# upstream releases the two as one version.
{ lib, pkgs }:

let
  version = "0.88.2";

  # Upstream's static musl build of the Swift CLI: it runs on NixOS as shipped,
  # where the glibc build would need its libraries patched in.
  cli = pkgs.stdenvNoCC.mkDerivation {
    pname = "codexbar-cli";
    inherit version;

    src = pkgs.fetchurl {
      url = "https://github.com/steipete/CodexBar/releases/download/v${version}/CodexBarCLI-v${version}-linux-musl-x86_64.tar.gz";
      hash = "sha256-yvhqai8m03IZ+YyVqYZYnGCQXSgFoT92I70hszhhkHc=";
    };
    sourceRoot = ".";

    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;
    dontPatchELF = true;

    # The binary resolves its own location and loads the bundle beside it, so
    # the two stay in one directory and bin/ holds only a link.
    installPhase = ''
      runHook preInstall
      install -Dm755 CodexBarCLI $out/libexec/codexbar/CodexBarCLI
      cp -r CodexBar_CodexBarCore.bundle VERSION THIRD_PARTY_NOTICES $out/libexec/codexbar/
      mkdir -p $out/bin
      ln -s $out/libexec/codexbar/CodexBarCLI $out/bin/codexbar
      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      test "$($out/bin/codexbar --version)" = "CodexBar ${version}"
      runHook postInstallCheck
    '';

    meta = {
      description = "Usage and spending of AI coding providers on the command line";
      homepage = "https://github.com/steipete/CodexBar";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" ];
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      mainProgram = "codexbar";
    };
  };
in
pkgs.stdenv.mkDerivation {
  pname = "codexbar-linux";
  inherit version;

  # The repository is mostly the macOS app. The Linux app needs its own
  # directory and the provider logos it compiles in.
  src = pkgs.fetchFromGitHub {
    owner = "steipete";
    repo = "CodexBar";
    tag = "v${version}";
    sparseCheckout = [
      "Integrations/Linux"
      "Sources/CodexBar/Resources"
    ];
    hash = "sha256-4bu+hdKAt6bObAP+iTGsz8qe+9L5eQ96iYwpogrXYaY=";
  };
  sourceRoot = "source/Integrations/Linux";

  nativeBuildInputs = [
    pkgs.qt6.qmake
    pkgs.qt6.wrapQtAppsHook
    pkgs.copyDesktopItems
  ];
  buildInputs = [
    pkgs.qt6.qtbase
    pkgs.qt6.qtdeclarative
    pkgs.qt6.qtsvg
    pkgs.qt6.qtwayland
  ];

  # qmake reads the version reported by --version from the environment.
  env.CODEXBAR_DESKTOP_VERSION = version;

  # Without --cli the app runs the executable saved in its preferences file,
  # which would keep a store path from an earlier generation. It applies the
  # flag only when it starts the backend, so the launcher entry and the
  # commands that talk to a running backend can carry it too.
  qtWrapperArgs = [
    "--add-flag"
    "--cli"
    "--add-flag"
    (lib.getExe cli)
  ];

  # Upstream's install.py writes the launcher entry and icon into the home
  # directory. These are the same two files.
  desktopItems = [
    (pkgs.makeDesktopItem {
      name = "com.steipete.CodexBar";
      desktopName = "CodexBar";
      comment = "AI usage, accounts and local spending";
      exec = "codexbar-linux --usage";
      icon = "codexbar";
      categories = [
        "Utility"
        "Development"
      ];
      startupWMClass = "com.steipete.CodexBar";
      actions = {
        Settings = {
          name = "Settings";
          exec = "codexbar-linux --settings";
        };
        Spending = {
          name = "Usage & Spend";
          exec = "codexbar-linux --spending";
        };
      };
    })
  ];
  postInstall = ''
    install -Dm644 icon.svg $out/share/icons/hicolor/scalable/apps/codexbar.svg
  '';

  passthru = { inherit cli; };

  meta = {
    description = "Usage and spending of AI coding providers in the desktop tray";
    homepage = "https://github.com/steipete/CodexBar";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "codexbar-linux";
  };
}
