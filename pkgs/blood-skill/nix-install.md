## Install

Nix manages this Blood install. To change the version, update the flake input that provides Blood, then rebuild. By default the wrapper refuses `blood update`, `blood toolchain install` and `blood toolchain default`, because they would install a second compiler under `~/.blood`.

`BLOOD_TOOLCHAIN` defaults to `local`, so the installed compiler ignores a project's `toolchain:` pin unless you set `BLOOD_TOOLCHAIN` yourself. The wrapper adds Git and LLD (`ld.lld`, `wasm-ld`) to the end of `PATH`, and Clang on Linux. On macOS, native builds use the Clang on your `PATH`.

`blood guide` prints a canonical package, the workflow and the core laws on one screen.
