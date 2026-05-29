#!/usr/bin/env python3
"""Validate inventory/services.yaml — catch schema drift at PR time."""
from __future__ import annotations
import sys
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator

ROOT = Path(__file__).resolve().parents[1]

SCHEMA = {
    "type": "object",
    "required": ["name", "domain", "stack", "replicas", "resources", "data_stores",
                 "comm_pattern", "sla", "node_selector"],
    "properties": {
        "name":         {"type": "string", "pattern": r"^[a-z0-9-]{2,40}$"},
        "domain":       {"enum": ["identity", "customer", "product", "payment", "fraud", "reporting", "platform"]},
        "stack":        {"enum": ["go", "java-spring", "python-fastapi", "nodejs"]},
        "replicas":     {"type": "integer", "minimum": 1},
        "resources":    {"type": "object",
                         "required": ["cpu_request", "cpu_limit", "memory_request", "memory_limit"]},
        "data_stores":  {"type": "array",
                         "items": {"type": "object",
                                   "required": ["type", "name"],
                                   "properties": {
                                       "type": {"enum": ["aurora_pg", "dynamodb", "elasticache_redis",
                                                         "s3", "sqs", "eventbridge", "appconfig",
                                                         "opensearch", "redshift", "neptune"]},
                                       "name": {"type": "string"},
                                   }}},
        "comm_pattern": {"enum": ["sync_rest", "sync_grpc", "async_event", "async_batch"]},
        "sla":          {"enum": ["critical", "standard", "best_effort"]},
        "node_selector": {"enum": ["on-demand-critical", "on-demand-standard", "spot-batch", "gpu-ml"]},
        "secrets":      {"type": "array", "items": {"type": "string"}},
    },
    "additionalProperties": True,
}


def main() -> int:
    data = yaml.safe_load((ROOT / "inventory" / "services.yaml").read_text())
    services = data.get("services", [])
    validator = Draft202012Validator(SCHEMA)
    errors = 0
    for svc in services:
        for err in validator.iter_errors(svc):
            print(f"  {svc.get('name', '?')}: {err.message}")
            errors += 1

    names = [s["name"] for s in services]
    dups = {n for n in names if names.count(n) > 1}
    if dups:
        print(f"  duplicate service names: {dups}")
        errors += len(dups)

    print(f"\nvalidated {len(services)} services, {errors} errors")
    return 0 if errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
