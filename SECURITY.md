# Security

Report vulnerabilities in this packaging privately through [GitHub Security Advisories](https://github.com/grisetio/blood-nix/security/advisories/new). Do not open a public issue.

Report vulnerabilities in the Blood compiler, standard library or packages to [anomalyco/blood](https://github.com/anomalyco/blood).

Only the latest commit on `main` gets fixes.

Each Blood release is pinned in `pkgs/releases.json` by commit and SHA-256 hash. Before the updater writes an entry, `gh release verify` checks GitHub's signed attestation for the release. The commit and archive hashes come from that attestation. This detects a tag or download that changed after publication, but not a release that was compromised before it.
