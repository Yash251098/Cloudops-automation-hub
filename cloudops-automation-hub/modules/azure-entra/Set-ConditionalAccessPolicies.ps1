# =============================================================
# CloudOps Automation Hub
# Module  : azure-entra
# Script  : Set-ConditionalAccessPolicies.ps1
# Purpose : Deploy and manage Conditional Access policies via
#           Microsoft Graph API (report-only → enforce lifecycle)
# =============================================================

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Identity.SignIns

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter()]
    [ValidateSet('Deploy', 'Report', 'Enable', 'Disable', 'Delete')]
    [string]$Action = 'Report',

    [Parameter()]
    [string]$PolicyId,    # Required for Enable/Disable/Delete

    [Parameter()]
    [string]$OutputPath = ".\reports\ca-policies-$(Get-Date -Format 'yyyyMMdd').json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $colors = @{ INFO='Cyan'; WARN='Yellow'; ERROR='Red'; OK='Green' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor ($colors[$Level] ?? 'White')
}

function Connect-Graph {
    $cred = New-Object System.Management.Automation.PSCredential(
        $env:AZURE_CLIENT_ID,
        ($env:AZURE_CLIENT_SECRET | ConvertTo-SecureString -AsPlainText -Force)
    )
    Connect-MgGraph -TenantId $env:AZURE_TENANT_ID -ClientSecretCredential $cred -NoWelcome
    Write-Log "Graph connected." -Level OK
}

# ─── Policy Definitions ───────────────────────────────────────
# Defines a set of standard CA policies. Each starts in report-only
# mode so they can be evaluated before enforcement.
function Get-PolicyDefinitions {
    return @(
        @{
            DisplayName = 'CA001 - Require MFA for All Users'
            State       = 'enabledForReportingButNotEnforced'
            Conditions  = @{
                Users       = @{ IncludeUsers = @('All'); ExcludeGroups = @() }
                Applications= @{ IncludeApplications = @('All') }
                ClientAppTypes = @('all')
            }
            GrantControls = @{
                Operator          = 'OR'
                BuiltInControls   = @('mfa')
            }
        },
        @{
            DisplayName = 'CA002 - Block Legacy Authentication'
            State       = 'enabledForReportingButNotEnforced'
            Conditions  = @{
                Users         = @{ IncludeUsers = @('All') }
                Applications  = @{ IncludeApplications = @('All') }
                ClientAppTypes = @('exchangeActiveSync','other')
            }
            GrantControls = @{
                Operator        = 'OR'
                BuiltInControls = @('block')
            }
        },
        @{
            DisplayName = 'CA003 - Require Compliant Device for M365'
            State       = 'enabledForReportingButNotEnforced'
            Conditions  = @{
                Users        = @{ IncludeUsers = @('All') }
                Applications = @{
                    IncludeApplications = @(
                        '00000002-0000-0ff1-ce00-000000000000', # Exchange Online
                        '00000003-0000-0ff1-ce00-000000000000'  # SharePoint Online
                    )
                }
                ClientAppTypes = @('browser','mobileAppsAndDesktopClients')
            }
            GrantControls = @{
                Operator        = 'AND'
                BuiltInControls = @('mfa','compliantDevice')
            }
        }
    )
}

# ─── Deploy Policies ─────────────────────────────────────────
function Deploy-CAPolicies {
    $policies = Get-PolicyDefinitions
    Write-Log "Deploying $($policies.Count) Conditional Access policies..."

    foreach ($p in $policies) {
        try {
            $existing = Get-MgIdentityConditionalAccessPolicy -Filter "displayName eq '$($p.DisplayName)'" -ErrorAction SilentlyContinue
            if ($existing) {
                Write-Log "Policy already exists: $($p.DisplayName) — skipping." -Level WARN
                continue
            }
            if ($PSCmdlet.ShouldProcess($p.DisplayName, "Create Conditional Access policy")) {
                $created = New-MgIdentityConditionalAccessPolicy -BodyParameter $p
                Write-Log "Created: $($p.DisplayName) [ID: $($created.Id)]" -Level OK
            }
        } catch {
            Write-Log "Failed: $($p.DisplayName) — $($_.Exception.Message)" -Level ERROR
        }
    }
}

# ─── Report All Policies ──────────────────────────────────────
function Report-CAPolicies {
    Write-Log "Fetching all Conditional Access policies..."
    $policies = Get-MgIdentityConditionalAccessPolicy -All

    $report = $policies | Select-Object Id, DisplayName, State, CreatedDateTime, ModifiedDateTime,
        @{ N='IncludeUsers';  E={ $_.Conditions.Users.IncludeUsers -join ',' } },
        @{ N='IncludeApps';   E={ $_.Conditions.Applications.IncludeApplications -join ',' } },
        @{ N='GrantControls'; E={ $_.GrantControls.BuiltInControls -join ',' } }

    $report | Format-Table -AutoSize
    $report | ConvertTo-Json -Depth 5 | Out-File -FilePath $OutputPath -Encoding UTF8
    Write-Log "Report saved: $OutputPath"
}

# ─── Toggle Policy State ──────────────────────────────────────
function Set-PolicyState {
    param([string]$Id, [string]$NewState)
    if ($PSCmdlet.ShouldProcess($Id, "Set policy state to $NewState")) {
        Update-MgIdentityConditionalAccessPolicy -ConditionalAccessPolicyId $Id -State $NewState
        Write-Log "Policy $Id set to: $NewState" -Level OK
    }
}

# ─── Main ────────────────────────────────────────────────────
Connect-Graph

switch ($Action) {
    'Deploy'  { Deploy-CAPolicies }
    'Report'  { Report-CAPolicies }
    'Enable'  { Set-PolicyState -Id $PolicyId -NewState 'enabled' }
    'Disable' { Set-PolicyState -Id $PolicyId -NewState 'disabled' }
    'Delete'  {
        if ($PSCmdlet.ShouldProcess($PolicyId, "Delete Conditional Access policy")) {
            Remove-MgIdentityConditionalAccessPolicy -ConditionalAccessPolicyId $PolicyId
            Write-Log "Policy $PolicyId deleted." -Level OK
        }
    }
}

Disconnect-MgGraph
Write-Log "Completed."
