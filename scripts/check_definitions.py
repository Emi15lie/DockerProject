#!/usr/bin/env python3
"""Static safety policy for the delivery definitions (CI gate, stdlib only).

usage:
  docker compose --env-file .env.example config --format json > /tmp/c.json
  python scripts/check_definitions.py --compose /tmp/c.json --dockerfile Dockerfile

Exits 1 and lists every violation. The same functions are unit-tested against a
deliberately unsafe model (tests/test_definitions_policy.py), so CI proves the
gate rejects a violated requirement instead of only ever passing.

This is our own check; it does not replace the instructor's trusted validator.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

PUBLISHED_SERVICE = "proxy"
PRIVATE_SERVICES = ("delivery-api", "postgres")
DANGEROUS_SOURCES = re.compile(r"(^/$|docker\.sock$|^/proc|^/sys|^/dev|^/etc$|^/root)")


def _caps(service: dict[str, Any]) -> list[str]:
    return [str(c).upper() for c in service.get("cap_drop") or []]


def check_compose(model: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    services: dict[str, Any] = model.get("services") or {}
    for name in (PUBLISHED_SERVICE, *PRIVATE_SERVICES):
        if name not in services:
            errors.append(f"missing service {name}")

    for name, svc in services.items():
        where = f"services.{name}"
        if svc.get("privileged"):
            errors.append(f"{where}: privileged is forbidden")
        for key in ("network_mode", "pid", "ipc", "userns_mode"):
            if str(svc.get(key, "")) == "host":
                errors.append(f"{where}: {key}: host is forbidden")
        if svc.get("devices"):
            errors.append(f"{where}: device mappings are forbidden")
        for cap in svc.get("cap_add") or []:
            errors.append(f"{where}: cap_add {cap} is not justified in this project")
        for vol in svc.get("volumes") or []:
            source = str(vol.get("source", "")) if isinstance(vol, dict) else str(vol).split(":")[0]
            if DANGEROUS_SOURCES.search(source):
                errors.append(f"{where}: dangerous host mount {source}")
        if "build" in svc:
            errors.append(f"{where}: build is forbidden; deploy a registry digest")
        for key, value in (svc.get("environment") or {}).items():
            if "PASSWORD" in key.upper() and not key.upper().endswith("_FILE"):
                errors.append(f"{where}: {key} puts a password in the environment; use a *_FILE secret")
            elif value and re.search(r"(gh[pousr]_|github_pat_)[A-Za-z0-9_]{20,}", str(value)):
                errors.append(f"{where}: {key} looks like a token")

        # Least privilege (TD05).
        if "ALL" not in _caps(svc):
            errors.append(f"{where}: cap_drop must include ALL")
        if not any("no-new-privileges" in str(o) for o in svc.get("security_opt") or []):
            errors.append(f"{where}: security_opt no-new-privileges:true required")
        if svc.get("read_only") is not True:
            errors.append(f"{where}: read_only: true required")
        user = str(svc.get("user", ""))
        if not user or user.split(":")[0] in ("0", "root"):
            errors.append(f"{where}: explicit non-root user required")
        if not svc.get("mem_limit") and not (svc.get("deploy", {}).get("resources", {}).get("limits", {}).get("memory")):
            errors.append(f"{where}: memory limit required")
        if not svc.get("cpus") and not (svc.get("deploy", {}).get("resources", {}).get("limits", {}).get("cpus")):
            errors.append(f"{where}: CPU limit required")
        if not svc.get("pids_limit"):
            errors.append(f"{where}: pids_limit required")
        if not svc.get("healthcheck") or svc["healthcheck"].get("disable"):
            errors.append(f"{where}: health check required")

        # Exposure.
        ports = svc.get("ports") or []
        if name in PRIVATE_SERVICES and ports:
            errors.append(f"{where}: must not publish host ports")
        for port in ports:
            host_ip = port.get("host_ip") if isinstance(port, dict) else None
            if host_ip != "127.0.0.1":
                errors.append(f"{where}: port {port} must bind host_ip 127.0.0.1")

    if PUBLISHED_SERVICE in services and not services[PUBLISHED_SERVICE].get("ports"):
        errors.append("services.proxy: must publish exactly the loopback HTTP port")

    # Network isolation: database reachable only on an internal network.
    networks: dict[str, Any] = model.get("networks") or {}
    pg_nets = list((services.get("postgres", {}).get("networks") or {}).keys())
    proxy_nets = set((services.get(PUBLISHED_SERVICE, {}).get("networks") or {}).keys())
    for net in pg_nets:
        if not networks.get(net, {}).get("internal"):
            errors.append(f"networks.{net}: PostgreSQL network must be internal")
        if net in proxy_nets:
            errors.append(f"networks.{net}: proxy must not share a network with PostgreSQL")
    return errors


def check_dockerfile(text: str) -> list[str]:
    errors: list[str] = []
    lines = [ln.strip() for ln in text.splitlines() if ln.strip() and not ln.strip().startswith("#")]
    args = dict(re.findall(r"^ARG\s+(\w+)=(\S+)", text, flags=re.M))
    froms = [ln for ln in lines if ln.upper().startswith("FROM ")]
    if not froms:
        return ["Dockerfile: no FROM"]
    for ln in froms:
        ref = ln.split()[1]
        resolved = re.sub(r"\$\{(\w+)\}", lambda m: args.get(m.group(1), m.group(0)), ref)
        if "@sha256:" not in resolved:
            errors.append(f"Dockerfile: base not pinned by digest: {ln}")
    last_stage = text[text.upper().rfind("\nFROM "):]
    users = re.findall(r"^USER\s+(\S+)", last_stage, flags=re.M)
    if not users or users[-1].split(":")[0] in ("0", "root"):
        errors.append("Dockerfile: final stage must end with a non-root USER")
    if not re.search(r"^HEALTHCHECK\s", last_stage, flags=re.M):
        errors.append("Dockerfile: final stage needs a HEALTHCHECK")
    if re.search(r"^ADD\s+https?://", text, flags=re.M):
        errors.append("Dockerfile: remote ADD is forbidden")
    cmd = re.findall(r"^CMD\s+(.*)$", last_stage, flags=re.M)
    if not cmd or not cmd[-1].lstrip().startswith("["):
        errors.append("Dockerfile: CMD must be exec form (PID 1 receives SIGTERM)")
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--compose", required=True, help="output of `docker compose config --format json`")
    parser.add_argument("--dockerfile", required=True)
    args = parser.parse_args(argv)
    errors = check_compose(json.loads(Path(args.compose).read_text(encoding="utf-8")))
    errors += check_dockerfile(Path(args.dockerfile).read_text(encoding="utf-8"))
    for error in errors:
        print(f"POLICY VIOLATION: {error}")
    if errors:
        print(f"FAIL: {len(errors)} policy violation(s)")
        return 1
    print("PASS: definition policy")
    return 0


if __name__ == "__main__":
    sys.exit(main())
