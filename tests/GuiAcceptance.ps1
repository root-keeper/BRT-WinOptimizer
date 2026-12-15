#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Interactive WPF acceptance driver for BRT WinOptimizer.
.DESCRIPTION
    Runs in an interactive, elevated Windows session (for example from Task
    Scheduler with /IT /RL HIGHEST). It launches the real GUI, drives it with
    UI Automation, captures screenshots and verifies the resulting system state
    with independent registry access. A disposable copy with a validation-only
    profile is used for Apply and Restore so the release profile is not altered.
#>
[CmdletBinding()]
param(
    [string]$SourceRoot = 'C:\BRTLab\BRT-WinOptimizer',
    [string]$TestRoot = 'C:\BRTLab\GUI Test Path',
    [string]$ResultPath = 'C:\BRTLab\GuiAcceptanceResult.txt',
    [string]$ScreenshotDir = 'C:\BRTLab\gui-screenshots'
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
if (-not ('BrtNativeWindow' -as [type])) {
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class BrtNativeWindow { [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string className, string windowName); }'
}
$script:Results = New-Object System.Collections.ArrayList
$script:ConsoleSid = $null
$windowTitle = 'BRT™ WinOptimizer - Declarative State Manager'

$script:TracePath = 'C:\BRTLab\GuiAcceptanceTrace.log'
function Write-Trace([string]$Message) {
    try { Add-Content -LiteralPath $script:TracePath -Value ((Get-Date -Format o) + ' ' + $Message) -Encoding UTF8 } catch { }
}

function Add-Result {
    param([string]$Name, [bool]$Passed, [string]$Detail = '')
    $entry = [PSCustomObject]@{ Name = $Name; Passed = $Passed; Detail = $Detail }
    [void]$script:Results.Add($entry)
    $status = if ($Passed) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1} - {2}" -f $status, $Name, $Detail)
}

function Get-ConsoleSid {
    if ($script:ConsoleSid) { return $script:ConsoleSid }
    $consoleUser = (Get-CimInstance Win32_ComputerSystem).UserName
    if (-not $consoleUser) { return $null }
    try {
        $script:ConsoleSid = (New-Object System.Security.Principal.NTAccount($consoleUser)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    } catch { return $null }
    return $script:ConsoleSid
}

function Clear-GuiTestRegistry {
    $sid = Get-ConsoleSid
    if (-not $sid) { return }
    try { [Microsoft.Win32.Registry]::Users.DeleteSubKeyTree($sid + '\Software\BRTWinOptimizerGuiValidation', $false) } catch { }
}

function Get-GuiTestRegistryValue {
    $sid = Get-ConsoleSid
    if (-not $sid) { return $null }
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::Users.OpenSubKey($sid + '\Software\BRTWinOptimizerGuiValidation', $false)
        if ($null -eq $key) { return $null }
        $value = $key.GetValue('Probe', $null)
        if ($null -eq $value) { return $null }
        return [int]$value
    } catch { return $null } finally { if ($key) { $key.Close() } }
}

function Save-Screenshot([string]$Name) {
    if (-not (Test-Path -LiteralPath $ScreenshotDir)) {
        $null = New-Item -ItemType Directory -Path $ScreenshotDir -Force
    }
    $path = Join-Path $ScreenshotDir $Name
    $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    $graphics = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
        $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $graphics.Dispose()
        $bmp.Dispose()
    }
    return $path
}

function Get-ByAutomationId($Root, [string]$AutomationId) {
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $AutomationId)
    return $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Get-EditValue($Element) {
    if (-not $Element) { return '' }
    try {
        $pattern = $Element.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        return [string]$pattern.Current.Value
    } catch { return '' }
}

function Set-EditValue($Element, [string]$Value) {
    if (-not $Element) { throw 'Edit control not found.' }
    $pattern = $Element.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    $pattern.SetValue($Value)
}

function Invoke-Button($Element) {
    if (-not $Element) { throw 'Button not found.' }
    $pattern = $Element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $pattern.Invoke()
}

function Get-UiStatus($Window) {
    $status = Get-ByAutomationId $Window 'TxtStatus'
    if (-not $status) { return '' }
    return [string]$status.Current.Name
}

function Wait-ForStatus($Window, [string]$Pattern, [int]$TimeoutSeconds) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $lastStatus = $null
    while ((Get-Date) -lt $deadline) {
        try {
            $currentStatus = Get-UiStatus $Window
            if ($currentStatus -ne $lastStatus) {
                Write-Trace ('Wait-ForStatus saw: [' + $currentStatus + ']')
                $lastStatus = $currentStatus
            }
            if ($currentStatus -match $Pattern) { return $true }
        } catch {
            Write-Trace ('Wait-ForStatus error: ' + $_.Exception.Message)
        }
        Start-Sleep -Milliseconds 300
    }
    Write-Trace ('Wait-ForStatus timed out with: [' + $lastStatus + ']')
    return $false
}

function Get-DataItems($Window) {
    $grid = Get-ByAutomationId $Window 'GridComponents'
    if (-not $grid) { return @() }
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
    $items = $grid.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
    $names = @()
    foreach ($item in $items) { $names += [string]$item.Current.Name }
    return $names
}

function Get-CheckBoxStates($Window) {
    $grid = Get-ByAutomationId $Window 'GridComponents'
    if (-not $grid) { return @() }
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::CheckBox)
    $boxes = $grid.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
    $states = @()
    foreach ($box in $boxes) {
        try {
            $pattern = $box.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
            $states += [string]$pattern.Current.ToggleState
        } catch { }
    }
    return $states
}

function Find-WindowByProcess([int]$ProcessId, [int]$TimeoutSeconds) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $ProcessId)
        $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)
        foreach ($candidate in $windows) {
            try {
                if ($candidate.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window -and $candidate.Current.Name -eq $windowTitle) { return $candidate }
            } catch { }
        }
        Start-Sleep -Milliseconds 300
    }
    return $null
}

function Find-WindowByTitle([string]$Title, [int]$TimeoutSeconds) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $Title)
        $candidate = [System.Windows.Automation.AutomationElement]::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Children, $condition)
        if ($candidate) {
            try {
                if ($candidate.Current.ControlType -eq [System.Windows.Automation.ControlType]::Window) { return $candidate }
            } catch { }
        }
        Start-Sleep -Milliseconds 300
    }
    return $null
}

function Find-Dialog([int]$ProcessId, [string]$Title, [int]$TimeoutSeconds) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $handle = [BrtNativeWindow]::FindWindow('#32770', $Title)
        if ($handle -ne [IntPtr]::Zero) {
            try {
                $candidate = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
                if ($candidate) { return $candidate }
            } catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Get-DialogText($Dialog) {
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $texts = $Dialog.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
    $parts = @()
    foreach ($text in $texts) { $parts += [string]$text.Current.Name }
    return ($parts -join ' ')
}

function Confirm-Dialog($Dialog) {
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
    $buttons = $Dialog.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
    $names = @()
    foreach ($button in $buttons) {
        $name = [string]$button.Current.Name
        $id = [string]$button.Current.AutomationId
        $names += ($name + '/' + $id)
        if ($id -eq '6' -or $name -match '^(Yes|Да|&Yes|&Да)$') {
            Invoke-Button $button
            return $true
        }
    }
    throw ('Yes button not found. Buttons: ' + ($names -join ', '))
}

function Get-ChildWorkerCount([int]$ParentId) {
    try {
        return @(Get-CimInstance Win32_Process -Filter ("ParentProcessId=" + $ParentId) | Where-Object { $_.Name -eq 'powershell.exe' }).Count
    } catch { return -1 }
}

function Close-Gui($Window, $Process) {
    if ($Window) {
        try {
            $windowPattern = $Window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern)
            $windowPattern.Close()
        } catch { }
    }
    if ($Process) {
        try {
            if (-not $Process.WaitForExit(8000)) { $Process.Kill() }
        } catch { }
        try { $Process.Dispose() } catch { }
    }
}

function New-GuiTestCopy {
    Clear-GuiTestRegistry
    if (Test-Path -LiteralPath $TestRoot) { Remove-Item -LiteralPath $TestRoot -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $TestRoot
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'scripts') -Destination $TestRoot -Recurse
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'WinOptimizer') -Destination $TestRoot -Recurse
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'Start-GUI.ps1') -Destination $TestRoot
    Copy-Item -LiteralPath (Join-Path $SourceRoot 'Start-GUI.bat') -Destination $TestRoot
    $components = @(
        [PSCustomObject]@{
            id = 'brt-gui-registry'; name = 'GUI Registry Probe'; subsystem = 'Test'; type = 'Test'
            automation = 'Registry'; action = 'CONFIGURE'; confidence = 'High'; reversible = $false
            side_effects = @('GUI validation key only'); depends_on = @()
            note = 'GUI validation registry value'; payload = @{ values = @(@{ hive = 'HKCU'; path = 'Software\BRTWinOptimizerGuiValidation'; name = 'Probe'; type = 'REG_DWORD'; value = 1 }) }
        },
        [PSCustomObject]@{
            id = 'brt-gui-manual'; name = 'GUI Manual Sample'; subsystem = 'Test'; type = 'Test'
            automation = 'Manual'; action = 'KEEP'; confidence = 'Low'; reversible = $false
            side_effects = @(); depends_on = @(); note = 'Manual sample row for filtering'; payload = @{ instruction = 'manual' }
        },
        [PSCustomObject]@{
            id = 'brt-gui-appx'; name = 'GUI Appx Sample'; subsystem = 'App'; type = 'App'
            automation = 'Appx'; action = 'KEEP'; confidence = 'Medium'; reversible = $false
            side_effects = @(); depends_on = @(); note = 'Appx sample row'; payload = @{ package_name = 'Microsoft.WindowsCalculator' }
        },
        [PSCustomObject]@{
            id = 'brt-gui-eligible'; name = 'GUI Eligible Sample'; subsystem = 'Test'; type = 'Test'
            automation = 'Registry'; action = 'KEEP'; confidence = 'High'; reversible = $true
            side_effects = @('Validation key only'); depends_on = @(); note = 'Eligible sample row for preset test'
            payload = @{ values = @(@{ hive = 'HKCU'; path = 'Software\BRTWinOptimizerGuiValidation'; name = 'EligibleProbe'; type = 'REG_DWORD'; value = 0 }) }
        }
    )
    $config = [PSCustomObject]@{ '$schema_version' = '1.0.0'; target_os = 'Windows 11 Home / Pro'; profile_name = 'gui-validation'; created_at = '2026-12-15'; components = $components }
    $json = $config | ConvertTo-Json -Depth 15
    [System.IO.File]::WriteAllText((Join-Path $TestRoot 'components.json'), $json, (New-Object System.Text.UTF8Encoding($true)))
}

# --- Phase 1: release profile GUI, search, preset, asynchronous Analyze ---
$phase1Process = $null
$phase1Window = $null
Write-Trace 'Phase 1 start'
try {
    $phase1Process = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', (Join-Path $SourceRoot 'Start-GUI.ps1')) -PassThru
    $phase1Window = Find-WindowByProcess $phase1Process.Id 40
    Add-Result 'GUI: direct STA launch opens the WPF window' ($null -ne $phase1Window) ('pid=' + $phase1Process.Id)
    if ($phase1Window) {
        Start-Sleep -Milliseconds 800
        $status = Get-UiStatus $phase1Window
        Add-Result 'GUI: release profile list is loaded' ($status -eq 'Components loaded: 158') ('status=' + $status)
        $items = @(Get-DataItems $phase1Window)
        Add-Result 'GUI: component rows are rendered' ($items.Count -gt 0) ('visibleRows=' + $items.Count)
        $loadedShot = Save-Screenshot '01-main-loaded.png'
        Add-Result 'GUI: loaded screenshot captured' (Test-Path -LiteralPath $loadedShot) $loadedShot

        $search = Get-ByAutomationId $phase1Window 'TxtSearch'
        Set-EditValue $search 'Recall'
        Start-Sleep -Milliseconds 900
        $filtered = @(Get-DataItems $phase1Window)
        $filteredOk = ($filtered.Count -gt 0 -and $filtered.Count -lt 20 -and ($filtered | Where-Object { $_ -match 'Recall' }).Count -gt 0)
        Add-Result 'GUI: search filters the component list' $filteredOk ('visibleRows=' + $filtered.Count)
        $filterShot = Save-Screenshot '02-main-filter.png'
        Add-Result 'GUI: filtered screenshot captured' (Test-Path -LiteralPath $filterShot) $filterShot
        Set-EditValue $search ''
        Start-Sleep -Milliseconds 500

        $analyze = Get-ByAutomationId $phase1Window 'BtnAnalyze'
        Invoke-Button $analyze
        Start-Sleep -Milliseconds 700
        $runningStatus = Get-UiStatus $phase1Window
        $analyzeDisabled = -not $analyze.Current.IsEnabled
        Add-Result 'GUI: Analyze runs asynchronously and shows progress' ($runningStatus -match '^Running Analyze\.\.\.' -and $analyzeDisabled) ('status=' + $runningStatus + '; disabled=' + $analyzeDisabled)
        $runningShot = Save-Screenshot '04-main-analyze-running.png'
        Add-Result 'GUI: running screenshot captured' (Test-Path -LiteralPath $runningShot) $runningShot
        Write-Trace 'Waiting for Analyze completion'
        $completed = Wait-ForStatus $phase1Window '^Ready\.$' 180
        Write-Trace ('Analyze wait result: ' + $completed)
        Add-Result 'GUI: Analyze completes and re-enables the UI' ($completed -and $analyze.Current.IsEnabled) ('status=' + (Get-UiStatus $phase1Window))
        Write-Trace 'Reading Analyze log'
        $logText = Get-EditValue (Get-ByAutomationId $phase1Window 'TxtLog')
        Write-Trace ('Analyze log length: ' + $logText.Length)
        Add-Result 'GUI: Analyze output is displayed' ($logText -match 'WinOptimizer audit' -and $logText -match 'Components: 158' -and $logText -match 'Compliant:') ('length=' + $logText.Length)
        Write-Trace 'Counting Analyze child workers'
        $workers = Get-ChildWorkerCount $phase1Process.Id
        Add-Result 'GUI: Analyze worker process exits' ($workers -eq 0) ('childWorkers=' + $workers)
        Write-Trace 'Saving completed screenshot'
        $doneShot = Save-Screenshot '05-main-analyze-complete.png'
        Add-Result 'GUI: completed screenshot captured' (Test-Path -LiteralPath $doneShot) $doneShot
    }
} catch {
    Add-Result 'GUI phase 1' $false $_.Exception.Message
} finally {
    Close-Gui $phase1Window $phase1Process
}

# --- Phase 2: disposable profile, batch launch, Apply and Restore from GUI ---
$phase2Window = $null
$phase2Process = $null
Write-Trace 'Phase 2 start'
try {
    New-GuiTestCopy
    $bat = Join-Path $TestRoot 'Start-GUI.bat'
    $launcher = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', ('"' + $bat + '"')) -PassThru -WindowStyle Hidden
    $null = $launcher.WaitForExit(15000)
    $phase2Window = Find-WindowByTitle $windowTitle 40
    Add-Result 'GUI: Start-GUI.bat launches from a path with spaces' ($null -ne $phase2Window) ('window=' + ($null -ne $phase2Window))
    if ($phase2Window) {
        $phase2Process = Get-Process -Id $phase2Window.Current.ProcessId -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 800
        $status = Get-UiStatus $phase2Window
        Add-Result 'GUI: disposable profile list is loaded' ($status -eq 'Components loaded: 4') ('status=' + $status)
        $items = @(Get-DataItems $phase2Window)
        $checkedStates = @(Get-CheckBoxStates $phase2Window)
        $checkedCount = @($checkedStates | Where-Object { $_ -eq 'On' }).Count
        $configureMatches = @($items | Where-Object { $_ -match 'CONFIGURE' }).Count
        Add-Result 'GUI: preselected action is shown' ($checkedCount -eq 1) ('rows=' + $items.Count + '; checked=' + $checkedCount + '; configureMatches=' + $configureMatches)
        $testLoadedShot = Save-Screenshot '06-test-loaded.png'
        Add-Result 'GUI: test profile screenshot captured' (Test-Path -LiteralPath $testLoadedShot) $testLoadedShot

        $apply = Get-ByAutomationId $phase2Window 'BtnApply'
        Invoke-Button $apply
        $applyDialog = Find-Dialog $phase2Window.Current.ProcessId 'Confirm Apply' 10
        if (-not $applyDialog) {
            Add-Result 'GUI: Apply confirmation dialog appears' $false 'dialog not found'
        } else {
            $dialogText = Get-DialogText $applyDialog
            $dialogShot = Save-Screenshot '07-test-apply-dialog.png'
            Add-Result 'GUI: Apply warning includes rollback limitation' ($dialogText -match 'Warning:' -and $dialogText -match 'no automatic rollback') ('warning=' + ($dialogText -match 'Warning:'))
            Add-Result 'GUI: apply dialog screenshot captured' (Test-Path -LiteralPath $dialogShot) $dialogShot
            $null = Confirm-Dialog $applyDialog
            Start-Sleep -Milliseconds 700
            $applyStatus = Get-UiStatus $phase2Window
            Add-Result 'GUI: Apply runs asynchronously' ($applyStatus -match '^Running Apply\.\.\.') ('status=' + $applyStatus)
            $applyDone = Wait-ForStatus $phase2Window '^Ready\.$' 120
            $applyLog = Get-EditValue (Get-ByAutomationId $phase2Window 'TxtLog')
            $probeValue = Get-GuiTestRegistryValue
            $journalPath = Join-Path $TestRoot 'applied_changes.jsonl'
            $journalLines = if (Test-Path -LiteralPath $journalPath) { @(Get-Content -LiteralPath $journalPath -Encoding UTF8).Count } else { 0 }
            Add-Result 'GUI: Apply completes and writes the registry value' ($applyDone -and $probeValue -eq 1 -and $journalLines -eq 2 -and $applyLog -match 'apply summary') ('value=' + $probeValue + '; journalLines=' + $journalLines + '; done=' + $applyDone)
            $applyShot = Save-Screenshot '08-test-apply-complete.png'
            Add-Result 'GUI: Apply result screenshot captured' (Test-Path -LiteralPath $applyShot) $applyShot
        }

        $restore = Get-ByAutomationId $phase2Window 'BtnRestore'
        Invoke-Button $restore
        $restoreDialog = Find-Dialog $phase2Window.Current.ProcessId 'Confirm Restore' 10
        if (-not $restoreDialog) {
            Add-Result 'GUI: Restore confirmation dialog appears' $false 'dialog not found'
        } else {
            $null = Confirm-Dialog $restoreDialog
            Start-Sleep -Milliseconds 700
            $restoreStatus = Get-UiStatus $phase2Window
            Add-Result 'GUI: Restore runs asynchronously' ($restoreStatus -match '^Running Restore\.\.\.') ('status=' + $restoreStatus)
            $restoreDone = Wait-ForStatus $phase2Window '^Ready\.$' 120
            $restoreLog = Get-EditValue (Get-ByAutomationId $phase2Window 'TxtLog')
            $probeValueAfter = Get-GuiTestRegistryValue
            $journalLinesAfter = if (Test-Path -LiteralPath $journalPath) { @(Get-Content -LiteralPath $journalPath -Encoding UTF8).Count } else { 0 }
            Add-Result 'GUI: Restore removes the value and keeps the journal' ($restoreDone -and $null -eq $probeValueAfter -and $journalLinesAfter -eq 2 -and $restoreLog -match 'restore summary') ('value=' + $probeValueAfter + '; journalLines=' + $journalLinesAfter + '; done=' + $restoreDone)
            $restoreShot = Save-Screenshot '09-test-restore-complete.png'
            Add-Result 'GUI: Restore result screenshot captured' (Test-Path -LiteralPath $restoreShot) $restoreShot
        }
        $clear = Get-ByAutomationId $phase2Window 'BtnClearAll'
        Invoke-Button $clear
        Start-Sleep -Milliseconds 400
        $general = Get-ByAutomationId $phase2Window 'BtnPresetRecommended'
        Invoke-Button $general
        Start-Sleep -Milliseconds 800
        $presetItems = @(Get-DataItems $phase2Window)
        $presetSelected = @($presetItems | Where-Object { $_ -notmatch 'Action=KEEP' }).Count
        Add-Result 'GUI: General preset selects an eligible row' ($presetSelected -eq 1) ('visibleNonKeep=' + $presetSelected)
        $presetShot = Save-Screenshot '10-test-preset.png'
        Add-Result 'GUI: preset screenshot captured' (Test-Path -LiteralPath $presetShot) $presetShot
        Invoke-Button $clear
        Start-Sleep -Milliseconds 300

        $workers = if ($phase2Process) { Get-ChildWorkerCount $phase2Process.Id } else { -1 }
        Add-Result 'GUI: no worker remains after Apply and Restore' ($workers -eq 0) ('childWorkers=' + $workers)
    }
} catch {
    Add-Result 'GUI phase 2' $false $_.Exception.Message
} finally {
    Close-Gui $phase2Window $phase2Process
    Clear-GuiTestRegistry
}

$passed = @($script:Results | Where-Object { $_.Passed }).Count
$failed = @($script:Results | Where-Object { -not $_.Passed }).Count
Write-Host ''
Write-Host ("GUI acceptance summary: {0} passed, {1} failed" -f $passed, $failed)
$lines = @()
foreach ($entry in $script:Results) {
    $status = if ($entry.Passed) { 'PASS' } else { 'FAIL' }
    $lines += ("{0}: {1} - {2}" -f $status, $entry.Name, $entry.Detail)
}
[System.IO.File]::WriteAllLines($ResultPath, [string[]]$lines, (New-Object System.Text.UTF8Encoding($true)))
if ($failed -gt 0) { exit 1 }
