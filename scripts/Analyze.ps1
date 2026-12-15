#Requires -RunAsAdministrator
# Compare system state with components.json.

[CmdletBinding()]
param()
$RootDir = Split-Path $PSScriptRoot -Parent

Write-Host "[DIAG] Starting analysis."

$ConfigPath = Join-Path $RootDir "components.json"
$ReportPath = Join-Path $RootDir "analyze_report.txt"

Write-Host "[DIAG] Checking configuration..."
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Configuration file not found: $ConfigPath"
    exit 1
}

Write-Host "[DIAG] Importing WinOptimizer.psd1..."
Import-Module (Join-Path $RootDir "WinOptimizer\WinOptimizer.psd1") -Force -ErrorAction Stop
Write-Host "[DIAG] Module imported."

Write-Host "[DIAG] Running preflight checks..."
Invoke-PreFlightCheck | Out-Null
Write-Host "[DIAG] Preflight checks complete."

Write-Verbose "Reading configuration"
$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
$components = $config.components

$stats = @{
    Compliant = 0
    Drift = 0
    MissingData = 0
    Skipped = 0
    Errors = 0
}

$report = @()

Write-Host "[DIAG] Checking components..."
foreach ($comp in $components) {
    Write-Verbose "Checking [$($comp.id)] $($comp.name)"
    
    if ($comp.action -eq "SKIP" -or $comp.action -eq "-") {
        Write-Verbose " -> Skipped"
        $stats.Skipped++
        continue
    }

    $isMissingData = $false

    # Check for incomplete payloads.
    if ($comp.automation -eq "Registry") {
        foreach ($val in $comp.payload.values) {
            if ($val.type -eq "FIXME" -or $val.value -eq "FIXME" -or $val.path -eq "FIXME") {
                $isMissingData = $true
                break
            }
        }
    } elseif ($comp.automation -eq "Script") {
        if ($comp.payload.script_block -match "FIXME") {
            $isMissingData = $true
        }
    } elseif ($comp.automation -eq "Manual" -or $comp.automation -eq "None") {
        Write-Verbose " -> Skipping manual or unmanaged component"
        $stats.Skipped++
        continue
    }

    if ($isMissingData) {
        Write-Verbose " -> MISSING_DATA (FIXME placeholder)"
        $stats.MissingData++
        $report += "[MISSING_DATA] $($comp.name) ($($comp.id))"
        continue
    }

    try {
        $drift = $false
        $currentState = "Unknown"
        $expectedState = "Unknown"

        switch ($comp.automation) {
            "Appx" {
                $currentState = Get-AppxState -PackageName $comp.payload.package_name
                if ($comp.action -eq "REMOVE") {
                    $expectedState = "Absent"
                    if ($currentState -ne $expectedState) { $drift = $true }
                } else {
                    # KEEP has no install action, so presence is informational rather than a requirement.
                    $expectedState = $currentState
                }
            }
            "Service" {
                $currentState = Get-ServiceState -ServiceName $comp.payload.service_name
                $expectedState = if ($comp.action -eq "DISABLE") { "Disabled" } else { $comp.payload.target_start_type }
                if ($currentState -ne $expectedState) { $drift = $true }
            }
            "Registry" {
                foreach ($val in $comp.payload.values) {
                    $currentValObj = Get-RegistryState -Hive $val.hive -Path $val.path -Name $val.name
                    $actualValue = if ($null -ne $currentValObj) { $currentValObj.Value } else { $null }
                    $currentState = $actualValue
                    $expectedState = $val.value
                    
                    if ($comp.action -eq "DISABLE" -or $comp.action -eq "CONFIGURE" -or $comp.action -eq "KEEP") {
                        $expectedKind = $null
                        if ($val.type -eq "REG_DWORD") {
                            $expectedKind = "DWord"
                            $expectedState = [int]$val.value
                        }
                        if (($expectedKind -and $currentValObj.Type -ne $expectedKind) -or
                            -not (Test-StateEquals -Before $actualValue -After $expectedState)) { $drift = $true; break }
                    } elseif ($comp.action -eq "REMOVE" -or $comp.action -eq "CLEAR") {
                        if ($null -ne $actualValue) { $drift = $true; break }
                        $expectedState = "Null"
                    }
                }
            }
            "ScheduledTask" {
                $currentState = Get-ScheduledTaskState -TaskPaths $comp.payload.task_paths
                if ($comp.action -eq "DISABLE") {
                    if ($currentState -contains "Ready" -or $currentState -contains "Running" -or $currentState -contains "Queued") { $drift = $true }
                    $expectedState = "Disabled/Absent"
                } elseif ($comp.action -eq "REMOVE") {
                    if ($currentState -match "Ready|Disabled|Running|Queued") { $drift = $true }
                    $expectedState = "Absent"
                } else {
                    # KEEP has no create action, so presence is informational rather than a requirement.
                    $expectedState = "Current"
                }
                $currentState = $currentState -join ", "
            }
            "OptionalFeature" {
                $currentState = Get-OptionalFeatureState -FeatureName $comp.payload.feature_name
                if ($comp.action -eq "REMOVE" -or $comp.action -eq "DISABLE") {
                    $expectedState = "Disabled/Absent"
                    if ($currentState -eq "Enabled") { $drift = $true }
                } else {
                    # KEEP has no enable action, so the current state is accepted.
                    $expectedState = $currentState
                }
            }
            "Capability" {
                $currentState = Get-CapabilityState -FeatureName $comp.payload.feature_name
                if ($comp.action -eq "REMOVE") {
                    $expectedState = "NotPresent/Absent"
                    if ($currentState -eq "Installed") { $drift = $true }
                } else {
                    # KEEP has no install action, so the current state is accepted.
                    $expectedState = $currentState
                }
            }
            "Script" {
                # Scripts have no state probe.
                if ($comp.action -ne "KEEP") {
                    $drift = $true
                    $expectedState = "Executed"
                    $currentState = "Pending"
                }
            }
            default { throw "Unsupported automation: $($comp.automation)" }
        }

        if ($drift) {
            $stats.Drift++
            $warnStr = if ($comp.confidence -eq "Low") { " [Low confidence]" } else { "" }
            Write-Verbose " -> DRIFT: expected '$expectedState', found '$currentState'$warnStr"
            $report += "[DRIFT] $($comp.name) ($($comp.id)) - Expected: $expectedState, Actual: $currentState$warnStr"
        } else {
            $stats.Compliant++
            Write-Verbose " -> COMPLIANT"
        }

    } catch {
        Write-Verbose " -> ERROR: $($_.Exception.Message)"
        $stats.Errors++
        $report += "[ERROR] $($comp.name) ($($comp.id)) - $($_.Exception.Message)"
    }
}

Write-Host "========================================="
Write-Host "BRT™ WinOptimizer audit"
Write-Host "========================================="
Write-Host "Components: $($components.Count)"
Write-Host "Compliant: $($stats.Compliant)"
Write-Host "Drift: $($stats.Drift)"
Write-Host "Skipped: $($stats.Skipped)"
Write-Host "Missing data: $($stats.MissingData)"
Write-Host "Errors: $($stats.Errors)"
Write-Host "========================================="

$reportContent = $report -join "`r`n"
Set-Content -LiteralPath $ReportPath -Value $reportContent -Encoding UTF8 -ErrorAction Stop
Write-Host "Report: $ReportPath"

if ($stats.Errors -gt 0) { exit 1 }