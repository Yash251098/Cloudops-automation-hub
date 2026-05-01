# =============================================================
# CloudOps Automation Hub
# Module  : m365
# Script  : Manage-TeamsExchange.ps1
# Purpose : Automate Microsoft Teams provisioning and Exchange
#           mailbox management via Microsoft Graph API
# =============================================================

#Requires -Modules Microsoft.Graph.Authentication, Microsoft.Graph.Teams, ExchangeOnlineManagement

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('CreateTeam','AddTeamMember','RemoveTeamMember','ListTeams',
                 'CreateMailbox','SetMailboxQuota','GetMailboxReport',
                 'CreateDistributionGroup','AddGroupMember')]
    [string]$Action,

    [Parameter()] [string]$TeamName,
    [Parameter()] [string]$TeamId,
    [Parameter()] [string]$UserId,
    [Parameter()] [string]$MailboxUPN,
    [Parameter()] [string]$GroupName,
    [Parameter()] [string]$GroupEmail,
    [Parameter()] [int]$QuotaGB = 50,
    [Parameter()] [string]$OutputPath = ".\reports\exchange-$(Get-Date -Format 'yyyyMMdd').csv"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $col[$Level]
}

function Connect-Services {
    Write-Log "Connecting to Microsoft Graph and Exchange Online..."
    $cred = New-Object System.Management.Automation.PSCredential(
        $env:AZURE_CLIENT_ID,
        ($env:AZURE_CLIENT_SECRET | ConvertTo-SecureString -AsPlainText -Force)
    )
    Connect-MgGraph -TenantId $env:AZURE_TENANT_ID -ClientSecretCredential $cred -NoWelcome
    Connect-ExchangeOnline -AppId $env:AZURE_CLIENT_ID `
        -CertificateThumbprint $env:EXCHANGE_CERT_THUMBPRINT `
        -Organization $env:M365_DOMAIN -ShowBanner:$false
    Write-Log "Connected to Graph and Exchange." -Level OK
}

# ─── TEAMS: Create Team ───────────────────────────────────────
function New-Team {
    param([string]$Name)
    Write-Log "Creating Microsoft Team: $Name"
    $params = @{
        DisplayName = $Name
        Description = "Team provisioned by CloudOps Automation Hub"
        Visibility  = "Private"
        Template    = @{ '@odata.bind' = "https://graph.microsoft.com/v1.0/teamsTemplates('standard')" }
        Members = @(
            @{
                '@odata.type' = '#microsoft.graph.aadUserConversationMember'
                Roles         = @('owner')
                '@odata.bind' = "https://graph.microsoft.com/v1.0/users('$env:AZURE_CLIENT_ID')"
            }
        )
    }
    if ($PSCmdlet.ShouldProcess($Name, "Create Team")) {
        $team = New-MgTeam -BodyParameter $params
        Write-Log "Team created: $Name [ID: $($team.Id)]" -Level OK
        return $team.Id
    }
}

# ─── TEAMS: Add Member ────────────────────────────────────────
function Add-TeamMember {
    param([string]$TId, [string]$User)
    Write-Log "Adding $User to team $TId..."
    $u = Get-MgUser -UserId $User
    $params = @{
        '@odata.type' = '#microsoft.graph.aadUserConversationMember'
        Roles         = @()
        '@odata.bind' = "https://graph.microsoft.com/v1.0/users('$($u.Id)')"
    }
    if ($PSCmdlet.ShouldProcess($User, "Add to Team")) {
        New-MgTeamMember -TeamId $TId -BodyParameter $params
        Write-Log "Added $($u.DisplayName) to team." -Level OK
    }
}

# ─── TEAMS: Remove Member ─────────────────────────────────────
function Remove-TeamMember {
    param([string]$TId, [string]$User)
    Write-Log "Removing $User from team $TId..."
    $members = Get-MgTeamMember -TeamId $TId
    $member = $members | Where-Object { $_.AdditionalProperties.userPrincipalName -eq $User }
    if (-not $member) { Write-Log "User not found in team." -Level WARN; return }
    if ($PSCmdlet.ShouldProcess($User, "Remove from Team")) {
        Remove-MgTeamMember -TeamId $TId -ConversationMemberId $member.Id
        Write-Log "Removed $User from team." -Level OK
    }
}

# ─── TEAMS: List All Teams ────────────────────────────────────
function Get-AllTeams {
    Write-Log "Listing all Microsoft Teams..."
    $teams = Get-MgTeam -All | Select-Object Id, DisplayName, Description,
        @{ N='Visibility'; E={ $_.AdditionalProperties.visibility } }
    $teams | Format-Table -AutoSize
}

# ─── EXCHANGE: Set Mailbox Quota ──────────────────────────────
function Set-MailboxQuotaLimit {
    param([string]$UPN, [int]$GB)
    Write-Log "Setting mailbox quota for $UPN to ${GB}GB..."
    $quota    = "${GB}GB"
    $warn     = "$([int]($GB * 0.9))GB"
    $prohibit = "$([int]($GB * 0.95))GB"
    if ($PSCmdlet.ShouldProcess($UPN, "Set mailbox quota to $GB GB")) {
        Set-Mailbox -Identity $UPN `
            -IssueWarningQuota $warn `
            -ProhibitSendQuota $prohibit `
            -ProhibitSendReceiveQuota $quota `
            -UseDatabaseQuotaDefaults $false
        Write-Log "Quota set: Warn=$warn, Send=$prohibit, Recv=$quota" -Level OK
    }
}

# ─── EXCHANGE: Mailbox Usage Report ───────────────────────────
function Export-MailboxReport {
    param([string]$Path)
    Write-Log "Collecting mailbox statistics..."
    $mailboxes = Get-Mailbox -ResultSize Unlimited |
        Get-MailboxStatistics |
        Select-Object DisplayName, MailboxTypeDetail,
            @{ N='SizeMB';      E={ [math]::Round($_.TotalItemSize.Value.ToMB(), 2) } },
            @{ N='Items';       E={ $_.ItemCount } },
            @{ N='LastLogon';   E={ $_.LastLogonTime } },
            @{ N='Database';    E={ $_.Database } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $mailboxes | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Mailbox report saved: $Path ($($mailboxes.Count) mailboxes)"
}

# ─── EXCHANGE: Create Distribution Group ─────────────────────
function New-DistGroup {
    param([string]$Name, [string]$Email)
    Write-Log "Creating distribution group: $Name ($Email)"
    if ($PSCmdlet.ShouldProcess($Name, "Create distribution group")) {
        New-DistributionGroup -Name $Name `
            -PrimarySmtpAddress $Email `
            -Type Distribution `
            -MemberJoinRestriction Closed
        Write-Log "Distribution group created: $Email" -Level OK
    }
}

# ─── EXCHANGE: Add Member to Distribution Group ───────────────
function Add-DistGroupMember {
    param([string]$Group, [string]$User)
    Write-Log "Adding $User to group $Group..."
    if ($PSCmdlet.ShouldProcess($User, "Add to distribution group $Group")) {
        Add-DistributionGroupMember -Identity $Group -Member $User
        Write-Log "Added $User to $Group." -Level OK
    }
}

# ─── Main ────────────────────────────────────────────────────
Connect-Services

switch ($Action) {
    'CreateTeam'            { New-Team -Name $TeamName }
    'AddTeamMember'         { Add-TeamMember -TId $TeamId -User $UserId }
    'RemoveTeamMember'      { Remove-TeamMember -TId $TeamId -User $UserId }
    'ListTeams'             { Get-AllTeams }
    'SetMailboxQuota'       { Set-MailboxQuotaLimit -UPN $MailboxUPN -GB $QuotaGB }
    'GetMailboxReport'      { Export-MailboxReport -Path $OutputPath }
    'CreateDistributionGroup' { New-DistGroup -Name $GroupName -Email $GroupEmail }
    'AddGroupMember'        { Add-DistGroupMember -Group $GroupName -User $UserId }
}

Disconnect-MgGraph
Disconnect-ExchangeOnline -Confirm:$false
Write-Log "Done."
