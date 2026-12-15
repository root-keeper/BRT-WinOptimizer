#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Reproducible Windows 11 acceptance scenarios for BRT WinOptimizer.
.DESCRIPTION
    Runs against a disposable, checkpointed VM. Every scenario works in a fresh
    temporary copy of the project. Independent Windows providers are used to
    verify the real system state; the application's own exit codes are not
    trusted as the only evidence. See docs/WINDOWS-VALIDATION.md.
#>
[CmdletBinding()]
param(
    [string]$WorkRoot = 'C:\BRTLab\Validation',
    [string]$ResultPath = 'C:\BRTLab\WindowsValidationResult.txt',
    [switch]$SkipCapability,
    [switch]$SkipOptionalFeature,
    [switch]$IncludeAppx
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$SourceRoot = Split-Path $PSScriptRoot -Parent
$PowerShellExe = (Get-Process -Id $PID).Path
$script:Results = New-Object System.Collections.ArrayList
$script:ConsoleSid = $null

function Add-Result {
    param([string]$Name, [bool]$Passed, [string]$Detail = '')
    $entry = [PSCustomObject]@{ Name = $Name; Passed = $Passed; Detail = $Detail }
    [void]$script:Results.Add($entry)
    $status = if ($Passed) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1} - {2}" -f $status, $Name, $Detail)
}

function Read-JsonFile([string]$Path) {
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Write-JsonFile([string]$Path, $Data) {
    $json = $Data | ConvertTo-Json -Depth 15
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($true)))
}

function Get-ConsoleSid {
    if ($script:ConsoleSid) { return $script:ConsoleSid }
    $consoleUser = (Get-CimInstance Win32_ComputerSystem).UserName
    if (-not $consoleUser) { return $null }
    try {
        $script:ConsoleSid = (New-Object System.Security.Principal.NTAccount($consoleUser)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    } catch {
        return $null
    }
    return $script:ConsoleSid
}

function New-WorkCopy([string]$Name) {
    if (-not (Test-Path -LiteralPath $WorkRoot)) {
        $null = New-Item -ItemType Directory -Path $WorkRoot -Force
    }
    $dest = Join-Path $WorkRoot ($Name + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $dest
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'scripts') -Destination $dest -Recurse
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'WinOptimizer') -Destination $dest -Recurse
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'components.json') -Destination $dest
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'components.example.json') -Destination $dest
    return $dest
}

function Set-ComponentAction([string]$Work, [string]$Id, [string]$Action) {
    $path = Join-Path $Work 'components.json'
    $config = Read-JsonFile $path
    $components = @($config.components)
    $found = $false
    foreach ($component in $components) {
        if ($component.id -eq $Id) {
            $component.action = $Action
            $found = $true
        }
    }
    if (-not $found) { throw "Component not found: $Id" }
    $config.components = $components
    Write-JsonFile $path $config
}

function Add-TestComponent([string]$Work, $Component) {
    $path = Join-Path $Work 'components.json'
    $config = Read-JsonFile $path
    $components = @($config.components)
    $components += $Component
    $config.components = $components
    Write-JsonFile $path $config
}

function Invoke-ChildScript([string]$Work, [string]$ScriptName, [string[]]$Arguments = @()) {
    $childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Work ('scripts\' + $ScriptName)))
    if ($Arguments -and $Arguments.Count -gt 0) { $childArgs += $Arguments }
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $PowerShellExe @childArgs 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPreference
    }
    return [PSCustomObject]@{ Output = $output; ExitCode = $exitCode }
}

function Get-JournalInfo([string]$Work) {
    $log = Join-Path $Work 'applied_changes.jsonl'
    if (-not (Test-Path -LiteralPath $log)) {
        return [PSCustomObject]@{ Exists = $false; LineCount = 0; Records = @() }
    }
    $lines = @(Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_.Trim().Length -gt 0 })
    $records = @()
    foreach ($line in $lines) {
        try { $records += ($line | ConvertFrom-Json) } catch { }
    }
    return [PSCustomObject]@{ Exists = $true; LineCount = $lines.Count; Records = $records }
}

function Get-RegistryProbeIndependent([string]$Hive, [string]$Path, [string]$Name) {
    $base = $null
    $full = $null
    if ($Hive -eq 'HKLM') {
        $base = [Microsoft.Win32.Registry]::LocalMachine
        $full = $Path
    } elseif ($Hive -eq 'HKCU') {
        $sid = Get-ConsoleSid
        if (-not $sid) { return @{ KeyExists = $false; Exists = $false; Error = 'No console SID' } }
        $base = [Microsoft.Win32.Registry]::Users
        $full = $sid + '\' + $Path
    } else {
        return @{ KeyExists = $false; Exists = $false; Error = 'Unsupported hive' }
    }
    $key = $null
    try {
        $key = $base.OpenSubKey($full, $false)
        if ($null -eq $key) { return @{ KeyExists = $false; Exists = $false } }
        if ($key.GetValueNames() -notcontains $Name) { return @{ KeyExists = $true; Exists = $false } }
        $kind = $key.GetValueKind($Name).ToString()
        $value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        return @{ KeyExists = $true; Exists = $true; Kind = $kind; Value = $value }
    } catch {
        return @{ KeyExists = $false; Exists = $false; Error = $_.Exception.Message }
    } finally {
        if ($key) { $key.Close() }
    }
}

function Format-RegistryProbe($Probe) {
    if (-not $Probe.Exists) {
        if ($Probe.KeyExists) { return 'missing' }
        return 'no-key'
    }
    $value = $Probe.Value
    if ($value -is [byte[]]) { $value = [Convert]::ToBase64String($value) }
    if ($value -is [array]) { $value = ($value -join '|') }
    return ([string]$Probe.Kind + ':' + [string]$value)
}

function Get-ServiceProbeIndependent([string]$Name) {
    $keyPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\' + $Name
    if (-not (Test-Path -LiteralPath $keyPath)) { return 'Absent' }
    $item = Get-ItemProperty -LiteralPath $keyPath -ErrorAction SilentlyContinue
    $start = if ($null -ne $item.Start) { [int]$item.Start } else { -1 }
    $delayed = if ($null -ne $item.DelayedAutoStart) { [int]$item.DelayedAutoStart } else { 0 }
    $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
    $status = if ($service) { [string]$service.Status } else { 'Unknown' }
    return ('Start=' + $start + ';Delayed=' + $delayed + ';Status=' + $status)
}

function Format-TaskProbe([string]$PathString, [hashtable]$TaskMap) {
    $match = [regex]::Match($PathString, '^(.*)\\([^\\]+)$')
    if ($match.Success) {
        $parent = $match.Groups[1].Value
        $taskName = $match.Groups[2].Value
        $taskPath = if ($parent -eq '') { '\' } else { $parent + '\' }
    } else {
        $taskPath = '\'
        $taskName = $PathString
    }
    $key = $taskPath + $taskName
    if ($TaskMap.ContainsKey($key)) { return ($taskName + '=' + $TaskMap[$key]) }
    return ($taskName + '=Absent')
}

function Get-ResourceFingerprint([string]$Work, [string[]]$Ids) {
    $config = Read-JsonFile (Join-Path $Work 'components.json')
    $components = @($config.components)
    if (-not $Ids -or $Ids.Count -eq 0) {
        $Ids = @($components | ForEach-Object { $_.id })
    }
    $selected = @($components | Where-Object { $Ids -contains $_.id } | Sort-Object id)
    $automationTypes = @($selected | ForEach-Object { $_.automation })
    $appxAll = @()
    if ($automationTypes -contains 'Appx') {
        $appxAll = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue)
    }
    $taskMap = @{}
    if ($automationTypes -contains 'ScheduledTask') {
        foreach ($task in @(Get-ScheduledTask -ErrorAction SilentlyContinue)) {
            $taskMap[($task.TaskPath + $task.TaskName)] = [string]$task.State
        }
    }
    $featureMap = @{}
    if ($automationTypes -contains 'OptionalFeature') {
        foreach ($feature in @(Get-WindowsOptionalFeature -Online -ErrorAction SilentlyContinue)) {
            $featureMap[$feature.FeatureName] = [string]$feature.State
        }
    }
    $capMap = @{}
    if ($automationTypes -contains 'Capability') {
        foreach ($capability in @(Get-WindowsCapability -Online -ErrorAction SilentlyContinue)) {
            $capMap[$capability.Name] = [string]$capability.State
        }
    }
    $result = [ordered]@{}
    foreach ($component in $selected) {
        $state = ''
        switch ($component.automation) {
            'Appx' {
                $versions = @($appxAll | Where-Object { $_.Name -eq $component.payload.package_name } | Sort-Object Version | ForEach-Object { [string]$_.Version })
                if ($versions.Count -eq 0) { $state = 'Absent' } else { $state = ($versions -join ',') }
            }
            'Service' {
                $state = Get-ServiceProbeIndependent ([string]$component.payload.service_name)
            }
            'ScheduledTask' {
                $parts = @()
                foreach ($taskPath in @($component.payload.task_paths)) {
                    $parts += (Format-TaskProbe $taskPath $taskMap)
                }
                $state = ($parts -join ';')
            }
            'Registry' {
                $vals = @()
                foreach ($value in @($component.payload.values)) {
                    $probe = Get-RegistryProbeIndependent -Hive $value.hive -Path $value.path -Name $value.name
                    $vals += ($value.name + '=' + (Format-RegistryProbe $probe))
                }
                $state = ($vals -join ';')
            }
            'OptionalFeature' {
                $name = [string]$component.payload.feature_name
                if ($featureMap.ContainsKey($name)) { $state = [string]$featureMap[$name] } else { $state = 'Absent' }
            }
            'Capability' {
                $name = [string]$component.payload.feature_name
                if ($capMap.ContainsKey($name)) { $state = [string]$capMap[$name] } else { $state = 'Absent' }
            }
            default { $state = 'unmanaged' }
        }
        $result[$component.id] = $state
    }
    return $result
}

function Test-FingerprintEqual($A, $B) {
    if ($A.Count -ne $B.Count) { return $false }
    foreach ($key in $A.Keys) {
        if (-not $B.Contains($key)) { return $false }
        $left = $A[$key] | ConvertTo-Json -Depth 5 -Compress
        $right = $B[$key] | ConvertTo-Json -Depth 5 -Compress
        if ($left -ne $right) { return $false }
    }
    return $true
}

function Write-JournalLines([string]$Path, [object[]]$Records) {
    $lines = @($Records | ForEach-Object { $_ | ConvertTo-Json -Depth 12 -Compress })
    [System.IO.File]::WriteAllLines($Path, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
}

function New-RegistryTestComponent([string]$Id, [string]$ValueName, [int]$Value) {
    return [PSCustomObject]@{
        id = $Id
        name = 'Validation Registry'
        subsystem = 'Test'
        type = 'Test'
        automation = 'Registry'
        action = 'CONFIGURE'
        confidence = 'High'
        reversible = $true
        side_effects = @('Validation key only')
        depends_on = @()
        note = 'Validation-only registry component.'
        payload = @{ values = @(@{ hive = 'HKCU'; path = 'Software\BRTWinOptimizerValidation'; name = $ValueName; type = 'REG_DWORD'; value = $Value }) }
    }
}

function Set-ValidationRegistryValue([string]$Name, [int]$Value) {
    $sid = Get-ConsoleSid
    $key = [Microsoft.Win32.Registry]::Users.CreateSubKey($sid + '\Software\BRTWinOptimizerValidation')
    try {
        $key.SetValue($Name, $Value, [Microsoft.Win32.RegistryValueKind]::DWord)
    } finally {
        $key.Close()
    }
}

function Clear-ValidationRegistry {
    $sid = Get-ConsoleSid
    try {
        [Microsoft.Win32.Registry]::Users.DeleteSubKeyTree($sid + '\Software\BRTWinOptimizerValidation', $false)
    } catch { }
}

$registryTarget = 'HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
$serviceTarget = 'stisvc'
$taskTarget = '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator'
$featureTarget = 'Printing-Foundation-InternetPrinting-Client'
$capabilityTarget = 'Language.OCR~~~en-US~0.0.1.0'

# 1. Default KEEP profile: audit, preview and no-op apply.
try {
    $work = New-WorkCopy 'keep'
    $before = Get-ResourceFingerprint $work @()
    $run = Invoke-ChildScript $work 'Analyze.ps1'
    Add-Result 'Keep: Analyze default profile' ($run.ExitCode -eq 0 -and (Test-Path -LiteralPath (Join-Path $work 'analyze_report.txt'))) ('exit=' + $run.ExitCode)
    $preview = Invoke-ChildScript $work 'Apply.ps1' @('-WhatIf')
    $afterPreview = Get-ResourceFingerprint $work @()
    $journal = Get-JournalInfo $work
    Add-Result 'Keep: Apply -WhatIf changes nothing' ($preview.ExitCode -eq 0 -and (Test-FingerprintEqual $before $afterPreview) -and -not $journal.Exists) ('exit=' + $preview.ExitCode)
    $apply = Invoke-ChildScript $work 'Apply.ps1'
    $afterApply = Get-ResourceFingerprint $work @()
    $journal = Get-JournalInfo $work
    Add-Result 'Keep: Apply default profile is a no-op' ($apply.ExitCode -eq 0 -and (Test-FingerprintEqual $before $afterApply) -and -not $journal.Exists) ('exit=' + $apply.ExitCode)
} catch {
    Add-Result 'Keep scenario' $false $_.Exception.Message
}

# 2. WhatIf on a selected registry component.
try {
    $work = New-WorkCopy 'whatif-registry'
    Set-ComponentAction $work $registryTarget 'CONFIGURE'
    $before = Get-ResourceFingerprint $work @($registryTarget)
    $run = Invoke-ChildScript $work 'Apply.ps1' @('-WhatIf')
    $after = Get-ResourceFingerprint $work @($registryTarget)
    $journal = Get-JournalInfo $work
    Add-Result 'Registry: Apply -WhatIf creates no value or journal' ($run.ExitCode -eq 0 -and (Test-FingerprintEqual $before $after) -and -not $journal.Exists) ('exit=' + $run.ExitCode + '; state=' + $after[$registryTarget])
} catch {
    Add-Result 'Registry WhatIf scenario' $false $_.Exception.Message
}

# 3. Registry round trip.
try {
    $work = New-WorkCopy 'registry'
    Set-ComponentAction $work $registryTarget 'CONFIGURE'
    $before = Get-ResourceFingerprint $work @($registryTarget)
    if ($before[$registryTarget] -notmatch '^SubscribedContent-338387Enabled=missing$') {
        Add-Result 'Registry: clean precondition' $false ('Unexpected initial state: ' + $before[$registryTarget])
    } else {
        $apply = Invoke-ChildScript $work 'Apply.ps1'
        $afterApply = Get-ResourceFingerprint $work @($registryTarget)
        $journal = Get-JournalInfo $work
        $prepared = @($journal.Records | Where-Object { $_.event -eq 'prepared' })
        $resultRecords = @($journal.Records | Where-Object { $_.event -eq 'result' })
        Add-Result 'Registry: Apply writes value and prepared/result records' ($apply.ExitCode -eq 0 -and $afterApply[$registryTarget] -match '^SubscribedContent-338387Enabled=DWord:0$' -and $journal.LineCount -eq 2 -and $prepared.Count -eq 1 -and $resultRecords.Count -eq 1 -and $resultRecords[0].status -eq 'applied') ('exit=' + $apply.ExitCode + '; state=' + $afterApply[$registryTarget] + '; lines=' + $journal.LineCount)

        $again = Invoke-ChildScript $work 'Apply.ps1'
        $journalAgain = Get-JournalInfo $work
        $afterAgain = Get-ResourceFingerprint $work @($registryTarget)
        Add-Result 'Registry: second Apply is idempotent' ($again.ExitCode -eq 0 -and $journalAgain.LineCount -eq 2 -and $afterAgain[$registryTarget] -eq $afterApply[$registryTarget]) ('exit=' + $again.ExitCode + '; lines=' + $journalAgain.LineCount)

        $audit = Invoke-ChildScript $work 'Analyze.ps1'
        $report = Get-Content -LiteralPath (Join-Path $work 'analyze_report.txt') -Raw -Encoding UTF8
        Add-Result 'Registry: Analyze reports compliance after Apply' ($audit.ExitCode -eq 0 -and $report -notmatch [regex]::Escape('(' + $registryTarget + ') -')) ('exit=' + $audit.ExitCode)

        $preview = Invoke-ChildScript $work 'Restore.ps1' @('-WhatIf')
        $journalPreview = Get-JournalInfo $work
        $afterPreview = Get-ResourceFingerprint $work @($registryTarget)
        Add-Result 'Registry: Restore -WhatIf changes nothing' ($preview.ExitCode -eq 0 -and $afterPreview[$registryTarget] -match 'DWord:0' -and $journalPreview.LineCount -eq 2) ('state=' + $afterPreview[$registryTarget])

        $restore = Invoke-ChildScript $work 'Restore.ps1'
        $afterRestore = Get-ResourceFingerprint $work @($registryTarget)
        $journalRestore = Get-JournalInfo $work
        Add-Result 'Registry: Restore removes the new value' ($restore.ExitCode -eq 0 -and (Test-FingerprintEqual $before $afterRestore) -and $journalRestore.LineCount -eq 2) ('exit=' + $restore.ExitCode + '; state=' + $afterRestore[$registryTarget])
    }
} catch {
    Add-Result 'Registry scenario' $false $_.Exception.Message
}

# 4. Service round trip.
try {
    $work = New-WorkCopy 'service'
    Set-ComponentAction $work $serviceTarget 'DISABLE'
    $before = Get-ResourceFingerprint $work @($serviceTarget)
    if ($before[$serviceTarget] -notmatch '^Start=3;Delayed=0;Status=') {
        Add-Result 'Service: clean precondition' $false ('Unexpected initial state: ' + $before[$serviceTarget])
    } else {
        $apply = Invoke-ChildScript $work 'Apply.ps1'
        $afterApply = Get-ResourceFingerprint $work @($serviceTarget)
        $journal = Get-JournalInfo $work
        Add-Result 'Service: Apply disables the service' ($apply.ExitCode -eq 0 -and $afterApply[$serviceTarget] -match '^Start=4;' -and $journal.LineCount -eq 2) ('exit=' + $apply.ExitCode + '; state=' + $afterApply[$serviceTarget] + '; lines=' + $journal.LineCount)
        $again = Invoke-ChildScript $work 'Apply.ps1'
        $journalAgain = Get-JournalInfo $work
        Add-Result 'Service: second Apply is idempotent' ($again.ExitCode -eq 0 -and $journalAgain.LineCount -eq 2) ('exit=' + $again.ExitCode + '; lines=' + $journalAgain.LineCount)
        $preview = Invoke-ChildScript $work 'Restore.ps1' @('-WhatIf')
        $afterPreview = Get-ResourceFingerprint $work @($serviceTarget)
        Add-Result 'Service: Restore -WhatIf changes nothing' ($preview.ExitCode -eq 0 -and $afterPreview[$serviceTarget] -eq $afterApply[$serviceTarget]) ('state=' + $afterPreview[$serviceTarget])
        $restore = Invoke-ChildScript $work 'Restore.ps1'
        $afterRestore = Get-ResourceFingerprint $work @($serviceTarget)
        $journalRestore = Get-JournalInfo $work
        Add-Result 'Service: Restore returns the previous startup type' ($restore.ExitCode -eq 0 -and (Test-FingerprintEqual $before $afterRestore) -and $journalRestore.LineCount -eq 2) ('exit=' + $restore.ExitCode + '; state=' + $afterRestore[$serviceTarget])
    }
} catch {
    Add-Result 'Service scenario' $false $_.Exception.Message
}

# 5. Scheduled task round trip with a two-path component.
try {
    $work = New-WorkCopy 'task'
    Set-ComponentAction $work $taskTarget 'DISABLE'
    $before = Get-ResourceFingerprint $work @($taskTarget)
    if ($before[$taskTarget] -notmatch 'Consolidator=Ready;UsbCeip=Ready') {
        Add-Result 'ScheduledTask: clean precondition' $false ('Unexpected initial state: ' + $before[$taskTarget])
    } else {
        $apply = Invoke-ChildScript $work 'Apply.ps1'
        $afterApply = Get-ResourceFingerprint $work @($taskTarget)
        $journal = Get-JournalInfo $work
        $prepared = @($journal.Records | Where-Object { $_.event -eq 'prepared' })
        Add-Result 'ScheduledTask: Apply disables both tasks' ($apply.ExitCode -eq 0 -and $afterApply[$taskTarget] -match 'Consolidator=Disabled;UsbCeip=Disabled' -and $journal.LineCount -eq 4 -and $prepared.Count -eq 2) ('exit=' + $apply.ExitCode + '; state=' + $afterApply[$taskTarget] + '; lines=' + $journal.LineCount)
        $again = Invoke-ChildScript $work 'Apply.ps1'
        $journalAgain = Get-JournalInfo $work
        Add-Result 'ScheduledTask: second Apply is idempotent' ($again.ExitCode -eq 0 -and $journalAgain.LineCount -eq 4) ('exit=' + $again.ExitCode + '; lines=' + $journalAgain.LineCount)
        $restore = Invoke-ChildScript $work 'Restore.ps1'
        $afterRestore = Get-ResourceFingerprint $work @($taskTarget)
        Add-Result 'ScheduledTask: Restore re-enables both tasks' ($restore.ExitCode -eq 0 -and (Test-FingerprintEqual $before $afterRestore)) ('exit=' + $restore.ExitCode + '; state=' + $afterRestore[$taskTarget])
    }
} catch {
    Add-Result 'ScheduledTask scenario' $false $_.Exception.Message
}

# 6. Optional feature round trip.
if (-not $SkipOptionalFeature) {
    try {
        $work = New-WorkCopy 'feature'
        Set-ComponentAction $work $featureTarget 'DISABLE'
        $before = Get-ResourceFingerprint $work @($featureTarget)
        if ($before[$featureTarget] -ne 'Enabled') {
            Add-Result 'OptionalFeature: clean precondition' $false ('Unexpected initial state: ' + $before[$featureTarget])
        } else {
            $apply = Invoke-ChildScript $work 'Apply.ps1'
            $afterApply = Get-ResourceFingerprint $work @($featureTarget)
            $journal = Get-JournalInfo $work
            Add-Result 'OptionalFeature: Apply disables the feature' ($apply.ExitCode -eq 0 -and $afterApply[$featureTarget] -match 'Disabled' -and $journal.LineCount -eq 2) ('exit=' + $apply.ExitCode + '; state=' + $afterApply[$featureTarget] + '; lines=' + $journal.LineCount)
            $again = Invoke-ChildScript $work 'Apply.ps1'
            $journalAgain = Get-JournalInfo $work
            Add-Result 'OptionalFeature: second Apply is idempotent' ($again.ExitCode -eq 0 -and $journalAgain.LineCount -eq 2) ('exit=' + $again.ExitCode + '; lines=' + $journalAgain.LineCount)
            $restore = Invoke-ChildScript $work 'Restore.ps1'
            $afterRestore = Get-ResourceFingerprint $work @($featureTarget)
            Add-Result 'OptionalFeature: Restore enables the feature' ($restore.ExitCode -eq 0 -and $afterRestore[$featureTarget] -eq 'Enabled') ('exit=' + $restore.ExitCode + '; state=' + $afterRestore[$featureTarget])
        }
    } catch {
        Add-Result 'OptionalFeature scenario' $false $_.Exception.Message
    }
}

# 7. Capability round trip.
if (-not $SkipCapability) {
    try {
        $work = New-WorkCopy 'capability'
        Set-ComponentAction $work $capabilityTarget 'REMOVE'
        $before = Get-ResourceFingerprint $work @($capabilityTarget)
        if ($before[$capabilityTarget] -ne 'Installed') {
            Add-Result 'Capability: clean precondition' $false ('Unexpected initial state: ' + $before[$capabilityTarget])
        } else {
            $apply = Invoke-ChildScript $work 'Apply.ps1'
            $afterApply = Get-ResourceFingerprint $work @($capabilityTarget)
            $journal = Get-JournalInfo $work
            Add-Result 'Capability: Apply removes the capability' ($apply.ExitCode -eq 0 -and $afterApply[$capabilityTarget] -match 'NotPresent|UninstallPending|Staged' -and $journal.LineCount -eq 2) ('exit=' + $apply.ExitCode + '; state=' + $afterApply[$capabilityTarget] + '; lines=' + $journal.LineCount)
            $again = Invoke-ChildScript $work 'Apply.ps1'
            $journalAgain = Get-JournalInfo $work
            Add-Result 'Capability: second Apply is idempotent' ($again.ExitCode -eq 0 -and $journalAgain.LineCount -eq 2) ('exit=' + $again.ExitCode + '; lines=' + $journalAgain.LineCount)
            $restore = Invoke-ChildScript $work 'Restore.ps1'
            $afterRestore = Get-ResourceFingerprint $work @($capabilityTarget)
            Add-Result 'Capability: Restore reinstalls the capability' ($restore.ExitCode -eq 0 -and $afterRestore[$capabilityTarget] -eq 'Installed') ('exit=' + $restore.ExitCode + '; state=' + $afterRestore[$capabilityTarget])
        }
    } catch {
        Add-Result 'Capability scenario' $false $_.Exception.Message
    }
}

# 8. Script handler: executes and is intentionally not journaled.
try {
    $work = New-WorkCopy 'script'
    $marker = Join-Path $work 'script-marker.txt'
    $scriptComponent = [PSCustomObject]@{
        id = 'brt-validation-script'
        name = 'Validation Script'
        subsystem = 'Test'
        type = 'Test'
        automation = 'Script'
        action = 'CONFIGURE'
        confidence = 'High'
        reversible = $false
        side_effects = @('Validation marker only')
        depends_on = @()
        note = 'Validation-only script component.'
        payload = @{ script_block = 'Set-Content -LiteralPath $env:BRT_VALIDATION_MARKER -Value "executed" -Encoding ASCII' }
    }
    Add-TestComponent $work $scriptComponent
    $oldMarker = $env:BRT_VALIDATION_MARKER
    $env:BRT_VALIDATION_MARKER = $marker
    try {
        $apply = Invoke-ChildScript $work 'Apply.ps1'
    } finally {
        $env:BRT_VALIDATION_MARKER = $oldMarker
    }
    $journal = Get-JournalInfo $work
    $markerText = if (Test-Path -LiteralPath $marker) { (Get-Content -LiteralPath $marker -Raw -Encoding ASCII).Trim() } else { '' }
    Add-Result 'Script: Apply executes the script without a rollback record' ($apply.ExitCode -eq 0 -and $markerText -eq 'executed' -and -not $journal.Exists) ('exit=' + $apply.ExitCode + '; marker=' + $markerText)
    if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force }
} catch {
    Add-Result 'Script scenario' $false $_.Exception.Message
}


# 9. Incomplete prepared operation recovery.
try {
    $work = New-WorkCopy 'incomplete'
    Clear-ValidationRegistry
    Set-ValidationRegistryValue 'Probe' 1
    $preparedRecord = [ordered]@{
        schema = 2
        event = 'prepared'
        session = 's-validation-incomplete'
        operation_id = 'validation-incomplete-op'
        automation = 'Registry'
        locator = @{ hive = 'HKCU'; path = 'Software\BRTWinOptimizerValidation'; name = 'Probe'; type = 'DWord'; sid = (Get-ConsoleSid) }
        before = $null
        after = 1
        timestamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    Write-JournalLines (Join-Path $work 'applied_changes.jsonl') @($preparedRecord)
    $restore = Invoke-ChildScript $work 'Restore.ps1'
    $probe = Get-RegistryProbeIndependent -Hive 'HKCU' -Path 'Software\BRTWinOptimizerValidation' -Name 'Probe'
    Add-Result 'Recovery: prepared-only operation reconciles the current state' ($restore.ExitCode -eq 0 -and -not $probe.Exists) ('exit=' + $restore.ExitCode + '; exists=' + $probe.Exists)

    Clear-ValidationRegistry
    $work2 = New-WorkCopy 'incomplete-noop'
    Write-JournalLines (Join-Path $work2 'applied_changes.jsonl') @($preparedRecord)
    $restore2 = Invoke-ChildScript $work2 'Restore.ps1'
    $probe2 = Get-RegistryProbeIndependent -Hive 'HKCU' -Path 'Software\BRTWinOptimizerValidation' -Name 'Probe'
    Add-Result 'Recovery: prepared-only operation with unchanged state is skipped' ($restore2.ExitCode -eq 0 -and -not $probe2.Exists) ('exit=' + $restore2.ExitCode + '; exists=' + $probe2.Exists)
    Clear-ValidationRegistry
} catch {
    Add-Result 'Incomplete recovery scenario' $false $_.Exception.Message
}

# 10. Legacy single-record journal compatibility.
try {
    $work = New-WorkCopy 'legacy'
    Clear-ValidationRegistry
    Set-ValidationRegistryValue 'LegacyProbe' 1
    $legacyRecord = [ordered]@{
        automation = 'Registry'
        locator = @{ hive = 'HKCU'; path = 'Software\BRTWinOptimizerValidation'; name = 'LegacyProbe'; type = 'DWord' }
        before = $null
        after = 1
        timestamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    Write-JournalLines (Join-Path $work 'applied_changes.jsonl') @($legacyRecord)
    $list = Invoke-ChildScript $work 'Restore.ps1' @('-ListSessions')
    $restore = Invoke-ChildScript $work 'Restore.ps1'
    $probe = Get-RegistryProbeIndependent -Hive 'HKCU' -Path 'Software\BRTWinOptimizerValidation' -Name 'LegacyProbe'
    Add-Result 'Legacy: single-record journal is listed and restored' ($list.ExitCode -eq 0 -and $list.Output -match 'legacy' -and $restore.ExitCode -eq 0 -and -not $probe.Exists) ('list=' + $list.ExitCode + '; restore=' + $restore.ExitCode + '; exists=' + $probe.Exists)
    Clear-ValidationRegistry
} catch {
    Add-Result 'Legacy journal scenario' $false $_.Exception.Message
}

# 11. An unwritable journal must prevent the mutation.
try {
    $work = New-WorkCopy 'journal-failure'
    Clear-ValidationRegistry
    Add-TestComponent $work (New-RegistryTestComponent 'brt-validation-journal' 'NoWrite' 1)
    $logPath = Join-Path $work 'applied_changes.jsonl'
    $null = New-Item -ItemType Directory -Path $logPath
    $apply = Invoke-ChildScript $work 'Apply.ps1'
    $probe = Get-RegistryProbeIndependent -Hive 'HKCU' -Path 'Software\BRTWinOptimizerValidation' -Name 'NoWrite'
    Add-Result 'Failure: unwritable journal prevents the mutation' ($apply.ExitCode -ne 0 -and -not $probe.Exists) ('exit=' + $apply.ExitCode + '; exists=' + $probe.Exists)
    Remove-Item -LiteralPath $logPath -Recurse -Force
    Clear-ValidationRegistry
} catch {
    Add-Result 'Journal failure scenario' $false $_.Exception.Message
}

# 12. Selective restore of one Apply session.
try {
    $work = New-WorkCopy 'sessions'
    Clear-ValidationRegistry
    Add-TestComponent $work (New-RegistryTestComponent 'brt-validation-sessions' 'SessionProbe' 0)
    $apply1 = Invoke-ChildScript $work 'Apply.ps1'
    $journal = Get-JournalInfo $work
    $firstPrepared = @($journal.Records | Where-Object { $_.event -eq 'prepared' })
    $session1 = $firstPrepared[0].session
    Set-ValidationRegistryValue 'SessionProbe' 1
    $apply2 = Invoke-ChildScript $work 'Apply.ps1'
    $journal2 = Get-JournalInfo $work
    $secondPrepared = @($journal2.Records | Where-Object { $_.event -eq 'prepared' })
    $session2 = $secondPrepared[1].session
    Add-Result 'Sessions: two Apply runs create two sessions' ($apply1.ExitCode -eq 0 -and $apply2.ExitCode -eq 0 -and $session1 -and $session2 -and $session1 -ne $session2 -and $journal2.LineCount -eq 4) ('s1=' + $session1 + '; s2=' + $session2 + '; lines=' + $journal2.LineCount)
    $restore2 = Invoke-ChildScript $work 'Restore.ps1' @('-Session', $session2)
    $probe2 = Get-RegistryProbeIndependent -Hive 'HKCU' -Path 'Software\BRTWinOptimizerValidation' -Name 'SessionProbe'
    Add-Result 'Sessions: restoring the second session preserves the earlier result' ($restore2.ExitCode -eq 0 -and $probe2.Exists -and $probe2.Kind -eq 'DWord' -and [int]$probe2.Value -eq 1) ('exit=' + $restore2.ExitCode + '; exists=' + $probe2.Exists + '; value=' + $probe2.Value)
    $restore1 = Invoke-ChildScript $work 'Restore.ps1' @('-Session', $session1)
    $probe1 = Get-RegistryProbeIndependent -Hive 'HKCU' -Path 'Software\BRTWinOptimizerValidation' -Name 'SessionProbe'
    Add-Result 'Sessions: restoring the first session removes the value' ($restore1.ExitCode -eq 0 -and -not $probe1.Exists) ('exit=' + $restore1.ExitCode + '; exists=' + $probe1.Exists)
    Clear-ValidationRegistry
} catch {
    Add-Result 'Selective session scenario' $false $_.Exception.Message
}



# 14. Resources absent on this build must be skipped without errors or journal entries.
try {
    $work = New-WorkCopy 'absent'
    Set-ComponentAction $work 'CrossDeviceService' 'DISABLE'
    Set-ComponentAction $work 'Print.IPP~~~~0.0.1.0' 'REMOVE'
    Set-ComponentAction $work 'Microsoft.Copilot' 'REMOVE'
    $targets = @('CrossDeviceService', 'Print.IPP~~~~0.0.1.0', 'Microsoft.Copilot')
    $before = Get-ResourceFingerprint $work $targets
    $apply = Invoke-ChildScript $work 'Apply.ps1'
    $after = Get-ResourceFingerprint $work $targets
    $journal = Get-JournalInfo $work
    Add-Result 'Absent: missing resources are skipped without journal entries' ($apply.ExitCode -eq 0 -and (Test-FingerprintEqual $before $after) -and -not $journal.Exists) ('exit=' + $apply.ExitCode + '; journal=' + $journal.Exists)
} catch {
    Add-Result 'Absent-resource scenario' $false $_.Exception.Message
}

# 13. Appx removal (irreversible; requires a verified VM checkpoint and -IncludeAppx).
if ($IncludeAppx) {
    try {
        $work = New-WorkCopy 'appx'
        $appxTarget = 'Microsoft.MicrosoftSolitaireCollection'
        Set-ComponentAction $work $appxTarget 'REMOVE'
        $before = Get-ResourceFingerprint $work @($appxTarget)
        if ($before[$appxTarget] -eq 'Absent') {
            Add-Result 'Appx: clean precondition' $false 'Target package is not installed.'
        } else {
            $apply = Invoke-ChildScript $work 'Apply.ps1'
            $afterApply = Get-ResourceFingerprint $work @($appxTarget)
            $journal = Get-JournalInfo $work
            Add-Result 'Appx: Apply removes the package and journals prepared/result' ($apply.ExitCode -eq 0 -and $afterApply[$appxTarget] -eq 'Absent' -and $journal.LineCount -eq 2) ('exit=' + $apply.ExitCode + '; state=' + $afterApply[$appxTarget] + '; lines=' + $journal.LineCount)
            $restore = Invoke-ChildScript $work 'Restore.ps1'
            $afterRestore = Get-ResourceFingerprint $work @($appxTarget)
            Add-Result 'Appx: Restore reports the package as non-restorable' ($restore.ExitCode -eq 0 -and $afterRestore[$appxTarget] -eq 'Absent' -and $restore.Output -match 'Skipping Appx') ('exit=' + $restore.ExitCode + '; state=' + $afterRestore[$appxTarget])
            Add-Result 'Appx: restore the VM checkpoint before further testing' $true ('package=' + $appxTarget)
        }
    } catch {
        Add-Result 'Appx scenario' $false $_.Exception.Message
    }
}

# Summary
$passed = @($script:Results | Where-Object { $_.Passed }).Count
$failed = @($script:Results | Where-Object { -not $_.Passed }).Count
Write-Host ''
Write-Host ("Windows validation summary: {0} passed, {1} failed" -f $passed, $failed)
$lines = @()
foreach ($entry in $script:Results) {
    $status = if ($entry.Passed) { 'PASS' } else { 'FAIL' }
    $lines += ("{0}: {1} - {2}" -f $status, $entry.Name, $entry.Detail)
}
[System.IO.File]::WriteAllLines($ResultPath, [string[]]$lines, (New-Object System.Text.UTF8Encoding($true)))
if ($failed -gt 0) { exit 1 }
