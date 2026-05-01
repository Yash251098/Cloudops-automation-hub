# =============================================================
# CloudOps Automation Hub
# Module  : endpoint-mgmt
# Script  : Manage-IntuneEndpoints.ps1
# Purpose : Manage Intune device compliance, enrollment,
#           Defender for Endpoint alerts, and device onboarding
# =============================================================

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.DeviceManagement,
#           Microsoft.Graph.DeviceManagement.Enrollment

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('ComplianceReport','NonCompliantReport','SyncDevice',
                 'RetireDevice','WipeDevice','EnableDefender',
                 'DefenderAlertReport','OnboardingReport','ForceSync')]
    [string]$Action,

    [Parameter()] [string]$DeviceId,
    [Parameter()] [string]$DeviceName,
    [Parameter()] [string]$UserId,
    [Parameter()] [string]$OutputPath = ".\reports\intune-$(Get-Date -Format 'yyyyMMdd').csv"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $col[$Level]
}

function Connect-Graph {
    $cred = New-Object System.Management.Automation.PSCredential(
        $env:AZURE_CLIENT_ID,
        ($env:AZURE_CLIENT_SECRET | ConvertTo-SecureString -AsPlainText -Force)
    )
    Connect-MgGraph -TenantId $env:AZURE_TENANT_ID -ClientSecretCredential $cred -NoWelcome
    Write-Log "Graph connected." -Level OK
}

# ─── Full Device Compliance Report ───────────────────────────
function Export-ComplianceReport {
    param([string]$Path)
    Write-Log "Fetching Intune managed device list..."

    $devices = Get-MgDeviceManagementManagedDevice -All |
        Select-Object DeviceName, UserPrincipalName, OperatingSystem, OsVersion,
            ComplianceState, ManagementAgent, DeviceEnrollmentType,
            LastSyncDateTime, JailBroken,
            @{ N='EncryptionEnabled'; E={ $_.IsEncrypted } },
            @{ N='DaysSinceSync';    E={
                if ($_.LastSyncDateTime) {
                    [int]((Get-Date) - $_.LastSyncDateTime).TotalDays
                } else { 'Never' }
            } }

    $compliant    = ($devices | Where-Object { $_.ComplianceState -eq 'compliant' }).Count
    $nonCompliant = ($devices | Where-Object { $_.ComplianceState -ne 'compliant' }).Count
    $unencrypted  = ($devices | Where-Object { -not $_.EncryptionEnabled }).Count
    $jailbroken   = ($devices | Where-Object { $_.JailBroken -ne 'Unknown' -and $_.JailBroken -ne 'False' }).Count

    Write-Log "--- Compliance Summary ---"
    Write-Log "Total Devices  : $($devices.Count)"
    Write-Log "Compliant      : $compliant" -Level OK
    Write-Log "Non-Compliant  : $nonCompliant" -Level WARN
    Write-Log "Unencrypted    : $unencrypted" -Level ERROR
    Write-Log "Jailbroken     : $jailbroken" -Level ERROR

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $devices | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Report saved: $Path"
}

# ─── Non-Compliant Devices Report ────────────────────────────
function Export-NonCompliantReport {
    param([string]$Path)
    Write-Log "Fetching non-compliant devices..."

    $devices = Get-MgDeviceManagementManagedDevice -All `
        -Filter "complianceState ne 'compliant'" |
        Select-Object DeviceName, UserPrincipalName, OperatingSystem, OsVersion,
            ComplianceState, LastSyncDateTime,
            @{ N='NonComplianceReasons'; E={
                (Get-MgDeviceManagementManagedDeviceNonCompliantSetting `
                    -ManagedDeviceId $_.Id -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty Setting) -join '; '
            } }

    Write-Log "Non-compliant devices: $($devices.Count)" -Level WARN
    $devices | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Report saved: $Path"
}

# ─── Sync a Device ───────────────────────────────────────────
function Invoke-DeviceSync {
    param([string]$Name)
    Write-Log "Requesting sync for device: $Name"
    $device = Get-MgDeviceManagementManagedDevice -Filter "deviceName eq '$Name'" | Select-Object -First 1
    if (-not $device) { Write-Log "Device not found: $Name" -Level ERROR; return }
    if ($PSCmdlet.ShouldProcess($Name, "Force sync")) {
        Invoke-MgSyncDeviceManagementManagedDevice -ManagedDeviceId $device.Id
        Write-Log "Sync requested for: $Name" -Level OK
    }
}

# ─── Retire a Device ─────────────────────────────────────────
function Invoke-DeviceRetire {
    param([string]$Name)
    Write-Log "Retiring device: $Name"
    $device = Get-MgDeviceManagementManagedDevice -Filter "deviceName eq '$Name'" | Select-Object -First 1
    if (-not $device) { Write-Log "Device not found: $Name" -Level ERROR; return }
    if ($PSCmdlet.ShouldProcess($Name, "Retire device (remove corporate data)")) {
        Invoke-MgRetireDeviceManagementManagedDevice -ManagedDeviceId $device.Id
        Write-Log "Device retired (corporate data removed): $Name" -Level OK
    }
}

# ─── Wipe a Device ───────────────────────────────────────────
function Invoke-DeviceWipe {
    param([string]$Name)
    Write-Log "Wiping device: $Name — THIS IS DESTRUCTIVE" -Level WARN
    $device = Get-MgDeviceManagementManagedDevice -Filter "deviceName eq '$Name'" | Select-Object -First 1
    if (-not $device) { Write-Log "Device not found: $Name" -Level ERROR; return }
    if ($PSCmdlet.ShouldProcess($Name, "FULL WIPE of device")) {
        $wipeParams = @{ KeepEnrollmentData = $false; KeepUserData = $false }
        Invoke-MgCleanDeviceManagementManagedDeviceWindowsDevice -ManagedDeviceId $device.Id `
            -BodyParameter $wipeParams
        Write-Log "Full wipe initiated on: $Name" -Level OK
    }
}

# ─── Defender Alerts Report ───────────────────────────────────
function Export-DefenderAlertReport {
    param([string]$Path)
    Write-Log "Fetching Microsoft Defender for Endpoint alerts via Graph..."

    $alerts = Invoke-MgGraphRequest -Method GET `
        -Uri "https://graph.microsoft.com/v1.0/security/alerts_v2?`$top=200" |
        ForEach-Object { $_.value } |
        Select-Object Id, Title, Severity, Status, CreatedDateTime,
            @{ N='Device';    E={ $_.evidence | Where-Object { $_.oDataType -eq '#microsoft.graph.deviceEvidence' } | Select-Object -First 1 -ExpandProperty deviceDnsName } },
            @{ N='Category';  E={ $_.category } },
            @{ N='Tactic';    E={ ($_.mitreTechniques -join ', ') } }

    Write-Log "Alerts found: $($alerts.Count)"
    $critical = ($alerts | Where-Object { $_.Severity -eq 'high' }).Count
    Write-Log "High severity: $critical" -Level $(if ($critical -gt 0) { 'ERROR' } else { 'OK' })

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $alerts | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Defender alert report saved: $Path"
}

# ─── Device Onboarding Report ─────────────────────────────────
function Export-OnboardingReport {
    param([string]$Path)
    Write-Log "Generating device onboarding health report..."

    $devices = Get-MgDeviceManagementManagedDevice -All |
        Select-Object DeviceName, UserPrincipalName, DeviceEnrollmentType,
            EnrolledDateTime, ManagementAgent, OperatingSystem, OsVersion,
            @{ N='AzureADJoined';    E={ $_.AzureAdRegistered } },
            @{ N='EnrollmentAge';    E={
                if ($_.EnrolledDateTime) {
                    "$([int]((Get-Date) - $_.EnrolledDateTime).TotalDays) days"
                } else { 'Unknown' }
            } },
            @{ N='DefenderEnabled';  E={ $_.IsSupervised } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $devices | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Onboarding report saved: $Path ($($devices.Count) devices)"
}

# ─── Force Sync All Stale Devices ────────────────────────────
function Invoke-ForceSyncAll {
    Write-Log "Finding devices not synced in the last 7 days..."
    $cutoff = (Get-Date).AddDays(-7)
    $stale = Get-MgDeviceManagementManagedDevice -All |
        Where-Object { $_.LastSyncDateTime -lt $cutoff -or -not $_.LastSyncDateTime }

    Write-Log "Stale devices found: $($stale.Count)" -Level WARN
    foreach ($d in $stale) {
        try {
            if ($PSCmdlet.ShouldProcess($d.DeviceName, "Force sync stale device")) {
                Invoke-MgSyncDeviceManagementManagedDevice -ManagedDeviceId $d.Id
                Write-Log "Sync queued: $($d.DeviceName)"
            }
        } catch {
            Write-Log "Sync failed for $($d.DeviceName): $($_.Exception.Message)" -Level ERROR
        }
    }
}

# ─── Main ────────────────────────────────────────────────────
Connect-Graph

switch ($Action) {
    'ComplianceReport'    { Export-ComplianceReport -Path $OutputPath }
    'NonCompliantReport'  { Export-NonCompliantReport -Path $OutputPath }
    'SyncDevice'          { Invoke-DeviceSync -Name $DeviceName }
    'RetireDevice'        { Invoke-DeviceRetire -Name $DeviceName }
    'WipeDevice'          { Invoke-DeviceWipe -Name $DeviceName }
    'DefenderAlertReport' { Export-DefenderAlertReport -Path $OutputPath }
    'OnboardingReport'    { Export-OnboardingReport -Path $OutputPath }
    'ForceSync'           { Invoke-ForceSyncAll }
}

Disconnect-MgGraph
Write-Log "Endpoint management operation completed."
