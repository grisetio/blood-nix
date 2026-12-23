{
  blood,
  blood-skill,
  runCommand,
}:
runCommand "blood-skill-check" {} ''
  test "$(cat ${blood-skill}/.version)" = ${blood.version}
  for file in SKILL.md std.sig pkg.sig references/{errors,language,traps}.md examples/hello.blood; do
    test -s "${blood-skill}/$file"
  done
  grep -Fxq 'name: blood' ${blood-skill}/SKILL.md
  diff -r ${blood-skill} ${blood}/libexec/blood/share/skill

  for file in SKILL.md std.sig pkg.sig references/{errors,language,nix,traps}.md examples/hello.blood; do
    test -s "${blood.skill}/$file"
  done
  grep -Fxq '## Nix' ${blood.skill}/SKILL.md
  grep -Fq 'github:grisetio/blood-nix' ${blood.skill}/SKILL.md
  grep -Fq 'buildBloodPackage' ${blood.skill}/SKILL.md
  grep -Fq 'nix develop -c blood' ${blood.skill}/SKILL.md
  grep -Fxq '## Build a Blood package' ${blood.skill}/references/nix.md
  grep -Fxq '## How the wrapper behaves' ${blood.skill}/references/nix.md
  if grep -Eq 'install\.sh|releases/download|\.local/blood' ${blood.skill}/SKILL.md; then
    echo "the managed skill still describes the upstream installer" >&2
    exit 1
  fi
  touch "$out"
''
