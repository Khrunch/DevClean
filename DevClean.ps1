#Requires -Version 5.1
<#
.SYNOPSIS
    DevClean - Modular Windows Developer Environment Cleaner.
.DESCRIPTION
    Launches the interactive WPF GUI by default, or runs in headless CLI mode
    for scanning, dry-run previews, and automated cleanup.
.EXAMPLE
    .\DevClean.ps1
.EXAMPLE
    .\DevClean.ps1 -NoGui -ScanOnly
.EXAMPLE
    .\DevClean.ps1 -NoGui -DryRun -Targets wsl,docker -Scopes app,residuals,integrations
#>
param(
    [switch]$NoGui,
    [switch]$ScanOnly,
    [switch]$DryRun,
    [switch]$IncludeClean,
    [string[]]$Targets = @(),
    [string[]]$Scopes = @("app", "residuals", "integrations"),
    [switch]$CreateRestorePoint,
    [switch]$SkipBackup,
    [switch]$Elevate,
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $ProjectRoot "config\targets.json"
}

. (Join-Path $ProjectRoot "src\Core.ps1")
. (Join-Path $ProjectRoot "src\HandlerRunner.ps1")
. (Join-Path $ProjectRoot "src\Detection.ps1")
. (Join-Path $ProjectRoot "src\Backup.ps1")
. (Join-Path $ProjectRoot "src\RemovalEngine.ps1")

if ($Elevate -and -not (Test-IsAdministrator)) {
    $extra = @()
    if ($NoGui) { $extra += "-NoGui" }
    if ($ScanOnly) { $extra += "-ScanOnly" }
    if ($DryRun) { $extra += "-DryRun" }
    Start-DevCleanElevated -ScriptPath $PSCommandPath -ExtraArguments $extra
    exit 0
}

if (-not $NoGui -and -not $ScanOnly) {
    . (Join-Path $ProjectRoot "src\GuiController.ps1")
    $null = Start-DevCleanGui -ProjectRoot $ProjectRoot -ConfigPath $ConfigPath
    exit 0
}

# Headless CLI mode
$catalog = @(Get-DevCleanTargets -ConfigPath $ConfigPath)
$scanResults = @(Invoke-DevCleanScan -Targets $catalog -ProjectRoot $ProjectRoot -IncludeClean:$IncludeClean)

Write-Host ""
Write-Host ("DevClean v{0} - System Scan Summary (Present Tools)" -f (Get-DevCleanVersion)) -ForegroundColor White
Write-Host "---------------------------------------------------" -ForegroundColor DarkGray
if ((Get-SafeCount -Collection $scanResults) -eq 0) {
    Write-Host "All clean: no supported development tools or residual files were detected." -ForegroundColor Green
} else {
    $scanResults | Select-Object TargetId, Status, FormattedSize,
        @{ Name = "Apps"; Expression = { (Get-SafeCount -Collection $_.Apps) + (Get-SafeCount -Collection $_.AppxPackages) } },
        @{ Name = "Residuals"; Expression = { Get-SafeCount -Collection $_.Residuals } },
        @{ Name = "Configs"; Expression = { Get-SafeCount -Collection $_.Configs } },
        @{ Name = "Integrations"; Expression = { (Get-SafeCount -Collection $_.PathEntries) + (Get-SafeCount -Collection $_.EnvVars) + (Get-SafeCount -Collection $_.TerminalProfiles) + (Get-SafeCount -Collection $_.VsCodeExtensions) } } |
        Format-Table -AutoSize
}

if ($ScanOnly) {
    exit 0
}

if ((Get-SafeCount -Collection $Targets) -eq 0) {
    Write-DevCleanLog -Level "WARN" -Message "No targets specified. Pass -Targets wsl,docker,nodejs,git (and -DryRun to preview safely)."
    exit 0
}

# Support comma-separated values passed as a single string (especially via powershell -File)
$validScopes = @("app", "residuals", "configs", "integrations")
$normalizedScopes = @($Scopes | ForEach-Object { $_.Split(',') } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
foreach ($sc in $normalizedScopes) {
    if ($validScopes -notcontains $sc) {
        throw "Invalid scope '$sc'. Allowed values: $($validScopes -join ', ')"
    }
}

$normalizedTargets = @($Targets | ForEach-Object { $_.Split(',') } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$selections = New-Object System.Collections.ArrayList

foreach ($tid in $normalizedTargets) {
    $match = $scanResults | Where-Object { $_.TargetId -ieq $tid } | Select-Object -First 1
    if (-not $match) {
        Write-DevCleanLog -Level "WARN" -Message "Unknown target id: '$tid'"
        continue
    }
    [void]$selections.Add([PSCustomObject]@{
        TargetId = $match.TargetId
        Scopes   = @($normalizedScopes)
    })
}

if ($selections.Count -eq 0) {
    Write-DevCleanLog -Level "WARN" -Message "No valid targets selected."
    exit 0
}

$options = @{
    DryRun             = [bool]$DryRun
    CreateRestorePoint = [bool]$CreateRestorePoint
    BackupConfigs      = (-not [bool]$SkipBackup)
}

$summary = Invoke-DevCleanRemoval -Selections @($selections) -ScanResults $scanResults -Options $options -ProjectRoot $ProjectRoot
Write-Host ""
Write-Host ("Summary: {0} item(s), {1} reclaimable/freed." -f $summary.TotalRemovedCount, $summary.FormattedBytes) -ForegroundColor Cyan
if ($summary.BackupFolder) {
    Write-Host ("Backup folder: {0}" -f $summary.BackupFolder) -ForegroundColor Gray
}
