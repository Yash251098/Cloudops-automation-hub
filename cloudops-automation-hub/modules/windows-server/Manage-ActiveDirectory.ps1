# =============================================================
# CloudOps Automation Hub
# Module  : windows-server
# Script  : Manage-ActiveDirectory.ps1
# Purpose : Automate AD user lifecycle (onboard/offboard),
#           OU management, group assignments, GPO reporting,
#           and stale account cleanup
# =============================================================

#Requires -Modules ActiveDirectory, GroupPolicy

[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [ValidateSet('OnboardUser','OffboardUser','ResetPassword','MoveToOU',
                 'AddToGroup','RemoveFromGroup','GPOReport','StaleAccountReport',
                 'BulkOnboard','UnlockAccount','ExpiredPasswordReport')]
    [string]$Action,

    [Parameter()] [string]$SamAccountName,
    [Parameter()] [string]$FirstName,
    [Parameter()] [string]$LastName,
    [Parameter()] [string]$Department,
    [Parameter()] [string]$Title,
    [Parameter()] [string]$Manager,
    [Parameter()] [string]$TargetOU,
    [Parameter()] [string]$GroupName,
    [Parameter()] [string]$CsvPath,
    [Parameter()] [int]$StaleDays      = 90,
    [Parameter()] [string]$OutputPath  = ".\reports\ad-$(Get-Date -Format 'yyyyMMdd').csv",
    [Parameter()] [string]$Domain      = $env:USERDNSDOMAIN
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $col = @{ INFO='Cyan'; OK='Green'; WARN='Yellow'; ERROR='Red' }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $Message" -ForegroundColor $col[$Level]
}

# ─── Generate Temp Password ───────────────────────────────────
function New-TempPassword {
    $chars = 'ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789!@#$'
    -join ((1..14) | ForEach-Object { $chars[(Get-Random -Max $chars.Length)] })
}

# ─── Onboard User ────────────────────────────────────────────
function New-ADUserOnboard {
    param(
        [string]$First, [string]$Last, [string]$Dept,
        [string]$JobTitle, [string]$Mgr, [string]$OU
    )
    $sam   = ($First[0] + $Last).ToLower() -replace '[^a-z0-9]', ''
    $upn   = "$sam@$Domain"
    $pass  = New-TempPassword
    $secPass = ConvertTo-SecureString $pass -AsPlainText -Force

    Write-Log "Onboarding user: $First $Last ($sam)"

    $params = @{
        SamAccountName        = $sam
        UserPrincipalName     = $upn
        GivenName             = $First
        Surname               = $Last
        DisplayName           = "$First $Last"
        Name                  = "$First $Last"
        Department            = $Dept
        Title                 = $JobTitle
        AccountPassword       = $secPass
        ChangePasswordAtLogon = $true
        Enabled               = $true
        Path                  = $OU
    }
    if ($Mgr) { $params['Manager'] = (Get-ADUser -Filter "SamAccountName -eq '$Mgr'").DistinguishedName }

    if ($PSCmdlet.ShouldProcess($sam, "Create AD user")) {
        New-ADUser @params
        Write-Log "AD user created: $sam | UPN: $upn | TempPass: $pass" -Level OK

        # Create home directory
        $homeDir = "\\$env:COMPUTERNAME\Users\$sam"
        if (-not (Test-Path $homeDir)) {
            New-Item -ItemType Directory -Path $homeDir -Force | Out-Null
            $acl = Get-Acl $homeDir
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                "$Domain\$sam", 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
            $acl.SetAccessRule($rule)
            Set-Acl -Path $homeDir -AclObject $acl
            Write-Log "Home directory created: $homeDir"
        }
    }
    return $sam
}

# ─── Offboard User ───────────────────────────────────────────
function Remove-ADUserOffboard {
    param([string]$Sam)
    Write-Log "Offboarding user: $Sam"
    $user = Get-ADUser -Identity $Sam -Properties MemberOf, DistinguishedName -ErrorAction Stop

    if ($PSCmdlet.ShouldProcess($Sam, "Offboard AD user")) {
        # Disable account
        Disable-ADAccount -Identity $Sam
        Write-Log "Account disabled: $Sam"

        # Remove from all groups (keep Domain Users)
        $user.MemberOf | ForEach-Object {
            Remove-ADGroupMember -Identity $_ -Members $Sam -Confirm:$false
        }
        Write-Log "Removed from all security groups."

        # Move to Disabled OU
        $disabledOU = "OU=Disabled,DC=$($Domain.Replace('.', ',DC='))"
        Move-ADObject -Identity $user.DistinguishedName -TargetPath $disabledOU -ErrorAction SilentlyContinue
        Write-Log "Moved to Disabled OU."

        # Set description with offboard date
        Set-ADUser -Identity $Sam -Description "OFFBOARDED: $(Get-Date -Format 'yyyy-MM-dd')"
        Write-Log "User '$Sam' offboarded successfully." -Level OK
    }
}

# ─── Bulk Onboard from CSV ────────────────────────────────────
# CSV: FirstName,LastName,Department,Title,Manager,TargetOU,Groups
function Invoke-BulkOnboard {
    param([string]$Path)
    $rows = Import-Csv -Path $Path
    Write-Log "Processing $($rows.Count) users for bulk onboard..."
    foreach ($r in $rows) {
        try {
            $sam = New-ADUserOnboard -First $r.FirstName -Last $r.LastName `
                -Dept $r.Department -JobTitle $r.Title -Mgr $r.Manager -OU $r.TargetOU
            # Add to specified groups
            if ($r.Groups) {
                $r.Groups.Split(';') | ForEach-Object {
                    Add-ADGroupMember -Identity $_.Trim() -Members $sam -ErrorAction SilentlyContinue
                    Write-Log "Added $sam to group: $_"
                }
            }
        } catch {
            Write-Log "Failed for $($r.FirstName) $($r.LastName): $($_.Exception.Message)" -Level ERROR
        }
    }
}

# ─── Reset Password ───────────────────────────────────────────
function Reset-UserPassword {
    param([string]$Sam)
    $newPass = New-TempPassword
    $secPass = ConvertTo-SecureString $newPass -AsPlainText -Force
    if ($PSCmdlet.ShouldProcess($Sam, "Reset password")) {
        Set-ADAccountPassword -Identity $Sam -NewPassword $secPass -Reset
        Set-ADUser -Identity $Sam -ChangePasswordAtLogon $true
        Write-Log "Password reset for $Sam. TempPass: $newPass" -Level OK
    }
}

# ─── Unlock Account ───────────────────────────────────────────
function Unlock-ADUserAccount {
    param([string]$Sam)
    $user = Get-ADUser -Identity $Sam -Properties LockedOut
    if ($user.LockedOut) {
        if ($PSCmdlet.ShouldProcess($Sam, "Unlock account")) {
            Unlock-ADAccount -Identity $Sam
            Write-Log "Account unlocked: $Sam" -Level OK
        }
    } else {
        Write-Log "Account is not locked: $Sam" -Level WARN
    }
}

# ─── Move to OU ───────────────────────────────────────────────
function Move-UserToOU {
    param([string]$Sam, [string]$OU)
    $user = Get-ADUser -Identity $Sam -ErrorAction Stop
    if ($PSCmdlet.ShouldProcess($Sam, "Move to OU: $OU")) {
        Move-ADObject -Identity $user.DistinguishedName -TargetPath $OU
        Write-Log "Moved $Sam to $OU" -Level OK
    }
}

# ─── GPO Report ───────────────────────────────────────────────
function Export-GPOReport {
    param([string]$Path)
    Write-Log "Generating GPO report..."
    $gpos = Get-GPO -All | Select-Object DisplayName, GpoStatus, CreationTime, ModificationTime,
        @{ N='WMIFilter';     E={ $_.WmiFilter.Name } },
        @{ N='ComputerLinks'; E={ (Get-GPOReport -Guid $_.Id -ReportType Xml | Select-Xml '//LinksTo/SOMPath').Node.InnerText -join '; ' } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $gpos | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "GPO report saved: $Path ($($gpos.Count) GPOs)"
}

# ─── Stale Account Report ─────────────────────────────────────
function Export-StaleAccountReport {
    param([string]$Path, [int]$DaysInactive)
    $cutoff = (Get-Date).AddDays(-$DaysInactive)
    Write-Log "Finding accounts inactive > $DaysInactive days (before $($cutoff.ToString('yyyy-MM-dd')))..."

    $stale = Get-ADUser -Filter { Enabled -eq $true } -Properties LastLogonDate, Department, Title |
        Where-Object { $_.LastLogonDate -lt $cutoff -or -not $_.LastLogonDate } |
        Select-Object SamAccountName, Name, Department, Title,
            @{ N='LastLogon'; E={ $_.LastLogonDate } },
            @{ N='DaysSinceLogon'; E={ if ($_.LastLogonDate) { [int]((Get-Date) - $_.LastLogonDate).TotalDays } else { 'Never' } } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $stale | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Stale accounts found: $($stale.Count). Report saved: $Path" -Level WARN
}

# ─── Expired Password Report ──────────────────────────────────
function Export-ExpiredPasswordReport {
    param([string]$Path)
    Write-Log "Finding users with expired or soon-to-expire passwords..."
    $users = Get-ADUser -Filter { Enabled -eq $true -and PasswordNeverExpires -eq $false } `
        -Properties PasswordLastSet, PasswordExpired, PasswordNeverExpires |
        Select-Object SamAccountName, Name, PasswordLastSet, PasswordExpired,
            @{ N='ExpiresOn'; E={
                $maxAge = (Get-ADDefaultDomainPasswordPolicy).MaxPasswordAge.Days
                if ($_.PasswordLastSet) { $_.PasswordLastSet.AddDays($maxAge) } else { 'Unknown' }
            } }

    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    $users | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    Write-Log "Password expiry report saved: $Path ($($users.Count) users)"
}

# ─── Main ────────────────────────────────────────────────────
switch ($Action) {
    'OnboardUser'          { New-ADUserOnboard -First $FirstName -Last $LastName `
                                -Dept $Department -JobTitle $Title -Mgr $Manager -OU $TargetOU }
    'OffboardUser'         { Remove-ADUserOffboard -Sam $SamAccountName }
    'ResetPassword'        { Reset-UserPassword -Sam $SamAccountName }
    'UnlockAccount'        { Unlock-ADUserAccount -Sam $SamAccountName }
    'MoveToOU'             { Move-UserToOU -Sam $SamAccountName -OU $TargetOU }
    'AddToGroup'           { Add-ADGroupMember -Identity $GroupName -Members $SamAccountName; Write-Log "Added $SamAccountName to $GroupName" -Level OK }
    'RemoveFromGroup'      { Remove-ADGroupMember -Identity $GroupName -Members $SamAccountName -Confirm:$false; Write-Log "Removed $SamAccountName from $GroupName" -Level OK }
    'BulkOnboard'          { Invoke-BulkOnboard -Path $CsvPath }
    'GPOReport'            { Export-GPOReport -Path $OutputPath }
    'StaleAccountReport'   { Export-StaleAccountReport -Path $OutputPath -DaysInactive $StaleDays }
    'ExpiredPasswordReport'{ Export-ExpiredPasswordReport -Path $OutputPath }
}

Write-Log "Active Directory operation completed."
