#Requires -Version 5.1
Set-StrictMode -Version Latest

function Get-InstalledUninstallEntries {
    $regPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )

    $entries = New-Object System.Collections.ArrayList
    foreach ($rp in $regPaths) {
        $items = try { @(Get-ItemProperty -Path $rp -ErrorAction SilentlyContinue) } catch { @() }
        foreach ($item in $items) {
            $dn = Get-OptionalProperty -Object $item -Name "DisplayName"
            if (-not [string]::IsNullOrWhiteSpace($dn)) {
                [void]$entries.Add([PSCustomObject]@{
                    DisplayName          = $dn
                    DisplayVersion       = Get-OptionalProperty -Object $item -Name "DisplayVersion" -Default ""
                    Publisher            = Get-OptionalProperty -Object $item -Name "Publisher" -Default ""
                    InstallLocation      = Get-OptionalProperty -Object $item -Name "InstallLocation" -Default ""
                    UninstallString      = Get-OptionalProperty -Object $item -Name "UninstallString" -Default ""
                    QuietUninstallString = Get-OptionalProperty -Object $item -Name "QuietUninstallString" -Default ""
                    RegistryKey          = $item.PSPath
                })
            }
        }
    }
    return @($entries)
}

function Get-InstalledAppxSafe {
    try {
        return @(Get-AppxPackage -ErrorAction Stop | Select-Object Name, PackageFullName, Version)
    } catch {
        return @()
    }
}

function Get-EnvPathEntries {
    param([ValidateSet("User", "Machine")][string]$Scope = "User")
    try {
        $raw = [Environment]::GetEnvironmentVariable("Path", $Scope)
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        return @($raw.Split(';') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    } catch {
        return @()
    }
}

function Invoke-DevCleanScan {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Targets,
        [Parameter(Mandatory = $true)]
        [string]$ProjectRoot,
        [switch]$IncludeClean,
        [scriptblock]$LogCallback,
        [hashtable]$ExtraContext = @{}
    )

    $totalChecked = Get-SafeCount -Collection $Targets
    Write-DevCleanLog -Level "SCAN" -Message "Starting system scan across $totalChecked supported suite(s)..." -LogCallback $LogCallback

    $allUninstall = @(Get-InstalledUninstallEntries)
    $allAppx = @(Get-InstalledAppxSafe)
    $allProcs = try { @(Get-Process -ErrorAction SilentlyContinue) } catch { @() }
    $allServices = try { @(Get-Service -ErrorAction Stop) } catch { @() }
    $userPathEntries = @(Get-EnvPathEntries -Scope "User")
    $machinePathEntries = @(Get-EnvPathEntries -Scope "Machine")

    $wtOverride = Get-OptionalProperty -Object $ExtraContext -Name "WindowsTerminalSettingsPath"
    $wtSettingsPath = Get-WindowsTerminalSettingsPath -OverridePath $wtOverride
    $wtProfiles = @()
    if ($wtSettingsPath) {
        try {
            $wtJson = Get-Content -LiteralPath $wtSettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($wtJson -and $wtJson.profiles -and $wtJson.profiles.list) {
                $wtProfiles = @($wtJson.profiles.list)
            }
        } catch {
            Write-DevCleanLog -Level "WARN" -Message "Could not parse Windows Terminal settings.json: $($_.Exception.Message)" -LogCallback $LogCallback
        }
    }

    $vsExtOverride = Get-OptionalProperty -Object $ExtraContext -Name "VsCodeExtensionsRoot"
    $vsExtRoot = Get-VsCodeExtensionsRoot -OverridePath $vsExtOverride
    $vsExtFolders = if (Test-Path -LiteralPath $vsExtRoot) {
        @(Get-ChildItem -LiteralPath $vsExtRoot -Directory -ErrorAction SilentlyContinue)
    } else { @() }

    $results = New-Object System.Collections.ArrayList

    foreach ($target in $Targets) {
        Write-DevCleanLog -Level "SCAN" -Message "Inspecting $($target.name)..." -LogCallback $LogCallback

        $appSection = Get-OptionalProperty -Object $target -Name "app"
        $detectedApps = New-Object System.Collections.ArrayList
        $detectedAppx = New-Object System.Collections.ArrayList
        $detectedProcs = New-Object System.Collections.ArrayList
        $detectedServices = New-Object System.Collections.ArrayList

        if ($appSection) {
            foreach ($pattern in @(Get-OptionalProperty -Object $appSection -Name "uninstallDisplayNames" -Default @())) {
                foreach ($entry in $allUninstall) {
                    if ($entry.DisplayName -like $pattern) {
                        if (-not ($detectedApps | Where-Object { $_.RegistryKey -eq $entry.RegistryKey })) {
                            [void]$detectedApps.Add($entry)
                        }
                    }
                }
            }

            foreach ($pattern in @(Get-OptionalProperty -Object $appSection -Name "appxPatterns" -Default @())) {
                foreach ($pkg in $allAppx) {
                    if ($pkg.Name -like $pattern) {
                        if (-not ($detectedAppx | Where-Object { $_.PackageFullName -eq $pkg.PackageFullName })) {
                            [void]$detectedAppx.Add($pkg)
                        }
                    }
                }
            }

            foreach ($procName in @(Get-OptionalProperty -Object $appSection -Name "processes" -Default @())) {
                foreach ($p in $allProcs) {
                    if ($p.ProcessName -ieq $procName) {
                        [void]$detectedProcs.Add([PSCustomObject]@{ Name = $p.ProcessName; Id = $p.Id })
                    }
                }
            }

            foreach ($svcName in @(Get-OptionalProperty -Object $appSection -Name "services" -Default @())) {
                foreach ($s in $allServices) {
                    if ($s.Name -ieq $svcName) {
                        [void]$detectedServices.Add([PSCustomObject]@{ Name = $s.Name; Status = $s.Status.ToString() })
                    }
                }
            }
        }

        # Residuals
        $detectedResiduals = New-Object System.Collections.ArrayList
        [long]$residualBytes = 0
        $seenRes = @{}
        foreach ($resPattern in @(Get-OptionalProperty -Object $target -Name "residuals" -Default @())) {
            foreach ($matchedPath in @(Resolve-DevCleanPathMatches -Pattern $resPattern)) {
                $key = $matchedPath.ToLowerInvariant()
                if (-not $seenRes.ContainsKey($key)) {
                    $seenRes[$key] = $true
                    $size = Get-PathSizeBytes -Path $matchedPath
                    $residualBytes += $size
                    [void]$detectedResiduals.Add([PSCustomObject]@{
                        Path          = $matchedPath
                        SizeBytes     = $size
                        FormattedSize = Format-ByteSize -Bytes $size
                        IsDirectory   = (Test-Path -LiteralPath $matchedPath -PathType Container)
                    })
                }
            }
        }

        # Configs
        $detectedConfigs = New-Object System.Collections.ArrayList
        [long]$configBytes = 0
        $seenCfg = @{}
        foreach ($cfgPattern in @(Get-OptionalProperty -Object $target -Name "configs" -Default @())) {
            foreach ($matchedPath in @(Resolve-DevCleanPathMatches -Pattern $cfgPattern)) {
                $key = $matchedPath.ToLowerInvariant()
                if (-not $seenCfg.ContainsKey($key)) {
                    $seenCfg[$key] = $true
                    $size = Get-PathSizeBytes -Path $matchedPath
                    $configBytes += $size
                    [void]$detectedConfigs.Add([PSCustomObject]@{
                        Path          = $matchedPath
                        SizeBytes     = $size
                        FormattedSize = Format-ByteSize -Bytes $size
                        IsDirectory   = (Test-Path -LiteralPath $matchedPath -PathType Container)
                    })
                }
            }
        }

        # Integrations
        $intSection = Get-OptionalProperty -Object $target -Name "integrations"
        $detectedPathEntries = New-Object System.Collections.ArrayList
        $detectedEnvVars = New-Object System.Collections.ArrayList
        $detectedWtProfiles = New-Object System.Collections.ArrayList
        $detectedVsExts = New-Object System.Collections.ArrayList

        if ($intSection) {
            foreach ($pat in @(Get-OptionalProperty -Object $intSection -Name "pathPatterns" -Default @())) {
                foreach ($pe in $userPathEntries) {
                    if ($pe -like $pat) {
                        if (-not ($detectedPathEntries | Where-Object { $_.Scope -eq "User" -and $_.Value -ieq $pe })) {
                            [void]$detectedPathEntries.Add([PSCustomObject]@{ Scope = "User"; Value = $pe })
                        }
                    }
                }
                foreach ($pe in $machinePathEntries) {
                    if ($pe -like $pat) {
                        if (-not ($detectedPathEntries | Where-Object { $_.Scope -eq "Machine" -and $_.Value -ieq $pe })) {
                            [void]$detectedPathEntries.Add([PSCustomObject]@{ Scope = "Machine"; Value = $pe })
                        }
                    }
                }
            }

            foreach ($evName in @(Get-OptionalProperty -Object $intSection -Name "envVars" -Default @())) {
                foreach ($scope in @("User", "Machine")) {
                    $val = [Environment]::GetEnvironmentVariable($evName, $scope)
                    if (-not [string]::IsNullOrWhiteSpace($val)) {
                        [void]$detectedEnvVars.Add([PSCustomObject]@{ Scope = $scope; Name = $evName; Value = $val })
                    }
                }
            }

            $wtSources = @(Get-OptionalProperty -Object $intSection -Name "windowsTerminalSources" -Default @())
            $wtNames = @(Get-OptionalProperty -Object $intSection -Name "windowsTerminalNames" -Default @())
            foreach ($prof in $wtProfiles) {
                $pSource = Get-OptionalProperty -Object $prof -Name "source" -Default ""
                $pName = Get-OptionalProperty -Object $prof -Name "name" -Default ""
                $pGuid = Get-OptionalProperty -Object $prof -Name "guid" -Default ""
                $matched = $false
                if ($pSource -and ($wtSources -contains $pSource)) { $matched = $true }
                if (-not $matched -and $pName) {
                    foreach ($np in $wtNames) {
                        if ($pName -like $np) { $matched = $true; break }
                    }
                }
                if ($matched) {
                    [void]$detectedWtProfiles.Add([PSCustomObject]@{
                        Name         = $pName
                        Source       = $pSource
                        Guid         = $pGuid
                        SettingsPath = $wtSettingsPath
                    })
                }
            }

            foreach ($extId in @(Get-OptionalProperty -Object $intSection -Name "vsCodeExtensions" -Default @())) {
                foreach ($folder in $vsExtFolders) {
                    if ($folder.Name -like "$extId-*") {
                        [void]$detectedVsExts.Add([PSCustomObject]@{
                            ExtensionId = $extId
                            FolderPath  = $folder.FullName
                        })
                    }
                }
            }
        }

        # Custom handler detection
        $handlerData = Invoke-DevCleanHandler -Target $target -Action "detect" -ProjectRoot $ProjectRoot -LogCallback $LogCallback -ExtraContext $ExtraContext
        $extraAppNotes = @()
        $handlerSaysInstalled = $false
        if ($handlerData) {
            $handlerSaysInstalled = [bool](Get-OptionalProperty -Object $handlerData -Name "AppInstalled" -Default $false)
            $extraAppNotes = @(Get-OptionalProperty -Object $handlerData -Name "Details" -Default @())

            $extraResiduals = @(Get-OptionalProperty -Object $handlerData -Name "ExtraResiduals" -Default @())
            foreach ($extraPath in $extraResiduals) {
                if ([string]::IsNullOrWhiteSpace($extraPath)) { continue }
                $normExtra = $extraPath.Trim().TrimEnd('\')
                $ekey = $normExtra.ToLowerInvariant()
                if (-not $seenRes.ContainsKey($ekey)) {
                    try {
                        if (Test-Path -LiteralPath $normExtra -ErrorAction Stop) {
                            $seenRes[$ekey] = $true
                            $size = Get-PathSizeBytes -Path $normExtra
                            $residualBytes += $size
                            [void]$detectedResiduals.Add([PSCustomObject]@{
                                Path          = $normExtra
                                SizeBytes     = $size
                                FormattedSize = Format-ByteSize -Bytes $size
                                IsDirectory   = (Test-Path -LiteralPath $normExtra -PathType Container)
                            })
                        }
                    } catch { }
                }
            }
        }

        $hasApp = ($detectedApps.Count -gt 0) -or ($detectedAppx.Count -gt 0) -or ($detectedServices.Count -gt 0) -or $handlerSaysInstalled
        $hasResiduals = ($detectedResiduals.Count -gt 0)
        $hasConfigs = ($detectedConfigs.Count -gt 0)
        $hasIntegrations = ($detectedPathEntries.Count -gt 0) -or ($detectedEnvVars.Count -gt 0) -or ($detectedWtProfiles.Count -gt 0) -or ($detectedVsExts.Count -gt 0)

        $status = if ($hasApp) {
            "Installed"
        } elseif ($hasResiduals -or $hasConfigs -or $hasIntegrations) {
            "ResidualsOnly"
        } else {
            "Clean"
        }

        [long]$appInstallBytes = 0
        $seenAppLoc = @{}
        foreach ($appEntry in @($detectedApps)) {
            $instLoc = Get-OptionalProperty -Object $appEntry -Name "InstallLocation" -Default ""
            if (-not [string]::IsNullOrWhiteSpace($instLoc)) {
                $cleanLoc = $instLoc.Trim().Trim('"').TrimEnd('\')
                $locKey = $cleanLoc.ToLowerInvariant()
                if ($cleanLoc -and -not $seenRes.ContainsKey($locKey) -and -not $seenCfg.ContainsKey($locKey) -and -not $seenAppLoc.ContainsKey($locKey)) {
                    $seenAppLoc[$locKey] = $true
                    try {
                        if (Test-Path -LiteralPath $cleanLoc -ErrorAction Stop) {
                            $appInstallBytes += Get-PathSizeBytes -Path $cleanLoc
                        }
                    } catch { }
                }
            }
        }

        [long]$totalBytes = $residualBytes + $configBytes + $appInstallBytes
        $hasDiskUsage = ($totalBytes -gt 0)

        if ($IncludeClean -or ($status -ne "Clean" -and $hasDiskUsage)) {
            [void]$results.Add([PSCustomObject]@{
                TargetId         = $target.id
                Target           = $target
                Name             = $target.name
                Category         = $target.category
                Description      = $target.description
                Status           = $status
                HasApp           = $hasApp
                HasResiduals     = $hasResiduals
                HasConfigs       = $hasConfigs
                HasIntegrations  = $hasIntegrations
                Apps             = @($detectedApps)
                AppxPackages     = @($detectedAppx)
                Processes        = @($detectedProcs)
                Services         = @($detectedServices)
                Residuals        = @($detectedResiduals)
                Configs          = @($detectedConfigs)
                PathEntries      = @($detectedPathEntries)
                EnvVars          = @($detectedEnvVars)
                TerminalProfiles = @($detectedWtProfiles)
                VsCodeExtensions = @($detectedVsExts)
                HandlerData      = $handlerData
                ExtraDetails     = @($extraAppNotes)
                ResidualBytes    = $residualBytes
                ConfigBytes      = $configBytes
                TotalBytes       = $totalBytes
                FormattedSize    = Format-ByteSize -Bytes $totalBytes
            })
        }
    }

    Write-DevCleanLog -Level "OK" -Message "Scan completed: $($results.Count) of $totalChecked suite(s) detected on this system." -LogCallback $LogCallback
    return @($results)
}
