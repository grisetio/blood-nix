# Security

Report vulnerabilities in this packaging privately through [GitHub Security Advisories](https://github.com/grisetio/blood-nix/security/advisories/new). Do not open a public issue.

Report vulnerabilities in the Blood compiler, standard library or packages to [anomalyco/blood](https://github.com/anomalyco/blood).

Only the latest commit on `main` gets fixes.

Each Blood release is pinned by SHA-256 hash in `pkgs/pin.json`. The hashes come from the release's own `SHA256SUMS.txt`, so they detect a changed download but not a compromised upstream release.
