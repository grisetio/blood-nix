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
  test "$(head -n 1 ${blood.installSection})" = '## Install'
  diff -r ${blood-skill} ${blood}/libexec/blood/share/skill
  touch "$out"
''
