# BRT™ WinOptimizer core module

function Mount-HKCU {
    <#
    .SYNOPSIS
    Resolve the console user's loaded registry hive on the HKU drive.
    #>
    $consoleUser = (Get-CimInstance Win32_ComputerSystem).UserName
    
    if ([string]::IsNullOrWhiteSpace($consoleUser)) {
        Write-Warning "Cannot identify the console user. Check for an active session."
        return $null
    }
    
    try {
        $objUser = New-Object System.Security.Principal.NTAccount($consoleUser)
        $sid = $objUser.Translate([System.Security.Principal.SecurityIdentifier]).Value
        
        if ($sid) {
            if (-not (Test-Path "HKU:")) {
                New-PSDrive -Name HKU -PSProvider Registry -Root HKEY_USERS -Scope Global | Out-Null
            }
            return "HKU:\$sid"
        }
    } catch {
        Write-Warning "Cannot resolve the SID for '$consoleUser': $_"
    }
    
    return $null
}

function Invoke-PreFlightCheck {
    <#
    .SYNOPSIS
    Check elevation and Windows version, then collect hardware indicators.
    The profile is informational and does not filter components.
    #>
    Write-Verbose "[Pre-Flight] Checking system..."

    # Administrator privileges
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        throw "Run BRT™ WinOptimizer as administrator."
    }

    # Windows version
    $os = Get-CimInstance Win32_OperatingSystem
    if ($os.Caption -notmatch "Windows 11") {
        Write-Warning "Expected Windows 11. Detected $($os.Caption)."
    }
    $build = [Environment]::OSVersion.Version.Build
    if ($build -lt 22000) {
        Write-Warning "Build $build is below the Windows 11 baseline (22000)."
    }

    # 3. Hardware Capability Profile
    $hwProfile = @{
        HasNFC = $false
        HasBattery = $false
        HasCamera = $false
        HasNPU = $false
    }

    # Proximity devices
    if (Get-PnpDevice -Class Proximity -ErrorAction SilentlyContinue) {
        $hwProfile.HasNFC = $true
    }

    # Battery
    if (Get-WmiObject Win32_Battery -ErrorAction SilentlyContinue) {
        $hwProfile.HasBattery = $true
    }

    # Camera
    if (Get-PnpDevice -Class Image -ErrorAction SilentlyContinue | Where-Object Status -eq "OK") {
        $hwProfile.HasCamera = $true
    }
    if (Get-PnpDevice -Class Camera -ErrorAction SilentlyContinue | Where-Object Status -eq "OK") {
        $hwProfile.HasCamera = $true
    }

    # NPU name heuristic
    if (Get-PnpDevice | Where-Object { $_.FriendlyName -match "NPU|Neural Processing Unit" -and $_.Status -eq "OK" }) {
        $hwProfile.HasNPU = $true
    }

    Write-Verbose "[Pre-Flight] Hardware profile"
    $hwProfile.GetEnumerator() | ForEach-Object { Write-Verbose "  $($_.Name): $($_.Value)" }

    return $hwProfile
}

# -----------------
# GETTERS
# -----------------

function Get-AppxState {
    param([string]$PackageName)
    $pkg = Get-AppxPackage -Name $PackageName -AllUsers -ErrorAction SilentlyContinue
    if ($pkg) {
        return "Installed"
    }
    return "Absent"
}

function Get-ServiceState {
    param([string]$ServiceName)
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($svc) {
        return $svc.StartType.ToString() # "Automatic", "Disabled", "Manual"
    }
    return "Absent"
}

function Get-RegistryState {
    param(
        [string]$Hive,
        [string]$Path,
        [string]$Name
    )
    
    # Resolve HKCU for the console user.
    $actualHive = $Hive
    if ($Hive -eq "HKCU") {
        $mounted = Mount-HKCU
        if ($mounted) {
            $actualHive = $mounted
        } else {
            throw "Cannot resolve HKCU for the console user. Skipping component."
        }
    } elseif ($Hive -eq "HKLM") {
        $actualHive = "HKLM:"
    }

    $fullPath = Join-Path $actualHive $Path
    
    try {
        $val = Get-ItemPropertyValue -Path $fullPath -Name $Name -ErrorAction Stop
        $key = Get-Item -Path $fullPath -ErrorAction Stop
        $kind = $key.GetValueKind($Name).ToString()
        return @{ Value = $val; Type = $kind }
    } catch {
        return $null # Missing or unreadable value
    }
}

function Get-ScheduledTaskState {
    param([string[]]$TaskPaths)
    $states = @()
    foreach ($path in $TaskPaths) {
        $task = $null
        if ($path -match "^(.*)\\([^\\]+)$") {
            $parent = $matches[1]
            $tName = $matches[2]
            $tPath = if ($parent -eq "") { "\" } else { "$parent\" }
            $task = Get-ScheduledTask -TaskPath $tPath -TaskName $tName -ErrorAction SilentlyContinue
        } else {
            $task = Get-ScheduledTask -TaskPath "\" -TaskName $path -ErrorAction SilentlyContinue
        }
        
        if ($task) {
            $states += $task.State.ToString()
        } else {
            $states += "Absent"
        }
    }
    return $states
}

function Get-ScheduledTaskConfigState {
    param([string]$State)
    if ($State -in @("Ready", "Running", "Queued", "Enabled")) {
        return "Enabled"
    }
    return $State
}

$script:OptFeatureCache = $null

function Get-OptionalFeatureState {
    [CmdletBinding()]
    param([string]$FeatureName, [switch]$Refresh)
    
    if ($Refresh -or $null -eq $script:OptFeatureCache) {
        Write-Host "[DISM] Reading optional features..." -ForegroundColor Yellow
        $script:OptFeatureCache = @{}
        $dismOut = dism.exe /Online /Get-Features /English
        $currentFeat = $null
        foreach ($line in $dismOut) {
            if ($line -match "^Feature Name : (.*)$") {
                $currentFeat = $matches[1].Trim()
            } elseif ($line -match "^State : (.*)$" -and $currentFeat) {
                $script:OptFeatureCache[$currentFeat] = $matches[1].Trim()
                $currentFeat = $null
            }
        }
        Write-Host "[DISM] Feature scan finished." -ForegroundColor Green
    }
    
    if ($script:OptFeatureCache.ContainsKey($FeatureName)) {
        return $script:OptFeatureCache[$FeatureName]
    }
    return "Absent"
}

$script:CapabilityCache = $null

function Get-CapabilityState {
    [CmdletBinding()]
    param([string]$FeatureName, [switch]$Refresh)
    
    if ($Refresh -or $null -eq $script:CapabilityCache) {
        Write-Host "[DISM] Reading capabilities..." -ForegroundColor Yellow
        $script:CapabilityCache = @{}
        $dismOut = dism.exe /Online /Get-Capabilities /English
        $currentCap = $null
        foreach ($line in $dismOut) {
            if ($line -match "^Capability Identity : (.*)$") {
                $currentCap = $matches[1].Trim()
            } elseif ($line -match "^State : (.*)$" -and $currentCap) {
                # Normalize "Not Present" to "NotPresent".
                $state = $matches[1].Trim() -replace " ", ""
                $script:CapabilityCache[$currentCap] = $state
                $currentCap = $null
            }
        }
        Write-Host "[DISM] Capability scan finished." -ForegroundColor Green
    }
    
    if ($script:CapabilityCache.ContainsKey($FeatureName)) {
        return $script:CapabilityCache[$FeatureName]
    }
    return "Absent"
}


# -----------------
# SETTERS
# -----------------

function Set-AppxState {
    [CmdletBinding()]
    param([string]$PackageName, [string]$Action)
    
    $before = Get-AppxState -PackageName $PackageName
    $after = $before
    
    if ($Action -eq "REMOVE" -and $before -eq "Installed") {
        Write-Verbose "[Appx] Removing $PackageName"
        Get-AppxPackage -Name $PackageName -AllUsers -ErrorAction SilentlyContinue | Remove-AppxPackage -AllUsers -ErrorAction Stop
        $after = "Absent"
    }
    
    return @{ before = $before; after = $after }
}

function Set-ServiceState {
    [CmdletBinding()]
    param([string]$ServiceName, [string]$Action, [string]$TargetStartType)
    
    $before = Get-ServiceState -ServiceName $ServiceName
    $after = $before
    
    if ($Action -eq "KEEP") {
        Write-Verbose "[Service] Keeping $ServiceName"
        return @{ before = $before; after = $after }
    }
    
    if ($Action -in @("DISABLE", "CONFIGURE")) {
        $actualTarget = if ($Action -eq "DISABLE") { "Disabled" } else { $TargetStartType }
        if ($before -ne $actualTarget -and $before -ne "Absent") {
            Write-Verbose "[Service] Setting $ServiceName to $actualTarget"
            Set-Service -Name $ServiceName -StartupType $actualTarget -ErrorAction Stop
            if ($actualTarget -eq "Disabled") {
                Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue
            }
            $after = $actualTarget
        }
    }
    
    return @{ before = $before; after = $after }
}

function Set-RegistryState {
    [CmdletBinding()]
    param([string]$Hive, [string]$Path, [string]$Name, [string]$Type, [object]$Value, [string]$Action)
    
    $beforeObj = Get-RegistryState -Hive $Hive -Path $Path -Name $Name
    $beforeValue = if ($null -ne $beforeObj) { $beforeObj.Value } else { $null }
    $beforeType  = if ($null -ne $beforeObj) { $beforeObj.Type } else { $null }
    
    $afterValue = $beforeValue
    
    if ($Action -eq "KEEP") {
        Write-Verbose "[Registry] Keeping $Hive\$Path\$Name"
        return @{ before = $beforeValue; before_type = $beforeType; after = $afterValue }
    }

    $actualHive = $Hive
    if ($Hive -eq "HKCU") {
        $mounted = Mount-HKCU
        if ($mounted) { 
            $actualHive = $mounted 
        } else { 
            throw "Cannot resolve HKCU for the console user. Skipping component."
        }
    } elseif ($Hive -eq "HKLM") {
        $actualHive = "HKLM:"
    }
    
    $fullPath = Join-Path $actualHive $Path

    if ($Action -eq "DISABLE" -or $Action -eq "CONFIGURE") {
        $regType = $null
        $targetValue = $Value
        switch ($Type) {
            "REG_DWORD" { $regType = "DWord"; $targetValue = [int]$Value }
            "REG_QWORD" { $regType = "QWord"; $targetValue = [long]$Value }
            "REG_BINARY" { $regType = "Binary"; $targetValue = [byte[]]$Value }
            "REG_MULTI_SZ" { $regType = "MultiString"; $targetValue = [string[]]$Value }
            "REG_EXPAND_SZ" { $regType = "ExpandString"; $targetValue = [string]$Value }
            "REG_SZ" { $regType = "String"; $targetValue = [string]$Value }
            default { throw "Unsupported registry value type: $Type" }
        }
        $needsWrite = ($null -eq $beforeObj) -or ($beforeObj.Type -ne $regType) -or
            (-not (Test-StateEquals -Before $beforeValue -After $targetValue))
        if ($needsWrite) {
            Write-Verbose "[Registry] Writing $fullPath\$Name = $targetValue ($Type)"
            if (-not (Test-Path $fullPath)) {
                New-Item -Path $fullPath -Force -ErrorAction Stop | Out-Null
            }
            Set-ItemProperty -Path $fullPath -Name $Name -Value $targetValue -Type $regType -ErrorAction Stop
            $afterValue = $targetValue
        }
    } elseif ($Action -eq "REMOVE" -or $Action -eq "CLEAR") {
        if ($null -ne $beforeObj) {
            Write-Verbose "[Registry] Removing $fullPath\$Name"
            Remove-ItemProperty -Path $fullPath -Name $Name -ErrorAction Stop
            $afterValue = $null
        }
    }
    
    return @{ before = $beforeValue; before_type = $beforeType; after = $afterValue }
}

function Set-ScheduledTaskState {
    [CmdletBinding()]
    param([string[]]$TaskPaths, [string]$Action)
    
    $beforeStates = @()
    $afterStates = @()

    foreach ($path in $TaskPaths) {
        $task = $null
        if ($path -match "^(.*)\\([^\\]+)$") {
            $parent = $matches[1]
            $tName = $matches[2]
            $tPath = if ($parent -eq "") { "\" } else { "$parent\" }
            $task = Get-ScheduledTask -TaskPath $tPath -TaskName $tName -ErrorAction SilentlyContinue
        } else {
            $task = Get-ScheduledTask -TaskPath "\" -TaskName $path -ErrorAction SilentlyContinue
        }

          if ($task) {
              $stateBefore = $task.State.ToString()
              
              if ($stateBefore -in @("Ready", "Running", "Queued")) {
                  $configStateBefore = "Enabled"
              } else {
                  $configStateBefore = $stateBefore
              }
              
              $beforeStates += $configStateBefore
              
              if ($Action -eq "DISABLE" -and $stateBefore -ne "Disabled") {
                  Write-Verbose "[Task] Disabling $path"
                  Disable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
                  $afterStates += "Disabled"
              } elseif ($Action -eq "REMOVE") {
                  Write-Verbose "[Task] Removing $path"
                  Unregister-ScheduledTask -TaskPath $task.TaskPath -TaskName $task.TaskName -Confirm:$false -ErrorAction Stop
                  $afterStates += "Absent"
              } elseif ($Action -eq "ENABLE" -and $stateBefore -eq "Disabled") {
                  Write-Verbose "[Task] Enabling $path"
                  Enable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
                  $afterStates += "Enabled"
              } else {
                  $afterStates += $configStateBefore
              }
          } else {
            $beforeStates += "Absent"
            $afterStates += "Absent"
        }
    }
    
    return @{ before = ($beforeStates -join ","); after = ($afterStates -join ",") }
}

function Set-OptionalFeatureState {
    [CmdletBinding()]
    param([string]$FeatureName, [string]$Action)
    
    $before = Get-OptionalFeatureState -FeatureName $FeatureName
    $after = $before
    
    if (($Action -eq "REMOVE" -or $Action -eq "DISABLE") -and $before -eq "Enabled") {
        Write-Verbose "[OptionalFeature] Disabling $FeatureName"
        dism.exe /Online /Disable-Feature /FeatureName:$FeatureName /NoRestart | Out-Host
        if ($LASTEXITCODE -notin @(0, 3010)) {
            throw "DISM failed to disable $FeatureName (exit code $LASTEXITCODE)."
        }
        $after = "Disabled"
    }
    
    return @{ before = $before; after = $after }
}

function Set-CapabilityState {
    [CmdletBinding()]
    param([string]$FeatureName, [string]$Action)
    
    $before = Get-CapabilityState -FeatureName $FeatureName
    $after = $before
    
    if ($Action -eq "REMOVE" -and $before -eq "Installed") {
        Write-Verbose "[Capability] Removing $FeatureName"
        dism.exe /Online /Remove-Capability /CapabilityName:$FeatureName /NoRestart | Out-Host
        if ($LASTEXITCODE -notin @(0, 3010)) {
            throw "DISM failed to remove $FeatureName (exit code $LASTEXITCODE)."
        }
        $after = "NotPresent"
    }
    
    return @{ before = $before; after = $after }
}

function Write-AuditLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][string]$Automation,
        [Parameter(Mandatory)][object]$Locator,
        [AllowNull()][object]$Before,
        [AllowNull()][object]$After,
        [ValidateSet('legacy', 'prepared', 'result')][string]$Event = 'legacy',
        [string]$Session,
        [string]$OperationId,
        [ValidateSet('applied', 'failed')][string]$Status,
        [string]$ErrorMessage
    )
    
    if ($Event -ne 'legacy') {
        if ([string]::IsNullOrWhiteSpace($Session)) { throw "A journal session id is required for '$Event' records." }
        if ([string]::IsNullOrWhiteSpace($OperationId)) { throw "A journal operation id is required for '$Event' records." }
    }
    if ($Event -eq 'result' -and [string]::IsNullOrWhiteSpace($Status)) {
        throw "A result status is required for result records."
    }
    
    $timestamp = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
    $entry = [ordered]@{}
    if ($Event -eq 'legacy') {
        # Keep the original single-record format for compatibility with existing tools.
        $entry['automation'] = $Automation
        $entry['locator'] = $Locator
        $entry['before'] = $Before
        $entry['after'] = $After
        $entry['timestamp'] = $timestamp
    } else {
        $entry['schema'] = 2
        $entry['event'] = $Event
        $entry['session'] = $Session
        $entry['operation_id'] = $OperationId
        $entry['automation'] = $Automation
        $entry['locator'] = $Locator
        $entry['before'] = $Before
        $entry['after'] = $After
        $entry['timestamp'] = $timestamp
        if ($Event -eq 'result') {
            $entry['status'] = $Status
            if (-not [string]::IsNullOrWhiteSpace($ErrorMessage)) {
                $entry['error'] = $ErrorMessage
            }
        }
    }
    
    $json = $entry | ConvertTo-Json -Depth 8 -Compress
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $fs = $null
    try {
        $fs = New-Object System.IO.FileStream($LogPath, [System.IO.FileMode]::Append,
            [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read, 4096,
            [System.IO.FileOptions]::WriteThrough)
        $bytes = $utf8.GetBytes($json + "`n")
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.Flush($true)
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

function New-JournalSessionId {
    $stamp = [DateTime]::UtcNow.ToString("yyyyMMddTHHmmssZ")
    $suffix = [guid]::NewGuid().ToString("N").Substring(0, 8)
    return "s-$stamp-$suffix"
}

function Invoke-JournaledChange {
    <#
    .SYNOPSIS
    Write a prepared record, perform one mutation and append its result.
    The prepared record is durable before the mutation starts. If the process
    stops between the two records, the operation remains incomplete and can be
    inspected or restored.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][string]$Session,
        [Parameter(Mandatory)][string]$Automation,
        [Parameter(Mandatory)][object]$Locator,
        [AllowNull()][object]$Before,
        [AllowNull()][object]$PlannedAfter,
        [Parameter(Mandatory)][scriptblock]$Mutate,
        [scriptblock]$ProbeAfter
    )
    
    $operationId = [guid]::NewGuid().ToString("N")
    Write-AuditLog -LogPath $LogPath -Automation $Automation -Locator $Locator -Before $Before -After $PlannedAfter -Event prepared -Session $Session -OperationId $operationId
    
    try {
        $null = & $Mutate
    } catch {
        $failure = $_
        $message = $failure.Exception.Message
        $actual = $null
        if ($ProbeAfter) {
            try { $actual = & $ProbeAfter } catch { $actual = $null }
        }
        try {
            Write-AuditLog -LogPath $LogPath -Automation $Automation -Locator $Locator -Before $Before -After $actual -Event result -Session $Session -OperationId $operationId -Status 'failed' -ErrorMessage $message
        } catch {
            throw "Mutation failed ($message) and the failure result could not be journaled: $($_.Exception.Message)"
        }
        throw $failure
    }
    
    $actual = $PlannedAfter
    if ($ProbeAfter) { $actual = & $ProbeAfter }
    Write-AuditLog -LogPath $LogPath -Automation $Automation -Locator $Locator -Before $Before -After $actual -Event result -Session $Session -OperationId $operationId -Status 'applied'
    return [PSCustomObject]@{
        Before = $Before
        After = $actual
        OperationId = $operationId
        Changed = (-not (Test-StateEquals -Before $Before -After $actual))
    }
}

function Get-JournalOperations {
    <#
    .SYNOPSIS
    Read a journal into logical operations. Legacy single records become
    operations in the synthetic 'legacy' session.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LogPath)
    
    $lines = @(Get-Content -LiteralPath $LogPath -Encoding UTF8 -ErrorAction Stop)
    $operations = [ordered]@{}
    $lineNumber = 0
    
    foreach ($line in $lines) {
        $lineNumber++
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $entry = $null
        try {
            $entry = $line | ConvertFrom-Json -ErrorAction Stop
        } catch {
            $id = "invalid-$lineNumber"
            $operations[$id] = [PSCustomObject]@{
                OperationId = $id; Session = 'invalid'; Order = $lineNumber;
                Automation = $null; Locator = $null; Before = $null; After = $null;
                PlannedAfter = $null; Status = 'invalid'; Error = "Malformed journal line $lineNumber"; IsLegacy = $false; Timestamp = $null
            }
            continue
        }
        if ($null -eq $entry -or $entry -isnot [System.Management.Automation.PSCustomObject]) {
            $id = "invalid-$lineNumber"
            $operations[$id] = [PSCustomObject]@{
                OperationId = $id; Session = 'invalid'; Order = $lineNumber;
                Automation = $null; Locator = $null; Before = $null; After = $null;
                PlannedAfter = $null; Status = 'invalid'; Error = "Journal line $lineNumber is not an object"; IsLegacy = $false; Timestamp = $null
            }
            continue
        }
        
        $hasEvent = $null -ne $entry.PSObject.Properties['event']
        if (-not $hasEvent) {
            if ($null -eq $entry.PSObject.Properties['automation'] -or $null -eq $entry.PSObject.Properties['locator']) {
                $id = "invalid-$lineNumber"
                $operations[$id] = [PSCustomObject]@{
                    OperationId = $id; Session = 'invalid'; Order = $lineNumber;
                    Automation = $null; Locator = $null; Before = $null; After = $null;
                    PlannedAfter = $null; Status = 'invalid'; Error = "Legacy journal line $lineNumber has no automation or locator"; IsLegacy = $false; Timestamp = $null
                }
                continue
            }
            $id = "legacy-$lineNumber"
            $operations[$id] = [PSCustomObject]@{
                OperationId = $id; Session = 'legacy'; Order = $lineNumber;
                Automation = $entry.automation; Locator = $entry.locator; Before = $entry.before; After = $entry.after;
                PlannedAfter = $null; Status = 'legacy'; Error = $null; IsLegacy = $true; Timestamp = $entry.timestamp
            }
            continue
        }
        
        $eventName = [string]$entry.event
        $operationId = [string]$entry.operation_id
        if ($eventName -in @('prepared', 'result') -and [string]::IsNullOrWhiteSpace($operationId)) {
            $id = "invalid-$lineNumber"
            $operations[$id] = [PSCustomObject]@{
                OperationId = $id; Session = 'invalid'; Order = $lineNumber;
                Automation = $null; Locator = $null; Before = $null; After = $null;
                PlannedAfter = $null; Status = 'invalid'; Error = "Journal line $lineNumber has no operation_id"; IsLegacy = $false; Timestamp = $null
            }
            continue
        }
        
        switch ($eventName) {
            'prepared' {
                if ($operations.Contains($operationId)) {
                    $existing = $operations[$operationId]
                    if ($existing.HasPrepared) {
                        # Duplicate prepared records are ambiguous; keep the first and report later.
                        continue
                    }
                    $existing.Automation = $entry.automation
                    $existing.Locator = $entry.locator
                    $existing.Before = $entry.before
                    $existing.PlannedAfter = $entry.after
                    if (-not $existing.HasResult) { $existing.After = $entry.after; $existing.Status = 'incomplete' }
                    $existing.HasPrepared = $true
                } else {
                    $operations[$operationId] = [PSCustomObject]@{
                        OperationId = $operationId; Session = [string]$entry.session; Order = $lineNumber;
                        Automation = $entry.automation; Locator = $entry.locator; Before = $entry.before;
                        After = $entry.after; PlannedAfter = $entry.after; Status = 'incomplete'; Error = $null;
                        HasPrepared = $true; HasResult = $false; IsLegacy = $false; Timestamp = $entry.timestamp
                    }
                }
            }
            'result' {
                $status = [string]$entry.status
                if ($status -notin @('applied', 'failed')) {
                    $id = "invalid-$lineNumber"
                    $operations[$id] = [PSCustomObject]@{
                        OperationId = $id; Session = 'invalid'; Order = $lineNumber;
                        Automation = $null; Locator = $null; Before = $null; After = $null;
                        PlannedAfter = $null; Status = 'invalid'; Error = "Journal line $lineNumber has an invalid result status"; IsLegacy = $false; Timestamp = $null
                    }
                    continue
                }
                if ($operations.Contains($operationId)) {
                    $op = $operations[$operationId]
                    $op.Status = $status
                    $op.After = $entry.after
                    $op.Error = $entry.error
                    $op.HasResult = $true
                    if (-not $op.Automation) { $op.Automation = $entry.automation }
                    if (-not $op.Locator) { $op.Locator = $entry.locator }
                    if ($null -eq $op.Before) { $op.Before = $entry.before }
                    if (-not $op.Timestamp) { $op.Timestamp = $entry.timestamp }
                } else {
                    # A result without its prepared record can still be restored from its own fields.
                    $operations[$operationId] = [PSCustomObject]@{
                        OperationId = $operationId; Session = [string]$entry.session; Order = $lineNumber;
                        Automation = $entry.automation; Locator = $entry.locator; Before = $entry.before;
                        After = $entry.after; PlannedAfter = $null; Status = $status; Error = $entry.error;
                        HasPrepared = $false; HasResult = $true; IsLegacy = $false; Timestamp = $entry.timestamp
                    }
                }
            }
            default {
                $id = "invalid-$lineNumber"
                $operations[$id] = [PSCustomObject]@{
                    OperationId = $id; Session = 'invalid'; Order = $lineNumber;
                    Automation = $null; Locator = $null; Before = $null; After = $null;
                    PlannedAfter = $null; Status = 'invalid'; Error = "Unknown journal event '$eventName' on line $lineNumber"; IsLegacy = $false; Timestamp = $null
                }
            }
        }
    }
    
    return @($operations.Values)
}

function Get-JournalSessions {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LogPath)
    
    $operations = @(Get-JournalOperations -LogPath $LogPath)
    $sessions = [ordered]@{}
    foreach ($op in $operations) {
        $sid = if ([string]::IsNullOrWhiteSpace([string]$op.Session)) { 'invalid' } else { [string]$op.Session }
        if (-not $sessions.Contains($sid)) {
            $sessions[$sid] = [PSCustomObject]@{
                Session = $sid; Operations = 0; Applied = 0; Failed = 0; Incomplete = 0;
                Legacy = 0; Invalid = 0; FirstTimestamp = $null; LastTimestamp = $null
            }
        }
        $s = $sessions[$sid]
        $s.Operations = $s.Operations + 1
        switch ([string]$op.Status) {
            'applied' { $s.Applied = $s.Applied + 1 }
            'failed' { $s.Failed = $s.Failed + 1 }
            'incomplete' { $s.Incomplete = $s.Incomplete + 1 }
            'legacy' { $s.Legacy = $s.Legacy + 1 }
            default { $s.Invalid = $s.Invalid + 1 }
        }
        if ($op.Timestamp) {
            if (-not $s.FirstTimestamp) { $s.FirstTimestamp = $op.Timestamp }
            $s.LastTimestamp = $op.Timestamp
        }
    }
    return @($sessions.Values)
}

function Test-StateEquals {
    param(
        [object]$Before,
        [object]$After
    )
    
    try {
        if ($null -eq $Before -and $null -eq $After) { return $true }
        if ($null -eq $Before -or $null -eq $After) { return $false }
        
        if ($Before.GetType() -ne $After.GetType()) { return $false }
        
        if ($Before -is [array]) {
            if ($Before.Length -ne $After.Length) { return $false }
            for ($i = 0; $i -lt $Before.Length; $i++) {
                if ($Before[$i] -ne $After[$i]) { return $false }
            }
            return $true
        }
        
        if ($Before -is [string]) {
            return $Before -ceq $After
        }
        
        return $Before.Equals($After)
    } catch {
        return $false
    }
}
