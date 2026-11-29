#Requires -Version 5.1
Set-StrictMode -Version Latest

function Remove-DevCleanPathItem {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [switch]$DryRun,
        [scriptblock]$LogCallback
    )

    if (-not (Test-IsSafeDeletePath -Path $Path)) {
        Write-DevCleanLog -Level "ERR" -Message "BLOCKED by safety guardrail: '$Path'" -LogCallback $LogCallback
        return [PSCustomObject]@{ Path = $Path; Status = "Blocked"; BytesFreed = [long]0; Message = "Protected path guardrail blocked deletion." }
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        return [PSCustomObject]@{ Path = $Path; Status = "AlreadyAbsent"; BytesFreed = [long]0; Message = "Already absent." }
    }

    [long]$size = Get-PathSizeBytes -Path $Path

    if ($DryRun) {
        Write-DevCleanLog -Level "DRY-RUN" -Message "Would delete: $Path ($(Format-ByteSize -Bytes $size))" -LogCallback $LogCallback
        return [PSCustomObject]@{ Path = $Path; Status = "DryRun"; BytesFreed = $size; Message = "Dry run." }
    }

    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-DevCleanLog -Level "REMOVE" -Message "Removed: $Path ($(Format-ByteSize -Bytes $size))" -LogCallback $LogCallback
        return [PSCustomObject]@{ Path = $Path; Status = "Removed"; BytesFreed = $size; Message = "Removed successfully." }
    } catch [System.UnauthorizedAccessException] {
        $msg = $_.Exception.Message
        Write-DevCleanLog -Level "WARN" -Message "Access denied (run as Admin or close locking apps): $Path" -LogCallback $LogCallback
        return [PSCustomObject]@{ Path = $Path; Status = "NeedsAdmin"; BytesFreed = [long]0; Message = $msg }
    } catch {
        $msg = $_.Exception.Message
        $status = if ($msg -match "Access.*denied|denied") { "NeedsAdmin" } else { "Failed" }
        Write-DevCleanLog -Level "WARN" -Message "Could not remove '$Path': $msg" -LogCallback $LogCallback
        return [PSCustomObject]@{ Path = $Path; Status = $status; BytesFreed = [long]0; Message = $msg }
    }
}

function Remove-WindowsTerminalProfiles {
    param(
        [string]$SettingsPath,
        [object[]]$ProfilesToRemove,
        [switch]$DryRun,
        [scriptblock]$LogCallback
    )

    if (-not $SettingsPath -or -not (Test-Path -LiteralPath $SettingsPath) -or -not $ProfilesToRemove -or $ProfilesToRemove.Count -eq 0) {
        return 0
    }

    try {
        $json = Get-Content -LiteralPath $SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $json -or -not $json.profiles -or -not $json.profiles.list) { return 0 }

        $guidsToRemove = @($ProfilesToRemove | ForEach-Object { $_.Guid } | Where-Object { $_ })
        $namesToRemove = @($ProfilesToRemove | ForEach-Object { $_.Name } | Where-Object { $_ })

        $originalList = @($json.profiles.list)
        $kept = New-Object System.Collections.ArrayList
        $removedCount = 0

        foreach ($p in $originalList) {
            $pGuid = Get-OptionalProperty -Object $p -Name "guid" -Default ""
            $pName = Get-OptionalProperty -Object $p -Name "name" -Default ""
            $match = ($pGuid -and ($guidsToRemove -contains $pGuid)) -or ($pName -and ($namesToRemove -contains $pName))
            if ($match) {
                $removedCount++
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would remove Windows Terminal profile '$pName' from $SettingsPath" -LogCallback $LogCallback
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Removing Windows Terminal profile '$pName'" -LogCallback $LogCallback
                }
            } else {
                [void]$kept.Add($p)
            }
        }

        if ($removedCount -gt 0 -and -not $DryRun) {
            $json.profiles.list = @($kept)
            $json | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $SettingsPath -Encoding UTF8
        }
        return $removedCount
    } catch {
        Write-DevCleanLog -Level "WARN" -Message "Failed updating Windows Terminal settings: $($_.Exception.Message)" -LogCallback $LogCallback
        return 0
    }
}

function Remove-EnvPathEntries {
    param(
        [object[]]$PathEntries,
        [switch]$DryRun,
        [scriptblock]$LogCallback
    )

    $removedCount = 0
    $isAdmin = Test-IsAdministrator

    foreach ($scope in @("User", "Machine")) {
        $scopeTargets = @($PathEntries | Where-Object { $_.Scope -eq $scope } | ForEach-Object { $_.Value })
        if ($scopeTargets.Count -eq 0) { continue }

        if ($scope -eq "Machine" -and -not $isAdmin) {
            Write-DevCleanLog -Level "WARN" -Message "Skipping Machine PATH pruning (requires Admin): $($scopeTargets -join ', ')" -LogCallback $LogCallback
            continue
        }

        $current = @(Get-EnvPathEntries -Scope $scope)
        $kept = New-Object System.Collections.ArrayList
        foreach ($entry in $current) {
            $shouldRemove = $false
            foreach ($t in $scopeTargets) {
                if ($entry -ieq $t) { $shouldRemove = $true; break }
            }
            if ($shouldRemove) {
                $removedCount++
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would remove [$scope] PATH entry: $entry" -LogCallback $LogCallback
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Removed [$scope] PATH entry: $entry" -LogCallback $LogCallback
                }
            } else {
                [void]$kept.Add($entry)
            }
        }

        if (-not $DryRun -and $kept.Count -ne $current.Count) {
            [Environment]::SetEnvironmentVariable("Path", ($kept -join ';'), $scope)
        }
    }

    return $removedCount
}

function Invoke-GenericAppUninstall {
    param(
        [object]$ScanResult,
        [switch]$DryRun,
        [scriptblock]$LogCallback
    )

    $target = $ScanResult.Target
    $appSection = Get-OptionalProperty -Object $target -Name "app"

    # 1. Stop running processes
    foreach ($p in @($ScanResult.Processes)) {
        if ($DryRun) {
            Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop process: $($p.Name) (PID $($p.Id))" -LogCallback $LogCallback
        } else {
            try {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                Write-DevCleanLog -Level "REMOVE" -Message "Stopped process: $($p.Name) (PID $($p.Id))" -LogCallback $LogCallback
            } catch { }
        }
    }

    # 2. Stop services
    foreach ($s in @($ScanResult.Services)) {
        if ($s.Status -ne "Stopped") {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop service: $($s.Name)" -LogCallback $LogCallback
            } elseif (Test-IsAdministrator) {
                try {
                    Stop-Service -Name $s.Name -Force -ErrorAction Stop
                    Write-DevCleanLog -Level "REMOVE" -Message "Stopped service: $($s.Name)" -LogCallback $LogCallback
                } catch {
                    Write-DevCleanLog -Level "WARN" -Message "Could not stop service '$($s.Name)': $($_.Exception.Message)" -LogCallback $LogCallback
                }
            } else {
                Write-DevCleanLog -Level "WARN" -Message "Stopping service '$($s.Name)' requires Administrator privileges." -LogCallback $LogCallback
            }
        }
    }

    # 3. Try Registry QuietUninstallString / MSI first, then Winget fallback
    $uninstalledAny = $false
    foreach ($appEntry in @($ScanResult.Apps)) {
        if (Invoke-DevCleanQuietUninstall -AppEntry $appEntry -DryRun:$DryRun -LogCallback $LogCallback) {
            $uninstalledAny = $true
        }
    }

    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $uninstalledAny -and $winget -and (Get-SafeCount -Collection $ScanResult.Apps) -gt 0 -and $appSection) {
        foreach ($wgId in @(Get-OptionalProperty -Object $appSection -Name "wingetIds" -Default @())) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would run: winget uninstall --id $wgId --silent --accept-source-agreements" -LogCallback $LogCallback
            } else {
                Write-DevCleanLog -Level "REMOVE" -Message "Attempting winget uninstall for $wgId..." -LogCallback $LogCallback
                $proc = Start-Process -FilePath $winget.Source -ArgumentList @("uninstall", "--id", $wgId, "--silent", "--accept-source-agreements") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                if ($proc -and $proc.ExitCode -eq 0) {
                    Write-DevCleanLog -Level "OK" -Message "Uninstalled $wgId via winget." -LogCallback $LogCallback
                }
            }
        }
    }

    # 4. Appx packages
    foreach ($pkg in @($ScanResult.AppxPackages)) {
        if ($DryRun) {
            Write-DevCleanLog -Level "DRY-RUN" -Message "Would uninstall Store package: $($pkg.PackageFullName)" -LogCallback $LogCallback
        } else {
            try {
                Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
                Write-DevCleanLog -Level "REMOVE" -Message "Removed Store package: $($pkg.Name)" -LogCallback $LogCallback
            } catch {
                Write-DevCleanLog -Level "WARN" -Message "Could not remove Store package '$($pkg.Name)': $($_.Exception.Message)" -LogCallback $LogCallback
            }
        }
    }
}

function Invoke-DevCleanRemoval {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Selections,
        [Parameter(Mandatory = $true)]
        [object[]]$ScanResults,
        [hashtable]$Options = @{},
        [Parameter(Mandatory = $true)]
        [string]$ProjectRoot,
        [scriptblock]$LogCallback,
        [scriptblock]$ProgressCallback,
        [hashtable]$ExtraContext = @{}
    )

    $dryRun = [bool](Get-OptionalProperty -Object $Options -Name "DryRun" -Default $false)
    $createRestorePoint = [bool](Get-OptionalProperty -Object $Options -Name "CreateRestorePoint" -Default $false)
    $backupConfigs = [bool](Get-OptionalProperty -Object $Options -Name "BackupConfigs" -Default $true)
    $backupRoot = Get-OptionalProperty -Object $Options -Name "BackupRoot"

    $selectionCount = Get-SafeCount -Collection $Selections
    $modeLabel = if ($dryRun) { "DRY RUN (PREVIEW ONLY)" } else { "LIVE CLEANUP" }
    Write-DevCleanLog -Level "INFO" -Message "=== Starting $modeLabel for $selectionCount selected target(s) ===" -LogCallback $LogCallback

    $backupFolder = $null
    $restorePointResult = $null

    if ($backupConfigs) {
        $backupRes = New-DevCleanConfigBackup -Selections $Selections -ScanResults $ScanResults -BackupRoot $backupRoot -DryRun:$dryRun -LogCallback $LogCallback
        $backupFolder = $backupRes.BackupFolder
    }

    if ($createRestorePoint) {
        $restorePointResult = New-DevCleanRestorePoint -DryRun:$dryRun -LogCallback $LogCallback
    }

    $itemResults = New-Object System.Collections.ArrayList
    $failedItems = New-Object System.Collections.ArrayList
    $needsAdminItems = New-Object System.Collections.ArrayList
    [long]$totalBytesFreed = 0
    $totalRemovedCount = 0

    $stepIndex = 0
    $totalSteps = [Math]::Max(1, $selectionCount)

    foreach ($sel in $Selections) {
        $stepIndex++
        $scan = $ScanResults | Where-Object { $_.TargetId -eq $sel.TargetId } | Select-Object -First 1
        if (-not $scan) { continue }

        if ($ProgressCallback) {
            & $ProgressCallback ([int](($stepIndex - 1) * 100 / $totalSteps)) "Processing $($scan.Name)..."
        }

        $scopes = @($sel.Scopes)
        $handlerExtra = $ExtraContext + @{ ScanResult = $scan; AllSelectedScopes = $scopes }
        Write-DevCleanLog -Level "INFO" -Message "--- Target: $($scan.Name) [Scopes: $($scopes -join ', ')] ---" -LogCallback $LogCallback

        # 1. App Uninstall
        if ($scopes -contains "app") {
            $handlerRes = Invoke-DevCleanHandler -Target $scan.Target -Action "remove" -Scopes @("app") -DryRun:$dryRun -ProjectRoot $ProjectRoot -LogCallback $LogCallback -ExtraContext $handlerExtra
            $handledApp = $false
            if ($handlerRes) {
                $handledApp = [bool](Get-OptionalProperty -Object $handlerRes -Name "HandledAppUninstall" -Default $false)
            }
            if (-not $handledApp) {
                Invoke-GenericAppUninstall -ScanResult $scan -DryRun:$dryRun -LogCallback $LogCallback
            }
        }

        # 2. Residuals
        if ($scopes -contains "residuals") {
            $null = Invoke-DevCleanHandler -Target $scan.Target -Action "remove" -Scopes @("residuals") -DryRun:$dryRun -ProjectRoot $ProjectRoot -LogCallback $LogCallback -ExtraContext $handlerExtra
            foreach ($res in @($scan.Residuals)) {
                $r = Remove-DevCleanPathItem -Path $res.Path -DryRun:$dryRun -LogCallback $LogCallback
                [void]$itemResults.Add($r)
                if ($r.Status -in @("Removed", "DryRun")) {
                    $totalBytesFreed += $r.BytesFreed
                    $totalRemovedCount++
                } elseif ($r.Status -eq "NeedsAdmin") {
                    [void]$needsAdminItems.Add($r)
                } elseif ($r.Status -in @("Failed", "Blocked")) {
                    [void]$failedItems.Add($r)
                }
            }
        }

        # 3. Configs
        if ($scopes -contains "configs") {
            foreach ($cfg in @($scan.Configs)) {
                $r = Remove-DevCleanPathItem -Path $cfg.Path -DryRun:$dryRun -LogCallback $LogCallback
                [void]$itemResults.Add($r)
                if ($r.Status -in @("Removed", "DryRun")) {
                    $totalBytesFreed += $r.BytesFreed
                    $totalRemovedCount++
                } elseif ($r.Status -eq "NeedsAdmin") {
                    [void]$needsAdminItems.Add($r)
                } elseif ($r.Status -in @("Failed", "Blocked")) {
                    [void]$failedItems.Add($r)
                }
            }
            $null = Invoke-DevCleanHandler -Target $scan.Target -Action "remove" -Scopes @("configs") -DryRun:$dryRun -ProjectRoot $ProjectRoot -LogCallback $LogCallback -ExtraContext $handlerExtra
        }

        # 4. Integrations (PATH, EnvVars, Windows Terminal, VS Code extensions)
        if ($scopes -contains "integrations") {
            $null = Remove-EnvPathEntries -PathEntries $scan.PathEntries -DryRun:$dryRun -LogCallback $LogCallback

            $isAdmin = Test-IsAdministrator
            foreach ($ev in @($scan.EnvVars)) {
                if ($ev.Scope -eq "Machine" -and -not $isAdmin) {
                    Write-DevCleanLog -Level "WARN" -Message "Skipping Machine env var '$($ev.Name)' (requires Admin)." -LogCallback $LogCallback
                    continue
                }
                if ($dryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would clear [$($ev.Scope)] env var: $($ev.Name)" -LogCallback $LogCallback
                } else {
                    [Environment]::SetEnvironmentVariable($ev.Name, $null, $ev.Scope)
                    Write-DevCleanLog -Level "REMOVE" -Message "Cleared [$($ev.Scope)] env var: $($ev.Name)" -LogCallback $LogCallback
                }
                $totalRemovedCount++
            }

            $termProfiles = @($scan.TerminalProfiles)
            if ((Get-SafeCount -Collection $termProfiles) -gt 0) {
                $wtPath = $termProfiles[0].SettingsPath
                $removedProfiles = Remove-WindowsTerminalProfiles -SettingsPath $wtPath -ProfilesToRemove $termProfiles -DryRun:$dryRun -LogCallback $LogCallback
                $totalRemovedCount += $removedProfiles
            }

            $useCustomVsRoot = [bool](Get-OptionalProperty -Object $ExtraContext -Name "VsCodeExtensionsRoot")
            $codeCmd = if ($useCustomVsRoot) { $null } else { Get-Command code -ErrorAction SilentlyContinue }
            foreach ($ext in @($scan.VsCodeExtensions)) {
                if ($dryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would remove VS Code extension: $($ext.ExtensionId)" -LogCallback $LogCallback
                    $totalRemovedCount++
                } else {
                    $removedViaCli = $false
                    if ($codeCmd) {
                        $proc = Start-Process -FilePath $codeCmd.Source -ArgumentList @("--uninstall-extension", $ext.ExtensionId) -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                        if ($proc -and $proc.ExitCode -eq 0) {
                            Write-DevCleanLog -Level "REMOVE" -Message "Uninstalled VS Code extension: $($ext.ExtensionId)" -LogCallback $LogCallback
                            $totalRemovedCount++
                            $removedViaCli = $true
                        }
                    }
                    if (-not $removedViaCli -and (Test-Path -LiteralPath $ext.FolderPath)) {
                        $r = Remove-DevCleanPathItem -Path $ext.FolderPath -DryRun:$false -LogCallback $LogCallback
                        [void]$itemResults.Add($r)
                        if ($r.Status -eq "Removed") { $totalRemovedCount++ }
                    }
                }
            }

            $null = Invoke-DevCleanHandler -Target $scan.Target -Action "remove" -Scopes @("integrations") -DryRun:$dryRun -ProjectRoot $ProjectRoot -LogCallback $LogCallback -ExtraContext ($ExtraContext + @{ ScanResult = $scan })
        }
    }

    if ($ProgressCallback) {
        & $ProgressCallback 100 "Completed."
    }

    Write-DevCleanLog -Level "OK" -Message "=== Finished $modeLabel | Items: $totalRemovedCount | Space: $(Format-ByteSize -Bytes $totalBytesFreed) | Needs Admin: $($needsAdminItems.Count) | Failed: $($failedItems.Count) ===" -LogCallback $LogCallback

    return [PSCustomObject]@{
        DryRun             = $dryRun
        BackupFolder       = $backupFolder
        RestorePointResult = $restorePointResult
        TotalRemovedCount  = $totalRemovedCount
        TotalBytesFreed    = $totalBytesFreed
        FormattedBytes     = Format-ByteSize -Bytes $totalBytesFreed
        ItemResults        = @($itemResults)
        NeedsAdminItems    = @($needsAdminItems)
        FailedItems        = @($failedItems)
    }
}
