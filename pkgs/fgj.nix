# fgj: a Forgejo CLI that follows gh's commands and flags. Not in nixpkgs.
{
  lib,
  buildGoModule,
  fetchFromGitea,
  gitMinimal,
  installShellFiles,
}:

buildGoModule (finalAttrs: {
  pname = "fgj";
  version = "0.7.0";

  src = fetchFromGitea {
    domain = "codeberg.org";
    owner = "romaintb";
    repo = "fgj";
    tag = "v${finalAttrs.version}";
    hash = "sha256-5K26vwGLSaUBjwbnwvdVjkeTxkbC+1iBZPwgOr9exI4=";
  };
  vendorHash = "sha256-tYO9F8TrixelU51finZ3WImPBUfG0AqI6MkkVr15TF4=";

  ldflags = [
    "-s"
    "-w"
    "-X codeberg.org/romaintb/fgj/cmd.version=${finalAttrs.version}"
  ];

  nativeBuildInputs = [ installShellFiles ];
  postInstall = ''
    for shell in bash fish; do
      HOME=$TMPDIR $out/bin/fgj completion $shell > fgj.$shell
      installShellCompletion --cmd fgj --$shell fgj.$shell
    done
  '';

  # Its tests create repositories.
  nativeCheckInputs = [ gitMinimal ];

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    HOME=$TMPDIR $out/bin/fgj --version | grep -F "${finalAttrs.version}"
    runHook postInstallCheck
  '';

  meta = {
    description = "Forgejo command-line client modelled on gh";
    homepage = "https://codeberg.org/romaintb/fgj";
    license = lib.licenses.mit;
    mainProgram = "fgj";
  };
})
