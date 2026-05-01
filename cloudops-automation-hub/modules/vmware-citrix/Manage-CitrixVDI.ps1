# =============================================================
# CloudOps Automation Hub
# Module  : vmware-citrix
# Script  : Manage-CitrixVDI.ps1
# Purpose : Monitor and manage Citrix VDI sessions, delivery
#           groups, machine catalogs, and perform auto-remediation
# =============================================================

#Requires -Modules Citrix.Broker.Admin.V2, Citrix.MachineCreation.Admin.V2

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('ListSessions','DisconnectIdle','ReportMachines',
                 'RestartStuckMachines','DrainDeliveryGroup',
                 'AddMachinesToCatalog','GetDeliveryGroupStats')]
    [string]$Action,

    [Parameter()] [string]$DeliveryController = $env:CITRIX_CONTROLLER,
    [Parameter()] [string]$DeliveryGroupName,
    [Parameter()] [string]$CatalogName,
    [Parameter()] [int]$IdleMinutes     = 120,
    [Parameter()] [int]$MachineCount    = 5,
    [Parameter()] [string]$OutputPath   = ".\reports\citrix-$(Get-Date -Format 'yyyyMMdd').csv"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $col[$Level]
}

# ─── List All Active Sessions ─────────────────────────────────
function Get-AllSessions {
    Write-Log "Retrieving all active Citrix sessions..."
    $sessions = Get-BrokerSession -AdminAddress $DeliveryController -MaxRecordCount 5000 |
        Select-Object UserName, SessionState, SessionStateChangeTime,
            MachineName, DesktopGroupName, ClientName, ClientAddress,
            @{ N='IdleMinutes'; E={ [math]::Round(($_.SessionStateChangeTime - (Get-Date)).TotalMinutes * -1, 0) } }

    $sessions | Format-Table -AutoSize
    Write-Log "Total sessions: $($sessions.Count)"
    return $sessions
}

# ─── Disconnect Idle Sessions ─────────────────────────────────
function Disconnect-IdleSessions {
    param([int]$IdleThresholdMinutes)
    Write-Log "Checking for sessions idle > $IdleThresholdMinutes minutes..."

    $threshold = (Get-Date).AddMinutes(-$IdleThresholdMinutes)
    $idleSessions = Get-BrokerSession -AdminAddress $DeliveryController -MaxRecordCount 5000 |
        Where-Object {
            $_.SessionState -eq 'Active' -and
            $_.SessionStateChangeTime -lt $threshold
        }

    Write-Log "Found $($idleSessions.Count) idle sessions." -Level WARN

    foreach ($s in $idleSessions) {
        $user = $s.UserName
        $machine = $s.MachineName
        if ($PSCmdlet.ShouldProcess("$user on $machine", "Disconnect idle session")) {
            Disconnect-BrokerSession -AdminAddress $DeliveryController -InputObject $s
            Write-Log "Disconnected idle session: $user on $machine" -Level OK
        }
    }
}

# ─── Machine Status Report ────────────────────────────────────
function Export-MachineReport {
    param([string]$Path)
    Write-Log "Generating Citrix machine report..."

    $machines = Get-BrokerMachine -AdminAddress $DeliveryController -MaxRecordCount 5000 |
        Select-Object DNSName, PowerState, RegistrationState, InMaintenanceMode,
            CatalogName, DesktopGroupName, SessionCount,
            @{ N='OSType';      E={ $_.OSType } },
            @{ N='AgentVersion';E={ $_.AgentVersion } },
            @{ N='LastDeregistered'; E={ $_.LastDeregisteredTime } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $machines | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8

    $registered   = ($machines | Where-Object { $_.RegistrationState -eq 'Registered' }).Count
    $unregistered = ($machines | Where-Object { $_.RegistrationState -ne 'Registered' }).Count
    $maintenance  = ($machines | Where-Object { $_.InMaintenanceMode }).Count

    Write-Log "Total: $($machines.Count) | Registered: $registered | Unregistered: $unregistered | Maintenance: $maintenance"
    Write-Log "Report saved: $Path"
}

# ─── Restart Stuck / Unregistered Machines ───────────────────
function Restart-StuckMachines {
    Write-Log "Finding stuck/unregistered machines..."
    $stuck = Get-BrokerMachine -AdminAddress $DeliveryController -MaxRecordCount 5000 |
        Where-Object {
            $_.RegistrationState -ne 'Registered' -and
            $_.PowerState -eq 'On' -and
            -not $_.InMaintenanceMode
        }

    Write-Log "Found $($stuck.Count) stuck machines." -Level WARN

    foreach ($m in $stuck) {
        Write-Log "Restarting: $($m.DNSName)" -Level WARN
        if ($PSCmdlet.ShouldProcess($m.DNSName, "Restart stuck machine")) {
            New-BrokerHostingPowerAction -AdminAddress $DeliveryController `
                -MachineName $m.MachineName -Action Restart | Out-Null
            Write-Log "Restart queued: $($m.DNSName)" -Level OK
        }
    }
}

# ─── Drain a Delivery Group ───────────────────────────────────
function Enable-DeliveryGroupDrain {
    param([string]$GroupName)
    Write-Log "Setting Delivery Group '$GroupName' to drain mode..."
    if ($PSCmdlet.ShouldProcess($GroupName, "Enable drain mode")) {
        Set-BrokerDesktopGroup -AdminAddress $DeliveryController `
            -Name $GroupName -Enabled $false
        Write-Log "Delivery Group '$GroupName' is now in drain mode. No new sessions will be accepted." -Level OK
    }
}

# ─── Delivery Group Stats ─────────────────────────────────────
function Get-DeliveryGroupStats {
    Write-Log "Fetching Delivery Group statistics..."
    $groups = Get-BrokerDesktopGroup -AdminAddress $DeliveryController |
        Select-Object Name, Enabled, TotalMachines, RegisteredMachines,
            TotalDesktops, DesktopsAvailable, DesktopsInUse, DesktopsDisconnected,
            @{ N='LoadIndex'; E={ $_.LoadIndex } }

    $groups | Format-Table -AutoSize
}

# ─── Add Machines to Catalog ──────────────────────────────────
function Add-MachinesToCatalog {
    param([string]$Catalog, [int]$Count)
    Write-Log "Adding $Count machines to catalog '$Catalog'..."
    $provScheme = Get-ProvScheme -AdminAddress $DeliveryController -CatalogName $Catalog
    if (-not $provScheme) { Write-Log "Provisioning scheme not found." -Level ERROR; return }

    if ($PSCmdlet.ShouldProcess($Catalog, "Add $Count machines")) {
        $task = New-ProvVM -AdminAddress $DeliveryController `
            -ProvisioningSchemeName $provScheme.ProvisioningSchemeName `
            -ADAccountName @((1..$Count | ForEach-Object { "VDI-$(Get-Random -Max 9999)$" }))
        Write-Log "Machine provisioning task started. TaskID: $($task.TaskId)" -Level OK
    }
}

# ─── Main ────────────────────────────────────────────────────
switch ($Action) {
    'ListSessions'          { Get-AllSessions }
    'DisconnectIdle'        { Disconnect-IdleSessions -IdleThresholdMinutes $IdleMinutes }
    'ReportMachines'        { Export-MachineReport -Path $OutputPath }
    'RestartStuckMachines'  { Restart-StuckMachines }
    'DrainDeliveryGroup'    { Enable-DeliveryGroupDrain -GroupName $DeliveryGroupName }
    'GetDeliveryGroupStats' { Get-DeliveryGroupStats }
    'AddMachinesToCatalog'  { Add-MachinesToCatalog -Catalog $CatalogName -Count $MachineCount }
}

Write-Log "Citrix operation completed."
