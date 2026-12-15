#Requires -RunAsAdministrator
# Restore recorded BRT™ WinOptimizer changes.

[CmdletBinding(SupportsShouldProcess=$true)]
param()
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
$lines = @(Get-Content -LiteralPath $LogPath -Encoding UTF8 -ErrorAction Stop)
if (-not $lines -or $lines.Count -eq 0) {
    Write-Warning "Empty journal. Nothing to restore."
    exit 0
}

# Replay newest entries first.
[array]::Reverse($lines)

$stats = @{ Restored = 0; Skipped = 0; Errors = 0 }

foreach ($line in $lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    
    try {
        $entry = $line | ConvertFrom-Json
        
        Write-Verbose "Restoring $($entry.automation) -> $($entry.locator | ConvertTo-Json -Compress)"
        
        $actionResult = $null

        if ($entry.automation -eq "Script" -or $entry.automation -eq "Manual") {
            Write-Verbose " -> Skipping $($entry.automation). Automatic restore is unavailable."
            $actionResult = "Skipped"
        } elseif (-not $PSCmdlet.ShouldProcess("Restore $($entry.automation)", "Restore state to $($entry.before)")) {
            Write-Host "Skipped: restore $($entry.automation)" -ForegroundColor Yellow
            $actionResult = "WhatIf"
        } else {
            switch ($entry.automation) {
                "Registry" {
                    $loc = $entry.locator
                    $actualHive = $loc.hive
                    if ($loc.hive -eq "HKCU") {
                        $actualHive = Mount-HKCU
                        if (-not $actualHive) {
                            Write-Warning "Cannot resolve HKCU. Skipping $($loc.path)"
                            $actionResult = "Skipped"
                            break
                        }
                        $currentSid = $actualHive -replace "^HKU:\\", ""
                        if ($loc.sid -and ($loc.sid -ne $currentSid)) {
                            Write-Warning "SID mismatch. Journal user $($loc.sid), current user $currentSid. Skipping $($loc.path)"
                            $actionResult = "Skipped"
                            break
                        }
                    } elseif ($loc.hive -eq "HKLM") {
                        $actualHive = "HKLM:"
                    }
                    $fullPath = Join-Path $actualHive $loc.path

                    if ($null -eq $entry.before) {
                        Remove-ItemProperty -Path $fullPath -Name $loc.name -ErrorAction Stop
                    } else {
                        if (-not (Test-Path $fullPath)) { New-Item -Path $fullPath -Force -ErrorAction Stop | Out-Null }
                        if ($loc.type) {
                            Set-ItemProperty -Path $fullPath -Name $loc.name -Value $entry.before -Type $loc.type -ErrorAction Stop
                        } else {
                            Set-ItemProperty -Path $fullPath -Name $loc.name -Value $entry.before -ErrorAction Stop
                        }
                    }
                    $actionResult = "Restored"
                }
                "Service" {
                    $loc = $entry.locator
                    if ($entry.before -ne "Absent" -and $entry.before -ne "Unknown") {
                        Set-Service -Name $loc.service_name -StartupType $entry.before -ErrorAction Stop
                    }
                    $actionResult = "Restored"
                }
                "Appx" {
                    Write-Verbose " -> Skipping Appx. Reinstall the package manually."
                    $actionResult = "Skipped"
                }
                "ScheduledTask" {
                    $loc = $entry.locator
                    $paths = @($loc.task_paths)
                    $states = @($entry.before -split ",")
                    
                    if ($paths.Count -ne $states.Count) {
                        throw "Task path count ($($paths.Count)) differs from state count ($($states.Count))."
                    }
                    
                    for ($i = 0; $i -lt $paths.Count; $i++) {
                        $path = $paths[$i]
                        $state = $states[$i]
                        
                        if ($entry.after -eq "Absent") {
                            throw "Cannot recreate deleted task $path without its definition."
                        }
                        if ($state -in @("Ready", "Running", "Queued", "Enabled")) {
                            if ($path -match "^(.*)\\([^\\]+)$") {
                                $parent = $matches[1]
                                $tName = $matches[2]
                                $tPath = if ($parent -eq "") { "\" } else { "$parent\" }
                                Enable-ScheduledTask -TaskPath $tPath -TaskName $tName -ErrorAction Stop | Out-Null
                            } else {
                                Enable-ScheduledTask -TaskPath "\" -TaskName $path -ErrorAction Stop | Out-Null
                            }
                        } elseif ($state -eq "Absent") {
                            throw "Cannot restore $path from an absent state."
                        }
                    }
                    $actionResult = "Restored"
                }
                "OptionalFeature" {
                    $loc = $entry.locator
                    if ($entry.before -eq "Enabled") {
                        dism.exe /Online /Enable-Feature /FeatureName:$($loc.feature_name) /NoRestart
                        if ($LASTEXITCODE -notin @(0, 3010)) {
                            throw "DISM failed to restore feature $($loc.feature_name) (exit code $LASTEXITCODE)."
                        }
                    }
                    $actionResult = "Restored"
                }
                "Capability" {
                    $loc = $entry.locator
                    if ($entry.before -eq "Installed") {
                        dism.exe /Online /Add-Capability /CapabilityName:$($loc.feature_name) /NoRestart
                        if ($LASTEXITCODE -notin @(0, 3010)) {
                            throw "DISM failed to restore capability $($loc.feature_name) (exit code $LASTEXITCODE)."
                        }
                    }
                    $actionResult = "Restored"
                }
                default {
                    throw "Unknown automation type: $($entry.automation)"
                }
            }
        }

        if ($null -eq $actionResult) {
            throw "Internal error: actionResult was not assigned for $($entry.automation)."
        }

        if ($actionResult -eq "Restored") { $stats.Restored++ }
        if ($actionResult -eq "Skipped") { $stats.Skipped++ }
    } catch {
        Write-Error "Failed to restore journal entry: $($_.Exception.Message)"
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
