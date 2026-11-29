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

$uninstallerCandidates = @(
    (Join-Path $env:LOCALAPPDATA "Programs\Windsurf\unins000.exe"),
    "C:\Program Files\Windsurf\unins000.exe"
)

$exeCandidates = @(
    (Join-Path $env:LOCALAPPDATA "Programs\Windsurf\Windsurf.exe"),
    "C:\Program Files\Windsurf\Windsurf.exe"
)

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    foreach ($exe in $exeCandidates) {
        if (Test-Path -LiteralPath $exe) {
            $installed = $true
            [void]$details.Add("Windsurf executable: $exe")
        }
    }

    foreach ($u in $uninstallerCandidates) {
        if (Test-Path -LiteralPath $u) {
            $installed = $true
            [void]$details.Add("InnoSetup uninstaller: $u")
        }
    }

    $extDir = Join-Path $env:USERPROFILE ".windsurf\extensions"
    if (Test-Path -LiteralPath $extDir) {
        $extCount = Get-SafeCount -Collection @(Get-ChildItem -LiteralPath $extDir -Directory -ErrorAction SilentlyContinue)
        if ($extCount -gt 0) {
            [void]$details.Add("Installed Windsurf extensions: $extCount folder(s)")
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
        foreach ($p in @(Get-Process -Name "Windsurf" -ErrorAction SilentlyContinue)) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop Windsurf process (PID $($p.Id))" -LogCallback $LogCallback
            } else {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            }
        }

        foreach ($u in $uninstallerCandidates) {
            if (Test-Path -LiteralPath $u) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would run Windsurf silent uninstaller: `"$u`" /VERYSILENT /NORESTART" -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Running Windsurf silent uninstaller ($u)..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath $u -ArgumentList @("/VERYSILENT", "/NORESTART") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and $proc.ExitCode -eq 0) {
                        Write-DevCleanLog -Level "OK" -Message "Windsurf IDE uninstalled successfully." -LogCallback $LogCallback
                        $handledApp = $true
                    }
                }
            }
        }
    }

    if ($Scopes -contains "configs" -and ($allScopes -contains "residuals") -and ($allScopes -contains "configs")) {
        foreach ($parentDir in @((Join-Path $env:APPDATA "Windsurf"), (Join-Path $env:USERPROFILE ".windsurf"))) {
            if (Test-Path -LiteralPath $parentDir) {
                $null = Remove-DevCleanPathItem -Path $parentDir -DryRun:$DryRun -LogCallback $LogCallback
            }
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
