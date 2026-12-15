#Requires -RunAsAdministrator
# Apply the saved BRT™ WinOptimizer profile.

[CmdletBinding(SupportsShouldProcess=$true)]
param()
$RootDir = Split-Path $PSScriptRoot -Parent

$VerbosePreference = "Continue"

$ConfigPath = Join-Path $RootDir "components.json"
$LogPath = Join-Path $RootDir "applied_changes.jsonl"

Write-Verbose "Starting Apply"
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found: $ConfigPath"
    exit 1
}

Import-Module (Join-Path $RootDir "WinOptimizer\WinOptimizer.psd1") -Force -ErrorAction Stop
Invoke-PreFlightCheck | Out-Null

$sessionId = New-JournalSessionId
if (Test-Path $LogPath) {
    try {
        $priorOperations = @(Get-JournalOperations -LogPath $LogPath)
        $incomplete = @($priorOperations | Where-Object { $_.Status -eq "incomplete" })
        $failed = @($priorOperations | Where-Object { $_.Status -eq "failed" })
        $invalid = @($priorOperations | Where-Object { $_.Status -eq "invalid" })
        if ($incomplete.Count -gt 0) {
            Write-Warning "Journal contains $($incomplete.Count) incomplete operation(s). Run Restore.ps1 to reconcile them with the current system state."
        }
        if ($failed.Count -gt 0) {
            Write-Warning "Journal contains $($failed.Count) failed operation(s). Review and restore them if needed."
        }
        if ($invalid.Count -gt 0) {
            Write-Warning "Journal contains $($invalid.Count) invalid record(s). Restore.ps1 will report them."
        }
    } catch {
        Write-Warning "Could not inspect the existing journal: $($_.Exception.Message)"
    }
}

$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
$components = $config.components

# Process handlers in the order documented in docs/PRODUCT.md.
$phases = @(
    "Appx",
    "Service",
    "OptionalFeature",
    "Capability",
    "ScheduledTask",
    "Registry",
    "Script"
)

$stats = @{
    Applied = 0
    Skipped = 0
    Errors = 0
    Executed = 0
}

foreach ($phase in $phases) {
    Write-Host ""
    Write-Host ">>> Phase: $phase <<<" -ForegroundColor Cyan
    $phaseComponents = $components | Where-Object { $_.automation -eq $phase }
    
    foreach ($comp in $phaseComponents) {
        Write-Verbose "Processing [$($comp.id)] $($comp.name)"
        
        if ($comp.action -eq "SKIP" -or $comp.action -eq "-") {
            Write-Verbose "Skipped (SKIP)"
            $stats.Skipped++
            continue
        }
        
        # Check for incomplete payloads.
        $isMissingData = $false
        if ($comp.automation -eq "Registry") {
            foreach ($val in $comp.payload.values) {
                if ($val.type -eq "FIXME" -or $val.value -eq "FIXME" -or $val.path -eq "FIXME") {
                    $isMissingData = $true; break
                }
            }
        } elseif ($comp.automation -eq "Script" -and $comp.payload.script_block -match "FIXME") {
            $isMissingData = $true
        }

        if ($isMissingData) {
            Write-Verbose "Skipped (MISSING_DATA/FIXME)"
            $stats.Skipped++
            continue
        }
        
        if ($comp.action -eq "KEEP") {
            Write-Verbose "Skipped (KEEP)"
            $stats.Skipped++
            continue
        }
        
        try {
            if ($PSCmdlet.ShouldProcess($comp.name, "Apply $($comp.action)")) {
                switch ($comp.automation) {
                    "Appx" {
                        if ($comp.action -ne "REMOVE") { $stats.Skipped++; break }
                        $packageName = [string]$comp.payload.package_name
                        $before = Get-AppxState -PackageName $packageName
                        if ($before -ne "Installed") { $stats.Skipped++; break }
                        $locator = @{ package_name = $packageName }
                        $result = Invoke-JournaledChange -LogPath $LogPath -Session $sessionId -Automation "Appx" -Locator $locator -Before $before -PlannedAfter "Absent" -Mutate {
                            Set-AppxState -PackageName $packageName -Action $comp.action
                        } -ProbeAfter {
                            Get-AppxState -PackageName $packageName
                        }
                        if ($result.Changed) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "Service" {
                        $serviceName = [string]$comp.payload.service_name
                        $before = Get-ServiceState -ServiceName $serviceName
                        $target = if ($comp.action -eq "DISABLE") { "Disabled" } else { [string]$comp.payload.target_start_type }
                        if ($comp.action -notin @("DISABLE", "CONFIGURE") -or $before -eq "Absent" -or $before -eq $target) {
                            $stats.Skipped++
                            break
                        }
                        $locator = @{ service_name = $serviceName }
                        $result = Invoke-JournaledChange -LogPath $LogPath -Session $sessionId -Automation "Service" -Locator $locator -Before $before -PlannedAfter $target -Mutate {
                            Set-ServiceState -ServiceName $serviceName -Action $comp.action -TargetStartType $comp.payload.target_start_type
                        } -ProbeAfter {
                            Get-ServiceState -ServiceName $serviceName
                        }
                        if ($result.Changed) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "Registry" {
                        $registryChanged = $false
                        foreach ($val in $comp.payload.values) {
                            $targetSid = $null
                            if ($val.hive -eq "HKCU") {
                                $mnt = Mount-HKCU
                                if ($mnt -match "^HKU:\\(.*)$") {
                                    $targetSid = $matches[1]
                                } else {
                                    throw "Cannot determine the console user SID for HKCU."
                                }
                            }
                            
                            $beforeObj = Get-RegistryState -Hive $val.hive -Path $val.path -Name $val.name
                            $beforeValue = if ($null -ne $beforeObj) { $beforeObj.Value } else { $null }
                            $beforeType = if ($null -ne $beforeObj) { $beforeObj.Type } else { $null }
                            
                            $desiredType = $null
                            $desiredValue = $val.value
                            switch ($val.type) {
                                "REG_DWORD" { $desiredType = "DWord"; $desiredValue = [int]$val.value }
                                "REG_QWORD" { $desiredType = "QWord"; $desiredValue = [long]$val.value }
                                "REG_BINARY" { $desiredType = "Binary"; $desiredValue = [byte[]]$val.value }
                                "REG_MULTI_SZ" { $desiredType = "MultiString"; $desiredValue = [string[]]$val.value }
                                "REG_EXPAND_SZ" { $desiredType = "ExpandString"; $desiredValue = [string]$val.value }
                                "REG_SZ" { $desiredType = "String"; $desiredValue = [string]$val.value }
                                default { throw "Unsupported registry value type: $($val.type)" }
                            }
                            
                            $needsChange = $false
                            if ($comp.action -eq "DISABLE" -or $comp.action -eq "CONFIGURE") {
                                $needsChange = ($null -eq $beforeObj) -or ($beforeObj.Type -ne $desiredType) -or
                                    (-not (Test-StateEquals -Before $beforeValue -After $desiredValue))
                            } elseif ($comp.action -eq "REMOVE" -or $comp.action -eq "CLEAR") {
                                $needsChange = ($null -ne $beforeObj)
                            }
                            if (-not $needsChange) { continue }
                            
                            $loc = @{ hive = $val.hive; path = $val.path; name = $val.name; type = $beforeType; target_type = $val.type }
                            if ($targetSid) { $loc.sid = $targetSid }
                            $planned = if ($comp.action -eq "REMOVE" -or $comp.action -eq "CLEAR") { $null } else { $desiredValue }
                            
                            $result = Invoke-JournaledChange -LogPath $LogPath -Session $sessionId -Automation "Registry" -Locator $loc -Before $beforeValue -PlannedAfter $planned -Mutate {
                                Set-RegistryState -Hive $val.hive -Path $val.path -Name $val.name -Type $val.type -Value $val.value -Action $comp.action
                            } -ProbeAfter {
                                $probe = Get-RegistryState -Hive $val.hive -Path $val.path -Name $val.name
                                if ($null -eq $probe) { $null } else { $probe.Value }
                            }
                            $registryChanged = $true
                        }
                        if ($registryChanged) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "ScheduledTask" {
                        $taskChanged = $false
                        foreach ($tpath in $comp.payload.task_paths) {
                            $raw = @(Get-ScheduledTaskState -TaskPaths @($tpath))
                            $rawState = if ($raw.Count -gt 0) { [string]$raw[0] } else { "Absent" }
                            $before = Get-ScheduledTaskConfigState -State $rawState
                            
                            $needsChange = $false
                            if ($comp.action -eq "DISABLE") {
                                $needsChange = $before -notin @("Disabled", "Absent")
                            } elseif ($comp.action -eq "REMOVE") {
                                $needsChange = $before -ne "Absent"
                            }
                            if (-not $needsChange) { continue }
                            
                            $planned = if ($comp.action -eq "REMOVE") { "Absent" } else { "Disabled" }
                            $taskLocator = @{ task_paths = @($tpath) }
                            $result = Invoke-JournaledChange -LogPath $LogPath -Session $sessionId -Automation "ScheduledTask" -Locator $taskLocator -Before $before -PlannedAfter $planned -Mutate {
                                Set-ScheduledTaskState -TaskPaths @($tpath) -Action $comp.action
                            } -ProbeAfter {
                                $probe = @(Get-ScheduledTaskState -TaskPaths @($tpath))
                                $probeState = if ($probe.Count -gt 0) { [string]$probe[0] } else { "Absent" }
                                Get-ScheduledTaskConfigState -State $probeState
                            }
                            if ($result.Changed) { $taskChanged = $true }
                        }
                        if ($taskChanged) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "OptionalFeature" {
                        $featureName = [string]$comp.payload.feature_name
                        $before = Get-OptionalFeatureState -FeatureName $featureName
                        if ($comp.action -notin @("REMOVE", "DISABLE") -or $before -ne "Enabled") {
                            $stats.Skipped++
                            break
                        }
                        $locator = @{ feature_name = $featureName }
                        $result = Invoke-JournaledChange -LogPath $LogPath -Session $sessionId -Automation "OptionalFeature" -Locator $locator -Before $before -PlannedAfter "Disabled" -Mutate {
                            Set-OptionalFeatureState -FeatureName $featureName -Action $comp.action
                        } -ProbeAfter {
                            Get-OptionalFeatureState -FeatureName $featureName -Refresh
                        }
                        if ($result.Changed) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "Capability" {
                        $featureName = [string]$comp.payload.feature_name
                        $before = Get-CapabilityState -FeatureName $featureName
                        if ($comp.action -ne "REMOVE" -or $before -ne "Installed") {
                            $stats.Skipped++
                            break
                        }
                        $locator = @{ feature_name = $featureName }
                        $result = Invoke-JournaledChange -LogPath $LogPath -Session $sessionId -Automation "Capability" -Locator $locator -Before $before -PlannedAfter "NotPresent" -Mutate {
                            Set-CapabilityState -FeatureName $featureName -Action $comp.action
                        } -ProbeAfter {
                            Get-CapabilityState -FeatureName $featureName -Refresh
                        }
                        if ($result.Changed) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "Script" {
                        $scriptBlock = [scriptblock]::Create($comp.payload.script_block)
                        Write-Verbose "[Script] Running $($comp.id)"
                        Invoke-Command -ScriptBlock $scriptBlock
                        $stats.Executed++
                    }
                    default {
                        throw "Unsupported automation: $($comp.automation)"
                    }
                }
            } else {
                Write-Host "Skipped: $($comp.action) for $($comp.name)" -ForegroundColor Yellow
            }
        } catch {
            Write-Error "Failed to apply $($comp.name): $($_.Exception.Message)"
            $stats.Errors++
        }
    }
}

Write-Host "========================================="
Write-Host "BRT™ WinOptimizer apply summary"
Write-Host "========================================="
Write-Host "Applied: $($stats.Applied)"
Write-Host "Skipped: $($stats.Skipped)"
Write-Host "Scripts executed: $($stats.Executed)"
Write-Host "Errors: $($stats.Errors)"
Write-Host "========================================="

if (Test-Path $LogPath) {
    try {
        $sessionOperations = @(Get-JournalOperations -LogPath $LogPath | Where-Object { $_.Session -eq $sessionId })
        if ($sessionOperations.Count -gt 0) {
            Write-Host "Journal session: $sessionId"
            Write-Host "Restore this session: .\scripts\Restore.ps1 -Session $sessionId"
        }
    } catch {
        Write-Warning "Could not read the journal after Apply: $($_.Exception.Message)"
    }
}

if ($stats.Errors -gt 0) { exit 1 }
