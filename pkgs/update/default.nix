{
  nix,
  python3,
  writeShellApplication,
}:
writeShellApplication {
  name = "blood-nix-update";
  runtimeInputs = [nix python3];
  text = ''
    exec python3 -I -B ${./bump.py} "$@"
  '';
  meta.description = "Pin a Blood release in a blood-nix checkout";
}
