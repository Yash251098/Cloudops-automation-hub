# =============================================================
# CloudOps Automation Hub
# Module  : windows-server
# Script  : Manage-PatchCompliance.ps1
# Purpose : Check Windows Update status, enforce patching,
#           generate compliance reports across servers
# =============================================================

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('CheckCompliance','InstallUpdates','Report','ScheduleReboot',
                 'GetPendingUpdates','CheckWSUSStatus')]
    [string]$Action,

    [Parameter()] [string[]]$ComputerNames,       # Comma-sep server list
    [Parameter()] [string]$ComputerListFile,      # Text file with one server per line
    [Parameter()] [string]$OutputPath   = ".\reports\patch-$(Get-Date -Format 'yyyyMMdd').csv",
    [Parameter()] [datetime]$RebootTime = (Get-Date).Date.AddDays(1).AddHours(2),  # 02:00 tomorrow
    [Parameter()] [switch]$CriticalOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $col[$Level]
}

# ─── Resolve Target Computers ─────────────────────────────────
function Get-TargetComputers {
    if ($ComputerNames) { return $ComputerNames }
    if ($ComputerListFile -and (Test-Path $ComputerListFile)) {
        return Get-Content $ComputerListFile | Where-Object { $_ -match '\S' }
    }
    return @($env:COMPUTERNAME)
}

# ─── Check Windows Update Compliance ─────────────────────────
function Get-UpdateCompliance {
    param([string]$Computer)
    try {
        $result = Invoke-Command -ComputerName $Computer -ScriptBlock {
            $session = New-Object -ComObject 'Microsoft.Update.Session'
            $searcher = $session.CreateUpdateSearcher()
            $updates = $searcher.Search("IsInstalled=0 AND IsHidden=0")
            $critical = ($updates.Updates | Where-Object { $_.MsrcSeverity -eq 'Critical' }).Count
            $important= ($updates.Updates | Where-Object { $_.MsrcSeverity -eq 'Important' }).Count
            $other    = $updates.Updates.Count - $critical - $important

            $lastInstall = (Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 1).InstalledOn

            [PSCustomObject]@{
                Computer        = $env:COMPUTERNAME
                PendingTotal    = $updates.Updates.Count
                Critical        = $critical
                Important       = $important
                Other           = $other
                LastPatchDate   = $lastInstall
                RebootRequired  = Test-Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired"
                OSVersion       = (Get-WmiObject Win32_OperatingSystem).Caption
                Compliant       = ($updates.Updates.Count -eq 0)
            }
        } -ErrorAction Stop
        return $result
    } catch {
        Write-Log "Failed to query $Computer: $($_.Exception.Message)" -Level ERROR
        return [PSCustomObject]@{ Computer=$Computer; PendingTotal='ERROR'; Compliant=$false }
    }
}

# ─── Install Updates Remotely ─────────────────────────────────
function Install-ServerUpdates {
    param([string]$Computer, [switch]$CritOnly)
    Write-Log "Installing updates on $Computer (CriticalOnly=$CritOnly)..."

    if ($PSCmdlet.ShouldProcess($Computer, "Install Windows Updates")) {
        Invoke-Command -ComputerName $Computer -ScriptBlock {
            param([bool]$CriticalOnly)
            $session  = New-Object -ComObject 'Microsoft.Update.Session'
            $searcher = $session.CreateUpdateSearcher()
            $results  = $searcher.Search("IsInstalled=0 AND IsHidden=0")

            $toInstall = if ($CriticalOnly) {
                $results.Updates | Where-Object { $_.MsrcSeverity -eq 'Critical' }
            } else {
                $results.Updates
            }

            if ($toInstall.Count -eq 0) {
                Write-Output "No updates to install."
                return
            }

            $collection = New-Object -ComObject 'Microsoft.Update.UpdateColl'
            $toInstall | ForEach-Object { $collection.Add($_) | Out-Null }

            $downloader = $session.CreateUpdateDownloader()
            $downloader.Updates = $collection
            $downloader.Download() | Out-Null

            $installer = $session.CreateUpdateInstaller()
            $installer.Updates = $collection
            $installResult = $installer.Install()
            Write-Output "Installed $($collection.Count) updates. ResultCode: $($installResult.ResultCode)"
        } -ArgumentList $CritOnly.IsPresent
        Write-Log "Update installation triggered on $Computer." -Level OK
    }
}

# ─── Get Pending Updates List ─────────────────────────────────
function Get-PendingUpdates {
    param([string]$Computer)
    Write-Log "Fetching pending updates for $Computer..."
    $updates = Invoke-Command -ComputerName $Computer -ScriptBlock {
        $session  = New-Object -ComObject 'Microsoft.Update.Session'
        $searcher = $session.CreateUpdateSearcher()
        $results  = $searcher.Search("IsInstalled=0 AND IsHidden=0")
        $results.Updates | Select-Object Title,
            @{ N='KB';       E={ ($_.KBArticleIDs -join ', ') } },
            @{ N='Severity'; E={ $_.MsrcSeverity } },
            @{ N='Size';     E={ "$([math]::Round($_.MaxDownloadSize / 1MB, 1)) MB" } }
    }
    $updates | Format-Table -AutoSize
}

# ─── Schedule Reboot ─────────────────────────────────────────
function Set-ScheduledReboot {
    param([string]$Computer, [datetime]$Time)
    Write-Log "Scheduling reboot on $Computer at $($Time.ToString('yyyy-MM-dd HH:mm'))..."
    if ($PSCmdlet.ShouldProcess($Computer, "Schedule reboot at $Time")) {
        Invoke-Command -ComputerName $Computer -ScriptBlock {
            param([datetime]$RebootTime)
            $delay = [int]($RebootTime - (Get-Date)).TotalSeconds
            if ($delay -lt 0) { Write-Output "Reboot time is in the past."; return }
            shutdown.exe /r /t $delay /c "CloudOps Automation Hub: Scheduled maintenance reboot"
            Write-Output "Reboot scheduled in $delay seconds ($RebootTime)"
        } -ArgumentList $Time
        Write-Log "Reboot scheduled on $Computer." -Level OK
    }
}

# ─── Check WSUS Connectivity ──────────────────────────────────
function Test-WSUSStatus {
    param([string]$Computer)
    Invoke-Command -ComputerName $Computer -ScriptBlock {
        $wsusServer = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate" `
            -ErrorAction SilentlyContinue).WUServer
        $lastSearch = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\Results\Detect" `
            -ErrorAction SilentlyContinue).LastSuccessTime
        [PSCustomObject]@{
            Computer    = $env:COMPUTERNAME
            WSUSServer  = $wsusServer ?? 'Not configured (using WU)'
            LastDetect  = $lastSearch
            AUEnabled   = (Get-Service -Name wuauserv).Status
        }
    }
}

# ─── Full Compliance Report ───────────────────────────────────
function Export-ComplianceReport {
    param([string]$Path)
    $computers = Get-TargetComputers
    Write-Log "Running patch compliance check on $($computers.Count) servers..."

    $results = $computers | ForEach-Object {
        Write-Log "Checking: $_"
        Get-UpdateCompliance -Computer $_
    }

    $compliant   = ($results | Where-Object { $_.Compliant }).Count
    $nonCompliant= ($results | Where-Object { -not $_.Compliant }).Count
    $withCritical= ($results | Where-Object { $_.Critical -gt 0 }).Count

    Write-Log "--- Summary ---"
    Write-Log "Total Servers  : $($computers.Count)"
    Write-Log "Compliant      : $compliant" -Level OK
    Write-Log "Non-Compliant  : $nonCompliant" -Level WARN
    Write-Log "With Critical  : $withCritical" -Level ERROR

    $results | Format-Table Computer, PendingTotal, Critical, Important, LastPatchDate, Compliant -AutoSize
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $results | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Compliance report saved: $Path"
}

# ─── Main ────────────────────────────────────────────────────
$targets = Get-TargetComputers

switch ($Action) {
    'CheckCompliance'  { Export-ComplianceReport -Path $OutputPath }
    'InstallUpdates'   {
        $targets | ForEach-Object { Install-ServerUpdates -Computer $_ -CritOnly:$CriticalOnly }
    }
    'GetPendingUpdates'{ $targets | ForEach-Object { Get-PendingUpdates -Computer $_ } }
    'ScheduleReboot'   { $targets | ForEach-Object { Set-ScheduledReboot -Computer $_ -Time $RebootTime } }
    'Report'           { Export-ComplianceReport -Path $OutputPath }
    'CheckWSUSStatus'  { $targets | ForEach-Object { Test-WSUSStatus -Computer $_ } | Format-Table -AutoSize }
}

Write-Log "Patch management operation completed."
