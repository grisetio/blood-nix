{
  blood-skill,
  python3,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation {
  pname = "blood-skill-install-section";
  inherit (blood-skill) version;
  nativeBuildInputs = [python3];
  buildCommand = ''
    python3 -I -B ${./install_section.py} ${blood-skill}/SKILL.md "$out"
  '';
}
