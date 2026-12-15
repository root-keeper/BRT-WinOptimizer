# Run without elevation from a clean checkout. No Windows providers are required.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:PSExe = (Get-Process -Id $PID).Path
$script:IsWindowsHost = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($env:OS -eq 'Windows_NT')
$script:Temps = New-Object System.Collections.ArrayList

trap {
    $failure = $_
    foreach ($temp in $script:Temps) {
        if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Write-Error ("Isolated check failed: " + $failure.Exception.Message)
    throw $failure
}

function Assert-True($condition, $message) {
    if (-not $condition) { throw $message }
}
function Parse-Source([string]$source) {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$errors)
    if ($errors) { throw ($errors -join [Environment]::NewLine) }
    return $ast
}
function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Write-JsonFile([string]$Path, $Data) {
    $json = $Data | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}
function New-FixtureState {
    return [PSCustomObject]@{
        regValue = 0
        service = 'Automatic'
        taskState = 'Ready'
        appxInstalled = $true
        failService = $false
        failServiceAfterMutation = $false
        failRegistry = $false
        failTask = $false
        failAppx = $false
    }
}
function Get-FixtureState([string]$RootDir) {
    return (Read-JsonFile (Join-Path $RootDir 'fixture-state.json'))
}
function Save-FixtureState([string]$RootDir, $State) {
    Write-JsonFile (Join-Path $RootDir 'fixture-state.json') $State
}
function New-FixtureComponentsFull {
    $metadata = @{ confidence = 'High'; reversible = $true; side_effects = @('Fixture side effect'); depends_on = @(); note = 'Fixture entry'; subsystem = 'Test'; type = 'Test' }
    $appx = @{ id = 'fixture-appx'; name = 'Fixture Appx'; automation = 'Appx'; action = 'REMOVE'; payload = @{ package_name = 'Fixture.App' } }
    $service = @{ id = 'fixture-service'; name = 'Fixture Service'; automation = 'Service'; action = 'DISABLE'; payload = @{ service_name = 'FixtureSvc'; target_start_type = 'Automatic' } }
    $task = @{ id = 'fixture-task'; name = 'Fixture Task'; automation = 'ScheduledTask'; action = 'DISABLE'; payload = @{ task_paths = @('FixtureTask') } }
    $registry = @{ id = 'fixture-registry'; name = 'Fixture Registry'; automation = 'Registry'; action = 'CONFIGURE'; payload = @{ values = @(@{ hive = 'HKLM'; path = 'Software\BRTWinOptimizerTest'; name = 'Probe'; type = 'REG_DWORD'; value = 1 }) } }
    $keep = @{ id = 'fixture-keep'; name = 'Fixture Keep'; automation = 'Registry'; action = 'KEEP'; payload = @{ values = @(@{ hive = 'HKLM'; path = 'Software\BRTWinOptimizerTest'; name = 'Probe'; type = 'REG_DWORD'; value = 1 }) } }
    foreach ($c in @($appx, $service, $task, $registry, $keep)) {
        foreach ($key in $metadata.Keys) { $c[$key] = $metadata[$key] }
    }
    $appx['reversible'] = $false
    return @($appx, $service, $task, $registry, $keep)
}
function New-FixtureComponentsServiceOnly {
    $metadata = @{ confidence = 'High'; reversible = $true; side_effects = @('Fixture side effect'); depends_on = @(); note = 'Fixture entry'; subsystem = 'Test'; type = 'Test' }
    $service = @{ id = 'fixture-service'; name = 'Fixture Service'; automation = 'Service'; action = 'DISABLE'; payload = @{ service_name = 'FixtureSvc'; target_start_type = 'Automatic' } }
    foreach ($key in $metadata.Keys) { $service[$key] = $metadata[$key] }
    return @($service)
}

$script:FixtureCode = @'
function Get-BrtFixtureState {
    $path = $env:BRT_FIXTURE_STATE
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Save-BrtFixtureState($state) {
    $path = $env:BRT_FIXTURE_STATE
    $json = $state | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
}
function Invoke-PreFlightCheck { }
function Get-RegistryState {
    param($Hive, $Path, $Name)
    $s = Get-BrtFixtureState
    if ($null -eq $s.regValue) { return $null }
    return @{ Value = [int]$s.regValue; Type = "DWord" }
}
function Set-RegistryState {
    param($Hive, $Path, $Name, $Type, $Value, $Action)
    $s = Get-BrtFixtureState
    $before = if ($null -eq $s.regValue) { $null } else { [int]$s.regValue }
    $beforeType = if ($null -eq $s.regValue) { $null } else { "DWord" }
    if ($s.failRegistry) { throw "fixture registry failure" }
    if ($Action -eq "REMOVE" -or $Action -eq "CLEAR") { $s.regValue = $null; $after = $null }
    else { $s.regValue = [int]$Value; $after = [int]$Value }
    Save-BrtFixtureState $s
    return @{ before = $before; before_type = $beforeType; after = $after }
}
function Get-ServiceState {
    param($ServiceName)
    $s = Get-BrtFixtureState
    return [string]$s.service
}
function Set-ServiceState {
    param($ServiceName, $Action, $TargetStartType)
    $s = Get-BrtFixtureState
    $before = [string]$s.service
    $target = if ($Action -eq "DISABLE") { "Disabled" } else { $TargetStartType }
    if ($s.failService) { throw "fixture service failure" }
    if ($s.failServiceAfterMutation) {
        $s.service = $target
        Save-BrtFixtureState $s
        throw "fixture service failure after mutation"
    }
    $s.service = $target
    Save-BrtFixtureState $s
    return @{ before = $before; after = $target }
}
function Get-ScheduledTaskState {
    param($TaskPaths)
    $s = Get-BrtFixtureState
    if (-not $s.taskState) { return @("Absent") }
    return @([string]$s.taskState)
}
function Set-ScheduledTaskState {
    param($TaskPaths, $Action)
    $s = Get-BrtFixtureState
    $before = Get-ScheduledTaskConfigState -State ([string]$s.taskState)
    if ($s.failTask) { throw "fixture task failure" }
    if ($Action -eq "REMOVE") { $s.taskState = "Absent"; $after = "Absent" }
    elseif ($Action -eq "ENABLE") { $s.taskState = "Ready"; $after = "Enabled" }
    else { $s.taskState = "Disabled"; $after = "Disabled" }
    Save-BrtFixtureState $s
    return @{ before = $before; after = $after }
}
function Get-AppxState {
    param($PackageName)
    $s = Get-BrtFixtureState
    if ($s.appxInstalled) { return "Installed" }
    return "Absent"
}
function Set-AppxState {
    param($PackageName, $Action)
    $s = Get-BrtFixtureState
    $before = if ($s.appxInstalled) { "Installed" } else { "Absent" }
    if ($s.failAppx) { throw "fixture appx failure" }
    if ($Action -eq "REMOVE" -and $s.appxInstalled) { $s.appxInstalled = $false; Save-BrtFixtureState $s }
    $after = if ($s.appxInstalled) { "Installed" } else { "Absent" }
    return @{ before = $before; after = $after }
}
'@

function New-FixtureRoot([string]$Name, $Components) {
    $temp = Join-Path ([IO.Path]::GetTempPath()) ("brt-check-" + $Name + "-" + [guid]::NewGuid().ToString("N"))
    $null = New-Item -ItemType Directory -Path (Join-Path $temp 'scripts'), (Join-Path $temp 'WinOptimizer')
    [void]$script:Temps.Add($temp)
    Copy-Item (Join-Path $root 'WinOptimizer/WinOptimizer.ps*') (Join-Path $temp 'WinOptimizer')
    Add-Content (Join-Path $temp 'WinOptimizer/WinOptimizer.psm1') -Encoding UTF8 -Value $script:FixtureCode
    foreach ($name in 'Analyze', 'Apply', 'Restore') {
        $src = Get-Content (Join-Path $root ("scripts/" + $name + ".ps1")) -Raw -Encoding UTF8
        $src = $src -replace '(?im)^#Requires -RunAsAdministrator', ''
        [System.IO.File]::WriteAllText((Join-Path $temp ("scripts/" + $name + ".ps1")), $src, (New-Object System.Text.UTF8Encoding($true)))
    }
    Write-JsonFile (Join-Path $temp 'components.json') @{ components = @($Components) }
    Save-FixtureState $temp (New-FixtureState)
    return $temp
}
function Invoke-FixtureScript([string]$RootDir, [string]$ScriptName, [string[]]$Arguments = @()) {
    $oldState = $env:BRT_FIXTURE_STATE
    $env:BRT_FIXTURE_STATE = Join-Path $RootDir 'fixture-state.json'
    try {
        $childArgs = @('-NoProfile')
        if ($script:IsWindowsHost) { $childArgs += @('-ExecutionPolicy', 'Bypass') }
        $childArgs += @('-File', (Join-Path $RootDir ("scripts/" + $ScriptName)))
        if ($Arguments -and $Arguments.Count -gt 0) { $childArgs += $Arguments }
        $oldPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $output = & $script:PSExe @childArgs 2>&1 | Out-String
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $oldPreference
        }
        return [PSCustomObject]@{ Output = $output; ExitCode = $exitCode }
    } finally {
        $env:BRT_FIXTURE_STATE = $oldState
    }
}
function New-JournalOp([string]$Event, [string]$Session, [string]$OperationId, [string]$Automation, $Locator, $Before, $After, [string]$Status = $null, [string]$ErrorMessage = $null) {
    $record = [ordered]@{
        schema = 2
        event = $Event
        session = $Session
        operation_id = $OperationId
        automation = $Automation
        locator = $Locator
        before = $Before
        after = $After
        timestamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    if ($Event -eq 'result') {
        $record['status'] = $Status
        if ($ErrorMessage) { $record['error'] = $ErrorMessage }
    }
    return $record
}
function Write-JournalLines([string]$LogPath, [object[]]$Records) {
    $lines = @($Records | ForEach-Object { $_ | ConvertTo-Json -Depth 12 -Compress })
    [System.IO.File]::WriteAllLines($LogPath, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
}

# --- Source parsing and profile validation ---
Get-ChildItem $root -Recurse -File -Include *.ps1,*.psm1,*.psd1 | ForEach-Object {
    $null = Parse-Source (Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8)
}
$profilePath = Join-Path $root 'components.json'
$example = Join-Path $root 'components.example.json'
Assert-True ((Get-FileHash $profilePath).Hash -eq (Get-FileHash $example).Hash) 'Release profiles differ'
$components = (Read-JsonFile $example).components
$ids = @{}
$requiredProperties = @('id', 'name', 'subsystem', 'type', 'automation', 'action', 'confidence', 'reversible', 'side_effects', 'depends_on', 'note', 'payload')
foreach ($c in $components) {
    Assert-True ($c.id -and !$ids.ContainsKey($c.id) -and $c.action -eq 'KEEP') "Invalid release entry $($c.id)"
    $ids[$c.id] = $true
    foreach ($property in $requiredProperties) {
        Assert-True ($null -ne $c.PSObject.Properties[$property]) "Missing $property for $($c.id)"
    }
    Assert-True (-not [string]::IsNullOrWhiteSpace([string]$c.name) -and -not [string]::IsNullOrWhiteSpace([string]$c.note)) "Empty name or note for $($c.id)"
    Assert-True ($c.confidence -in @('High', 'Medium', 'Low')) "Invalid confidence for $($c.id)"
    Assert-True ($c.id -notmatch 'FIXME' -and $c.name -notmatch 'FIXME' -and $c.name -notmatch 'Future Component') "Placeholder component $($c.id)"
    Assert-True ($c.side_effects -is [array] -and $c.depends_on -is [array]) "Metadata arrays expected for $($c.id)"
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
                Assert-True ($value.path -notmatch '\.\.\.' -and $value.path -notmatch 'FIXME') $c.id
            }
        }
        OptionalFeature { Assert-True ($payload.feature_name -and $payload.feature_name -notmatch '<') $c.id }
        Capability { Assert-True ($payload.feature_name -and $payload.feature_name -notmatch '<') $c.id }
        Script { Assert-True ($payload.script_block) $c.id }
        Manual {}
        None {}
        default { throw "Unknown handler for $($c.id)" }
    }
    if ($c.payload.script_block) { $null = Parse-Source $c.payload.script_block }
    if ($c.automation -in 'Appx','Script','Manual','None') {
        Assert-True (!$c.reversible) "Unsupported restore for $($c.id)"
    }
}

foreach ($requiredId in @('WSAIFabricSvc', 'Recall', 'MSTeams', 'Microsoft.ZuneMusic', 'Microsoft.Copilot', 'Printing-Foundation-InternetPrinting-Client', 'HKCU\Software\Policies\Microsoft\Windows\System\PublishUserActivities')) {
    Assert-True ($ids.ContainsKey($requiredId)) "Missing verified component $requiredId"
}
foreach ($removedId in @('Microsoft.XboxApp', 'NFC', 'MicrosoftTeams', 'Microsoft.ZuneVideo', 'Microsoft.Windows.Copilot', 'Windows Recall (Future Component)', 'Recall API', 'Recall Snapshots', 'Recall Index', 'Recall OCR', 'Recall AI Models', 'Recall NPU Components')) {
    Assert-True (-not $ids.ContainsKey($removedId)) "Removed or replaced component is still present: $removedId"
}

# --- GUI XAML and bulk selection harness ---
$gui = Get-Content (Join-Path $root 'Start-GUI.ps1') -Raw -Encoding UTF8
$xaml = [xml]($gui.Split([string[]]@("@'"), 2, 'None')[1].Split([string[]]@("'@"), 2, 'None')[0])
foreach ($match in [regex]::Matches($gui, 'FindName\("([^"]+)"\)')) {
    $name = $match.Groups[1].Value
    Assert-True ($xaml.SelectNodes("//*[@Name='$name']").Count -eq 1) "Missing or duplicate $name"
}
Assert-True ($gui -match 'Start-GuiWorker' -and $gui -match 'DispatcherTimer') 'Asynchronous GUI worker helper is missing'
Assert-True ($gui -notmatch 'Start-Process[^\r\n]*-Wait') 'GUI worker still blocks the UI thread'
Assert-True ($gui -match 'Add_Closing') 'GUI should handle a running worker when the window closes'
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

# --- Journal unit checks ---
$journalDir = Join-Path ([IO.Path]::GetTempPath()) ("brt-journal-" + [guid]::NewGuid().ToString("N"))
$null = New-Item -ItemType Directory -Path $journalDir
[void]$script:Temps.Add($journalDir)
Import-Module (Join-Path $root 'WinOptimizer/WinOptimizer.psd1') -Force

$writeLog = Join-Path $journalDir 'write.jsonl'
Write-AuditLog -LogPath $writeLog -Automation 'Service' -Locator @{ service_name = 'X' } -Before 'Automatic' -After 'Disabled'
$legacyRecord = (Get-Content -LiteralPath $writeLog -Encoding UTF8 | ConvertFrom-Json)
Assert-True ($null -eq $legacyRecord.PSObject.Properties['event'] -and $legacyRecord.before -eq 'Automatic' -and $legacyRecord.after -eq 'Disabled') 'Legacy journal shape changed'
Write-AuditLog -LogPath $writeLog -Automation 'Registry' -Locator @{ hive = 'HKLM'; path = 'P'; name = 'N'; type = 'DWord' } -Before 0 -After 1 -Event prepared -Session 's-unit' -OperationId 'op-unit'
Write-AuditLog -LogPath $writeLog -Automation 'Registry' -Locator @{ hive = 'HKLM'; path = 'P'; name = 'N'; type = 'DWord' } -Before 0 -After 1 -Event result -Session 's-unit' -OperationId 'op-unit' -Status applied
Assert-True (@(Get-Content -LiteralPath $writeLog -Encoding UTF8).Count -eq 3) 'Expected three journal lines'
$unitOps = @(Get-JournalOperations -LogPath $writeLog)
Assert-True ($unitOps.Count -eq 2) 'Expected two logical operations'
Assert-True ($unitOps[0].Status -eq 'legacy' -and $unitOps[0].Session -eq 'legacy') 'Legacy operation not recognized'
Assert-True ($unitOps[1].Status -eq 'applied' -and $unitOps[1].Session -eq 's-unit' -and $unitOps[1].Before -eq 0 -and $unitOps[1].After -eq 1) 'New journal grouping failed'
Assert-True (@(Get-JournalSessions -LogPath $writeLog).Count -eq 2) 'Expected two journal sessions'

$parseLog = Join-Path $journalDir 'parse.jsonl'
$parseRecords = @(
    [ordered]@{ automation = 'Service'; locator = @{ service_name = 'X' }; before = 'Automatic'; after = 'Disabled'; timestamp = '2026-01-01T00:00:00Z' },
    (New-JournalOp 'prepared' 's1' 'op1' 'Registry' @{ hive = 'HKLM'; path = 'P'; name = 'N'; type = 'DWord' } 0 1),
    (New-JournalOp 'result' 's1' 'op1' 'Registry' @{ hive = 'HKLM'; path = 'P'; name = 'N'; type = 'DWord' } 0 1 'applied'),
    (New-JournalOp 'prepared' 's2' 'op2' 'Service' @{ service_name = 'X' } 'Automatic' 'Disabled')
)
$parseLines = @($parseRecords | ForEach-Object { $_ | ConvertTo-Json -Depth 12 -Compress })
$parseLines += 'not-json'
[System.IO.File]::WriteAllLines($parseLog, [string[]]$parseLines, (New-Object System.Text.UTF8Encoding($false)))
$parsedOps = @(Get-JournalOperations -LogPath $parseLog)
Assert-True ($parsedOps.Count -eq 4) 'Unexpected parsed operation count'
Assert-True (@($parsedOps | Where-Object { $_.Status -eq 'applied' }).Count -eq 1) 'Applied operation missing'
Assert-True (@($parsedOps | Where-Object { $_.Status -eq 'incomplete' }).Count -eq 1) 'Incomplete operation missing'
Assert-True (@($parsedOps | Where-Object { $_.Status -eq 'invalid' }).Count -eq 1) 'Invalid operation missing'

$failed = & {
    $ErrorActionPreference = 'Continue'
    try {
        Write-AuditLog -LogPath (Join-Path $journalDir 'missing/log.jsonl') -Automation Service -Locator @{} -Before 0 -After 1
        return $false
    } catch { return $true }
}
Assert-True $failed 'Journal failure was ignored'

# --- Fixture scenario: Analyze, WhatIf, Apply, idempotence, Restore ---
$base = New-FixtureRoot 'base' (New-FixtureComponentsFull)
$statePath = Join-Path $base 'fixture-state.json'
$logPath = Join-Path $base 'applied_changes.jsonl'

$result = Invoke-FixtureScript $base 'Analyze.ps1'
Assert-True ($result.ExitCode -eq 0) 'Fixture Analyze failed'
$report = Get-Content -LiteralPath (Join-Path $base 'analyze_report.txt') -Raw -Encoding UTF8
Assert-True (([regex]::Matches($report, '\[DRIFT\]')).Count -eq 5) 'Unexpected fixture drift count'
Assert-True ($report -notmatch '\[ERROR\]') 'Fixture Analyze reported errors'

$result = Invoke-FixtureScript $base 'Apply.ps1' @('-WhatIf')
Assert-True ($result.ExitCode -eq 0) 'WhatIf Apply failed'
Assert-True (-not (Test-Path -LiteralPath $logPath)) 'Preview wrote a journal'
$state = Get-FixtureState $base
Assert-True ($state.service -eq 'Automatic' -and $state.regValue -eq 0 -and $state.taskState -eq 'Ready' -and $state.appxInstalled) 'WhatIf changed fixture state'

$result = Invoke-FixtureScript $base 'Apply.ps1'
Assert-True ($result.ExitCode -eq 0) 'Fixture Apply failed'
$state = Get-FixtureState $base
Assert-True ($state.service -eq 'Disabled' -and $state.regValue -eq 1 -and $state.taskState -eq 'Disabled' -and -not $state.appxInstalled) 'Fixture Apply did not reach target state'
Assert-True (@(Get-Content -LiteralPath $logPath -Encoding UTF8).Count -eq 8) 'Expected prepared and result records for four operations'
$ops = @(Get-JournalOperations -LogPath $logPath)
Assert-True ($ops.Count -eq 4) 'Expected four journal operations'
Assert-True (@($ops | Where-Object { $_.Status -ne 'applied' }).Count -eq 0) 'Expected all operations applied'
$session1 = $ops[0].Session
Assert-True (@($ops | Where-Object { $_.Session -ne $session1 }).Count -eq 0) 'Apply operations share one session'
Assert-True (@($ops | Where-Object { $_.Automation -eq 'Appx' }).Count -eq 1) 'Appx operation missing from journal'
Assert-True (@($ops | Where-Object { $_.Automation -eq 'Service' }).Count -eq 1) 'Service operation missing from journal'
Assert-True (@($ops | Where-Object { $_.Automation -eq 'ScheduledTask' }).Count -eq 1) 'ScheduledTask operation missing from journal'
Assert-True (@($ops | Where-Object { $_.Automation -eq 'Registry' }).Count -eq 1) 'Registry operation missing from journal'

$result = Invoke-FixtureScript $base 'Analyze.ps1'
Assert-True ($result.ExitCode -eq 0) 'Fixture post-Apply Analyze failed'
$report = Get-Content -LiteralPath (Join-Path $base 'analyze_report.txt') -Raw -Encoding UTF8
Assert-True (([regex]::Matches($report, '\[DRIFT\]')).Count -eq 0) 'Fixture drift remained after Apply'

$result = Invoke-FixtureScript $base 'Apply.ps1'
Assert-True ($result.ExitCode -eq 0) 'Second Apply failed'
Assert-True (@(Get-Content -LiteralPath $logPath -Encoding UTF8).Count -eq 8) 'Second Apply wrote journal records'
Assert-True (@(Get-JournalOperations -LogPath $logPath).Count -eq 4) 'Second Apply added operations'

$result = Invoke-FixtureScript $base 'Restore.ps1' @('-WhatIf')
Assert-True ($result.ExitCode -eq 0) 'Restore WhatIf failed'
Assert-True ($result.Output -match '(?s)Restoring Registry.*Restoring ScheduledTask.*Restoring Service.*Restoring Appx') 'Unexpected Restore preview order'
Assert-True (@(Get-Content -LiteralPath $logPath -Encoding UTF8).Count -eq 8) 'Restore preview modified the journal'
$state = Get-FixtureState $base
Assert-True ($state.service -eq 'Disabled' -and $state.regValue -eq 1 -and $state.taskState -eq 'Disabled') 'Restore preview changed state'

$result = Invoke-FixtureScript $base 'Restore.ps1'
Assert-True ($result.ExitCode -eq 0) 'Restore failed'
$state = Get-FixtureState $base
Assert-True ($state.service -eq 'Automatic' -and $state.regValue -eq 0 -and $state.taskState -eq 'Ready') 'Restore did not return previous state'
Assert-True (-not $state.appxInstalled) 'Appx restore should be skipped, not reinstall'
Assert-True (@(Get-Content -LiteralPath $logPath -Encoding UTF8).Count -eq 8) 'Restore changed the journal'

# --- Fixture scenario: legacy journal format ---
$legacyRoot = New-FixtureRoot 'legacy' (New-FixtureComponentsFull)
$legacyStatePath = Join-Path $legacyRoot 'fixture-state.json'
$legacyLog = Join-Path $legacyRoot 'applied_changes.jsonl'
$legacyState = Get-FixtureState $legacyRoot
$legacyState.service = 'Disabled'
$legacyState.regValue = 1
$legacyState.taskState = 'Disabled'
$legacyState.appxInstalled = $false
Save-FixtureState $legacyRoot $legacyState
$legacyRecords = @(
    [ordered]@{ automation = 'Registry'; locator = @{ hive = 'HKLM'; path = 'Software\BRTWinOptimizerTest'; name = 'Probe'; type = 'DWord' }; before = 0; after = 1; timestamp = '2026-01-01T00:00:00Z' },
    [ordered]@{ automation = 'Service'; locator = @{ service_name = 'FixtureSvc' }; before = 'Automatic'; after = 'Disabled'; timestamp = '2026-01-01T00:00:01Z' },
    [ordered]@{ automation = 'ScheduledTask'; locator = @{ task_paths = @('FixtureTask') }; before = 'Enabled'; after = 'Disabled'; timestamp = '2026-01-01T00:00:02Z' }
)
Write-JournalLines $legacyLog $legacyRecords
$result = Invoke-FixtureScript $legacyRoot 'Restore.ps1' @('-ListSessions')
Assert-True ($result.ExitCode -eq 0 -and $result.Output -match 'Session: legacy \| operations=3') 'Legacy session listing failed'
$result = Invoke-FixtureScript $legacyRoot 'Restore.ps1' @('-WhatIf')
Assert-True ($result.ExitCode -eq 0 -and $result.Output -match '(?s)Restoring ScheduledTask.*Restoring Service.*Restoring Registry') 'Legacy restore preview order failed'
$result = Invoke-FixtureScript $legacyRoot 'Restore.ps1'
Assert-True ($result.ExitCode -eq 0) 'Legacy Restore failed'
$legacyState = Get-FixtureState $legacyRoot
Assert-True ($legacyState.service -eq 'Automatic' -and $legacyState.regValue -eq 0 -and $legacyState.taskState -eq 'Ready') 'Legacy restore did not return previous state'
Assert-True (@(Get-Content -LiteralPath $legacyLog -Encoding UTF8).Count -eq 3) 'Legacy Restore changed the journal'

# --- Fixture scenario: sessions and selective rollback ---
$sessionRoot = New-FixtureRoot 'sessions' (New-FixtureComponentsFull)
$sessionLog = Join-Path $sessionRoot 'applied_changes.jsonl'
$result = Invoke-FixtureScript $sessionRoot 'Apply.ps1'
Assert-True ($result.ExitCode -eq 0) 'Session first Apply failed'
$ops = @(Get-JournalOperations -LogPath $sessionLog)
$session1 = $ops[0].Session
$sessionState = Get-FixtureState $sessionRoot
$sessionState.service = 'Automatic'
$sessionState.regValue = 0
$sessionState.taskState = 'Disabled'
$sessionState.appxInstalled = $false
Save-FixtureState $sessionRoot $sessionState
$result = Invoke-FixtureScript $sessionRoot 'Apply.ps1'
Assert-True ($result.ExitCode -eq 0) 'Session second Apply failed'
$ops = @(Get-JournalOperations -LogPath $sessionLog)
$session2 = ($ops | Where-Object { $_.Session -ne $session1 } | Select-Object -First 1).Session
Assert-True ($session2 -and $session2 -ne $session1) 'Second Apply did not create a new session'
$sessions = @(Get-JournalSessions -LogPath $sessionLog)
Assert-True ($sessions.Count -eq 2) 'Expected two journal sessions'
Assert-True ((($sessions | Where-Object { $_.Session -eq $session2 }).Operations) -eq 2) 'Expected two operations in second session'

$result = Invoke-FixtureScript $sessionRoot 'Restore.ps1' @('-Session', 'missing-session')
Assert-True ($result.ExitCode -ne 0) 'Unknown session was accepted'
$sessionState = Get-FixtureState $sessionRoot
Assert-True ($sessionState.service -eq 'Disabled' -and $sessionState.regValue -eq 1) 'Unknown session changed state'

$result = Invoke-FixtureScript $sessionRoot 'Restore.ps1' @('-Session', $session2)
Assert-True ($result.ExitCode -eq 0) 'Selective Restore failed'
$sessionState = Get-FixtureState $sessionRoot
Assert-True ($sessionState.service -eq 'Automatic' -and $sessionState.regValue -eq 0) 'Selective Restore did not restore second session'
Assert-True ($sessionState.taskState -eq 'Disabled' -and -not $sessionState.appxInstalled) 'Selective Restore touched another session'

$result = Invoke-FixtureScript $sessionRoot 'Restore.ps1' @('-Session', $session1)
Assert-True ($result.ExitCode -eq 0) 'First session Restore failed'
$sessionState = Get-FixtureState $sessionRoot
Assert-True ($sessionState.service -eq 'Automatic' -and $sessionState.regValue -eq 0 -and $sessionState.taskState -eq 'Ready') 'First session Restore did not return previous state'

# --- Fixture scenario: interrupted, failed and unwritable journals ---
$recoveryRoot = New-FixtureRoot 'recovery' (New-FixtureComponentsServiceOnly)
$recoveryLog = Join-Path $recoveryRoot 'applied_changes.jsonl'
$recoveryState = Get-FixtureState $recoveryRoot
$recoveryState.service = 'Disabled'
Save-FixtureState $recoveryRoot $recoveryState
$prepared = New-JournalOp 'prepared' 's-incomplete' 'op-incomplete' 'Service' @{ service_name = 'FixtureSvc' } 'Automatic' 'Disabled'
Write-JournalLines $recoveryLog @($prepared)
$result = Invoke-FixtureScript $recoveryRoot 'Restore.ps1'
Assert-True ($result.ExitCode -eq 0 -and $result.Output -match 'incomplete') 'Incomplete operation was not recovered'
$recoveryState = Get-FixtureState $recoveryRoot
Assert-True ($recoveryState.service -eq 'Automatic') 'Incomplete operation was not restored'

$recoveryState = Get-FixtureState $recoveryRoot
$recoveryState.service = 'Automatic'
Save-FixtureState $recoveryRoot $recoveryState
Write-JournalLines $recoveryLog @($prepared)
$result = Invoke-FixtureScript $recoveryRoot 'Restore.ps1'
Assert-True ($result.ExitCode -eq 0) 'Prepared-only no-op restore failed'
$recoveryState = Get-FixtureState $recoveryRoot
Assert-True ($recoveryState.service -eq 'Automatic') 'Prepared-only no-op changed state'

Remove-Item -LiteralPath $recoveryLog -Force
$recoveryState = Get-FixtureState $recoveryRoot
$recoveryState.service = 'Automatic'
$recoveryState.failServiceAfterMutation = $true
Save-FixtureState $recoveryRoot $recoveryState
$result = Invoke-FixtureScript $recoveryRoot 'Apply.ps1'
Assert-True ($result.ExitCode -ne 0) 'Failing Apply returned success'
$recoveryState = Get-FixtureState $recoveryRoot
Assert-True ($recoveryState.service -eq 'Disabled') 'Fixture failure did not occur after mutation'
$failedOps = @(Get-JournalOperations -LogPath $recoveryLog)
Assert-True ($failedOps.Count -eq 1 -and $failedOps[0].Status -eq 'failed') 'Failed operation was not journaled as failed'
$recoveryState.failServiceAfterMutation = $false
Save-FixtureState $recoveryRoot $recoveryState
$result = Invoke-FixtureScript $recoveryRoot 'Restore.ps1'
Assert-True ($result.ExitCode -eq 0) 'Restore of failed operation failed'
$recoveryState = Get-FixtureState $recoveryRoot
Assert-True ($recoveryState.service -eq 'Automatic') 'Failed operation was not restored'

Remove-Item -LiteralPath $recoveryLog -Force
$recoveryState = Get-FixtureState $recoveryRoot
$recoveryState.service = 'Automatic'
Save-FixtureState $recoveryRoot $recoveryState
$null = New-Item -ItemType Directory -Path $recoveryLog
$result = Invoke-FixtureScript $recoveryRoot 'Apply.ps1'
Assert-True ($result.ExitCode -ne 0) 'Unwritable journal Apply returned success'
$recoveryState = Get-FixtureState $recoveryRoot
Assert-True ($recoveryState.service -eq 'Automatic') 'Mutation happened without a prepared journal record'
Remove-Item -LiteralPath $recoveryLog -Recurse -Force

$malformedRoot = New-FixtureRoot 'malformed' (New-FixtureComponentsFull)
$malformedLog = Join-Path $malformedRoot 'applied_changes.jsonl'
$malformedState = Get-FixtureState $malformedRoot
$malformedState.regValue = 1
Save-FixtureState $malformedRoot $malformedState
$malformedRecords = @(
    [ordered]@{ automation = 'Registry'; locator = @{ hive = 'HKLM'; path = 'Software\BRTWinOptimizerTest'; name = 'Probe'; type = 'DWord' }; before = 0; after = 1; timestamp = '2026-01-01T00:00:00Z' }
)
$malformedLines = @($malformedRecords | ForEach-Object { $_ | ConvertTo-Json -Depth 12 -Compress })
$malformedLines += 'not-json'
[System.IO.File]::WriteAllLines($malformedLog, [string[]]$malformedLines, (New-Object System.Text.UTF8Encoding($false)))
$result = Invoke-FixtureScript $malformedRoot 'Restore.ps1'
Assert-True ($result.ExitCode -ne 0) 'Malformed journal returned success'
$malformedState = Get-FixtureState $malformedRoot
Assert-True ($malformedState.regValue -eq 0) 'Valid legacy entry was not restored beside a malformed line'
Assert-True ($result.Output -match 'Malformed journal line 2') 'Malformed journal was not reported'

foreach ($temp in $script:Temps) { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue } }
Write-Output "Passed isolated checks for $($components.Count) components."
