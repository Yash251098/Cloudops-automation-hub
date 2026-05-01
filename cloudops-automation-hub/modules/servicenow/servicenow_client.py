#!/usr/bin/env python3
"""
CloudOps Automation Hub
Module  : servicenow
Script  : servicenow_client.py
Purpose : Automate ServiceNow Incident creation, CMDB sync,
          Change Request management, and alert-to-ticket workflows
"""

import os
import json
import logging
import requests
from datetime import datetime, timezone
from typing import Optional, Any
from dataclasses import dataclass, field, asdict

logging.basicConfig(
    level=logging.INFO,
    format="[%(asctime)s] [%(levelname)s] %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S"
)
log = logging.getLogger(__name__)


# ─── Config ──────────────────────────────────────────────────
@dataclass
class SNowConfig:
    instance: str = field(default_factory=lambda: os.environ["SNOW_INSTANCE"])
    username: str = field(default_factory=lambda: os.environ["SNOW_USERNAME"])
    password: str = field(default_factory=lambda: os.environ["SNOW_PASSWORD"])
    api_version: str = "v2"

    @property
    def base_url(self) -> str:
        return f"https://{self.instance}/api/now/{self.api_version}"


# ─── ServiceNow Client ────────────────────────────────────────
class ServiceNowClient:
    def __init__(self, config: SNowConfig):
        self.cfg = config
        self.session = requests.Session()
        self.session.auth = (config.username, config.password)
        self.session.headers.update({
            "Content-Type": "application/json",
            "Accept": "application/json"
        })

    def _url(self, table: str) -> str:
        return f"{self.cfg.base_url}/table/{table}"

    def _get(self, table: str, params: dict = None) -> list[dict]:
        resp = self.session.get(self._url(table), params=params, timeout=30)
        resp.raise_for_status()
        return resp.json().get("result", [])

    def _post(self, table: str, payload: dict) -> dict:
        resp = self.session.post(self._url(table), json=payload, timeout=30)
        resp.raise_for_status()
        return resp.json().get("result", {})

    def _patch(self, table: str, sys_id: str, payload: dict) -> dict:
        url = f"{self._url(table)}/{sys_id}"
        resp = self.session.patch(url, json=payload, timeout=30)
        resp.raise_for_status()
        return resp.json().get("result", {})

    # ─── INCIDENTS ────────────────────────────────────────────
    def create_incident(
        self,
        short_description: str,
        description: str,
        caller_id: str,
        urgency: int = 2,       # 1=High, 2=Medium, 3=Low
        impact: int = 2,
        category: str = "infrastructure",
        subcategory: str = "os",
        assignment_group: str = "",
        configuration_item: str = ""
    ) -> dict:
        """Create a new ServiceNow incident."""
        payload = {
            "short_description": short_description,
            "description": description,
            "caller_id": caller_id,
            "urgency": str(urgency),
            "impact": str(impact),
            "category": category,
            "subcategory": subcategory,
            "assignment_group": assignment_group,
            "cmdb_ci": configuration_item,
            "state": "1"  # New
        }
        result = self._post("incident", payload)
        log.info(f"Incident created: {result.get('number')} | SysID: {result.get('sys_id')}")
        return result

    def get_incidents(self, state: str = "1", limit: int = 50) -> list[dict]:
        """Get incidents filtered by state."""
        params = {
            "sysparm_query": f"state={state}",
            "sysparm_limit": limit,
            "sysparm_fields": "number,short_description,state,urgency,assigned_to,opened_at"
        }
        return self._get("incident", params)

    def update_incident(self, sys_id: str, updates: dict) -> dict:
        """Update an existing incident."""
        result = self._patch("incident", sys_id, updates)
        log.info(f"Incident {sys_id} updated.")
        return result

    def resolve_incident(self, sys_id: str, resolution_notes: str,
                          resolution_code: str = "Solved (Permanently)") -> dict:
        """Resolve an incident."""
        payload = {
            "state": "6",  # Resolved
            "close_notes": resolution_notes,
            "close_code": resolution_code
        }
        result = self._patch("incident", sys_id, payload)
        log.info(f"Incident {sys_id} resolved.")
        return result

    # ─── CHANGE REQUESTS ──────────────────────────────────────
    def create_change_request(
        self,
        short_description: str,
        description: str,
        change_type: str = "normal",   # normal, emergency, standard
        risk: str = "3",               # 1=High, 2=Medium, 3=Low, 4=Very Low
        assignment_group: str = "",
        start_date: str = "",
        end_date: str = ""
    ) -> dict:
        """Create a Change Request."""
        payload = {
            "short_description": short_description,
            "description": description,
            "type": change_type,
            "risk": risk,
            "assignment_group": assignment_group,
            "start_date": start_date,
            "end_date": end_date,
            "state": "-5"  # New
        }
        result = self._post("change_request", payload)
        log.info(f"Change Request created: {result.get('number')}")
        return result

    # ─── CMDB ─────────────────────────────────────────────────
    def sync_cmdb_server(
        self,
        name: str,
        ip_address: str,
        os: str,
        environment: str,
        location: str = "",
        manufacturer: str = "",
        model: str = "",
        cpu_count: int = 0,
        ram_gb: int = 0,
        classification: str = "Production"
    ) -> dict:
        """Create or update a server CI in the CMDB."""
        # Check if CI already exists
        existing = self._get("cmdb_ci_server", {
            "sysparm_query": f"name={name}",
            "sysparm_limit": 1
        })

        payload = {
            "name": name,
            "ip_address": ip_address,
            "os": os,
            "environment": environment,
            "location": location,
            "manufacturer": manufacturer,
            "model_id": model,
            "cpu_count": str(cpu_count),
            "ram": str(ram_gb * 1024),  # SNOW uses MB
            "classification": classification,
            "install_status": "1",       # Installed
            "operational_status": "1"    # Operational
        }

        if existing:
            sys_id = existing[0]["sys_id"]
            result = self._patch("cmdb_ci_server", sys_id, payload)
            log.info(f"CMDB CI updated: {name} [SysID: {sys_id}]")
        else:
            result = self._post("cmdb_ci_server", payload)
            log.info(f"CMDB CI created: {name} [SysID: {result.get('sys_id')}]")
        return result

    def get_cmdb_ci(self, name: str) -> Optional[dict]:
        """Look up a CMDB CI by name."""
        results = self._get("cmdb_ci_server", {
            "sysparm_query": f"name={name}",
            "sysparm_fields": "sys_id,name,ip_address,os,environment,operational_status",
            "sysparm_limit": 1
        })
        return results[0] if results else None

    # ─── ALERTS TO TICKETS ────────────────────────────────────
    def alert_to_incident(self, alert: dict) -> dict:
        """Convert a monitoring alert dict to a ServiceNow incident."""
        severity_map = {"critical": 1, "high": 1, "medium": 2, "low": 3}
        urgency = severity_map.get(alert.get("severity", "medium").lower(), 2)

        short_desc = f"[AUTO] {alert.get('alert_name', 'Unknown Alert')} on {alert.get('host', 'Unknown')}"
        description = (
            f"Source    : {alert.get('source', 'Monitoring')}\n"
            f"Host      : {alert.get('host', 'N/A')}\n"
            f"Severity  : {alert.get('severity', 'N/A')}\n"
            f"Message   : {alert.get('message', 'N/A')}\n"
            f"Triggered : {alert.get('timestamp', datetime.now(timezone.utc).isoformat())}\n"
            f"Details   : {json.dumps(alert.get('details', {}), indent=2)}"
        )
        return self.create_incident(
            short_description=short_desc,
            description=description,
            caller_id="cloudops_automation",
            urgency=urgency,
            impact=urgency,
            category="infrastructure"
        )


# ─── Bulk CMDB Sync ───────────────────────────────────────────
def sync_servers_from_json(client: ServiceNowClient, json_file: str):
    """Sync a list of servers from a JSON inventory file to CMDB."""
    with open(json_file, "r") as f:
        servers = json.load(f)
    log.info(f"Syncing {len(servers)} servers to CMDB...")
    for s in servers:
        try:
            client.sync_cmdb_server(**s)
        except Exception as e:
            log.error(f"Failed to sync {s.get('name', '?')}: {e}")


# ─── Main (Demo) ──────────────────────────────────────────────
if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="CloudOps ServiceNow Automation")
    parser.add_argument("--action", required=True,
        choices=["create-incident", "list-incidents", "create-change",
                 "sync-cmdb", "alert-to-ticket"],
        help="Action to perform")
    parser.add_argument("--description", help="Short description for ticket")
    parser.add_argument("--cmdb-file",   help="JSON file for CMDB sync")
    parser.add_argument("--alert-file",  help="JSON alert file for ticket creation")
    args = parser.parse_args()

    cfg    = SNowConfig()
    client = ServiceNowClient(cfg)

    if args.action == "create-incident":
        client.create_incident(
            short_description=args.description or "Test incident from CloudOps Hub",
            description="Created automatically by CloudOps Automation Hub.",
            caller_id="cloudops_automation"
        )

    elif args.action == "list-incidents":
        incidents = client.get_incidents(state="1", limit=20)
        for inc in incidents:
            print(f"  {inc['number']} | {inc['short_description']} | Urgency: {inc['urgency']}")

    elif args.action == "create-change":
        client.create_change_request(
            short_description=args.description or "Test change from CloudOps Hub",
            description="Automated change request from CloudOps Automation Hub."
        )

    elif args.action == "sync-cmdb":
        if not args.cmdb_file:
            parser.error("--cmdb-file required for sync-cmdb")
        sync_servers_from_json(client, args.cmdb_file)

    elif args.action == "alert-to-ticket":
        if not args.alert_file:
            parser.error("--alert-file required for alert-to-ticket")
        with open(args.alert_file) as f:
            alert = json.load(f)
        client.alert_to_incident(alert)
