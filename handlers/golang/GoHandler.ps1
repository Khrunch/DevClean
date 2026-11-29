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
    $extraResiduals = New-Object System.Collections.ArrayList
    $installed = $false

    $goCmd = Get-Command go.exe -ErrorAction SilentlyContinue
    if ($goCmd) {
        $installed = $true
        $verOut = Invoke-QuickProcess -FilePath $goCmd.Source -Arguments "version" -TimeoutMs 2500
        $ver = if ($verOut) { ($verOut -split "`r?`n" | Select-Object -First 1).Trim() } else { "" }
        $suffix = if ($ver) { " ($ver)" } else { "" }
        [void]$details.Add("Go executable: $($goCmd.Source)$suffix")
    }

    foreach ($envKey in @("GOPATH", "GOMODCACHE")) {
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
