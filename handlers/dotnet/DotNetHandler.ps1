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

    $dotnetCmd = Get-Command dotnet.exe -ErrorAction SilentlyContinue
    if ($dotnetCmd) {
        $installed = $true
        [void]$details.Add("dotnet CLI: $($dotnetCmd.Source)")

        $sdks = @()
        $sdkOut = Invoke-QuickProcess -FilePath $dotnetCmd.Source -Arguments "--list-sdks" -TimeoutMs 2500
        if (-not [string]::IsNullOrWhiteSpace($sdkOut)) {
            $sdks = @($sdkOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }
        foreach ($sdk in $sdks) {
            [void]$details.Add("SDK: $sdk")
        }

        $runtimes = @()
        $rtOut = Invoke-QuickProcess -FilePath $dotnetCmd.Source -Arguments "--list-runtimes" -TimeoutMs 2500
        if (-not [string]::IsNullOrWhiteSpace($rtOut)) {
            $runtimes = @($rtOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }
        foreach ($rt in $runtimes) {
            [void]$details.Add("Runtime: $rt")
        }

        if ((Get-SafeCount -Collection $sdks) -eq 0 -and (Get-SafeCount -Collection $runtimes) -gt 0) {
            [void]$details.Add("Note: Only shared .NET Runtime(s) detected (no SDK). Some Windows desktop apps may depend on these runtimes.")
        }
    }

    $nugetEnv = [Environment]::GetEnvironmentVariable("NUGET_PACKAGES", "User")
    if (-not [string]::IsNullOrWhiteSpace($nugetEnv) -and (Test-Path -LiteralPath $nugetEnv -ErrorAction SilentlyContinue)) {
        [void]$extraResiduals.Add($nugetEnv)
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
