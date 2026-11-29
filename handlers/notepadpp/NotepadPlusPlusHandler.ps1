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
    "C:\Program Files\Notepad++\uninstall.exe",
    "C:\Program Files (x86)\Notepad++\uninstall.exe"
)

$exeCandidates = @(
    "C:\Program Files\Notepad++\notepad++.exe",
    "C:\Program Files (x86)\Notepad++\notepad++.exe"
)

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    foreach ($exe in $exeCandidates) {
        if (Test-Path -LiteralPath $exe) {
            $installed = $true
            [void]$details.Add("Notepad++ executable: $exe")
        }
    }

    foreach ($u in $uninstallerCandidates) {
        if (Test-Path -LiteralPath $u) {
            $installed = $true
            [void]$details.Add("NSIS uninstaller: $u")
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
        foreach ($p in @(Get-Process -Name "notepad++" -ErrorAction SilentlyContinue)) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop Notepad++ process (PID $($p.Id))" -LogCallback $LogCallback
            } else {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            }
        }

        foreach ($u in $uninstallerCandidates) {
            if (Test-Path -LiteralPath $u) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would run Notepad++ silent uninstaller: `"$u`" /S" -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Running Notepad++ silent uninstaller ($u)..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath $u -ArgumentList @("/S") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and $proc.ExitCode -eq 0) {
                        Write-DevCleanLog -Level "OK" -Message "Notepad++ uninstalled successfully." -LogCallback $LogCallback
                        $handledApp = $true
                    } else {
                        Write-DevCleanLog -Level "WARN" -Message "Notepad++ uninstaller exited with code $($proc.ExitCode)." -LogCallback $LogCallback
                    }
                }
            }
        }
    }

    if ($Scopes -contains "configs" -and ($allScopes -contains "residuals") -and ($allScopes -contains "configs")) {
        $parentDir = Join-Path $env:APPDATA "Notepad++"
        if (Test-Path -LiteralPath $parentDir) {
            $null = Remove-DevCleanPathItem -Path $parentDir -DryRun:$DryRun -LogCallback $LogCallback
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
