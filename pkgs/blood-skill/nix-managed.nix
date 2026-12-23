{
  blood,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  pname = "blood-skill-nix-managed";
  inherit (blood.skill) version;
  buildCommand = ''
    cp -r --no-preserve=mode ${blood.skill} "$out"
    substituteInPlace "$out/SKILL.md" \
      --replace-fail "$(<${blood.installSection})" "$(<${./nix-install.md})"
  '';
}
