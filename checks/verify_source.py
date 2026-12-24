from __future__ import annotations

import argparse
import filecmp
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Any, NamedTuple

ENTRY = "blood.drive.main"
ROUTE = "query-v2"
LOG_TAIL = 8000


class VerificationError(Exception):
    pass


class Compiler(NamedTuple):
    name: str
    path: Path
    version: str


class Stage(NamedTuple):
    compiler: Compiler
    built_by: str
    wall_seconds: float
    peak_rss_bytes: int | None
    phase_seconds: dict[str, float]


def sha256(path: Path) -> str:
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def isolated_environment(directory: Path) -> dict[str, str]:
    home, temporary = directory / "home", directory / "tmp"
    home.mkdir(parents=True)
    temporary.mkdir()
    return {**os.environ, "HOME": str(home), "TMPDIR": str(temporary)}


def run(compiler: Compiler, arguments: list[str], scratch: Path, workspace: Path) -> subprocess.CompletedProcess[bytes]:
    result = subprocess.run(
        [compiler.path, *arguments],
        cwd=workspace,
        env=isolated_environment(scratch),
        stdin=subprocess.DEVNULL,
        capture_output=True,
    )
    if result.returncode != 0:
        log = (result.stdout + b"\n" + result.stderr).decode("utf-8", "replace").strip()
        raise VerificationError(f"{compiler.name} exited with status {result.returncode}: {' '.join(arguments)}\n{log[-LOG_TAIL:]}")
    return result


def require_version(compiler: Compiler, workspace: Path) -> None:
    with tempfile.TemporaryDirectory() as scratch:
        reported = run(compiler, ["--version"], Path(scratch), workspace).stdout.decode("utf-8", "replace").strip()
    if not f"{reported} ".startswith(f"blood {compiler.version} "):
        raise VerificationError(f"{compiler.name} reports {reported!r} instead of Blood {compiler.version}")


def parse_receipt(name: str, stdout: bytes) -> dict[str, Any]:
    try:
        receipt = json.loads(stdout)
    except ValueError as error:
        raise VerificationError(f"the build of {name} printed no JSON receipt: {error}") from error
    if not isinstance(receipt, dict) or receipt.get("ok") is not True or receipt.get("route") != ROUTE:
        raise VerificationError(f"the receipt for {name} is not a successful {ROUTE} build: {json.dumps(receipt)[:LOG_TAIL]}")
    return receipt


def parse_profile(stderr: bytes) -> dict[str, Any]:
    for line in stderr.splitlines():
        try:
            profile = json.loads(line)
        except ValueError:
            continue
        if isinstance(profile, dict) and profile.get("profile") == 1:
            return profile
    return {}


def peak_rss_bytes(receipt: dict[str, Any], profile: dict[str, Any]) -> int | None:
    peak = profile.get("peak_rss_bytes", receipt.get("peak_rss_bytes"))
    return peak if isinstance(peak, int) and peak > 0 else None


def phase_seconds(profile: dict[str, Any]) -> dict[str, float]:
    phases = profile.get("stages")
    return {
        phase["stage"]: round(phase["total_ns"] / 1e9, 1)
        for phase in (phases if isinstance(phases, list) else [])
        if isinstance(phase, dict) and isinstance(phase.get("stage"), str) and isinstance(phase.get("total_ns"), int)
    }


def build(name: str, builder: Compiler, version: str, workspace: Path, work: Path) -> Stage:
    print(f"{name}: building with {builder.name}", flush=True)
    directory = work / name
    scratch = directory / "scratch"
    output = directory / "blood"
    arguments = ["--db", str(scratch / "db"), "--json", "--self-profile-json", "build", ENTRY, "-o", str(output)]
    started = time.monotonic()
    result = run(builder, arguments, scratch, workspace)
    wall_seconds = round(time.monotonic() - started, 1)
    receipt = parse_receipt(name, result.stdout)
    if not output.is_file() or not os.access(output, os.X_OK):
        raise VerificationError(f"{builder.name} reported success but wrote no executable for {name}")
    shutil.rmtree(scratch)
    compiler = Compiler(name, output, version)
    require_version(compiler, workspace)
    profile = parse_profile(result.stderr)
    print(f"{name}: built in {wall_seconds} s, SHA-256 {sha256(output)}", flush=True)
    return Stage(
        compiler=compiler,
        built_by=builder.name,
        wall_seconds=wall_seconds,
        peak_rss_bytes=peak_rss_bytes(receipt, profile),
        phase_seconds=phase_seconds(profile),
    )


def identical(left: Stage, right: Stage) -> bool:
    return filecmp.cmp(left.compiler.path, right.compiler.path, shallow=False)


def describe_input(compiler: Compiler, released: Path) -> dict[str, str]:
    return {"version": compiler.version, "releasedSha256": sha256(released), "runSha256": sha256(compiler.path)}


def describe_stage(stage: Stage) -> dict[str, Any]:
    return {
        "builtBy": stage.built_by,
        "sha256": sha256(stage.compiler.path),
        "bytes": stage.compiler.path.stat().st_size,
        "wallSeconds": stage.wall_seconds,
        "peakRssBytes": stage.peak_rss_bytes,
        "phaseSeconds": stage.phase_seconds,
    }


def c_compiler_version() -> str:
    result = subprocess.run([os.environ["BLOOD_CC"], "--version"], stdout=subprocess.PIPE, text=True, check=True)
    return result.stdout.splitlines()[0]


def verify(options: argparse.Namespace) -> dict[str, Any]:
    c_compiler = c_compiler_version()
    seed = Compiler("seed", options.seed, options.seed_version)
    official = Compiler("official", options.official, options.version)
    for compiler in (seed, official):
        require_version(compiler, options.workspace)

    def rebuild(name: str, builder: Compiler) -> Stage:
        return build(name, builder, options.version, options.workspace, options.work)

    stage1 = rebuild("stage1", seed)
    stage2 = rebuild("stage2", stage1.compiler)
    stage3 = rebuild("stage3", stage2.compiler)
    official_rebuild = rebuild("official-rebuild", official)
    stages = (stage1, stage2, stage3, official_rebuild)
    return {
        "version": options.version,
        "commit": options.commit,
        "system": options.system,
        "cCompiler": c_compiler,
        "stage2MatchesStage3": identical(stage2, stage3),
        "stage2MatchesOfficialRebuild": identical(stage2, official_rebuild),
        "seed": describe_input(seed, options.released_seed),
        "official": describe_input(official, options.released_official),
        "stages": {stage.compiler.name: describe_stage(stage) for stage in stages},
    }


def failures(report: dict[str, Any]) -> list[str]:
    found: list[str] = []
    if not report["stage2MatchesStage3"]:
        found.append("stage2 and stage3 differ, so this source is not a fixpoint of its own compiler")
    if not report["stage2MatchesOfficialRebuild"]:
        found.append("stage2 and official-rebuild differ, so the official binary does not compile this source as its own source does")
    return found


def render_summary(report: dict[str, Any]) -> str:
    def verdict(matches: bool) -> str:
        return "byte-identical" if matches else "**DIFFERENT**"

    lines = [
        f"# Blood {report['version']} rebuilt from source",
        "",
        f"- `stage2` and `stage3`: {verdict(report['stage2MatchesStage3'])}",
        f"- `stage2` and `official-rebuild`: {verdict(report['stage2MatchesOfficialRebuild'])}",
        f"- Source commit: `{report['commit']}`",
        f"- System: `{report['system']}`",
        f"- C compiler: {report['cCompiler']}",
        "",
        "| Compiler | Built by | SHA-256 | Wall time | Peak RSS |",
        "|---|---|---|---|---|",
    ]
    for name in ("seed", "official"):
        described = report[name]
        lines.append(f"| `{name}` {described['version']}, as released | upstream | `{described['releasedSha256']}` | | |")
        lines.append(f"| `{name}` {described['version']}, as run here | upstream | `{described['runSha256']}` | | |")
    for name, stage in report["stages"].items():
        rss = f"{stage['peakRssBytes'] / 2**30:.2f} GiB" if stage["peakRssBytes"] else ""
        lines.append(f"| `{name}` | `{stage['builtBy']}` | `{stage['sha256']}` | {stage['wallSeconds']:.0f} s | {rss} |")
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Rebuild a Blood release from source and prove that the result reproduces itself.")
    for name in ("version", "commit", "system", "seed-version"):
        parser.add_argument(f"--{name}", required=True)
    for name in ("seed", "released-seed", "official", "released-official", "workspace", "work", "out"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    options = parser.parse_args(argv)
    try:
        report = verify(options)
    except VerificationError as error:
        print(f"verify-source: {error}", file=sys.stderr)
        return 1
    summary = render_summary(report)
    print(summary, flush=True)
    found = failures(report)
    if found:
        print("\n".join(f"verify-source: {failure}" for failure in found), file=sys.stderr)
        return 1
    options.out.mkdir()
    (options.out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    (options.out / "summary.md").write_text(summary, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
