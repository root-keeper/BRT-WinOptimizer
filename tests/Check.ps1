# Run without elevation from a clean checkout. No Windows providers are required.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
function Assert-True($condition, $message) {
    if (-not $condition) { throw $message }
}
function Parse-Source([string]$source) {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$errors)
    if ($errors) { throw ($errors -join "`n") }
    return $ast
}
Get-ChildItem $root -Recurse -File -Include *.ps1,*.psm1,*.psd1 | ForEach-Object {
    $null = Parse-Source (Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8)
}
$profilePath = Join-Path $root 'components.json'
$example = Join-Path $root 'components.example.json'
Assert-True ((Get-FileHash $profilePath).Hash -eq (Get-FileHash $example).Hash) 'Release profiles differ'
$components = (Get-Content $example -Raw -Encoding UTF8 | ConvertFrom-Json).components
$ids = @{}
foreach ($c in $components) {
    Assert-True ($c.id -and !$ids.ContainsKey($c.id) -and $c.action -eq 'KEEP') "Invalid release entry $($c.id)"
    $ids[$c.id] = $true
    $payload = $c.payload
    switch ($c.automation) {
        Appx { Assert-True $payload.package_name $c.id }
        Service { Assert-True ($payload.service_name -and $payload.target_start_type) $c.id }
        ScheduledTask { Assert-True ($payload.task_paths.Count -gt 0) $c.id }
        Registry {
            Assert-True ($payload.values.Count -gt 0) $c.id
            foreach ($value in $payload.values) {
                Assert-True ($value.hive -in 'HKCU','HKLM' -and $value.path -and $value.name -and
                    $value.type -eq 'REG_DWORD' -and $null -ne $value.value) $c.id
            }
        }
        OptionalFeature { Assert-True $payload.feature_name $c.id }
        Capability { Assert-True $payload.feature_name $c.id }
        Script { Assert-True $payload.script_block $c.id }
        Manual {}
        None {}
        default { throw "Unknown handler for $($c.id)" }
    }
    if ($c.payload.script_block) { $null = Parse-Source $c.payload.script_block }
    if ($c.automation -in 'Appx','Script','Manual','None') {
        Assert-True (!$c.reversible) "Unsupported restore for $($c.id)"
    }
    if ($c.automation -eq 'Capability') {
        Assert-True ($c.payload.feature_name -notmatch '<lang>') "Unresolved capability $($c.id)"
    }
}
$gui = Get-Content (Join-Path $root 'Start-GUI.ps1') -Raw -Encoding UTF8
$xaml = [xml]($gui.Split([string[]]@("@'"), 2, 'None')[1].Split([string[]]@("'@"), 2, 'None')[0])
foreach ($match in [regex]::Matches($gui, 'FindName\("([^"]+)"\)')) {
    $name = $match.Groups[1].Value
    Assert-True ($xaml.SelectNodes("//*[@Name='$name']").Count -eq 1) "Missing or duplicate $name"
}
# Evaluate only the row mapping and preset normalization with a stand-in for the grid.
$tree = Parse-Source $gui
$loop = $tree.Find({param($n) $n -is [Management.Automation.Language.ForEachStatementAst] -and $n.Variable.VariablePath.UserPath -eq 'c'}, $true)
$preset = $tree.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Apply-PresetState'}, $true)
$compItems = New-Object System.Collections.ObjectModel.ObservableCollection[psobject]
$gridComponents = @{Items = [pscustomobject]@{}}
$gridComponents.Items | Add-Member ScriptMethod Refresh {}
. ([scriptblock]::Create($loop.Extent.Text))
. ([scriptblock]::Create($preset.Extent.Text))
Assert-True ($compItems.Count -gt 0 -and !($compItems | Where-Object IsSelected)) 'Unexpected default selection'
foreach ($item in $compItems) { $item.IsSelected = $true }
Apply-PresetState
foreach ($item in $compItems) {
    if ($item.Automation -in 'Appx','Script','Manual','None' -or $item.Id -match 'FamilySafety|Defender|SCardSvr|WbioSrvc') {
        Assert-True ($item.Action -eq 'KEEP') "Unexpected bulk selection $($item.Id)"
    }
}

$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
try {
    $null = New-Item -ItemType Directory -Path "$temp/scripts","$temp/WinOptimizer"
    # Copy the module into a private fixture and override all probes used by the synthetic profile.
    Copy-Item "$root/WinOptimizer/WinOptimizer.ps*" "$temp/WinOptimizer"
    Add-Content "$temp/WinOptimizer/WinOptimizer.psm1" -Encoding UTF8 -Value @'
function Invoke-PreFlightCheck {}
function Get-RegistryState { @{Value = [int]1; Type = 'DWord'} }
function Get-ServiceState { 'Disabled' }
function Get-ScheduledTaskState { 'Queued' }
function Set-ScheduledTaskState { @{before = 'Enabled'; after = 'Disabled'} }
function Set-ServiceState { @{before = 'Automatic'; after = 'Disabled'} }
'@
    foreach ($name in 'Analyze','Apply','Restore') {
        $src = Get-Content "$root/scripts/$name.ps1" -Raw -Encoding UTF8
        $src -replace '(?im)^#Requires -RunAsAdministrator','' | Set-Content "$temp/scripts/$name.ps1" -Encoding UTF8
    }
    @'
{"components":[
{"name":"test","automation":"Service","action":"DISABLE","payload":{"service_name":"Fixture","target_start_type":"Automatic"}},
{"name":"value","automation":"Registry","action":"KEEP","payload":{"values":[{"hive":"HKLM","type":"REG_DWORD","value":1}]}},
{"name":"queue","automation":"ScheduledTask","action":"DISABLE","payload":{"task_paths":["fixture"]}}
]}
'@ | Set-Content "$temp/components.json" -Encoding UTF8
    $log = "$temp/applied_changes.jsonl"
    & "$temp/scripts/Analyze.ps1" *> $null
    $report = @(Get-Content "$temp/analyze_report.txt")
    Assert-True ($report.Count -eq 1 -and $report[0] -match '^\[DRIFT\] queue') 'Unexpected drift report'
    & "$temp/scripts/Apply.ps1" -WhatIf *> $null
    Assert-True (!(Test-Path $log)) 'Preview wrote a journal'
    & "$temp/scripts/Apply.ps1" *> $null
    $lines = @(Get-Content $log)
    Assert-True ($lines.Count -eq 2) 'Expected one record per mutation'
    $records = $lines | ForEach-Object { $_ | ConvertFrom-Json }
    Assert-True ($records[0].before -eq 'Automatic' -and $records[1].automation -eq 'ScheduledTask') 'Journal data mismatch'
    # Only use preview mode. Never call Windows restore handlers.
    $preview = (& "$temp/scripts/Restore.ps1" -WhatIf *>&1 | Out-String)
    Assert-True ($preview -match '(?s)Restoring ScheduledTask.*Restoring Service') 'Wrong replay order'
    $lines[0] | Set-Content $log -Encoding UTF8
    $preview = (& "$temp/scripts/Restore.ps1" -WhatIf *>&1 | Out-String)
    Assert-True ($preview -match 'Restoring Service') 'Single entry replay failed'

    # A missing destination must raise a terminating error even with the default preference.
    $failed = & {
        $ErrorActionPreference = 'Continue'
        Import-Module "$temp/WinOptimizer/WinOptimizer.psd1" -Force -ErrorAction Stop
        try {
            Write-AuditLog -LogPath "$temp/missing/log.jsonl" -Automation Service -Locator @{} -Before 0 -After 1
            return $false
        } catch { return $true }
    }
    Assert-True $failed 'Journal failure was ignored'
} finally {
    if (Test-Path $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
Write-Output "Passed isolated checks for $($components.Count) components."
