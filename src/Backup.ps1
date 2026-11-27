#Requires -Version 5.1
Set-StrictMode -Version Latest

function New-DevCleanRestorePoint {
    param(
        [string]$Description = ("DevClean Backup - " + (Get-Date -Format "yyyy-MM-dd HH:mm")),
        [switch]$DryRun,
        [scriptblock]$LogCallback
    )

    if ($DryRun) {
        Write-DevCleanLog -Level "DRY-RUN" -Message "Would create Windows System Restore Point: '$Description'" -LogCallback $LogCallback
        return [PSCustomObject]@{
            Success = $true
            Status  = "DryRun"
            Message = "Dry run: restore point skipped."
        }
    }

    if (-not (Test-IsAdministrator)) {
        Write-DevCleanLog -Level "WARN" -Message "Skipping Windows System Restore Point (requires Administrator privileges)." -LogCallback $LogCallback
        return [PSCustomObject]@{
            Success = $false
            Status  = "NeedsAdmin"
            Message = "Administrator privileges are required to create a Windows System Restore Point."
        }
    }

    try {
        Write-DevCleanLog -Level "BACKUP" -Message "Creating Windows System Restore Point '$Description'..." -LogCallback $LogCallback
        Checkpoint-Computer -Description $Description -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop -WarningVariable warnVar
        if ($warnVar) {
            $warnText = ($warnVar | Out-String).Trim()
            Write-DevCleanLog -Level "WARN" -Message "Restore point notice: $warnText" -LogCallback $LogCallback
            return [PSCustomObject]@{
                Success = $true
                Status  = "CooldownOrWarning"
                Message = $warnText
            }
        }
        Write-DevCleanLog -Level "OK" -Message "Windows System Restore Point created successfully." -LogCallback $LogCallback
        return [PSCustomObject]@{
            Success = $true
            Status  = "Created"
            Message = "Created '$Description'."
        }
    } catch {
        $errMsg = $_.Exception.Message
        Write-DevCleanLog -Level "WARN" -Message "Could not create Windows System Restore Point: $errMsg" -LogCallback $LogCallback
        return [PSCustomObject]@{
            Success = $false
            Status  = "Failed"
            Message = $errMsg
        }
    }
}

function New-DevCleanConfigBackup {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Selections,
        [Parameter(Mandatory = $true)]
        [object[]]$ScanResults,
        [string]$BackupRoot,
        [switch]$DryRun,
        [scriptblock]$LogCallback,
        [long]$MaxSingleItemBytes = 50MB
    )

    if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
        $BackupRoot = Join-Path $env:LOCALAPPDATA "DevClean\Backups"
    }

    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $sessionDir = Join-Path $BackupRoot $stamp

    if ($DryRun) {
        Write-DevCleanLog -Level "DRY-RUN" -Message "Would create local config & PATH backup at: $sessionDir" -LogCallback $LogCallback
        return [PSCustomObject]@{
            Success      = $true
            BackupFolder = $sessionDir
            BackedUp     = @()
        }
    }

    New-Item -ItemType Directory -Path $sessionDir -Force | Out-Null
    $filesDir = Join-Path $sessionDir "files"
    New-Item -ItemType Directory -Path $filesDir -Force | Out-Null

    Write-DevCleanLog -Level "BACKUP" -Message "Saving PATH, environment variables, and selected configs to: $sessionDir" -LogCallback $LogCallback

    # 1. Snapshot environment variables
    $userEnv = @{}
    foreach ($entry in ([Environment]::GetEnvironmentVariables("User").GetEnumerator())) {
        $userEnv[$entry.Key] = $entry.Value
    }
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")

    $envSnapshot = [PSCustomObject]@{
        CreatedAt   = (Get-Date).ToString("o")
        UserPath    = [Environment]::GetEnvironmentVariable("Path", "User")
        MachinePath = $machinePath
        UserEnvVars = $userEnv
    }
    $envSnapshot | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $sessionDir "environment.json") -Encoding UTF8

    # 2. Snapshot selected config files + Windows Terminal settings.json if integrations selected
    $backedUpItems = New-Object System.Collections.ArrayList
    $seenPaths = @{}

    foreach ($sel in $Selections) {
        $scan = $ScanResults | Where-Object { $_.TargetId -eq $sel.TargetId } | Select-Object -First 1
        if (-not $scan) { continue }

        $pathsToSave = New-Object System.Collections.ArrayList
        if ($sel.Scopes -contains "configs") {
            foreach ($cfg in @($scan.Configs)) {
                [void]$pathsToSave.Add($cfg.Path)
            }
        }
        if ($sel.Scopes -contains "integrations") {
            foreach ($prof in @($scan.TerminalProfiles)) {
                if ($prof.SettingsPath) {
                    [void]$pathsToSave.Add($prof.SettingsPath)
                }
            }
        }

        foreach ($p in $pathsToSave) {
            $key = $p.ToLowerInvariant()
            if ($seenPaths.ContainsKey($key)) { continue }
            $seenPaths[$key] = $true

            if (-not (Test-Path -LiteralPath $p)) { continue }
            $size = Get-PathSizeBytes -Path $p
            if ($size -gt $MaxSingleItemBytes) {
                Write-DevCleanLog -Level "WARN" -Message "Skipping backup of large item ($((Format-ByteSize -Bytes $size))): $p" -LogCallback $LogCallback
                continue
            }

            $safeName = ($backedUpItems.Count.ToString("000")) + "_" + (Split-Path -Leaf $p)
            $destPath = Join-Path $filesDir $safeName
            try {
                Copy-Item -LiteralPath $p -Destination $destPath -Recurse -Force -ErrorAction Stop
                [void]$backedUpItems.Add([PSCustomObject]@{
                    OriginalPath = $p
                    BackupPath   = $destPath
                    IsDirectory  = (Test-Path -LiteralPath $p -PathType Container)
                })
            } catch {
                Write-DevCleanLog -Level "WARN" -Message "Could not back up '$p': $($_.Exception.Message)" -LogCallback $LogCallback
            }
        }
    }

    $manifest = [PSCustomObject]@{
        CreatedAt = (Get-Date).ToString("o")
        Items     = @($backedUpItems)
    }
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $sessionDir "manifest.json") -Encoding UTF8

    # 3. Generate one-click Restore-Backup.ps1 helper
    $restoreScript = @'
#Requires -Version 5.1
param([switch]$RestoreUserEnv)
Set-StrictMode -Version Latest

$backupDir = $PSScriptRoot
$manifestPath = Join-Path $backupDir "manifest.json"
$envPath = Join-Path $backupDir "environment.json"

if (Test-Path -LiteralPath $manifestPath) {
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($item in @($manifest.Items)) {
        if (Test-Path -LiteralPath $item.BackupPath) {
            $parent = Split-Path -Parent $item.OriginalPath
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
            Copy-Item -LiteralPath $item.BackupPath -Destination $item.OriginalPath -Recurse -Force
            Write-Host "[RESTORED] $($item.OriginalPath)" -ForegroundColor Green
        }
    }
}

if ($RestoreUserEnv -and (Test-Path -LiteralPath $envPath)) {
    $envData = Get-Content -LiteralPath $envPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -ne $envData.UserPath) {
        [Environment]::SetEnvironmentVariable("Path", $envData.UserPath, "User")
        Write-Host "[RESTORED] User PATH" -ForegroundColor Green
    }
    if ($envData.UserEnvVars) {
        foreach ($prop in $envData.UserEnvVars.PSObject.Properties) {
            if ($prop.Name -ine "Path") {
                [Environment]::SetEnvironmentVariable($prop.Name, [string]$prop.Value, "User")
            }
        }
        Write-Host "[RESTORED] User environment variables" -ForegroundColor Green
    }
} elseif (Test-Path -LiteralPath $envPath) {
    Write-Host "Tip: Run with -RestoreUserEnv to also restore User PATH and environment variables." -ForegroundColor Cyan
}
'@
    Set-Content -LiteralPath (Join-Path $sessionDir "Restore-Backup.ps1") -Value $restoreScript -Encoding UTF8

    Write-DevCleanLog -Level "OK" -Message "Local backup saved ($($backedUpItems.Count) config item(s) + environment snapshot)." -LogCallback $LogCallback

    return [PSCustomObject]@{
        Success      = $true
        BackupFolder = $sessionDir
        BackedUp     = @($backedUpItems)
    }
}
