# ☁️ CloudOps Automation Hub

> An enterprise-grade IT automation framework covering Azure, Microsoft 365, VMware, Citrix, Windows Server, ServiceNow, and Endpoint Management — all in one modular GitHub repository.

![PowerShell](https://img.shields.io/badge/PowerShell-5391FE?style=flat&logo=powershell&logoColor=white)
![Python](https://img.shields.io/badge/Python-3776AB?style=flat&logo=python&logoColor=white)
![Azure](https://img.shields.io/badge/Azure-0078D4?style=flat&logo=microsoftazure&logoColor=white)
![GitHub Actions](https://img.shields.io/badge/GitHub_Actions-2088FF?style=flat&logo=github-actions&logoColor=white)

---

## 📁 Project Structure

```
cloudops-automation-hub/
├── modules/
│   ├── azure-entra/         # Azure IaC, RBAC, Conditional Access, Entra ID automation
│   ├── m365/                # License, Teams, Exchange automation via Graph API
│   ├── vmware-citrix/       # VM provisioning, VDI session management, snapshots
│   ├── windows-server/      # AD lifecycle, GPO reports, patch compliance
│   ├── servicenow/          # Incident creation, CMDB sync, change requests
│   └── endpoint-mgmt/       # Intune compliance, Defender alerts, device onboarding
├── .github/workflows/       # CI/CD pipelines for each module
├── dashboards/              # HTML infrastructure reporting dashboard
├── docs/                    # Architecture, runbooks, setup guides
└── README.md
```

---

## 🚀 Modules Overview

| Module | Tech | Key Scripts |
|---|---|---|
| Azure & Entra ID | Bicep, PowerShell, Graph API | Resource groups, RBAC, Conditional Access |
| Microsoft 365 | PowerShell, Graph API | License mgmt, Teams, Exchange |
| VMware & Citrix | PowerCLI, Citrix SDK | VM provisioning, VDI monitoring |
| Windows Server | PowerShell, RSAT | AD lifecycle, GPO, patching |
| ServiceNow | REST API, Python | Incidents, CMDB sync, changes |
| Endpoint Mgmt | PowerShell, Intune API | Compliance, Defender, onboarding |

---

## ⚙️ Prerequisites

- PowerShell 7.x+
- Python 3.10+
- Azure CLI / Az PowerShell module
- Microsoft.Graph PowerShell module
- VMware PowerCLI
- RSAT Tools (for AD/GPO management)

---

## 🔐 Environment Variables

Create a `.env` file or set these as GitHub Secrets:

```env
AZURE_TENANT_ID=your-tenant-id
AZURE_CLIENT_ID=your-client-id
AZURE_CLIENT_SECRET=your-client-secret
AZURE_SUBSCRIPTION_ID=your-subscription-id
SNOW_INSTANCE=your-instance.service-now.com
SNOW_USERNAME=your-snow-username
SNOW_PASSWORD=your-snow-password
VCENTER_SERVER=your-vcenter-server
VCENTER_USER=your-vcenter-user
VCENTER_PASSWORD=your-vcenter-password
```

---
