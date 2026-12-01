#!/usr/bin/env python3
"""Verify the production deployment silence contract: the host watchdog's
container checks pause for a bounded time around convergence and verification."""

from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PLAYBOOK = ROOT / "ansible/playbooks/deploy.yml"
DEFAULTS = ROOT / "ansible/roles/deployment_silence/defaults/main.yml"
PRESENT = ROOT / "ansible/roles/deployment_silence/tasks/present.yml"
ABSENT = ROOT / "ansible/roles/deployment_silence/tasks/absent.yml"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"Deployment silence contract failed: {message}")


def ordered_positions(text: str, markers: list[str]) -> list[int]:
    positions = [text.find(marker) for marker in markers]
    require(all(position >= 0 for position in positions), "deploy role sequence is incomplete")
    return positions


def main() -> None:
    playbook = PLAYBOOK.read_text()
    defaults = DEFAULTS.read_text()
    present = PRESENT.read_text()
    absent = ABSENT.read_text()

    positions = ordered_positions(
        playbook,
        [
            "deployment_silence_state: present",
            "            tasks_from: converge",
            "        name: verify",
            "deployment_silence_state: absent",
            "        name: cleanup",
        ],
    )
    require(positions == sorted(positions), "silence must wrap app convergence and verification")
    require(
        "deployment_silence_duration_minutes: 15" in defaults,
        "the automatic safety expiry must remain 15 minutes",
    )
    require(
        "      - maintenance\n      - start\n      - --minutes\n" in present
        and "deployment_silence_duration_minutes" in present,
        "the deployment must pause the watchdog container checks for the bounded duration",
    )
    require("      - maintenance\n      - stop\n" in absent,
            "successful verification must resume the watchdog container checks")
    for retired in ("alertmanager", "/api/v2/silence"):
        require(retired not in present + absent, f"the retired Alertmanager silence is back ({retired})")

    print("Deployment silence contract verified")


if __name__ == "__main__":
    main()
