{
  gh,
  git,
  nix,
  python3,
  writeShellApplication,
}:
writeShellApplication {
  name = "blood-nix-update";
  runtimeInputs = [gh git nix python3];
  text = ''
    exec python3 -I -B ${./bump.py} "$@"
  '';
  meta.description = "Verify and pin a Blood release in a blood-nix checkout";
}
