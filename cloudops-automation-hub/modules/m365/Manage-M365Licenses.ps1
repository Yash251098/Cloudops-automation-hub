# =============================================================
# CloudOps Automation Hub
# Module  : m365
# Script  : Manage-M365Licenses.ps1
# Purpose : Automate Microsoft 365 license assignment, removal,
#           and reporting via Microsoft Graph API
# =============================================================

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Users

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('Assign', 'Remove', 'Report', 'ReportUnlicensed', 'BulkAssign')]
    [string]$Action,

    [Parameter()]
    [string]$UserId,

    [Parameter()]
    [string]$SkuPartNumber,     # e.g. 'ENTERPRISEPREMIUM' for E3, 'SPE_E5' for E5

    [Parameter()]
    [string]$CsvPath,

    [Parameter()]
    [string]$OutputPath = ".\reports\m365-licenses-$(Get-Date -Format 'yyyyMMdd').csv"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# SKU friendly name map
$SkuMap = @{
    'E3'        = 'ENTERPRISEPACK'
    'E5'        = 'SPE_E5'
    'F1'        = 'DESKLESSPACK'
    'F3'        = 'ENTERPRISEPACKWITHOUTPROPLUS'
    'BUSINESS'  = 'O365_BUSINESS_PREMIUM'
    'EMS_E3'    = 'EMS'
    'EMS_E5'    = 'EMSPREMIUM'
    'INTUNE'    = 'INTUNE_A'
    'DEFENDER'  = 'WIN_DEF_ATP'
}

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor ($col[$Level])
}

function Connect-Graph {
    $cred = New-Object System.Management.Automation.PSCredential(
        $env:AZURE_CLIENT_ID,
        ($env:AZURE_CLIENT_SECRET | ConvertTo-SecureString -AsPlainText -Force)
    )
    Connect-MgGraph -TenantId $env:AZURE_TENANT_ID -ClientSecretCredential $cred -NoWelcome
}

function Resolve-SkuId {
    param([string]$SkuName)
    $partNumber = $SkuMap[$SkuName] ?? $SkuName
    $sku = Get-MgSubscribedSku -All | Where-Object { $_.SkuPartNumber -eq $partNumber }
    if (-not $sku) { throw "SKU not found: $SkuName ($partNumber)" }
    return $sku.SkuId
}

# ─── Assign License ───────────────────────────────────────────
function Add-License {
    param([string]$User, [string]$Sku)
    $skuId = Resolve-SkuId -SkuName $Sku
    $params = @{
        AddLicenses    = @(@{ SkuId = $skuId; DisabledPlans = @() })
        RemoveLicenses = @()
    }
    if ($PSCmdlet.ShouldProcess($User, "Assign license $Sku")) {
        Set-MgUserLicense -UserId $User -BodyParameter $params
        Write-Log "License $Sku assigned to $User" -Level OK
    }
}

# ─── Remove License ───────────────────────────────────────────
function Remove-License {
    param([string]$User, [string]$Sku)
    $skuId = Resolve-SkuId -SkuName $Sku
    $params = @{
        AddLicenses    = @()
        RemoveLicenses = @($skuId)
    }
    if ($PSCmdlet.ShouldProcess($User, "Remove license $Sku")) {
        Set-MgUserLicense -UserId $User -BodyParameter $params
        Write-Log "License $Sku removed from $User" -Level OK
    }
}

# ─── Bulk Assign from CSV ─────────────────────────────────────
# CSV format: UserPrincipalName,License
function Invoke-BulkAssign {
    param([string]$Path)
    $rows = Import-Csv -Path $Path
    Write-Log "Processing $($rows.Count) license assignments..."
    foreach ($r in $rows) {
        try {
            Add-License -User $r.UserPrincipalName -Sku $r.License
        } catch {
            Write-Log "Failed for $($r.UserPrincipalName): $($_.Exception.Message)" -Level ERROR
        }
    }
}

# ─── License Usage Report ─────────────────────────────────────
function Export-LicenseReport {
    param([string]$Path)
    Write-Log "Generating license report..."

    $skus = Get-MgSubscribedSku -All | Select-Object SkuPartNumber,
        @{ N='Purchased'; E={ $_.PrepaidUnits.Enabled } },
        @{ N='Assigned';  E={ $_.ConsumedUnits } },
        @{ N='Available'; E={ $_.PrepaidUnits.Enabled - $_.ConsumedUnits } },
        @{ N='Warning';   E={ $_.PrepaidUnits.Warning } }

    $skus | Format-Table -AutoSize
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $skus | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Report saved: $Path"
}

# ─── Find Unlicensed Users ────────────────────────────────────
function Export-UnlicensedUsers {
    param([string]$Path)
    Write-Log "Finding unlicensed users..."

    $unlicensed = Get-MgUser -All -Property DisplayName, UserPrincipalName, AccountEnabled,
        AssignedLicenses, Department, CreatedDateTime |
        Where-Object { $_.AssignedLicenses.Count -eq 0 -and $_.AccountEnabled -eq $true } |
        Select-Object DisplayName, UserPrincipalName, Department, CreatedDateTime

    Write-Log "Found $($unlicensed.Count) unlicensed active users." -Level WARN
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $unlicensed | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Unlicensed user report saved: $Path"
}

# ─── Main ────────────────────────────────────────────────────
Connect-Graph

switch ($Action) {
    'Assign'          { Add-License -User $UserId -Sku $SkuPartNumber }
    'Remove'          { Remove-License -User $UserId -Sku $SkuPartNumber }
    'BulkAssign'      { Invoke-BulkAssign -Path $CsvPath }
    'Report'          { Export-LicenseReport -Path $OutputPath }
    'ReportUnlicensed'{ Export-UnlicensedUsers -Path $OutputPath }
}

Disconnect-MgGraph
Write-Log "Done."
