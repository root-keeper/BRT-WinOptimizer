#Requires -RunAsAdministrator
# Restore recorded BRT™ WinOptimizer changes.

[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [string]$Session,
    [switch]$ListSessions
)
$RootDir = Split-Path $PSScriptRoot -Parent

$VerbosePreference = "Continue"
$LogPath = Join-Path $RootDir "applied_changes.jsonl"

Write-Verbose "Starting Restore"
if (-not (Test-Path $LogPath)) {
    Write-Error "Cannot restore without the journal: $LogPath"
    exit 1
}

Import-Module (Join-Path $RootDir "WinOptimizer\WinOptimizer.psd1") -Force -ErrorAction Stop
Invoke-PreFlightCheck | Out-Null

Write-Verbose "Reading journal..."
$operations = @(Get-JournalOperations -LogPath $LogPath)
if ($operations.Count -eq 0) {
    Write-Warning "Empty journal. Nothing to restore."
    exit 0
}

$sessions = @(Get-JournalSessions -LogPath $LogPath)
if ($ListSessions) {
    Write-Host "BRT™ WinOptimizer journal sessions"
    Write-Host "-----------------------------------"
    foreach ($s in $sessions) {
        Write-Host ("Session: {0} | operations={1} applied={2} failed={3} incomplete={4} legacy={5} invalid={6} first={7} last={8}" -f $s.Session, $s.Operations, $s.Applied, $s.Failed, $s.Incomplete, $s.Legacy, $s.Invalid, $s.FirstTimestamp, $s.LastTimestamp)
    }
    exit 0
}

if ($Session) {
    # In new journals each Apply run has its own session id. Old records use the synthetic "legacy" session.
    $selectedOperations = @($operations | Where-Object { $_.Session -eq $Session })
    if ($selectedOperations.Count -eq 0) {
        Write-Error "Session '$Session' was not found in the journal."
        Write-Host "Available sessions:"
        foreach ($s in $sessions) { Write-Host ("  " + $s.Session) }
        exit 1
    }
} else {
    $selectedOperations = $operations
}

# Replay newest operations first.
$selectedOperations = @($selectedOperations | Sort-Object Order -Descending)

$stats = @{ Restored = 0; Skipped = 0; Errors = 0 }

foreach ($op in $selectedOperations) {
    if ($op.Status -eq "invalid") {
        Write-Error ("Invalid journal record: {0}" -f $op.Error)
        $stats.Errors++
        continue
    }
    
    if ($op.Status -eq "incomplete") {
        Write-Warning ("Operation {0} ({1}) is incomplete: it was prepared without a result. The current state will be checked before restoring." -f $op.OperationId, $op.Automation)
    } elseif ($op.Status -eq "failed") {
        Write-Warning ("Operation {0} ({1}) failed. The current state will be checked before restoring." -f $op.OperationId, $op.Automation)
    }
    
    try {
        $automation = [string]$op.Automation
        $locator = $op.Locator
        
        Write-Verbose "Restoring $automation -> $($locator | ConvertTo-Json -Compress)"
        $actionResult = $null
        
        if ($automation -eq "Script" -or $automation -eq "Manual") {
            Write-Verbose " -> Skipping $automation. Automatic restore is unavailable."
            $actionResult = "Skipped"
        } elseif (-not $PSCmdlet.ShouldProcess("Restore $automation", "Restore state to $($op.Before)")) {
            Write-Host "Skipped: restore $automation" -ForegroundColor Yellow
            $actionResult = "WhatIf"
        } else {
            if (-not $locator) { throw "Journal operation has no locator." }
            switch ($automation) {
                "Registry" {
                    if (-not $locator.hive -or -not $locator.path -or -not $locator.name) {
                        throw "Registry locator is incomplete."
                    }
                    $actualHive = $locator.hive
                    if ($locator.hive -eq "HKCU") {
                        $actualHive = Mount-HKCU
                        if (-not $actualHive) {
                            Write-Warning "Cannot resolve HKCU. Skipping $($locator.path)"
                            $actionResult = "Skipped"
                            break
                        }
                        $currentSid = $actualHive -replace "^HKU:\\", ""
                        if ($locator.sid -and ($locator.sid -ne $currentSid)) {
                            Write-Warning "SID mismatch. Journal user $($locator.sid), current user $currentSid. Skipping $($locator.path)"
                            $actionResult = "Skipped"
                            break
                        }
                    } elseif ($locator.hive -eq "HKLM") {
                        $actualHive = "HKLM:"
                    } else {
                        throw "Unsupported hive: $($locator.hive)"
                    }
                    
                    $currentObj = Get-RegistryState -Hive $locator.hive -Path $locator.path -Name $locator.name
                    $currentValue = if ($null -ne $currentObj) { $currentObj.Value } else { $null }
                    $currentType = if ($null -ne $currentObj) { $currentObj.Type } else { $null }
                    $restoreType = switch ([string]$locator.type) {
                        "DWord" { "REG_DWORD" }
                        "QWord" { "REG_QWORD" }
                        "Binary" { "REG_BINARY" }
                        "MultiString" { "REG_MULTI_SZ" }
                        "ExpandString" { "REG_EXPAND_SZ" }
                        "String" { "REG_SZ" }
                        default { [string]$locator.type }
                    }
                    
                    if ($null -eq $op.Before) {
                        if ($null -eq $currentObj) {
                            Write-Verbose " -> Already absent"
                            $actionResult = "Skipped"
                            break
                        }
                        $null = Set-RegistryState -Hive $locator.hive -Path $locator.path -Name $locator.name -Type $restoreType -Value $null -Action "CLEAR"
                    } else {
                        $typeMatches = (-not $locator.type) -or ($currentType -eq $locator.type)
                        if ($typeMatches -and (Test-StateEquals -Before $currentValue -After $op.Before)) {
                            Write-Verbose " -> Already at the previous state"
                            $actionResult = "Skipped"
                            break
                        }
                        $null = Set-RegistryState -Hive $locator.hive -Path $locator.path -Name $locator.name -Type $restoreType -Value $op.Before -Action "CONFIGURE"
                    }
                    $actionResult = "Restored"
                }
                "Service" {
                    $serviceName = [string]$locator.service_name
                    $beforeState = [string]$op.Before
                    if (-not $serviceName) { throw "Service locator is incomplete." }
                    if ($beforeState -in @("Absent", "Unknown", "")) {
                        Write-Verbose " -> Previous startup type is not restorable"
                        $actionResult = "Skipped"
                        break
                    }
                    $currentState = Get-ServiceState -ServiceName $serviceName
                    if ($currentState -eq $beforeState) {
                        Write-Verbose " -> Already at the previous startup type"
                        $actionResult = "Skipped"
                        break
                    }
                    $null = Set-ServiceState -ServiceName $serviceName -Action "CONFIGURE" -TargetStartType $beforeState
                    $actionResult = "Restored"
                }
                "Appx" {
                    Write-Verbose " -> Skipping Appx. Reinstall the package manually."
                    $actionResult = "Skipped"
                }
                "ScheduledTask" {
                    $paths = @($locator.task_paths)
                    $beforeStates = @([string]$op.Before -split ",")
                    $afterStates = @([string]$op.After -split ",")
                    if ($paths.Count -ne $beforeStates.Count) {
                        throw "Task path count ($($paths.Count)) differs from before state count ($($beforeStates.Count))."
                    }
                    if ($paths.Count -ne $afterStates.Count) {
                        throw "Task path count ($($paths.Count)) differs from after state count ($($afterStates.Count))."
                    }
                    
                    $taskRestored = $false
                    for ($i = 0; $i -lt $paths.Count; $i++) {
                        $path = [string]$paths[$i]
                        $beforeState = Get-ScheduledTaskConfigState -State ([string]$beforeStates[$i])
                        $afterState = [string]$afterStates[$i]
                        
                        if ($afterState -eq "Absent") {
                            throw "Cannot recreate deleted task $path without its definition."
                        }
                        if ($beforeState -eq "Absent") {
                            throw "Cannot restore $path from an absent state."
                        }
                        if ($beforeState -eq "Enabled") {
                            $currentRaw = @(Get-ScheduledTaskState -TaskPaths @($path))
                            $currentValue = if ($currentRaw.Count -gt 0) { [string]$currentRaw[0] } else { "Absent" }
                            $currentConfig = Get-ScheduledTaskConfigState -State $currentValue
                            if ($currentConfig -eq "Enabled") {
                                Write-Verbose " -> $path is already enabled"
                                continue
                            }
                                                        $taskResult = Set-ScheduledTaskState -TaskPaths @($path) -Action "ENABLE"
                            if ($taskResult.after -ne "Enabled") {
                                throw "Could not enable task $path (state after: $($taskResult.after))."
                            }
                            $taskRestored = $true
                        } else {
                            Write-Verbose " -> $path previous state '$beforeState' does not require enabling"
                        }
                    }
                    if ($taskRestored) { $actionResult = "Restored" } else { $actionResult = "Skipped" }
                }
                "OptionalFeature" {
                    $featureName = [string]$locator.feature_name
                    if (-not $featureName) { throw "Feature locator is incomplete." }
                    if ($op.Before -eq "Enabled") {
                        $currentState = Get-OptionalFeatureState -FeatureName $featureName -Refresh
                        if ($currentState -eq "Enabled") {
                            Write-Verbose " -> Feature is already enabled"
                            $actionResult = "Skipped"
                            break
                        }
                        dism.exe /Online /Enable-Feature /FeatureName:$featureName /NoRestart
                        if ($LASTEXITCODE -notin @(0, 3010)) {
                            throw "DISM failed to restore feature $featureName (exit code $LASTEXITCODE)."
                        }
                        $actionResult = "Restored"
                    } else {
                        Write-Verbose " -> Previous feature state '$($op.Before)' does not require enabling"
                        $actionResult = "Skipped"
                    }
                }
                "Capability" {
                    $featureName = [string]$locator.feature_name
                    if (-not $featureName) { throw "Capability locator is incomplete." }
                    if ($op.Before -eq "Installed") {
                        $currentState = Get-CapabilityState -FeatureName $featureName -Refresh
                        if ($currentState -eq "Installed") {
                            Write-Verbose " -> Capability is already installed"
                            $actionResult = "Skipped"
                            break
                        }
                        dism.exe /Online /Add-Capability /CapabilityName:$featureName /NoRestart
                        if ($LASTEXITCODE -notin @(0, 3010)) {
                            throw "DISM failed to restore capability $featureName (exit code $LASTEXITCODE)."
                        }
                        $actionResult = "Restored"
                    } else {
                        Write-Verbose " -> Previous capability state '$($op.Before)' does not require installation"
                        $actionResult = "Skipped"
                    }
                }
                default {
                    throw "Unknown automation type: $automation"
                }
            }
        }
        
        if ($null -eq $actionResult) {
            throw "Internal error: actionResult was not assigned for $automation."
        }
        
        if ($actionResult -eq "Restored") { $stats.Restored++ }
        if ($actionResult -eq "Skipped") { $stats.Skipped++ }
    } catch {
        Write-Error "Failed to restore journal operation $($op.OperationId): $($_.Exception.Message)"
        $stats.Errors++
    }
}

Write-Host "========================================="
Write-Host "BRT™ WinOptimizer restore summary"
Write-Host "========================================="
Write-Host "Restored: $($stats.Restored)"
Write-Host "Skipped: $($stats.Skipped)"
Write-Host "Errors: $($stats.Errors)"
Write-Host "========================================="

if ($stats.Errors -gt 0) { exit 1 }
