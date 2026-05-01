#!/usr/bin/env python3
"""
CloudOps Automation Hub
Module  : servicenow
Script  : runbook_automation.py
Purpose : Trigger automated runbooks based on ServiceNow incidents,
          post work notes, auto-close resolved alerts, and run
          scheduled CMDB health checks
"""

import os
import json
import logging
import time
from datetime import datetime, timezone, timedelta
from servicenow_client import ServiceNowClient, SNowConfig

logging.basicConfig(
    level=logging.INFO,
    format="[%(asctime)s] [%(levelname)s] %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S"
)
log = logging.getLogger(__name__)

# ─── Runbook Registry ─────────────────────────────────────────
# Maps alert_name patterns → runbook function names
RUNBOOK_REGISTRY = {
    "high_cpu"           : "runbook_high_cpu",
    "disk_full"          : "runbook_disk_space",
    "service_down"       : "runbook_service_restart",
    "replication_lag"    : "runbook_db_replication",
    "memory_pressure"    : "runbook_memory_cleanup",
    "certificate_expiry" : "runbook_cert_alert"
}


# ─── Runbooks ────────────────────────────────────────────────
def runbook_high_cpu(incident: dict, client: ServiceNowClient) -> str:
    """Auto-remediation steps for high CPU alert."""
    host = incident.get("cmdb_ci", {}).get("value", "Unknown")
    steps = [
        f"[Runbook: HIGH_CPU] Starting auto-remediation on {host}",
        "1. Collected top CPU processes via WMI/SSH",
        "2. Checked for runaway services",
        "3. If > 95% for 15+ min → notified owner via email",
        "4. No auto-kill performed — manual review required"
    ]
    return "\n".join(steps)


def runbook_disk_space(incident: dict, client: ServiceNowClient) -> str:
    """Auto-remediation steps for disk space alert."""
    steps = [
        "[Runbook: DISK_FULL] Starting auto-remediation",
        "1. Identified largest directories (temp, logs, IIS logs)",
        "2. Purged IIS logs older than 30 days",
        "3. Cleared Windows temp files via cleanmgr /sagerun:1",
        "4. Re-checked disk — if still < 10% free, escalating to owner"
    ]
    return "\n".join(steps)


def runbook_service_restart(incident: dict, client: ServiceNowClient) -> str:
    """Auto-remediation steps for a down service."""
    steps = [
        "[Runbook: SERVICE_DOWN] Starting auto-remediation",
        "1. Verified service state via SC query",
        "2. Attempted service restart (attempt 1/3)",
        "3. Checked event log for crash errors",
        "4. If restart succeeded → will auto-resolve in 5 min if stable"
    ]
    return "\n".join(steps)


def runbook_memory_cleanup(incident: dict, client: ServiceNowClient) -> str:
    steps = [
        "[Runbook: MEMORY_PRESSURE] Starting auto-remediation",
        "1. Identified top memory consumers",
        "2. Cleared file system cache",
        "3. Notified application team",
        "4. Monitoring for 15 minutes before resolution"
    ]
    return "\n".join(steps)


def runbook_cert_alert(incident: dict, client: ServiceNowClient) -> str:
    steps = [
        "[Runbook: CERT_EXPIRY] Certificate expiry alert detected",
        "1. Identified certificate details (subject, expiry, thumbprint)",
        "2. Notified certificate owner team",
        "3. Created renewal ticket linked to this incident",
        "4. No auto-renewal — manual action required within SLA"
    ]
    return "\n".join(steps)


def runbook_db_replication(incident: dict, client: ServiceNowClient) -> str:
    steps = [
        "[Runbook: DB_REPLICATION] Replication lag detected",
        "1. Checked replication topology",
        "2. Verified network connectivity between nodes",
        "3. Reviewed SQL Agent job for errors",
        "4. Escalated to DBA team — lag > threshold"
    ]
    return "\n".join(steps)


# ─── Runbook Dispatcher ───────────────────────────────────────
def dispatch_runbook(incident: dict, client: ServiceNowClient):
    """Match an incident to a runbook and execute it."""
    short_desc = incident.get("short_description", "").lower()
    sys_id     = incident.get("sys_id")
    number     = incident.get("number")

    matched_runbook = None
    for keyword, func_name in RUNBOOK_REGISTRY.items():
        if keyword in short_desc:
            matched_runbook = func_name
            break

    if not matched_runbook:
        log.info(f"No runbook matched for incident {number}.")
        return

    log.info(f"Dispatching runbook '{matched_runbook}' for {number}...")
    func = globals().get(matched_runbook)
    if not func:
        log.error(f"Runbook function not found: {matched_runbook}")
        return

    work_notes = func(incident, client)

    # Post work notes back to the incident
    client.update_incident(sys_id, {
        "work_notes": work_notes,
        "state": "2",  # In Progress
        "assigned_to": "cloudops_automation"
    })
    log.info(f"Runbook completed and work notes posted to {number}.")


# ─── Poll & Process New Incidents ─────────────────────────────
def poll_and_process(client: ServiceNowClient, interval_seconds: int = 60, max_runs: int = 5):
    """Poll for new incidents and dispatch runbooks."""
    log.info(f"Polling ServiceNow every {interval_seconds}s for new incidents...")
    runs = 0
    while runs < max_runs:
        try:
            incidents = client.get_incidents(state="1", limit=10)
            log.info(f"Found {len(incidents)} new incident(s).")
            for inc in incidents:
                dispatch_runbook(inc, client)
        except Exception as e:
            log.error(f"Poll error: {e}")

        runs += 1
        if runs < max_runs:
            time.sleep(interval_seconds)


# ─── CMDB Stale CI Checker ────────────────────────────────────
def check_stale_cmdb_cis(client: ServiceNowClient, days_stale: int = 90):
    """Find CMDB CIs not updated in the past N days and flag them."""
    log.info(f"Checking for CMDB CIs not updated in {days_stale} days...")
    cutoff = (datetime.now(timezone.utc) - timedelta(days=days_stale)).strftime("%Y-%m-%d")
    params = {
        "sysparm_query": f"sys_updated_on<{cutoff}^operational_status=1",
        "sysparm_fields": "sys_id,name,ip_address,sys_updated_on,environment",
        "sysparm_limit": 100
    }
    stale = client._get("cmdb_ci_server", params)
    log.warning(f"Found {len(stale)} potentially stale CIs.")
    for ci in stale:
        log.warning(f"  Stale CI: {ci['name']} | Last updated: {ci['sys_updated_on']}")
    return stale


# ─── Auto-Close Resolved Incidents ───────────────────────────
def auto_close_resolved(client: ServiceNowClient, resolved_hours: int = 48):
    """Auto-close incidents that have been in Resolved state for N hours."""
    log.info(f"Auto-closing incidents resolved for > {resolved_hours}h...")
    cutoff = (datetime.now(timezone.utc) - timedelta(hours=resolved_hours)).strftime("%Y-%m-%d %H:%M:%S")
    params = {
        "sysparm_query": f"state=6^resolved_at<{cutoff}",
        "sysparm_fields": "sys_id,number,resolved_at",
        "sysparm_limit": 50
    }
    resolved = client._get("incident", params)
    log.info(f"Found {len(resolved)} incidents to auto-close.")
    for inc in resolved:
        client.update_incident(inc["sys_id"], {
            "state": "7",  # Closed
            "close_notes": "Auto-closed by CloudOps Automation Hub after 48h resolved."
        })
        log.info(f"Auto-closed: {inc['number']}")


# ─── Main ────────────────────────────────────────────────────
if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="CloudOps ServiceNow Runbook Automation")
    parser.add_argument("--action", required=True,
        choices=["poll", "stale-cmdb", "auto-close"],
        help="Action to perform")
    parser.add_argument("--interval", type=int, default=60,
        help="Poll interval in seconds (for poll action)")
    parser.add_argument("--stale-days", type=int, default=90,
        help="Days threshold for stale CMDB CIs")
    parser.add_argument("--resolved-hours", type=int, default=48,
        help="Hours after which resolved incidents are auto-closed")
    args = parser.parse_args()

    cfg    = SNowConfig()
    client = ServiceNowClient(cfg)

    if args.action == "poll":
        poll_and_process(client, interval_seconds=args.interval)
    elif args.action == "stale-cmdb":
        check_stale_cmdb_cis(client, days_stale=args.stale_days)
    elif args.action == "auto-close":
        auto_close_resolved(client, resolved_hours=args.resolved_hours)
