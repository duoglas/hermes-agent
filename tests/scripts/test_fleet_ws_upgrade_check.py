from __future__ import annotations

import subprocess
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "fleet-ws-upgrade-check.sh"


def _git(repo: Path, *args: str) -> str:
    completed = subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        text=True,
        capture_output=True,
    )
    return completed.stdout.strip()


def _init_fixture(tmp_path: Path) -> Path:
    upstream = tmp_path / "upstream.git"
    fork = tmp_path / "fork.git"
    seed = tmp_path / "seed"
    checkout = tmp_path / "checkout"

    subprocess.run(["git", "init", "--bare", str(upstream)], check=True, capture_output=True)
    subprocess.run(["git", "init", "--bare", str(fork)], check=True, capture_output=True)
    subprocess.run(["git", "init", "-b", "main", str(seed)], check=True, capture_output=True)
    _git(seed, "config", "user.name", "Test User")
    _git(seed, "config", "user.email", "test@example.com")
    (seed / "README.md").write_text("upstream\n", encoding="utf-8")
    _git(seed, "add", "README.md")
    _git(seed, "commit", "-m", "initial")
    _git(seed, "remote", "add", "origin", str(upstream))
    _git(seed, "push", "origin", "main")

    subprocess.run(
        ["git", "clone", "--branch", "main", str(upstream), str(checkout)],
        check=True,
        capture_output=True,
    )
    _git(checkout, "config", "user.name", "Test User")
    _git(checkout, "config", "user.email", "test@example.com")
    _git(checkout, "remote", "add", "fork", str(fork))
    _git(checkout, "switch", "-c", "fleet/responses-websocket")
    (checkout / "fleet.txt").write_text("websocket\n", encoding="utf-8")
    _git(checkout, "add", "fleet.txt")
    _git(checkout, "commit", "-m", "fleet websocket")
    return checkout


def test_status_is_read_only_and_reports_branch(tmp_path: Path):
    checkout = _init_fixture(tmp_path)
    before_head = _git(checkout, "rev-parse", "HEAD")
    before_status = _git(checkout, "status", "--porcelain=v1")

    completed = subprocess.run(
        [str(SCRIPT), "--repo", str(checkout), "--status"],
        check=True,
        text=True,
        capture_output=True,
    )

    assert "mode: status (read-only)" in completed.stdout
    assert "branch: fleet/responses-websocket" in completed.stdout
    assert _git(checkout, "rev-parse", "HEAD") == before_head
    assert _git(checkout, "status", "--porcelain=v1") == before_status


def test_dry_run_rebases_only_in_temporary_clone(tmp_path: Path):
    checkout = _init_fixture(tmp_path)
    before_head = _git(checkout, "rev-parse", "HEAD")
    before_status = _git(checkout, "status", "--porcelain=v1")

    completed = subprocess.run(
        [str(SCRIPT), "--repo", str(checkout), "--dry-run"],
        check=True,
        text=True,
        capture_output=True,
    )

    assert "mode: isolated dry-run" in completed.stdout
    assert "dry-run rebase: PASS" in completed.stdout
    assert _git(checkout, "rev-parse", "HEAD") == before_head
    assert _git(checkout, "status", "--porcelain=v1") == before_status
