# llm-agents.nix #12179: Orca verifies the upstream bytes of its packaged
# browser payloads before uploading them to a remote host. Preserve them
# across fixup, including manual autoPatchelf. This rebuilds Orca locally.
{ jq, upstreamOrca }:

upstreamOrca.overrideAttrs (old: {
  preFixup = (old.preFixup or "") + ''
    orcaResources="$out/lib/Orca/resources"
    orcaBrowserBackup=$(mktemp -d)
    ${jq}/bin/jq -r '
      [.targets[] | select(.packagedBrowser == true) | [.browserSha256, .browserName]]
      | unique[] | @tsv
    ' "$orcaResources/orcad-template/orcad-template.json" > "$orcaBrowserBackup/browsers"
    while IFS=$'\t' read -r checksum browser; do
      cp -p -- "$orcaResources/$browser" "$orcaBrowserBackup/$browser"
    done < "$orcaBrowserBackup/browsers"
  '';

  postFixup = (old.postFixup or "") + ''
    while IFS=$'\t' read -r checksum browser; do
      cp -p --remove-destination -- "$orcaBrowserBackup/$browser" "$orcaResources/$browser"
      (cd "$orcaResources" && printf '%s  %s\n' "$checksum" "$browser" | sha256sum --strict --check)
    done < "$orcaBrowserBackup/browsers"
    rm -r -- "$orcaBrowserBackup"
  '';
})
