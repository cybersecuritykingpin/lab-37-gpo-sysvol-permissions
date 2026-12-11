#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy

<#
.SYNOPSIS
    Lab 37: GPO SYSVOL troubleshooting. Breaks, resets, and verifies the file half of a GPO.

.EXAMPLE
    C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
    C:\Lab\Invoke-Lab.ps1 -Action Verify
    C:\Lab\Invoke-Lab.ps1 -Action Reset
#>

param(
    [Parameter(Mandatory)]
    [ValidateSet('Reset', 'Break', 'Verify')]
    [string]$Action,

    [ValidateRange(1, 2)]
    [int]$Scenario
)

$ErrorActionPreference = 'Stop'
$expectedDomain = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.Name -ne 'DC01' -or $computer.Domain -ne $expectedDomain -or $computer.DomainRole -ne 5) {
    throw 'Run this script on DC01, the lab domain controller.'
}
if ($Action -eq 'Break' -and -not $Scenario) {
    throw 'Choose a scenario: -Scenario 1 or 2.'
}

$domain = Get-ADDomain -Identity $expectedDomain
$domainDn = $domain.DistinguishedName
$root = "OU=Corp,$domainDn"
$servers = "OU=Servers,$root"
$stateFile = 'C:\Lab\state.json'

$serverGpo = 'Corp Server Baseline'
$systemKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\System'
$caption = 'Corp Server Notice'
$oldText = 'Authorized administrators only. Every session on this server is logged.'
$newText = 'Authorized administrators only. Sessions are recorded and reviewed weekly.'
$authenticatedUsers = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-11')

$tickets = @{
    1 = @'
TICKET 1 - Banner change never reached APP01
From: Security team
Yesterday we changed the server banner text in Corp Server Baseline to "...Sessions are
recorded and reviewed weekly." APP01 still shows the old text at logon, and gpupdate on
APP01 reports an error. The GPO looks fine in Group Policy Management. Find out why APP01
can't get the new version, and fix it.
'@
    2 = @'
TICKET 2 - Group Policy errors on APP01 after a SYSVOL "cleanup"
From: Server team
Someone tidied up files in SYSVOL to save space. Now gpupdate on APP01 fails, and the new
banner text ("...Sessions are recorded and reviewed weekly.") never arrives. Corp Server
Baseline still shows every setting in Group Policy Management. Find out what's missing,
and fix it so the GPO's AD and SYSVOL halves agree.
'@
}

function Write-Pass([string]$Message) { Write-Host "PASS  $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "FAIL  $Message" -ForegroundColor Red }
function Write-Hint([string]$Message) { Write-Host "      $Message" -ForegroundColor Yellow }

function Initialize-OrganizationalUnit([string]$Name, [string]$Path) {
    $dn = "OU=$Name,$Path"
    if (-not (Get-ADOrganizationalUnit -LDAPFilter "(distinguishedName=$dn)" -SearchBase $Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $true
    }
}

function Get-GpoPaths {
    $gpo = Get-GPO -Name $serverGpo
    [pscustomobject]@{
        Gpo       = $gpo
        Folder    = "C:\Windows\SYSVOL\domain\Policies\{$($gpo.Id)}"
        Container = "CN={$($gpo.Id)},CN=Policies,CN=System,$domainDn"
    }
}

function Test-AuthenticatedUsersRead([string]$Folder) {
    $rules = (Get-Acl -Path $Folder).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])
    [bool]($rules | Where-Object {
            $_.AccessControlType -eq 'Allow' -and
            $_.IdentityReference -eq $authenticatedUsers -and
            ($_.FileSystemRights -band [System.Security.AccessControl.FileSystemRights]::ReadAndExecute) -eq
            [System.Security.AccessControl.FileSystemRights]::ReadAndExecute
        })
}

function Set-Banner([string]$Text) {
    Set-GPRegistryValue -Name $serverGpo -Key $systemKey -ValueName 'legalnoticecaption' -Type String -Value $caption | Out-Null
    Set-GPRegistryValue -Name $serverGpo -Key $systemKey -ValueName 'legalnoticetext' -Type String -Value $Text | Out-Null
}

function Invoke-App01Refresh {
    Invoke-Command -ComputerName APP01 -ScriptBlock {
        $output = gpupdate.exe /target:computer /force /wait:120
        $system = Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\System'
        [pscustomobject]@{ Output = ($output -join ' '); Text = $system.legalnoticetext; Caption = $system.legalnoticecaption }
    }
}

function Reset-Lab {
    Initialize-OrganizationalUnit 'Corp' $domainDn
    Initialize-OrganizationalUnit 'Servers' $root

    $gpo = Get-GPO -All | Where-Object DisplayName -eq $serverGpo
    if ($gpo) {
        # Rebuild the GPO so SYSVOL permissions and files are exactly as GPMC creates them.
        Remove-GPO -Guid $gpo.Id | Out-Null
    }
    New-GPO -Name $serverGpo -Comment 'Applies to computers in the Servers OU.' | Out-Null
    Set-Banner $oldText
    New-GPLink -Name $serverGpo -Target $servers -LinkEnabled Yes | Out-Null

    $app01 = Get-ADComputer -LDAPFilter '(sAMAccountName=APP01$)'
    if (-not $app01) { throw 'APP01 has no computer account. Check the join-domain Run Command.' }
    if ($app01.DistinguishedName -ne "CN=APP01,$servers") {
        Move-ADObject -Identity $app01.DistinguishedName -TargetPath $servers
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = 0 } | ConvertTo-Json)
    try {
        Invoke-App01Refresh | Out-Null
        Write-Output 'APP01 refreshed its computer policy.'
    } catch {
        Write-Warning "APP01 didn't refresh its policy now ($($_.Exception.Message)). Run gpupdate /force on APP01."
    }
    Write-Output 'Reset complete. Corp Server Baseline is healthy in AD and SYSVOL.'
}

function Invoke-Break([int]$Number) {
    Reset-Lab | Out-Null

    # The change that should reach APP01.
    Set-Banner $newText
    $paths = Get-GpoPaths

    switch ($Number) {
        1 {
            # Copy any inherited entries as explicit ones first, so every Authenticated Users entry can be removed.
            $acl = Get-Acl -Path $paths.Folder
            $acl.SetAccessRuleProtection($true, $true)
            Set-Acl -Path $paths.Folder -AclObject $acl
            $acl = Get-Acl -Path $paths.Folder
            $acl.PurgeAccessRules($authenticatedUsers)
            Set-Acl -Path $paths.Folder -AclObject $acl
        }
        2 { Remove-Item -Path (Join-Path $paths.Folder 'gpt.ini') -Force }
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = $Number } | ConvertTo-Json)
    try { Invoke-App01Refresh | Out-Null } catch { }
    Write-Output ''
    Write-Output $tickets[$Number]
    Write-Output ''
    Write-Output 'Investigate from APP01 and DC01. When you think it''s fixed, run:'
    Write-Output '  C:\Lab\Invoke-Lab.ps1 -Action Verify'
}

function Test-Lab {
    $scenario = 0
    if (Test-Path $stateFile) { $scenario = (Get-Content $stateFile -Raw | ConvertFrom-Json).Scenario }
    if ($scenario) { Write-Output "Checking scenario $scenario." }
    $failed = 0
    $paths = Get-GpoPaths

    if (Test-AuthenticatedUsersRead $paths.Folder) {
        Write-Pass 'Authenticated Users can read the GPO''s SYSVOL folder.'
    } else {
        Write-Fail 'Computers can''t read the GPO''s SYSVOL folder.'
        Write-Hint "Compare the folder's permissions with the GPO's Delegation tab in GPMC: $($paths.Folder)"
        $failed++
    }

    $gptIni = Join-Path $paths.Folder 'gpt.ini'
    $adVersion = (Get-ADObject -Identity $paths.Container -Properties versionNumber).versionNumber
    if (Test-Path $gptIni) {
        $line = Select-String -Path $gptIni -Pattern '^\s*Version\s*=\s*(\d+)' | Select-Object -First 1
        $fileVersion = if ($line) { [int]$line.Matches[0].Groups[1].Value } else { -1 }
        if ($fileVersion -eq $adVersion) {
            Write-Pass "gpt.ini exists, and its version ($fileVersion) matches AD."
        } else {
            Write-Fail "gpt.ini says version $fileVersion, but the GPO in AD is version $adVersion."
            Write-Hint 'The two halves of a GPO keep separate version numbers. They must match.'
            $failed++
        }
    } else {
        Write-Fail "gpt.ini is missing from $($paths.Folder)."
        Write-Hint 'Clients read gpt.ini first. Look at the versionNumber attribute on the GPO''s AD object.'
        $failed++
    }

    try {
        $state = Invoke-App01Refresh
    } catch {
        Write-Fail "DC01 couldn't reach APP01: $($_.Exception.Message)"
        throw 'Verification stopped. Make sure APP01 is running, then rerun Verify.'
    }

    if ($state.Caption -eq $caption -and $state.Text -eq $newText) {
        Write-Pass 'APP01 applied the new banner text.'
    } else {
        Write-Fail "APP01 still shows: ""$($state.Text)"""
        Write-Hint 'On APP01, check the System log for Group Policy errors, such as event 1058, and their error code.'
        $failed++
    }

    if ($failed -gt 0) { throw "$failed check(s) failed. Keep investigating, then rerun Verify." }
    Write-Pass 'All checks passed. The GPO is consistent in AD and SYSVOL, and APP01 applies it.'
    Write-Output 'Before you move on, write down the cause in one sentence, as you would in a ticket note.'
}

switch ($Action) {
    'Reset'  { Reset-Lab }
    'Break'  { Invoke-Break $Scenario }
    'Verify' { Test-Lab }
}
