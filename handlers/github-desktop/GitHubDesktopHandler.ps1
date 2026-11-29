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

$localRoot = Join-Path $env:LOCALAPPDATA "GitHubDesktop"
$exePath = Join-Path $localRoot "GitHubDesktop.exe"
$updaterPath = Join-Path $localRoot "Update.exe"

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    if (Test-Path -LiteralPath $exePath) {
        $installed = $true
        [void]$details.Add("GitHub Desktop executable: $exePath")
    }

    if (Test-Path -LiteralPath $updaterPath) {
        $installed = $true
        [void]$details.Add("Squirrel uninstaller: $updaterPath --uninstall -s")
    }

    if (Test-Path -LiteralPath $localRoot) {
        $appDirs = @(Get-ChildItem -LiteralPath $localRoot -Directory -Filter "app-*" -ErrorAction SilentlyContinue)
        foreach ($d in $appDirs) {
            [void]$details.Add("Installed release folder: $($d.Name)")
        }
    }

    return [PSCustomObject]@{
        AppInstalled = $installed
        Details      = @($details)
    }
}

if ($Action -eq "remove") {
    $handledApp = $false
    $allScopes = @(Get-OptionalProperty -Object $ExtraContext -Name "AllSelectedScopes" -Default $Scopes)

    if ($Scopes -contains "app") {
        foreach ($p in @(Get-Process -Name "GitHubDesktop" -ErrorAction SilentlyContinue)) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop GitHub Desktop process (PID $($p.Id))" -LogCallback $LogCallback
            } else {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            }
        }

        if (Test-Path -LiteralPath $updaterPath) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would run GitHub Desktop silent uninstaller: `"$updaterPath`" --uninstall -s" -LogCallback $LogCallback
                $handledApp = $true
            } else {
                Write-DevCleanLog -Level "REMOVE" -Message "Running GitHub Desktop Squirrel uninstaller..." -LogCallback $LogCallback
                $proc = Start-Process -FilePath $updaterPath -ArgumentList @("--uninstall", "-s") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                if ($proc -and $proc.ExitCode -eq 0) {
                    Write-DevCleanLog -Level "OK" -Message "GitHub Desktop uninstalled successfully." -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "WARN" -Message "GitHub Desktop uninstaller exited with code $($proc.ExitCode)." -LogCallback $LogCallback
                }
            }
        }
    }

    if ($Scopes -contains "configs" -and ($allScopes -contains "residuals") -and ($allScopes -contains "configs")) {
        $roamingDir = Join-Path $env:APPDATA "GitHub Desktop"
        if (Test-Path -LiteralPath $roamingDir) {
            $null = Remove-DevCleanPathItem -Path $roamingDir -DryRun:$DryRun -LogCallback $LogCallback
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
