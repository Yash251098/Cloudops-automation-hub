# =============================================================
# CloudOps Automation Hub
# Module  : endpoint-mgmt
# Script  : Invoke-DeviceOnboarding.ps1
# Purpose : Full end-to-end new device onboarding runbook:
#           Entra ID join check → Intune enrollment → Compliance
#           baseline → Software deployment → ServiceNow ticket
# =============================================================

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.DeviceManagement

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)] [string]$DeviceName,
    [Parameter(Mandatory)] [string]$AssignedUserUPN,
    [Parameter()]          [string]$DeviceType     = 'Windows',   # Windows, iOS, Android, macOS
    [Parameter()]          [string]$Department,
    [Parameter()]          [switch]$CreateSNowTicket,
    [Parameter()]          [string]$OutputPath = ".\reports\onboarding-$(Get-Date -Format 'yyyyMMdd-HHmmss').json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$onboardingLog = [System.Collections.Generic.List[hashtable]]::new()

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO', [string]$Step = '')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    $ts  = Get-Date -Format 'HH:mm:ss'
    Write-Host "[$ts] [$Level] $Message" -ForegroundColor $col[$Level]
    $onboardingLog.Add(@{ Timestamp=$ts; Level=$Level; Step=$Step; Message=$Message })
}

function Connect-Graph {
    $cred = New-Object System.Management.Automation.PSCredential(
        $env:AZURE_CLIENT_ID,
        ($env:AZURE_CLIENT_SECRET | ConvertTo-SecureString -AsPlainText -Force)
    )
    Connect-MgGraph -TenantId $env:AZURE_TENANT_ID -ClientSecretCredential $cred -NoWelcome
}

# ─── Step 1: Validate User in Entra ID ───────────────────────
function Step1-ValidateUser {
    Write-Log "Step 1: Validating user '$AssignedUserUPN' in Entra ID..." -Step "ValidateUser"
    $user = Get-MgUser -UserId $AssignedUserUPN -Property DisplayName, AccountEnabled,
        AssignedLicenses, Department -ErrorAction Stop

    if (-not $user.AccountEnabled) {
        Write-Log "User account is DISABLED: $AssignedUserUPN" -Level ERROR -Step "ValidateUser"
        throw "Cannot onboard device to disabled user."
    }
    if ($user.AssignedLicenses.Count -eq 0) {
        Write-Log "User has no M365 license assigned — onboarding may be incomplete." -Level WARN -Step "ValidateUser"
    }
    Write-Log "User validated: $($user.DisplayName) | Enabled: $($user.AccountEnabled)" -Level OK -Step "ValidateUser"
    return $user
}

# ─── Step 2: Check if Device Already Enrolled ────────────────
function Step2-CheckDeviceExists {
    Write-Log "Step 2: Checking if device '$DeviceName' already exists in Intune..." -Step "CheckDevice"
    $existing = Get-MgDeviceManagementManagedDevice -Filter "deviceName eq '$DeviceName'" | Select-Object -First 1
    if ($existing) {
        Write-Log "Device already exists in Intune: $DeviceName [ID: $($existing.Id)]" -Level WARN -Step "CheckDevice"
        return $existing
    }
    Write-Log "Device not yet enrolled. Will monitor for enrollment." -Level INFO -Step "CheckDevice"
    return $null
}

# ─── Step 3: Assign Device to User (if enrolled) ─────────────
function Step3-AssignDeviceToUser {
    param([object]$Device, [object]$User)
    Write-Log "Step 3: Assigning device to user '$($User.UserPrincipalName)'..." -Step "AssignDevice"
    if (-not $Device) { Write-Log "No device to assign yet (not enrolled)." -Level WARN -Step "AssignDevice"; return }

    if ($PSCmdlet.ShouldProcess($Device.DeviceName, "Assign primary user")) {
        $params = @{
            '@odata.id' = "https://graph.microsoft.com/v1.0/users/$($User.Id)"
        }
        Set-MgDeviceManagementManagedDeviceUser -ManagedDeviceId $Device.Id -BodyParameter $params -ErrorAction SilentlyContinue
        Write-Log "Device assigned to $($User.DisplayName)." -Level OK -Step "AssignDevice"
    }
}

# ─── Step 4: Apply Compliance Policy ─────────────────────────
function Step4-VerifyCompliancePolicy {
    param([object]$Device)
    Write-Log "Step 4: Checking compliance policy assignment..." -Step "CompliancePolicy"
    if (-not $Device) { Write-Log "Device not enrolled — skipping compliance check." -Level WARN -Step "CompliancePolicy"; return }

    $state = $Device.ComplianceState
    Write-Log "Compliance state: $state" -Step "CompliancePolicy" -Level $(
        switch ($state) { 'compliant' { 'OK' } 'noncompliant' { 'ERROR' } default { 'WARN' } }
    )
}

# ─── Step 5: Trigger Device Sync ─────────────────────────────
function Step5-TriggerSync {
    param([object]$Device)
    Write-Log "Step 5: Triggering Intune sync..." -Step "TriggerSync"
    if (-not $Device) { Write-Log "Device not enrolled — skipping sync." -Level WARN -Step "TriggerSync"; return }

    if ($PSCmdlet.ShouldProcess($Device.DeviceName, "Trigger Intune sync")) {
        Invoke-MgSyncDeviceManagementManagedDevice -ManagedDeviceId $Device.Id
        Write-Log "Sync triggered for: $DeviceName" -Level OK -Step "TriggerSync"
    }
}

# ─── Step 6: Verify Required Apps Are Installed ──────────────
function Step6-VerifyApps {
    param([object]$Device)
    Write-Log "Step 6: Checking required application assignments..." -Step "AppVerification"
    if (-not $Device) { Write-Log "Device not enrolled — skipping app check." -Level WARN -Step "AppVerification"; return }

    $appStates = Get-MgDeviceManagementManagedDeviceMobileAppConfigurationState `
        -ManagedDeviceId $Device.Id -ErrorAction SilentlyContinue

    $required = @("Microsoft 365 Apps", "Microsoft Defender", "Company Portal")
    foreach ($app in $required) {
        $found = $appStates | Where-Object { $_.DisplayName -like "*$app*" }
        if ($found) {
            Write-Log "App found: $app — State: $($found.State)" -Level OK -Step "AppVerification"
        } else {
            Write-Log "App NOT found/assigned: $app" -Level WARN -Step "AppVerification"
        }
    }
}

# ─── Step 7: Create ServiceNow Ticket ────────────────────────
function Step7-CreateSNowTicket {
    param([object]$User)
    if (-not $CreateSNowTicket) { return }
    Write-Log "Step 7: Creating ServiceNow onboarding ticket..." -Step "SNowTicket"

    try {
        $payload = @{
            short_description = "Device Onboarding: $DeviceName for $($User.DisplayName)"
            description       = "CloudOps Automation Hub initiated device onboarding.`nDevice: $DeviceName`nUser: $AssignedUserUPN`nType: $DeviceType`nDepartment: $Department`nTimestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
            caller_id         = "cloudops_automation"
            category          = "endpoint"
            subcategory       = "onboarding"
            urgency           = "3"
            impact            = "3"
        }
        $headers = @{
            Authorization = "Basic $([Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$env:SNOW_USERNAME`:$env:SNOW_PASSWORD")))"
            "Content-Type" = "application/json"
        }
        $resp = Invoke-RestMethod -Method POST `
            -Uri "https://$env:SNOW_INSTANCE/api/now/v2/table/incident" `
            -Headers $headers -Body ($payload | ConvertTo-Json) -ErrorAction Stop
        Write-Log "ServiceNow ticket created: $($resp.result.number)" -Level OK -Step "SNowTicket"
    } catch {
        Write-Log "Failed to create ServiceNow ticket: $($_.Exception.Message)" -Level WARN -Step "SNowTicket"
    }
}

# ─── Step 8: Save Onboarding Report ──────────────────────────
function Step8-SaveReport {
    param([object]$Device)
    Write-Log "Step 8: Saving onboarding report..." -Step "SaveReport"
    $report = @{
        OnboardingDate  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        DeviceName      = $DeviceName
        DeviceType      = $DeviceType
        AssignedUser    = $AssignedUserUPN
        Department      = $Department
        IntuneDeviceId  = $Device?.Id
        ComplianceState = $Device?.ComplianceState
        OSVersion       = $Device?.OsVersion
        EnrolledDate    = $Device?.EnrolledDateTime
        Steps           = $onboardingLog
        Status          = if ($onboardingLog | Where-Object { $_.Level -eq 'ERROR' }) { 'Failed' } else { 'Success' }
    }

    New-Item -ItemType Directory -Force -Path (Split-Path $OutputPath) | Out-Null
    $report | ConvertTo-Json -Depth 5 | Out-File -FilePath $OutputPath -Encoding UTF8
    Write-Log "Onboarding report saved: $OutputPath" -Level OK -Step "SaveReport"
}

# ─── Main Onboarding Flow ─────────────────────────────────────
Connect-Graph

Write-Log "===== Device Onboarding Started: $DeviceName =====" -Level OK
Write-Log "Assigned User : $AssignedUserUPN"
Write-Log "Device Type   : $DeviceType"
Write-Log "Department    : $Department"
Write-Log "================================================="

$user   = Step1-ValidateUser
$device = Step2-CheckDeviceExists
        Step3-AssignDeviceToUser -Device $device -User $user
        Step4-VerifyCompliancePolicy -Device $device
        Step5-TriggerSync -Device $device
        Step6-VerifyApps -Device $device
        Step7-CreateSNowTicket -User $user
        Step8-SaveReport -Device $device

Write-Log "===== Onboarding Runbook Completed =====" -Level OK

Disconnect-MgGraph
