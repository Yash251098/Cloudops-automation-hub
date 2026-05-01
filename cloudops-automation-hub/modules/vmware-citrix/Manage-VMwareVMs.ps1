# =============================================================
# CloudOps Automation Hub
# Module  : vmware-citrix
# Script  : Manage-VMwareVMs.ps1
# Purpose : Automate VM provisioning, snapshots, power mgmt,
#           and reporting using VMware PowerCLI
# =============================================================

#Requires -Modules VMware.PowerCLI

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('Provision','Decommission','Snapshot','RemoveSnapshot',
                 'PowerOn','PowerOff','Restart','Report','Clone')]
    [string]$Action,

    [Parameter()] [string]$VMName,
    [Parameter()] [string]$TemplateName,
    [Parameter()] [string]$DatastoreName,
    [Parameter()] [string]$ClusterName,
    [Parameter()] [string]$NetworkName,
    [Parameter()] [string]$FolderName   = 'CloudOps-Managed',
    [Parameter()] [string]$SnapshotName = "Snapshot-$(Get-Date -Format 'yyyyMMdd-HHmmss')",
    [Parameter()] [int]$CPUCount        = 2,
    [Parameter()] [int]$MemoryGB        = 4,
    [Parameter()] [int]$DiskGB          = 60,
    [Parameter()] [string]$OutputPath   = ".\reports\vmware-$(Get-Date -Format 'yyyyMMdd').csv"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $col[$Level]
}

# ─── Connect to vCenter ───────────────────────────────────────
function Connect-VCenter {
    Write-Log "Connecting to vCenter: $env:VCENTER_SERVER"
    Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false -Scope User | Out-Null
    Connect-VIServer -Server $env:VCENTER_SERVER `
                     -User $env:VCENTER_USER `
                     -Password $env:VCENTER_PASSWORD `
                     -Force | Out-Null
    Write-Log "Connected to vCenter." -Level OK
}

# ─── Provision VM from Template ───────────────────────────────
function New-VMFromTemplate {
    param(
        [string]$Name, [string]$Template, [string]$Datastore,
        [string]$Cluster, [string]$Network, [string]$Folder,
        [int]$CPU, [int]$MemGB, [int]$DiskSizeGB
    )
    Write-Log "Provisioning VM: $Name from template $Template"

    $template  = Get-Template -Name $Template -ErrorAction Stop
    $datastore = Get-Datastore -Name $Datastore -ErrorAction Stop
    $cluster   = Get-Cluster -Name $Cluster -ErrorAction Stop
    $folder    = Get-Folder -Name $Folder -ErrorAction SilentlyContinue
    if (-not $folder) {
        $folder = New-Folder -Name $Folder -Location (Get-Datacenter | Get-Folder -Name 'vm')
        Write-Log "Created folder: $Folder"
    }

    if ($PSCmdlet.ShouldProcess($Name, "Provision VM")) {
        $vm = New-VM -Name $Name `
                     -Template $template `
                     -Datastore $datastore `
                     -ResourcePool $cluster `
                     -Location $folder `
                     -DiskStorageFormat Thin

        # Adjust hardware specs
        Set-VM -VM $vm -NumCpu $CPU -MemoryGB $MemGB -Confirm:$false | Out-Null

        # Resize first disk if needed
        $disk = Get-HardDisk -VM $vm | Select-Object -First 1
        if ($disk.CapacityGB -lt $DiskSizeGB) {
            Set-HardDisk -HardDisk $disk -CapacityGB $DiskSizeGB -Confirm:$false | Out-Null
        }

        # Set network adapter
        if ($Network) {
            $nic = Get-NetworkAdapter -VM $vm | Select-Object -First 1
            Set-NetworkAdapter -NetworkAdapter $nic -NetworkName $Network -Confirm:$false | Out-Null
        }

        # Power on
        Start-VM -VM $vm -Confirm:$false | Out-Null
        Write-Log "VM '$Name' provisioned and powered on. CPU=$CPU, MEM=${MemGB}GB, DISK=${DiskSizeGB}GB" -Level OK
    }
}

# ─── Decommission VM ─────────────────────────────────────────
function Remove-VMSafely {
    param([string]$Name)
    Write-Log "Decommissioning VM: $Name"
    $vm = Get-VM -Name $Name -ErrorAction Stop

    if ($PSCmdlet.ShouldProcess($Name, "Power off and delete VM")) {
        if ($vm.PowerState -eq 'PoweredOn') {
            Stop-VM -VM $vm -Confirm:$false | Out-Null
            Write-Log "Powered off: $Name"
        }
        # Take final snapshot before removal
        New-Snapshot -VM $vm -Name "PRE-DECOMMISSION-$(Get-Date -Format 'yyyyMMdd')" `
                     -Description "Final snapshot before decommission" -Confirm:$false | Out-Null
        Remove-VM -VM $vm -DeletePermanently -Confirm:$false
        Write-Log "VM '$Name' decommissioned and deleted." -Level OK
    }
}

# ─── Snapshot Management ─────────────────────────────────────
function New-VMSnapshot {
    param([string]$Name, [string]$SnapName)
    Write-Log "Creating snapshot '$SnapName' on VM '$Name'..."
    $vm = Get-VM -Name $Name -ErrorAction Stop
    if ($PSCmdlet.ShouldProcess($Name, "Create snapshot $SnapName")) {
        New-Snapshot -VM $vm -Name $SnapName -Memory:$false -Quiesce:$true -Confirm:$false | Out-Null
        Write-Log "Snapshot created: $SnapName" -Level OK
    }
}

function Remove-VMSnapshot {
    param([string]$Name, [string]$SnapName)
    Write-Log "Removing snapshot '$SnapName' from VM '$Name'..."
    $vm   = Get-VM -Name $Name -ErrorAction Stop
    $snap = Get-Snapshot -VM $vm -Name $SnapName -ErrorAction Stop
    if ($PSCmdlet.ShouldProcess($SnapName, "Remove snapshot")) {
        Remove-Snapshot -Snapshot $snap -RemoveChildren -Confirm:$false
        Write-Log "Snapshot removed." -Level OK
    }
}

# ─── Power Management ────────────────────────────────────────
function Set-VMPower {
    param([string]$Name, [string]$State)
    $vm = Get-VM -Name $Name -ErrorAction Stop
    switch ($State) {
        'PowerOn'  { if ($vm.PowerState -ne 'PoweredOn')  { Start-VM   -VM $vm -Confirm:$false | Out-Null; Write-Log "Powered on: $Name"   -Level OK } }
        'PowerOff' { if ($vm.PowerState -ne 'PoweredOff') { Stop-VM    -VM $vm -Confirm:$false | Out-Null; Write-Log "Powered off: $Name"  -Level OK } }
        'Restart'  { Restart-VM  -VM $vm -Confirm:$false | Out-Null; Write-Log "Restarted: $Name" -Level OK }
    }
}

# ─── VM Inventory Report ──────────────────────────────────────
function Export-VMReport {
    param([string]$Path)
    Write-Log "Collecting VM inventory..."
    $vms = Get-VM | Select-Object Name, PowerState, NumCpu,
        @{ N='MemoryGB';   E={ [math]::Round($_.MemoryGB, 1) } },
        @{ N='DiskGB';     E={ [math]::Round(($_ | Get-HardDisk | Measure-Object CapacityGB -Sum).Sum, 1) } },
        @{ N='GuestOS';    E={ $_.Guest.OsFullName } },
        @{ N='IPAddress';  E={ ($_.Guest.IPAddress | Where-Object { $_ -match '\d+\.\d+' }) -join ', ' } },
        @{ N='Host';       E={ $_.VMHost.Name } },
        @{ N='Datastore';  E={ ($_ | Get-Datastore).Name -join ', ' } },
        @{ N='Snapshots';  E={ (Get-Snapshot -VM $_ -ErrorAction SilentlyContinue).Count } },
        @{ N='ToolsStatus';E={ $_.ExtensionData.Guest.ToolsStatus } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $vms | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "VM report saved: $Path ($($vms.Count) VMs)"
}

# ─── Clone VM ────────────────────────────────────────────────
function Copy-VM {
    param([string]$SourceName, [string]$NewName)
    Write-Log "Cloning '$SourceName' → '$NewName'..."
    $source = Get-VM -Name $SourceName -ErrorAction Stop
    if ($PSCmdlet.ShouldProcess($NewName, "Clone from $SourceName")) {
        New-VM -VM $source -Name $NewName -Confirm:$false | Out-Null
        Write-Log "Clone created: $NewName" -Level OK
    }
}

# ─── Main ────────────────────────────────────────────────────
Connect-VCenter

switch ($Action) {
    'Provision'      { New-VMFromTemplate -Name $VMName -Template $TemplateName -Datastore $DatastoreName `
                           -Cluster $ClusterName -Network $NetworkName -Folder $FolderName `
                           -CPU $CPUCount -MemGB $MemoryGB -DiskSizeGB $DiskGB }
    'Decommission'   { Remove-VMSafely -Name $VMName }
    'Snapshot'       { New-VMSnapshot -Name $VMName -SnapName $SnapshotName }
    'RemoveSnapshot' { Remove-VMSnapshot -Name $VMName -SnapName $SnapshotName }
    'PowerOn'        { Set-VMPower -Name $VMName -State 'PowerOn' }
    'PowerOff'       { Set-VMPower -Name $VMName -State 'PowerOff' }
    'Restart'        { Set-VMPower -Name $VMName -State 'Restart' }
    'Report'         { Export-VMReport -Path $OutputPath }
    'Clone'          { Copy-VM -SourceName $VMName -NewName "$VMName-clone" }
}

Disconnect-VIServer -Server * -Confirm:$false
Write-Log "Disconnected from vCenter. Done."
