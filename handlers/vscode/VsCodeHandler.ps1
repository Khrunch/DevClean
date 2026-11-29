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
    "C:\Program Files\Microsoft VS Code\unins000.exe",
    (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\unins000.exe")
)

$exeCandidates = @(
    "C:\Program Files\Microsoft VS Code\Code.exe",
    (Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\Code.exe")
)

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    foreach ($exe in $exeCandidates) {
        if (Test-Path -LiteralPath $exe) {
            $installed = $true
            $scopeLabel = if ($exe.StartsWith("C:\Program Files")) { "System" } else { "User" }
            [void]$details.Add("VS Code ($scopeLabel install): $exe")
        }
    }

    foreach ($u in $uninstallerCandidates) {
        if (Test-Path -LiteralPath $u) {
            $installed = $true
            [void]$details.Add("InnoSetup uninstaller: $u")
        }
    }

    $extDir = Join-Path $env:USERPROFILE ".vscode\extensions"
    if (Test-Path -LiteralPath $extDir) {
        $extCount = (Get-SafeCount -Collection @(Get-ChildItem -LiteralPath $extDir -Directory -ErrorAction SilentlyContinue))
        if ($extCount -gt 0) {
            [void]$details.Add("Installed extensions: $extCount folder(s) in $extDir")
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
        foreach ($p in @(Get-Process -Name "Code" -ErrorAction SilentlyContinue)) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop VS Code process (PID $($p.Id))" -LogCallback $LogCallback
            } else {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
            }
        }

        foreach ($u in $uninstallerCandidates) {
            if (Test-Path -LiteralPath $u) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would run VS Code silent uninstaller: `"$u`" /VERYSILENT /NORESTART" -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Running VS Code silent uninstaller ($u)..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath $u -ArgumentList @("/VERYSILENT", "/NORESTART") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and $proc.ExitCode -eq 0) {
                        Write-DevCleanLog -Level "OK" -Message "Visual Studio Code uninstalled successfully." -LogCallback $LogCallback
                        $handledApp = $true
                    } else {
                        Write-DevCleanLog -Level "WARN" -Message "VS Code uninstaller exited with code $($proc.ExitCode)." -LogCallback $LogCallback
                    }
                }
            }
        }
    }

    if ($Scopes -contains "configs" -and ($allScopes -contains "residuals") -and ($allScopes -contains "configs")) {
        foreach ($parentDir in @((Join-Path $env:APPDATA "Code"), (Join-Path $env:USERPROFILE ".vscode"))) {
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
