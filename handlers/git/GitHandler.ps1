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
    "C:\Program Files\Git\unins000.exe",
    "C:\Program Files (x86)\Git\unins000.exe",
    (Join-Path $env:LOCALAPPDATA "Programs\Git\unins000.exe")
)

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    $gitCmd = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($gitCmd) {
        $installed = $true
        $ver = ""
        try { $ver = (& $gitCmd.Source --version 2>$null) } catch { }
        [void]$details.Add("Git executable: $($gitCmd.Source) ($ver)")
    }

    foreach ($u in $uninstallerCandidates) {
        if (Test-Path -LiteralPath $u) {
            $installed = $true
            [void]$details.Add("InnoSetup uninstaller: $u")
        }
    }

    return [PSCustomObject]@{
        AppInstalled = $installed
        Details      = @($details)
    }
}

if ($Action -eq "remove") {
    $handledApp = $false

    if ($Scopes -contains "app") {
        foreach ($u in $uninstallerCandidates) {
            if (Test-Path -LiteralPath $u) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would run Git silent uninstaller: `"$u`" /VERYSILENT /NORESTART" -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Running Git uninstaller ($u)..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath $u -ArgumentList @("/VERYSILENT", "/NORESTART") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and $proc.ExitCode -eq 0) {
                        Write-DevCleanLog -Level "OK" -Message "Git for Windows uninstalled successfully." -LogCallback $LogCallback
                        $handledApp = $true
                    } else {
                        Write-DevCleanLog -Level "WARN" -Message "Git uninstaller exited with code $($proc.ExitCode)." -LogCallback $LogCallback
                    }
                }
            }
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
