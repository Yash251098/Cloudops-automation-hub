# =============================================================
# CloudOps Automation Hub
# Module  : azure-entra
# Script  : Manage-EntraUsers.ps1
# Purpose : Bulk create, update, disable, and report on
#           Entra ID (Azure AD) users via Microsoft Graph API
# =============================================================

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Users, Microsoft.Graph.Groups

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('Create', 'Disable', 'Update', 'Report', 'AssignGroup')]
    [string]$Action,

    [Parameter()]
    [string]$CsvPath,           # Path to CSV for bulk operations

    [Parameter()]
    [string]$UserId,            # Single user UPN or Object ID

    [Parameter()]
    [string]$GroupId,           # Group Object ID for AssignGroup action

    [Parameter()]
    [string]$OutputPath = ".\reports\entra-users-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ─── Logging Helper ──────────────────────────────────────────
function Write-Log {
    param([string]$Message, [ValidateSet('INFO','WARN','ERROR')]$Level = 'INFO')
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $color = @{ INFO = 'Cyan'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
    Write-Host "[$ts] [$Level] $Message" -ForegroundColor $color
}

# ─── Connect to Graph ─────────────────────────────────────────
function Connect-ToGraph {
    Write-Log "Connecting to Microsoft Graph..."
    $tenantId = $env:AZURE_TENANT_ID
    $clientId = $env:AZURE_CLIENT_ID
    $clientSecret = $env:AZURE_CLIENT_SECRET | ConvertTo-SecureString -AsPlainText -Force
    $credential = New-Object System.Management.Automation.PSCredential($clientId, $clientSecret)

    Connect-MgGraph -TenantId $tenantId -ClientSecretCredential $credential -NoWelcome
    Write-Log "Connected to Graph successfully."
}

# ─── Create Users from CSV ────────────────────────────────────
function New-EntraUsersFromCsv {
    param([string]$Path)

    if (-not (Test-Path $Path)) {
        Write-Log "CSV not found: $Path" -Level ERROR
        throw "CSV file does not exist."
    }

    $users = Import-Csv -Path $Path
    Write-Log "Found $($users.Count) users to create."

    foreach ($u in $users) {
        $upn = "$($u.Username)@$($u.Domain)"
        $params = @{
            DisplayName       = $u.DisplayName
            UserPrincipalName = $upn
            MailNickname      = $u.Username
            Department        = $u.Department
            JobTitle          = $u.JobTitle
            UsageLocation     = $u.UsageLocation ?? 'IN'
            AccountEnabled    = $true
            PasswordProfile   = @{
                ForceChangePasswordNextSignIn = $true
                Password = New-TempPassword
            }
        }
        try {
            if ($PSCmdlet.ShouldProcess($upn, "Create Entra ID user")) {
                $newUser = New-MgUser -BodyParameter $params
                Write-Log "Created user: $upn (ID: $($newUser.Id))"
            }
        } catch {
            Write-Log "Failed to create $upn — $($_.Exception.Message)" -Level ERROR
        }
    }
}

# ─── Disable a User ───────────────────────────────────────────
function Disable-EntraUser {
    param([string]$UserIdentifier)

    Write-Log "Disabling user: $UserIdentifier"
    try {
        if ($PSCmdlet.ShouldProcess($UserIdentifier, "Disable Entra ID account")) {
            Update-MgUser -UserId $UserIdentifier -AccountEnabled:$false
            Write-Log "Account disabled: $UserIdentifier"
        }
    } catch {
        Write-Log "Failed to disable $UserIdentifier — $($_.Exception.Message)" -Level ERROR
    }
}

# ─── Assign User to Group ─────────────────────────────────────
function Add-UserToGroup {
    param([string]$UserIdentifier, [string]$GroupObjectId)

    Write-Log "Adding $UserIdentifier to group $GroupObjectId..."
    try {
        $user = Get-MgUser -UserId $UserIdentifier -ErrorAction Stop
        $bodyParam = @{ '@odata.id' = "https://graph.microsoft.com/v1.0/users/$($user.Id)" }

        if ($PSCmdlet.ShouldProcess($UserIdentifier, "Add to group $GroupObjectId")) {
            New-MgGroupMember -GroupId $GroupObjectId -BodyParameter $bodyParam
            Write-Log "User $($user.DisplayName) added to group."
        }
    } catch {
        Write-Log "Failed to add to group — $($_.Exception.Message)" -Level ERROR
    }
}

# ─── Generate User Report ─────────────────────────────────────
function Export-UserReport {
    param([string]$Path)

    Write-Log "Generating Entra ID user report..."
    $allUsers = Get-MgUser -All -Property DisplayName, UserPrincipalName, AccountEnabled,
        Department, JobTitle, CreatedDateTime, SignInActivity, UsageLocation |
        Select-Object DisplayName, UserPrincipalName, AccountEnabled, Department,
            JobTitle, UsageLocation, CreatedDateTime,
            @{ N='LastSignIn'; E={ $_.SignInActivity.LastSignInDateTime } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $allUsers | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Report exported to: $Path ($($allUsers.Count) users)"
}

# ─── Temp Password Generator ──────────────────────────────────
function New-TempPassword {
    $chars = 'ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789!@#$'
    -join ((1..16) | ForEach-Object { $chars[(Get-Random -Max $chars.Length)] })
}

# ─── Main Entry ───────────────────────────────────────────────
Connect-ToGraph

switch ($Action) {
    'Create'      { New-EntraUsersFromCsv -Path $CsvPath }
    'Disable'     { Disable-EntraUser -UserIdentifier $UserId }
    'AssignGroup' { Add-UserToGroup -UserIdentifier $UserId -GroupObjectId $GroupId }
    'Report'      { Export-UserReport -Path $OutputPath }
    'Update'      { Write-Log "Update action: use Update-MgUser with specific params." -Level WARN }
}

Disconnect-MgGraph
Write-Log "Done."
