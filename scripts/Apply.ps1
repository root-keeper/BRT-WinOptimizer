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
    Write-Host "`n>>> Phase: $phase <<<" -ForegroundColor Cyan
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
                $result = $null
                $locator = $null

                switch ($comp.automation) {
                    "Appx" {
                        $result = Set-AppxState -PackageName $comp.payload.package_name -Action $comp.action
                        $locator = @{ package_name = $comp.payload.package_name }
                    }
                    "Service" {
                        $result = Set-ServiceState -ServiceName $comp.payload.service_name -Action $comp.action -TargetStartType $comp.payload.target_start_type
                        $locator = @{ service_name = $comp.payload.service_name }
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
                            $r = Set-RegistryState -Hive $val.hive -Path $val.path -Name $val.name -Type $val.type -Value $val.value -Action $comp.action
                            $loc = @{ hive = $val.hive; path = $val.path; name = $val.name; type = $r.before_type }
                            if ($targetSid) { $loc.sid = $targetSid }
                            if (-not (Test-StateEquals -Before $r.before -After $r.after)) {
                                Write-AuditLog -LogPath $LogPath -Automation "Registry" -Locator $loc -Before $r.before -After $r.after
                                $registryChanged = $true
                            }
                        }
                        if ($registryChanged) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "ScheduledTask" {
                        $taskChanged = $false
                        foreach ($tpath in $comp.payload.task_paths) {
                            $taskResult = Set-ScheduledTaskState -TaskPaths @($tpath) -Action $comp.action
                            $taskLocator = @{ task_paths = @($tpath) }
                            if (-not (Test-StateEquals -Before $taskResult.before -After $taskResult.after)) {
                                Write-AuditLog -LogPath $LogPath -Automation "ScheduledTask" -Locator $taskLocator -Before $taskResult.before -After $taskResult.after
                                $taskChanged = $true
                            }
                        }
                        if ($taskChanged) { $stats.Applied++ } else { $stats.Skipped++ }
                    }
                    "OptionalFeature" {
                        $result = Set-OptionalFeatureState -FeatureName $comp.payload.feature_name -Action $comp.action
                        $locator = @{ feature_name = $comp.payload.feature_name }
                    }
                    "Capability" {
                        $result = Set-CapabilityState -FeatureName $comp.payload.feature_name -Action $comp.action
                        $locator = @{ feature_name = $comp.payload.feature_name }
                    }
                    "Script" {
                        $scriptBlock = [scriptblock]::Create($comp.payload.script_block)
                        Write-Verbose "[Script] Running $($comp.id)"
                        Invoke-Command -ScriptBlock $scriptBlock
                        $stats.Executed++
                    }
                }

                if ($result -and $locator) {
                    if (-not (Test-StateEquals -Before $result.before -After $result.after)) {
                        Write-AuditLog -LogPath $LogPath -Automation $comp.automation -Locator $locator -Before $result.before -After $result.after
                        $stats.Applied++
                    } else {
                        $stats.Skipped++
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
