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

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    $localPyRoot = Join-Path $env:LOCALAPPDATA "Programs\Python"
    if (Test-Path -LiteralPath $localPyRoot) {
        $dirs = @(Get-ChildItem -LiteralPath $localPyRoot -Directory -ErrorAction SilentlyContinue)
        foreach ($d in $dirs) {
            $exe = Join-Path $d.FullName "python.exe"
            if (Test-Path -LiteralPath $exe) {
                $installed = $true
                $verOut = Invoke-QuickProcess -FilePath $exe -Arguments "--version" -TimeoutMs 2500
                $ver = if ($verOut) { ($verOut -split "`r?`n" | Select-Object -First 1).Trim() } else { "" }
                $suffix = if ($ver) { " ($ver)" } else { "" }
                [void]$details.Add("Python runtime: $exe$suffix")
            } elseif ($d.Name -ieq "Launcher") {
                $installed = $true
                [void]$details.Add("Python Launcher: $($d.FullName)")
            }
        }
    }

    foreach ($tool in @("uv", "poetry", "jupyter", "pyenv")) {
        $cmd = Get-Command $tool -ErrorAction SilentlyContinue
        if ($cmd) {
            [void]$details.Add("Detected Python tool: $tool ($($cmd.Source))")
        }
    }

    return [PSCustomObject]@{
        AppInstalled = $installed
        Details      = @($details)
    }
}

if ($Action -eq "remove") {
    $handledApp = $false
    $scan = Get-OptionalProperty -Object $ExtraContext -Name "ScanResult"

    if ($Scopes -contains "app" -and $scan) {
        foreach ($appEntry in @($scan.Apps)) {
            if (Invoke-DevCleanQuietUninstall -AppEntry $appEntry -DryRun:$DryRun -LogCallback $LogCallback) {
                $handledApp = $true
            }
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
