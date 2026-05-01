# =============================================================
# CloudOps Automation Hub
# Module  : dashboards
# Script  : Generate-Dashboard.ps1
# Purpose : Generate an HTML executive dashboard from CSV
#           reports produced by all modules
# =============================================================

param (
    [string]$ReportFolder = ".\reports",
    [string]$OutputHtml   = ".\dashboards\cloudops-dashboard.html"
)

function Get-CsvSafe {
    param([string]$Path)
    if (Test-Path $Path) { Import-Csv $Path } else { @() }
}

# ─── Load all report data ─────────────────────────────────────
$entraUsers      = Get-CsvSafe "$ReportFolder\entra-users.csv"
$m365Licenses    = Get-CsvSafe "$ReportFolder\m365-licenses.csv"
$m365Unlicensed  = Get-CsvSafe "$ReportFolder\m365-unlicensed.csv"
$vmware          = Get-CsvSafe "$ReportFolder\vmware-vms.csv"
$adStale         = Get-CsvSafe "$ReportFolder\ad-stale-accounts.csv"
$patchCompliance = Get-CsvSafe "$ReportFolder\patch-compliance.csv"
$intuneCompliance= Get-CsvSafe "$ReportFolder\intune-compliance.csv"
$defenderAlerts  = Get-CsvSafe "$ReportFolder\defender-alerts.csv"

# ─── Compute Stats ────────────────────────────────────────────
$totalUsers      = $entraUsers.Count
$enabledUsers    = ($entraUsers | Where-Object { $_.AccountEnabled -eq 'True' }).Count

$totalDevices    = $intuneCompliance.Count
$compliantDev    = ($intuneCompliance | Where-Object { $_.ComplianceState -eq 'compliant' }).Count
$nonCompliantDev = $totalDevices - $compliantDev

$totalVMs        = $vmware.Count
$poweredOnVMs    = ($vmware | Where-Object { $_.PowerState -eq 'PoweredOn' }).Count

$patchedServers  = ($patchCompliance | Where-Object { $_.Compliant -eq 'True' }).Count
$totalServers    = $patchCompliance.Count

$criticalAlerts  = ($defenderAlerts | Where-Object { $_.Severity -eq 'high' }).Count

$staleAccounts   = $adStale.Count

$genTime = Get-Date -Format 'yyyy-MM-dd HH:mm:ss UTC'

# ─── Build HTML ───────────────────────────────────────────────
$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>CloudOps Automation Hub — Dashboard</title>
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body { font-family: 'Segoe UI', sans-serif; background: #0f1117; color: #e2e8f0; }
  header { background: linear-gradient(135deg, #0078d4, #005a9e);
           padding: 24px 32px; display: flex; align-items: center; justify-content: space-between; }
  header h1 { font-size: 1.6rem; font-weight: 700; }
  header span { font-size: 0.85rem; opacity: 0.8; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr));
          gap: 16px; padding: 24px 32px; }
  .card { background: #1e2130; border-radius: 12px; padding: 20px;
          border-left: 4px solid #0078d4; }
  .card.green  { border-color: #22c55e; }
  .card.yellow { border-color: #f59e0b; }
  .card.red    { border-color: #ef4444; }
  .card.blue   { border-color: #3b82f6; }
  .card .label { font-size: 0.78rem; text-transform: uppercase; letter-spacing: 0.08em;
                 color: #94a3b8; margin-bottom: 8px; }
  .card .value { font-size: 2.2rem; font-weight: 700; line-height: 1; }
  .card .sub   { font-size: 0.8rem; color: #64748b; margin-top: 6px; }
  .section { padding: 0 32px 24px; }
  .section h2 { font-size: 1rem; color: #94a3b8; margin-bottom: 12px;
                border-bottom: 1px solid #2d3748; padding-bottom: 8px; }
  table { width: 100%; border-collapse: collapse; font-size: 0.82rem; }
  th { background: #2d3748; color: #94a3b8; text-align: left;
       padding: 10px 12px; text-transform: uppercase; font-size: 0.72rem; }
  td { padding: 9px 12px; border-bottom: 1px solid #1a2035; }
  tr:hover td { background: #252b3b; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 12px; font-size: 0.72rem; font-weight: 600; }
  .badge.green  { background: #14532d; color: #4ade80; }
  .badge.red    { background: #450a0a; color: #f87171; }
  .badge.yellow { background: #431407; color: #fbbf24; }
  .badge.blue   { background: #1e3a5f; color: #60a5fa; }
  footer { text-align: center; padding: 24px; color: #475569; font-size: 0.78rem; }
  .bar-bg { background: #2d3748; border-radius: 4px; height: 8px; overflow: hidden; }
  .bar-fill { height: 100%; border-radius: 4px; background: #22c55e; }
  .bar-fill.yellow { background: #f59e0b; }
  .bar-fill.red    { background: #ef4444; }
</style>
</head>
<body>
<header>
  <div>
    <h1>☁️ CloudOps Automation Hub</h1>
    <div style="font-size:0.85rem;opacity:0.7;margin-top:4px;">Infrastructure Operations Dashboard</div>
  </div>
  <span>Generated: $genTime</span>
</header>

<!-- KPI Cards -->
<div class="grid">
  <div class="card blue">
    <div class="label">Entra ID Users</div>
    <div class="value">$totalUsers</div>
    <div class="sub">$enabledUsers enabled accounts</div>
  </div>
  <div class="card $(if ($nonCompliantDev -eq 0) {'green'} elseif ($nonCompliantDev -lt 10) {'yellow'} else {'red'})">
    <div class="label">Device Compliance</div>
    <div class="value">$compliantDev / $totalDevices</div>
    <div class="sub">$nonCompliantDev non-compliant devices</div>
    <div class="bar-bg" style="margin-top:8px;">
      <div class="bar-fill $(if ($nonCompliantDev -gt 5) {'yellow'} else {''})"
           style="width: $(if ($totalDevices -gt 0) { [int]($compliantDev/$totalDevices*100) } else { 0 })%"></div>
    </div>
  </div>
  <div class="card $(if ($poweredOnVMs -gt 0) {'blue'} else {'green'})">
    <div class="label">VMware VMs</div>
    <div class="value">$poweredOnVMs</div>
    <div class="sub">Powered on of $totalVMs total</div>
  </div>
  <div class="card $(if ($criticalAlerts -eq 0) {'green'} elseif ($criticalAlerts -lt 5) {'yellow'} else {'red'})">
    <div class="label">Defender Alerts</div>
    <div class="value">$criticalAlerts</div>
    <div class="sub">High severity alerts</div>
  </div>
  <div class="card $(if ($staleAccounts -eq 0) {'green'} elseif ($staleAccounts -lt 20) {'yellow'} else {'red'})">
    <div class="label">Stale AD Accounts</div>
    <div class="value">$staleAccounts</div>
    <div class="sub">Inactive &gt; 90 days</div>
  </div>
  <div class="card $(if ($patchedServers -eq $totalServers) {'green'} elseif ($patchedServers -gt $totalServers*0.8) {'yellow'} else {'red'})">
    <div class="label">Patch Compliance</div>
    <div class="value">$patchedServers / $totalServers</div>
    <div class="sub">Servers fully patched</div>
  </div>
</div>

<!-- M365 License Table -->
<div class="section">
  <h2>📦 Microsoft 365 License Usage</h2>
  <table>
    <tr><th>SKU</th><th>Purchased</th><th>Assigned</th><th>Available</th><th>Status</th></tr>
$(
    $m365Licenses | ForEach-Object {
        $avail = [int]$_.Available
        $badge = if ($avail -gt 10) { 'green' } elseif ($avail -gt 0) { 'yellow' } else { 'red' }
        $status = if ($avail -gt 10) { 'Healthy' } elseif ($avail -gt 0) { 'Low' } else { 'Critical' }
        "    <tr><td>$($_.SkuPartNumber)</td><td>$($_.Purchased)</td><td>$($_.Assigned)</td><td>$avail</td><td><span class='badge $badge'>$status</span></td></tr>"
    } | Out-String
)
  </table>
</div>

<!-- Non-Compliant Devices -->
$(if ($nonCompliantDev -gt 0) {
"<div class='section'>
  <h2>⚠️ Non-Compliant Devices ($nonCompliantDev)</h2>
  <table>
    <tr><th>Device</th><th>User</th><th>OS</th><th>Last Sync</th><th>State</th></tr>
$(
    ($intuneCompliance | Where-Object { $_.ComplianceState -ne 'compliant' } | Select-Object -First 20) | ForEach-Object {
        "    <tr><td>$($_.DeviceName)</td><td>$($_.UserPrincipalName)</td><td>$($_.OperatingSystem)</td><td>$($_.LastSyncDateTime)</td><td><span class='badge red'>$($_.ComplianceState)</span></td></tr>"
    } | Out-String
)
  </table>
</div>"
})

<!-- Stale Accounts -->
$(if ($staleAccounts -gt 0) {
"<div class='section'>
  <h2>👤 Stale AD Accounts ($staleAccounts)</h2>
  <table>
    <tr><th>Username</th><th>Display Name</th><th>Department</th><th>Last Logon</th><th>Days Inactive</th></tr>
$(
    ($adStale | Select-Object -First 15) | ForEach-Object {
        $days = $_.DaysSinceLogon
        $badge = if ([int]$days -gt 180) { 'red' } elseif ([int]$days -gt 90) { 'yellow' } else { 'blue' }
        "    <tr><td>$($_.SamAccountName)</td><td>$($_.Name)</td><td>$($_.Department)</td><td>$($_.LastLogon)</td><td><span class='badge $badge'>$days days</span></td></tr>"
    } | Out-String
)
  </table>
</div>"
})

<!-- Defender Alerts -->
$(if ($defenderAlerts.Count -gt 0) {
"<div class='section'>
  <h2>🛡️ Defender for Endpoint Alerts</h2>
  <table>
    <tr><th>Title</th><th>Device</th><th>Severity</th><th>Category</th><th>Created</th></tr>
$(
    ($defenderAlerts | Select-Object -First 15) | ForEach-Object {
        $badge = switch ($_.Severity) { 'high' {'red'} 'medium' {'yellow'} 'low' {'green'} default {'blue'} }
        "    <tr><td>$($_.Title)</td><td>$($_.Device)</td><td><span class='badge $badge'>$($_.Severity)</span></td><td>$($_.Category)</td><td>$($_.CreatedDateTime)</td></tr>"
    } | Out-String
)
  </table>
</div>"
})

<footer>
  CloudOps Automation Hub &nbsp;|&nbsp; Generated by GitHub Actions &nbsp;|&nbsp; $genTime
</footer>
</body>
</html>
"@

New-Item -ItemType Directory -Force -Path (Split-Path $OutputHtml) | Out-Null
$html | Out-File -FilePath $OutputHtml -Encoding UTF8
Write-Host "Dashboard generated: $OutputHtml" -ForegroundColor Green
