#!/usr/bin/env python3
"""Contract for the lean production monitoring (phases A to C, December 2026).

The server runs no metrics stack: no Grafana, Prometheus, Alertmanager,
cAdvisor, Node Exporter or Blackbox Exporter, and no Ansible wiring, Makefile
tunnel or repository directory for them. The host watchdog role is wired into
the deploy playbook, its units and backup OnFailure= hooks exist, the services
carry Docker healthchecks, and its dead-man check is a Waitcher heartbeat.
External HTTP and TLS checks live in Waitcher (owned-sites-monitoring); the
verify role checks the public routes directly. No local monitoring overlay.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ANSIBLE = ROOT / "ansible"
WATCHDOG = ANSIBLE / "roles/watchdog"
failures: list[str] = []


def require(condition: bool, message: str) -> None:
    if not condition:
        failures.append(message)


def read(relative: str) -> str:
    return (ROOT / relative).read_text()


def compose(*files: str) -> dict:
    command = ["docker", "compose"]
    for filename in files:
        command.extend(("-f", filename))
    command.extend(("config", "--no-env-resolution", "--format", "json"))
    result = subprocess.run(command, cwd=ROOT, check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def condition(services: dict, service: str, dependency: str) -> str | None:
    return ((services[service].get("depends_on") or {}).get(dependency) or {}).get("condition")


RETIRED_SERVICES = ("grafana", "prometheus", "alertmanager", "cadvisor", "node-exporter", "blackbox-exporter",
                    "influxdb")


def no_metrics_stack(server: dict) -> None:
    for base in ("docker-compose.server.yml", "docker-compose.yml", "lightweight-docker-compose.yml"):
        services = server["services"] if base == "docker-compose.server.yml" else compose(base)["services"]
        for name in RETIRED_SERVICES:
            require(name not in services, f"{base} must not run {name}")
    require("prometheus-data" not in server.get("volumes", {}) and "alertmanager-data" not in server.get("volumes", {}),
            "docker-compose.server.yml must not declare the retired monitoring volumes")
    for relative in ("docker-compose.monitoring.yml", "grafana", "prometheus", "alertmanager", "blackbox",
                     "scripts/verify-monitoring-overlay.sh"):
        require(not (ROOT / relative).exists(), f"{relative} belongs to the retired monitoring stack")
    for relative in ("ansible/inventory/group_vars/production/main.yml",
                     "ansible/inventory/group_vars/production/vault.yml.example",
                     "ansible/roles/app/tasks/prepare.yml", "ansible/roles/app/tasks/converge.yml",
                     "ansible/roles/verify/tasks/main.yml", "ansible/roles/deployment_silence/tasks/present.yml",
                     "ansible/roles/deployment_silence/tasks/absent.yml", "Makefile", "run-docker-compose.sh",
                     ".github/workflows/test.yml"):
        text = read(relative)
        for marker in ("http://prometheus:", "http://alertmanager:", "blackbox-exporter:", "node-exporter:",
                       "ansible-tunnel-prometheus", "docker-compose.monitoring.yml", "/etc/grafana/"):
            require(marker not in text, f"{relative} still references {marker}")
    group_vars = read("ansible/inventory/group_vars/production/main.yml")
    copy_paths = re.search(r"^app_copy_paths:\n((?:  .*\n)+)", group_vars, re.M)
    require(copy_paths is not None and not any(f"  - {name}\n" in copy_paths.group(1)
                                               for name in ("grafana", "prometheus", "alertmanager", "blackbox")),
            "app_copy_paths must not copy monitoring assets to the server")
    prepare = read("ansible/roles/app/tasks/prepare.yml")
    require("Remove the retired monitoring assets" in prepare,
            "the app role must remove the deployed monitoring directories")
    require("for volume in prometheus-data alertmanager-data" in read("ansible/roles/app/tasks/converge.yml"),
            "the app role must remove the retired monitoring volumes")
    verify = read("ansible/roles/verify/tasks/main.yml")
    for url in ("https://awesome.byst.re/login", "https://aitesters.byst.re/login",
                "https://aitesters.byst.re/v3/api-docs"):
        require(f"    - {url}\n" in verify, f"the verify role must check the public route {url}")
    # Every Rust service behind the gateway has a direct health check on both sites.
    for service, port in (("warehouse-service", 4003), ("payment-service", 4004), ("notification-service", 4005),
                          ("delivery-service", 4006), ("llm-service", 4007)):
        for host in (service, "aitesters-" + service):
            url = f"http://{host}:{port}/actuator/health"
            require(f"    - {url}\n" in verify, f"the verify role must check the direct route {url}")


def phase_b_compose(server: dict) -> None:
    services = server["services"]
    for service in ("backend", "aitesters-backend", "gateway", "edge", "activemq", "frontend",
                    "aitesters-frontend", "warehouse-service", "aitesters-warehouse-service",
                    "payment-service", "aitesters-payment-service", "notification-service",
                    "aitesters-notification-service", "delivery-service", "aitesters-delivery-service",
                    "postgres", "aitesters-postgres", "docs"):
        test = (services[service].get("healthcheck") or {}).get("test") or []
        require(len(test) > 1 and not services[service]["healthcheck"].get("disable"),
                f"{service} must have a Docker healthcheck")
    require((services["consumer"].get("healthcheck") or {}).get("test")
            == ["CMD", "/jms-email-consumer-rs", "healthcheck"],
            "the consumer's distroless image must run its own healthcheck probe")
    require((services["ollama-mock"].get("healthcheck") or {}).get("test")
            == ["CMD", "/ollama-mock-rattle", "healthcheck"],
            "the Ollama mock's scratch image must run its own healthcheck probe")
    for service, dependency, expected in (("edge", "gateway", "service_healthy"),
                                          ("consumer", "activemq", "service_healthy"),
                                          ("gateway", "backend", "service_healthy"),
                                          ("warehouse-service", "backend", "service_healthy"),
                                          ("payment-service", "backend", "service_healthy"),
                                          ("notification-service", "backend", "service_healthy"),
                                          ("notification-service", "activemq", "service_healthy"),
                                          ("delivery-service", "backend", "service_healthy"),
                                          ("gateway", "aitesters-backend", "service_started"),
                                          ("backend", "activemq", "service_started")):
        require(condition(services, service, dependency) == expected,
                f"{service} must depend on {dependency} with {expected}")
    # Commerce events travel only through the backend's feed (ADR 12): the event consumers
    # and aitesters-backend (local email outbox) do not wait for the broker.
    for service in ("warehouse-service", "payment-service", "delivery-service",
                    "aitesters-warehouse-service", "aitesters-payment-service",
                    "aitesters-notification-service", "aitesters-delivery-service",
                    "aitesters-backend"):
        require(condition(services, service, "activemq") is None,
                f"{service} must not depend on activemq")



def phase_b_watchdog(server: dict) -> None:
    playbook = read("ansible/playbooks/deploy.yml")
    markers = ["        name: swap", "        name: watchdog", "        name: postgres_backup",
               "deployment_silence_state: present", "            tasks_from: converge", "        name: verify",
               "deployment_silence_state: absent"]
    positions = [playbook.find(marker) for marker in markers]
    require(all(position >= 0 for position in positions) and positions == sorted(positions),
            "deploy.yml must install the watchdog before postgres_backup and the deployment silence")

    for relative in ("files/awesome-watchdog.py", "tasks/main.yml", "defaults/main.yml",
                     "templates/config.json.j2", "templates/awesome-watchdog.service.j2",
                     "templates/awesome-watchdog.timer.j2", "templates/awesome-watchdog-notify@.service.j2"):
        require((WATCHDOG / relative).exists(), f"watchdog role file {relative} is missing")
    if failures:
        return
    defaults = (WATCHDOG / "defaults/main.yml").read_text()
    tasks = (WATCHDOG / "tasks/main.yml").read_text()
    timer = (WATCHDOG / "templates/awesome-watchdog.timer.j2").read_text()
    service = (WATCHDOG / "templates/awesome-watchdog.service.j2").read_text()
    notify = (WATCHDOG / "templates/awesome-watchdog-notify@.service.j2").read_text()
    config = (WATCHDOG / "templates/config.json.j2").read_text()

    require("watchdog_schedule: minutely" in defaults and "OnCalendar={{ watchdog_schedule }}" in timer,
            "the watchdog timer must run every minute")
    require("{{ watchdog_script_path }} run" in service and "Type=oneshot" in service,
            "awesome-watchdog.service must run one watchdog pass")
    require("Requires=docker.service" not in service,
            "the watchdog must still run (and report) when Docker is down")
    require("notify-unit-failure %i" in notify, "the notify@ unit must report the failed unit")
    for loop_item in ("awesome-watchdog.service", "awesome-watchdog.timer", "awesome-watchdog-notify@.service"):
        require(f"    - {loop_item}\n" in tasks, f"the watchdog role must install {loop_item}")
    require("name: awesome-watchdog.timer" in tasks and "enabled: true" in tasks and "state: started" in tasks,
            "the watchdog role must enable and start the timer")
    require("alertmanager_telegram_bot_token" in defaults and "alertmanager_telegram_chat_id" in defaults,
            "the watchdog must reuse the Alertmanager Telegram Vault variables")
    require('watchdog_waitcher_heartbeat_token: ""' in defaults
            and "watchdog_waitcher_heartbeat_url: https://waitcher.dev/api/v1/heartbeat/events" in defaults,
            "the Waitcher heartbeat must be optional, disabled by default and aimed at waitcher.dev")
    require('"heartbeat_token": watchdog_waitcher_heartbeat_token' in config,
            "the watchdog config must carry the Waitcher heartbeat token")
    require("watchdog_waitcher_heartbeat_token:" in read("ansible/inventory/group_vars/production/vault.yml.example"),
            "vault.yml.example must document watchdog_waitcher_heartbeat_token")
    monitors = (ROOT.parent / "owned-sites-monitoring/awesome-localstack/waitcher.json")
    if monitors.exists():  # sibling checkout on the owner's machine; absent in CI
        keys = {monitor["key"] for monitor in json.loads(monitors.read_text())["monitors"]}
        require({"home", "health", "tls", "watchdog"} <= keys,
                "owned-sites-monitoring must declare the home, health, tls and watchdog monitors")
    require("difference(watchdog_oneshot_services)" in defaults and "app_compose_src" in defaults,
            "the watched container set must come from docker-compose.server.yml minus the one-shots")
    require("watchdog_internal_http_checks: []" in defaults,
            "every service has a Docker healthcheck, so the watchdog needs no HTTP probe")
    require("watchdog_memory_available_min_mib: 300" in defaults,
            "the watchdog must alert below 300 MiB of available memory")
    require('postgres_backup_root ~ "/restore-check.ok"' in config,
            "the watchdog must read the restore-check stamp the restore script writes")

    backup = ANSIBLE / "roles/postgres_backup/templates"
    for unit in ("awesome-postgres-backup.service.j2", "awesome-postgres-restore-check.service.j2"):
        require("OnFailure=awesome-watchdog-notify@%n.service" in (backup / unit).read_text(),
                f"{unit} must notify Telegram on failure")
    require('touch "${BACKUP_ROOT}/restore-check.ok"' in (backup / "postgres-restore-check.sh.j2").read_text(),
            "a successful restore check must record its stamp")

    verify = read("ansible/roles/verify/tasks/main.yml")
    require("awesome-watchdog.timer" in verify and "failed_when: verify_watchdog_timer.stdout != 'active'" in verify,
            "the verify role must check that the watchdog timer is active")
    require("      - --dry-run\n" in verify, "the verify role must dry-run the watchdog")
    present = read("ansible/roles/deployment_silence/tasks/present.yml")
    absent = read("ansible/roles/deployment_silence/tasks/absent.yml")
    require("      - maintenance\n      - start\n" in present and "deployment_silence_duration_minutes" in present,
            "the deployment silence must pause the watchdog container checks for its bounded duration")
    require("      - maintenance\n      - stop\n" in absent,
            "a successful deployment must resume the watchdog container checks")

    watched = sorted(set(server["services"]) - {"postgres-roles", "aitesters-postgres-roles"})
    require(len(watched) >= 18 and "edge" in watched, "unexpected server service set for the watchdog")


def main() -> int:
    server = compose("docker-compose.server.yml")
    no_metrics_stack(server)
    phase_b_compose(server)
    phase_b_watchdog(server)
    if failures:
        for failure in failures:
            print(f"ERROR: {failure}", file=sys.stderr)
        return 1
    print("Lean production monitoring contract verified (no metrics stack, watchdog with Waitcher heartbeat)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
