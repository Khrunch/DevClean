#Requires -Version 5.1
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("detect", "remove")]
    [string]$Action,
    [object]$Target,
    [string[]]$Scopes = @(),
    [switch]$DryRun,
    [scriptblock]$LogCallback,
    [hashtable]$ExtraContext = @{}
)

Set-StrictMode -Version Latest

# The Flutter SDK has no installer or uninstall registry entry: it is a git checkout
# or extracted zip placed anywhere on disk. Candidate roots are collected from
# FLUTTER_ROOT, `flutter` on PATH, and common documented locations, and each one is
# only accepted after it is verified to be a real Flutter SDK. This keeps folders
# that merely happen to be named "flutter" (e.g. a projects folder) from being deleted.

function Test-FlutterSdkRoot {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { return $false }
    try {
        $item = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    } catch {
        return $false
    }
    if (-not $item.PSIsContainer) { return $false }
    # Never follow junctions/symlinks (FVM and Puro link "current"/"default" SDKs);
    # recursive removal through a link could delete the link target's contents.
    if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Root "bin\flutter.bat") -PathType Leaf) -and
           (Test-Path -LiteralPath (Join-Path $Root "packages\flutter_tools\pubspec.yaml") -PathType Leaf)
}

function Get-FlutterSdkRoots {
    $candidates = New-Object System.Collections.ArrayList

    foreach ($scope in @("Process", "User", "Machine")) {
        $val = [Environment]::GetEnvironmentVariable("FLUTTER_ROOT", $scope)
        if (-not [string]::IsNullOrWhiteSpace($val)) { [void]$candidates.Add($val) }
    }

    foreach ($cmd in @(Get-Command flutter -All -CommandType Application -ErrorAction SilentlyContinue)) {
        $binDir = Split-Path -Parent $cmd.Source
        if ($binDir) { [void]$candidates.Add((Split-Path -Parent $binDir)) }
    }

    foreach ($p in @(
            "C:\src\flutter",
            "C:\flutter",
            "C:\tools\flutter",
            (Join-Path $env:USERPROFILE "flutter"),
            (Join-Path $env:USERPROFILE "develop\flutter"),
            (Join-Path $env:USERPROFILE "dev\flutter"),
            (Join-Path $env:LOCALAPPDATA "flutter"))) {
        [void]$candidates.Add($p)
    }

    $seen = @{}
    $roots = New-Object System.Collections.ArrayList
    foreach ($c in $candidates) {
        $norm = $c.Trim().TrimEnd('\')
        $key = $norm.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if (Test-FlutterSdkRoot -Root $norm) { [void]$roots.Add($norm) }
    }
    return @($roots)
}

function Get-FlutterSdkVersion {
    param([string]$Root)
    # Read version metadata from disk instead of running `flutter --version`, which
    # can take many seconds (Dart snapshot startup, update checks).
    $jsonPath = Join-Path $Root "bin\cache\flutter.version.json"
    if (Test-Path -LiteralPath $jsonPath -PathType Leaf) {
        try {
            $info = Get-Content -LiteralPath $jsonPath -Raw -ErrorAction Stop | ConvertFrom-Json
            $fw = Get-OptionalProperty -Object $info -Name "frameworkVersion"
            $ch = Get-OptionalProperty -Object $info -Name "channel"
            $dv = Get-OptionalProperty -Object $info -Name "dartSdkVersion"
            if ($fw) {
                $text = "Flutter $fw"
                if ($ch) { $text += " ($ch)" }
                if ($dv) { $text += ", Dart $dv" }
                return $text
            }
        } catch { }
    }
    $legacy = Join-Path $Root "version"
    if (Test-Path -LiteralPath $legacy -PathType Leaf) {
        $line = Get-Content -LiteralPath $legacy -TotalCount 1 -ErrorAction SilentlyContinue
        if ($line) { return "Flutter $($line.Trim())" }
    }
    return ""
}

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $extraResiduals = New-Object System.Collections.ArrayList
    $installed = $false

    $sdkRoots = @(Get-FlutterSdkRoots)
    foreach ($root in $sdkRoots) {
        $installed = $true
        $ver = Get-FlutterSdkVersion -Root $root
        $suffix = if ($ver) { " ($ver)" } else { "" }
        $kind = if (Test-Path -LiteralPath (Join-Path $root ".git")) { "git checkout" } else { "archive" }
        [void]$details.Add("Flutter SDK [$kind]: $root$suffix")

        # bin\cache holds downloaded engine artifacts and the bundled Dart SDK.
        # It is regenerated on the next `flutter` run, so it is a cache residual.
        $binCache = Join-Path $root "bin\cache"
        if (Test-Path -LiteralPath $binCache -PathType Container) {
            [void]$extraResiduals.Add($binCache)
        }
    }

    # Standalone Dart SDKs and package-manager installs (Scoop/Chocolatey/FVM/Puro shims)
    # are reported but not uninstalled here: their owners manage those folders.
    $flutterBins = @($sdkRoots | ForEach-Object { (Join-Path $_ "bin").ToLowerInvariant() })
    $seenDartDirs = @{}
    foreach ($cmd in @(Get-Command dart -All -CommandType Application -ErrorAction SilentlyContinue)) {
        $dartDir = (Split-Path -Parent $cmd.Source).TrimEnd('\').ToLowerInvariant()
        if ($flutterBins -contains $dartDir -or $seenDartDirs.ContainsKey($dartDir)) { continue }
        $seenDartDirs[$dartDir] = $true
        $installed = $true
        [void]$details.Add("Other dart on PATH (not removed by DevClean): $($cmd.Source)")
    }

    foreach ($envKey in @("PUB_CACHE", "FVM_CACHE_PATH", "PURO_ROOT")) {
        $val = [Environment]::GetEnvironmentVariable($envKey, "User")
        if (-not [string]::IsNullOrWhiteSpace($val) -and (Test-Path -LiteralPath $val -ErrorAction SilentlyContinue)) {
            [void]$details.Add("$envKey = $val")
            [void]$extraResiduals.Add($val)
        }
    }

    return [PSCustomObject]@{
        AppInstalled   = $installed
        Details        = @($details)
        ExtraResiduals = @($extraResiduals)
    }
}

if ($Action -eq "remove") {
    $handledApp = $false

    if ($Scopes -contains "app") {
        foreach ($root in @(Get-FlutterSdkRoots)) {
            $rootPrefix = $root.TrimEnd('\') + "\"

            # Stop only processes running from inside this SDK (dart analysis server,
            # flutter_tester, DevTools), so locked files do not block removal.
            $sdkProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
                    $procPath = $null
                    try { $procPath = $_.Path } catch { }
                    $procPath -and $procPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
                })
            foreach ($p in $sdkProcs) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop process $($p.ProcessName) (PID $($p.Id)) running from the Flutter SDK" -LogCallback $LogCallback
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Stopping $($p.ProcessName) (PID $($p.Id)) running from the Flutter SDK" -LogCallback $LogCallback
                    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                }
            }

            $r = Remove-DevCleanPathItem -Path $root -DryRun:$DryRun -LogCallback $LogCallback
            if ($r.Status -in @("Removed", "DryRun", "AlreadyAbsent")) {
                $handledApp = $true
            } elseif ($r.Status -eq "Blocked") {
                # Test-IsSafeDeletePath only allows the documented SDK locations and deeper
                # user-profile paths; custom roots such as D:\Work\flutter must be deleted by hand.
                Write-DevCleanLog -Level "WARN" -Message "Flutter SDK at $root is outside DevClean's safe-delete locations; delete this folder manually. Caches, configs and PATH entries are still cleaned." -LogCallback $LogCallback
            } else {
                Write-DevCleanLog -Level "WARN" -Message "Flutter SDK at $root was not removed ($($r.Status)): $($r.Message)" -LogCallback $LogCallback
            }
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
