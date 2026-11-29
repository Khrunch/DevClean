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

    $javaCmd = Get-Command java.exe -ErrorAction SilentlyContinue
    if ($javaCmd) {
        $installed = $true
        $verOut = Invoke-QuickProcess -FilePath $javaCmd.Source -Arguments "-version" -TimeoutMs 2500
        $ver = if ($verOut) { ($verOut -split "`r?`n" | Select-Object -First 1).Trim() } else { "" }
        $suffix = if ($ver) { " ($ver)" } else { "" }
        [void]$details.Add("Java executable: $($javaCmd.Source)$suffix")
    }

    foreach ($tool in @("javac", "mvn", "gradle")) {
        $cmd = Get-Command $tool -ErrorAction SilentlyContinue
        if ($cmd) {
            [void]$details.Add("Detected Java build tool: $tool ($($cmd.Source))")
        }
    }

    foreach ($envKey in @("JAVA_HOME", "GRADLE_USER_HOME")) {
        $val = [Environment]::GetEnvironmentVariable($envKey, "User")
        if ([string]::IsNullOrWhiteSpace($val)) { $val = [Environment]::GetEnvironmentVariable($envKey, "Machine") }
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
