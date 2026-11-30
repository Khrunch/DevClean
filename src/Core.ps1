#Requires -Version 5.1
Set-StrictMode -Version Latest

$script:DevCleanVersion = "1.2.0"

function Get-DevCleanVersion {
    return $script:DevCleanVersion
}

if (-not ("DevClean.FastDiskScanner" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Collections.Generic;

namespace DevClean
{
    public static class FastDiskScanner
    {
        public static long GetPathSize(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return 0;

            try
            {
                if (File.Exists(path))
                {
                    return new FileInfo(path).Length;
                }

                if (!Directory.Exists(path))
                {
                    return 0;
                }

                long total = 0;
                var stack = new Stack<string>();
                stack.Push(path);

                while (stack.Count > 0)
                {
                    string currentDir = stack.Pop();
                    try
                    {
                        var dirInfo = new DirectoryInfo(currentDir);
                        if ((dirInfo.Attributes & FileAttributes.ReparsePoint) != 0)
                        {
                            continue;
                        }

                        foreach (string file in Directory.EnumerateFiles(currentDir))
                        {
                            try
                            {
                                total += new FileInfo(file).Length;
                            }
                            catch { }
                        }

                        foreach (string subDir in Directory.EnumerateDirectories(currentDir))
                        {
                            stack.Push(subDir);
                        }
                    }
                    catch { }
                }

                return total;
            }
            catch
            {
                return 0;
            }
        }
    }
}
"@ -Language CSharp -ErrorAction Stop
}

function Get-DevCleanRoot {
    param([string]$FallbackRoot)
    if ($FallbackRoot -and (Test-Path -LiteralPath $FallbackRoot)) {
        return (Resolve-Path -LiteralPath $FallbackRoot).Path
    }
    return (Split-Path -Parent $PSScriptRoot)
}

function Write-DevCleanLog {
    param(
        [ValidateSet("INFO", "SCAN", "BACKUP", "DRY-RUN", "REMOVE", "OK", "WARN", "ERR")]
        [string]$Level = "INFO",
        [string]$Message,
        [scriptblock]$LogCallback
    )

    $timestamp = Get-Date -Format "HH:mm:ss"
    $line = "[$timestamp] [$Level] $Message"

    if ($null -ne $LogCallback) {
        & $LogCallback $Level $line $Message
    } else {
        switch ($Level) {
            "ERR"     { Write-Host $line -ForegroundColor Red }
            "WARN"    { Write-Host $line -ForegroundColor Yellow }
            "OK"      { Write-Host $line -ForegroundColor Green }
            "DRY-RUN" { Write-Host $line -ForegroundColor Cyan }
            default   { Write-Host $line }
        }
    }
}

function Test-IsAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Start-DevCleanElevated {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,
        [string[]]$ExtraArguments = @()
    )

    $psExe = (Get-Process -Id $PID).Path
    if (-not $psExe) { $psExe = "powershell.exe" }

    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", "`"$ScriptPath`"")
    if ($ExtraArguments -and $ExtraArguments.Count -gt 0) {
        $argList += $ExtraArguments
    }

    Start-Process -FilePath $psExe -Verb RunAs -ArgumentList ($argList -join " ")
}

function Get-DevCleanTargets {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath
    )

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "Target catalog not found at: $ConfigPath"
    }

    $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8
    $parsed = $raw | ConvertFrom-Json
    if (-not $parsed -or -not $parsed.targets) {
        throw "Invalid targets.json schema: missing 'targets' array."
    }

    return @($parsed.targets)
}

function Expand-DevCleanPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    return $expanded.TrimEnd('\')
}

function Resolve-DevCleanPathMatches {
    param([string]$Pattern)

    $expanded = Expand-DevCleanPath -Path $Pattern
    if ([string]::IsNullOrWhiteSpace($expanded)) { return @() }
    if ($expanded -match "%[^%]+%") { return @() }

    $results = New-Object System.Collections.ArrayList

    if ($expanded -match '[\*\?]') {
        $parent = Split-Path -Parent $expanded
        $leaf = Split-Path -Leaf $expanded
        try {
            if ($parent -and (Test-Path -LiteralPath $parent -ErrorAction Stop)) {
                $matches = @(Get-ChildItem -LiteralPath $parent -Filter $leaf -Force -ErrorAction SilentlyContinue)
                foreach ($m in $matches) {
                    [void]$results.Add($m.FullName)
                }
            }
        } catch { }
    } else {
        try {
            if (Test-Path -LiteralPath $expanded -ErrorAction Stop) {
                [void]$results.Add($expanded)
            }
        } catch { }
    }

    return @($results)
}

function Get-PathSizeBytes {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return [long]0 }
    return [DevClean.FastDiskScanner]::GetPathSize($Path)
}

function Format-ByteSize {
    param([long]$Bytes)
    if ($Bytes -le 0) { return "0 B" }
    if ($Bytes -lt 1KB) { return "$Bytes B" }
    if ($Bytes -lt 1MB) { return ("{0:N1} KB" -f ($Bytes / 1KB)) }
    if ($Bytes -lt 1GB) { return ("{0:N1} MB" -f ($Bytes / 1MB)) }
    return ("{0:N2} GB" -f ($Bytes / 1GB))
}

function Test-IsSafeDeletePath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path -match "%[^%]+%") { return $false }

    try {
        $fullPath = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    } catch {
        return $false
    }

    # Block drive roots like C: or C:\
    if ($fullPath -match '^[A-Za-z]:$') { return $false }

    $lower = $fullPath.ToLowerInvariant()

    # Block anything inside Windows directory
    $winDir = [Environment]::GetFolderPath("Windows").TrimEnd('\').ToLowerInvariant()
    if ($lower -eq $winDir -or $lower.StartsWith("$winDir\")) { return $false }

    $protectedExact = @(
        "c:\program files",
        "c:\program files (x86)",
        "c:\programdata",
        "c:\users",
        "c:\users\public",
        $env:USERPROFILE.TrimEnd('\').ToLowerInvariant(),
        $env:APPDATA.TrimEnd('\').ToLowerInvariant(),
        $env:LOCALAPPDATA.TrimEnd('\').ToLowerInvariant(),
        (Join-Path $env:LOCALAPPDATA "Packages").ToLowerInvariant(),
        (Join-Path $env:LOCALAPPDATA "Programs").ToLowerInvariant(),
        (Join-Path $env:LOCALAPPDATA "Microsoft").ToLowerInvariant(),
        (Join-Path $env:LOCALAPPDATA "Temp").ToLowerInvariant(),
        (Join-Path $env:USERPROFILE "Desktop").ToLowerInvariant(),
        (Join-Path $env:USERPROFILE "Documents").ToLowerInvariant(),
        (Join-Path $env:USERPROFILE "Downloads").ToLowerInvariant(),
        (Join-Path $env:USERPROFILE "OneDrive").ToLowerInvariant()
    )

    if ($protectedExact -contains $lower) { return $false }

    # Allow explicit known portable dev toolchain roots at drive level (e.g. C:\mingw64, C:\msys64, C:\w64devkit)
    if ($lower -match '^[a-z]:\\(msys64|msys32|mingw64|mingw32|w64devkit|llvm-mingw|winlibs)$') {
        return $true
    }

    # Allow the documented Flutter SDK locations (C:\flutter, C:\src\flutter, C:\tools\flutter).
    # FlutterHandler only passes these after verifying bin\flutter.bat + packages\flutter_tools.
    if ($lower -match '^[a-z]:\\(flutter|src\\flutter|tools\\flutter)$') {
        return $true
    }

    # Require reasonable path depth: e.g. C:\A\B (at least 3 parts), unless parent is ProgramData / Program Files
    $segments = @($fullPath.Split('\') | Where-Object { $_ -ne "" })
    if ($segments.Count -lt 3) { return $false }

    $parentLower = (Split-Path -Parent $fullPath).TrimEnd('\').ToLowerInvariant()
    if ($segments.Count -eq 3) {
        $allowedDepth3Parents = @(
            "c:\program files",
            "c:\program files (x86)",
            "c:\programdata",
            $env:USERPROFILE.TrimEnd('\').ToLowerInvariant()
        )
        # Also allow temp test sandboxes like C:\Users\...\AppData\Local\Temp\... (which have depth > 3 anyway)
        if ($allowedDepth3Parents -notcontains $parentLower) {
            return $false
        }
    }

    return $true
}

function Get-WindowsTerminalSettingsPath {
    param([string]$OverridePath)

    if ($OverridePath -and (Test-Path -LiteralPath $OverridePath)) {
        return $OverridePath
    }

    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"),
        (Join-Path $env:LOCALAPPDATA "Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json"),
        (Join-Path $env:LOCALAPPDATA "Microsoft\Windows Terminal\settings.json")
    )

    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) {
            return $c
        }
    }

    return $null
}

function Get-VsCodeExtensionsRoot {
    param([string]$OverridePath)
    if ($OverridePath) { return $OverridePath }
    return (Join-Path $env:USERPROFILE ".vscode\extensions")
}

function Get-SafeCount {
    param([object]$Collection)
    if ($null -eq $Collection) { return 0 }
    if ($Collection -is [string]) { return 1 }
    if ($Collection -is [System.Collections.ICollection]) { return $Collection.Count }
    return @($Collection).Count
}

function Get-OptionalProperty {
    param(
        [object]$Object,
        [string]$Name,
        [object]$Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [hashtable]) {
        if ($Object.ContainsKey($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Invoke-QuickProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [string]$Arguments = "",
        [int]$TimeoutMs = 2500
    )

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FilePath
        $psi.Arguments = $Arguments
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        if (-not $proc.WaitForExit($TimeoutMs)) {
            try { $proc.Kill() } catch { }
            return ""
        }

        $stdout = if ($outTask.Wait(500)) { $outTask.Result } else { "" }
        $stderr = if ($errTask.Wait(500)) { $errTask.Result } else { "" }
        if (-not [string]::IsNullOrWhiteSpace($stdout)) { return $stdout.Trim() }
        return $stderr.Trim()
    } catch {
        return ""
    }
}

function Invoke-DevCleanQuietUninstall {
    param(
        [object]$AppEntry,
        [switch]$DryRun,
        [scriptblock]$LogCallback
    )

    if ($null -eq $AppEntry) { return $false }
    $quiet = Get-OptionalProperty -Object $AppEntry -Name "QuietUninstallString" -Default ""
    $regular = Get-OptionalProperty -Object $AppEntry -Name "UninstallString" -Default ""
    $cmdRaw = if (-not [string]::IsNullOrWhiteSpace($quiet)) { $quiet.Trim() } else { $regular.Trim() }
    if ([string]::IsNullOrWhiteSpace($cmdRaw)) { return $false }

    # MSI GUID silent uninstall
    if ($cmdRaw -match "msiexec(\.exe)?.*(\{[0-9A-Fa-f\-]+\})") {
        $guid = $Matches[2]
        if ($DryRun) {
            Write-DevCleanLog -Level "DRY-RUN" -Message "Would uninstall '$($AppEntry.DisplayName)' via: msiexec.exe /x $guid /qn /norestart" -LogCallback $LogCallback
            return $true
        }
        Write-DevCleanLog -Level "REMOVE" -Message "Uninstalling '$($AppEntry.DisplayName)' via MSI..." -LogCallback $LogCallback
        $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList @("/x", $guid, "/qn", "/norestart") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
        if ($null -ne $proc -and ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)) {
            Write-DevCleanLog -Level "OK" -Message "Uninstalled '$($AppEntry.DisplayName)'." -LogCallback $LogCallback
            return $true
        }
        return $false
    }

    # For non-MSI uninstallers, only run automatically when a QuietUninstallString is defined
    if ([string]::IsNullOrWhiteSpace($quiet)) { return $false }

    $exe = $null
    $argsStr = ""
    if ($cmdRaw.StartsWith('"')) {
        $endQuote = $cmdRaw.IndexOf('"', 1)
        if ($endQuote -gt 1) {
            $exe = $cmdRaw.Substring(1, $endQuote - 1)
            $argsStr = $cmdRaw.Substring($endQuote + 1).Trim()
        }
    } else {
        $parts = $cmdRaw -split '\s+', 2
        $exe = $parts[0]
        if ((Get-SafeCount -Collection $parts) -gt 1) { $argsStr = $parts[1] }
    }

    if ([string]::IsNullOrWhiteSpace($exe) -or -not (Test-Path -LiteralPath $exe)) { return $false }

    if ($DryRun) {
        Write-DevCleanLog -Level "DRY-RUN" -Message "Would run silent uninstaller for '$($AppEntry.DisplayName)': `"$exe`" $argsStr" -LogCallback $LogCallback
        return $true
    }

    Write-DevCleanLog -Level "REMOVE" -Message "Running silent uninstaller for '$($AppEntry.DisplayName)'..." -LogCallback $LogCallback
    $proc = if ([string]::IsNullOrWhiteSpace($argsStr)) {
        Start-Process -FilePath $exe -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
    } else {
        Start-Process -FilePath $exe -ArgumentList $argsStr -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
    }
    if ($null -ne $proc -and ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)) {
        Write-DevCleanLog -Level "OK" -Message "Uninstalled '$($AppEntry.DisplayName)'." -LogCallback $LogCallback
        return $true
    }
    return $false
}
