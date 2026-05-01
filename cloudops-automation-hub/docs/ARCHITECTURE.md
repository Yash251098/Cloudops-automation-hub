# CloudOps Automation Hub — Architecture & Runbook Guide

## Architecture Overview

```
                        ┌─────────────────────────────────────┐
                        │     GitHub Actions CI/CD Pipeline    │
                        │  (Scheduled + Manual + PR triggers)  │
                        └────────────────┬────────────────────┘
                                         │
               ┌─────────────────────────┼──────────────────────────┐
               │                         │                          │
    ┌──────────▼──────────┐  ┌──────────▼──────────┐  ┌───────────▼─────────┐
    │   Azure & Entra ID  │  │   Microsoft 365      │  │  VMware & Citrix     │
    │  ─────────────────  │  │  ────────────────    │  │  ─────────────────   │
    │  • Bicep IaC        │  │  • License Mgmt      │  │  • VM Provisioning   │
    │  • RBAC Automation  │  │  • Teams/Exchange    │  │  • VDI Monitoring    │
    │  • Conditional Access│  │  • Graph API         │  │  • Snapshots         │
    └─────────────────────┘  └──────────────────────┘  └──────────────────────┘

    ┌──────────────────────┐  ┌──────────────────────┐  ┌──────────────────────┐
    │   Windows Server     │  │    ServiceNow         │  │  Endpoint Mgmt       │
    │  ─────────────────   │  │  ────────────────     │  │  ─────────────────   │
    │  • AD User Lifecycle │  │  • Incident Auto-     │  │  • Intune Compliance │
    │  • GPO Reporting     │  │    creation           │  │  • Defender Alerts   │
    │  • Patch Compliance  │  │  • CMDB Sync          │  │  • Device Onboarding │
    │  • Stale Accounts    │  │  • Runbook Dispatch   │  │  • Force Sync        │
    └──────────────────────┘  └──────────────────────┘  └──────────────────────┘
                                         │
                        ┌────────────────▼────────────────────┐
                        │       HTML Operations Dashboard      │
                        │  (Generated from all module reports) │
                        └─────────────────────────────────────┘
```

---

## Environment Setup

### 1. Required PowerShell Modules

```powershell
Install-Module -Name Microsoft.Graph            -Force -Scope CurrentUser
Install-Module -Name ExchangeOnlineManagement   -Force -Scope CurrentUser
Install-Module -Name VMware.PowerCLI            -Force -Scope CurrentUser
Install-Module -Name ActiveDirectory            -Force -Scope CurrentUser
Install-Module -Name GroupPolicy                -Force -Scope CurrentUser
Install-Module -Name PSScriptAnalyzer           -Force -Scope CurrentUser
```

### 2. Python Dependencies

```bash
pip install requests
```

### 3. Azure CLI

```bash
curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash
az login --service-principal -u $AZURE_CLIENT_ID -p $AZURE_CLIENT_SECRET --tenant $AZURE_TENANT_ID
```

### 4. GitHub Secrets Required

| Secret | Description |
|--------|-------------|
| `AZURE_TENANT_ID` | Azure AD Tenant ID |
| `AZURE_CLIENT_ID` | Service Principal App ID |
| `AZURE_CLIENT_SECRET` | Service Principal Secret |
| `AZURE_SUBSCRIPTION_ID` | Azure Subscription ID |
| `SNOW_INSTANCE` | ServiceNow instance (e.g. `dev12345.service-now.com`) |
| `SNOW_USERNAME` | ServiceNow API username |
| `SNOW_PASSWORD` | ServiceNow API password |
| `VCENTER_SERVER` | vCenter FQDN or IP |
| `VCENTER_USER` | vCenter service account |
| `VCENTER_PASSWORD` | vCenter service account password |
| `M365_DOMAIN` | Your M365 domain (e.g. `company.onmicrosoft.com`) |
| `EXCHANGE_CERT_THUMBPRINT` | Certificate thumbprint for Exchange Online auth |

---

## Module Runbooks

### Azure & Entra ID

```powershell
# Deploy core Azure infrastructure
az deployment group create \
  --resource-group rg-cloudops-prod \
  --template-file ./modules/azure-entra/deploy-core-infra.bicep \
  --parameters environment=prod

# Generate Entra ID user report
.\modules\azure-entra\Manage-EntraUsers.ps1 -Action Report

# Deploy Conditional Access policies (report-only mode)
.\modules\azure-entra\Set-ConditionalAccessPolicies.ps1 -Action Deploy

# Enable a CA policy (after review)
.\modules\azure-entra\Set-ConditionalAccessPolicies.ps1 -Action Enable -PolicyId <guid>
```

### Microsoft 365

```powershell
# Assign E3 license to a user
.\modules\m365\Manage-M365Licenses.ps1 -Action Assign -UserId user@domain.com -SkuPartNumber E3

# Bulk assign from CSV
.\modules\m365\Manage-M365Licenses.ps1 -Action BulkAssign -CsvPath .\data\licenses.csv

# Create a Teams team
.\modules\m365\Manage-TeamsExchange.ps1 -Action CreateTeam -TeamName "Infrastructure Team"

# Get mailbox report
.\modules\m365\Manage-TeamsExchange.ps1 -Action GetMailboxReport
```

### VMware & Citrix

```powershell
# Provision a new VM from template
.\modules\vmware-citrix\Manage-VMwareVMs.ps1 `
  -Action Provision -VMName "SRV-WEB-05" `
  -TemplateName "WIN2022-TEMPLATE" `
  -ClusterName "Prod-Cluster-01" `
  -DatastoreName "SAN-VMFS-01" `
  -CPUCount 4 -MemoryGB 8 -DiskGB 80

# List Citrix idle sessions
.\modules\vmware-citrix\Manage-CitrixVDI.ps1 -Action ListSessions

# Disconnect sessions idle > 2 hours
.\modules\vmware-citrix\Manage-CitrixVDI.ps1 -Action DisconnectIdle -IdleMinutes 120
```

### Windows Server

```powershell
# Onboard a new user
.\modules\windows-server\Manage-ActiveDirectory.ps1 `
  -Action OnboardUser -FirstName "Arjun" -LastName "Singh" `
  -Department "IT" -Title "Systems Admin" -TargetOU "OU=IT,DC=corp,DC=local"

# Offboard a user
.\modules\windows-server\Manage-ActiveDirectory.ps1 -Action OffboardUser -SamAccountName arjun.singh

# Bulk onboard from CSV
.\modules\windows-server\Manage-ActiveDirectory.ps1 -Action BulkOnboard -CsvPath .\sample-bulk-onboard.csv

# Check patch compliance across all servers
.\modules\windows-server\Manage-PatchCompliance.ps1 -Action CheckCompliance -ComputerListFile .\servers.txt
```

### ServiceNow

```bash
# Create a manual incident
python modules/servicenow/servicenow_client.py \
  --action create-incident \
  --description "High CPU on SRV-WEB-01 - auto-detected"

# Sync CMDB from JSON inventory
python modules/servicenow/servicenow_client.py \
  --action sync-cmdb \
  --cmdb-file modules/servicenow/sample-cmdb-servers.json

# Start runbook polling loop
python modules/servicenow/runbook_automation.py --action poll --interval 60

# Auto-close resolved incidents
python modules/servicenow/runbook_automation.py --action auto-close --resolved-hours 48
```

### Endpoint Management

```powershell
# Full Intune compliance report
.\modules\endpoint-mgmt\Manage-IntuneEndpoints.ps1 -Action ComplianceReport

# Force sync all stale devices
.\modules\endpoint-mgmt\Manage-IntuneEndpoints.ps1 -Action ForceSync

# Run device onboarding runbook
.\modules\endpoint-mgmt\Invoke-DeviceOnboarding.ps1 `
  -DeviceName "LAPTOP-HR-042" `
  -AssignedUserUPN "user@company.com" `
  -Department "HR" `
  -CreateSNowTicket
```

---

## Dashboard Generation

```powershell
# After all reports are generated
.\dashboards\Generate-Dashboard.ps1 -ReportFolder .\reports -OutputHtml .\dashboards\index.html
```

Then open `dashboards/index.html` in any browser for the full ops view.

---

## Security Notes

- All scripts use **service principal authentication** — no interactive login required in CI/CD
- Secrets are stored as **GitHub Encrypted Secrets**, never hardcoded
- Bicep IaC enforces **minimum TLS 1.2**, **no public blob access**, **Key Vault purge protection**
- Conditional Access policies deploy in **report-only mode first** before enforcement
- VM decommission takes a **final snapshot** before deletion as a safety net
- All destructive operations require **-WhatIf review** before execution in production
