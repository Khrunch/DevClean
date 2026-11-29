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

    foreach ($bin in @("rustup", "rustc", "cargo")) {
        $cmd = Get-Command $bin -ErrorAction SilentlyContinue
        if ($cmd) {
            $installed = $true
            $verOut = Invoke-QuickProcess -FilePath $cmd.Source -Arguments "--version" -TimeoutMs 2500
            $ver = if ($verOut) { ($verOut -split "`r?`n" | Select-Object -First 1).Trim() } else { "" }
            $suffix = if ($ver) { " ($ver)" } else { "" }
            [void]$details.Add("${bin}: $($cmd.Source)$suffix")
        }
    }

    foreach ($envKey in @("CARGO_HOME", "RUSTUP_HOME")) {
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
    $allScopes = @(Get-OptionalProperty -Object $ExtraContext -Name "AllSelectedScopes" -Default $Scopes)

    if ($Scopes -contains "app") {
        $rustup = Get-Command rustup.exe -ErrorAction SilentlyContinue
        if ($rustup) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would run: rustup self uninstall -y" -LogCallback $LogCallback
                $handledApp = $true
            } else {
                Write-DevCleanLog -Level "REMOVE" -Message "Uninstalling Rust toolchains via rustup self uninstall -y..." -LogCallback $LogCallback
                $proc = Start-Process -FilePath $rustup.Source -ArgumentList @("self", "uninstall", "-y") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                if ($proc -and $proc.ExitCode -eq 0) {
                    Write-DevCleanLog -Level "OK" -Message "Rust and rustup uninstalled cleanly." -LogCallback $LogCallback
                    $handledApp = $true
                }
            }
        }
    }

    if ($Scopes -contains "configs" -and ($allScopes -contains "residuals") -and ($allScopes -contains "configs")) {
        $cargoDir = Join-Path $env:USERPROFILE ".cargo"
        if (Test-Path -LiteralPath $cargoDir) {
            $null = Remove-DevCleanPathItem -Path $cargoDir -DryRun:$DryRun -LogCallback $LogCallback
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
