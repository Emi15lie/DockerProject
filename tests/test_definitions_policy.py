"""The CI definition gate must reject a deliberately violated requirement."""
from __future__ import annotations

import copy
import importlib.util
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location("check_definitions", ROOT / "scripts" / "check_definitions.py")
policy = importlib.util.module_from_spec(_spec)
assert _spec.loader is not None
_spec.loader.exec_module(policy)

HARDENED = {
    "cap_drop": ["ALL"],
    "security_opt": ["no-new-privileges:true"],
    "read_only": True,
    "mem_limit": "64m",
    "cpus": 0.25,
    "pids_limit": 50,
    "healthcheck": {"test": ["CMD", "true"]},
}
SAFE = {
    "services": {
        "proxy": {**HARDENED, "user": "101:101", "networks": {"edge": {}},
                  "ports": [{"target": 8080, "published": "8080", "host_ip": "127.0.0.1"}]},
        "delivery-api": {**HARDENED, "user": "10001:10001", "networks": {"edge": {}, "data": {}},
                         "environment": {"POSTGRES_PASSWORD_FILE": "/run/secrets/postgres_password.txt"}},
        "postgres": {**HARDENED, "user": "70:70", "networks": {"data": {}},
                     "volumes": [{"type": "volume", "source": "pgdata", "target": "/var/lib/postgresql/data"}]},
    },
    "networks": {"edge": {}, "data": {"internal": True}},
}


def violations(mutate) -> list[str]:
    model = copy.deepcopy(SAFE)
    mutate(model)
    return policy.check_compose(model)


def test_safe_model_passes():
    assert policy.check_compose(copy.deepcopy(SAFE)) == []


def test_public_database_is_rejected():
    errors = violations(lambda m: m["services"]["postgres"].update(
        ports=[{"target": 5432, "published": "5432", "host_ip": "0.0.0.0"}]))
    assert any("must not publish host ports" in e for e in errors)


def test_wildcard_proxy_binding_is_rejected():
    errors = violations(lambda m: m["services"]["proxy"]["ports"][0].pop("host_ip"))
    assert any("127.0.0.1" in e for e in errors)


def test_docker_socket_and_privileged_are_rejected():
    def unsafe(m):
        api = m["services"]["delivery-api"]
        api["privileged"] = True
        api["volumes"] = [{"type": "bind", "source": "/var/run/docker.sock", "target": "/var/run/docker.sock"}]
    errors = violations(unsafe)
    assert any("privileged" in e for e in errors)
    assert any("docker.sock" in e for e in errors)


def test_root_user_missing_hardening_and_password_env_are_rejected():
    def unsafe(m):
        api = m["services"]["delivery-api"]
        api["user"] = "0"
        api.pop("cap_drop")
        api["read_only"] = False
        api["environment"]["POSTGRES_PASSWORD"] = "x"
    errors = violations(unsafe)
    for fragment in ("non-root", "cap_drop", "read_only", "POSTGRES_PASSWORD"):
        assert any(fragment in e for e in errors), fragment


def test_database_on_non_internal_or_proxy_network_is_rejected():
    def unsafe(m):
        m["networks"]["data"]["internal"] = False
        m["services"]["proxy"]["networks"]["data"] = {}
    errors = violations(unsafe)
    assert any("must be internal" in e for e in errors)
    assert any("proxy must not share" in e for e in errors)


def test_repository_dockerfile_passes_and_unsafe_dockerfile_fails():
    assert policy.check_dockerfile((ROOT / "Dockerfile").read_text(encoding="utf-8")) == []
    unsafe = "FROM python:3.12-slim\nUSER root\nCMD gunicorn wsgi:application\n"
    errors = policy.check_dockerfile(unsafe)
    assert any("pinned by digest" in e for e in errors)
    assert any("non-root USER" in e for e in errors)
    assert any("exec form" in e for e in errors)
