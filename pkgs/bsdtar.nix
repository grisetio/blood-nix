{
  libarchive,
  runCommand,
}:
runCommand "blood-bsdtar" {} ''
  mkdir -p "$out/bin"
  ln -s ${libarchive}/bin/bsdtar "$out/bin/tar"
''
