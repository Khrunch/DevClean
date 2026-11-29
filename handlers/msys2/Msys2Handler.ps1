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

$msysRoots = @("C:\msys64", "C:\msys32")

if ($Action -eq "detect") {
    $details = New-Object System.Collections.ArrayList
    $installed = $false

    foreach ($root in $msysRoots) {
        if (Test-Path -LiteralPath $root) {
            $installed = $true
            [void]$details.Add("MSYS2 root: $root")

            $uninst = Join-Path $root "uninstall.exe"
            if (Test-Path -LiteralPath $uninst) {
                [void]$details.Add("MSYS2 uninstaller: $uninst")
            }

            $pkgCache = Join-Path $root "var\cache\pacman\pkg"
            if (Test-Path -LiteralPath $pkgCache) {
                $cacheSize = Format-ByteSize -Bytes (Get-PathSizeBytes -Path $pkgCache)
                [void]$details.Add("Pacman package cache: $pkgCache ($cacheSize)")
            }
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
        foreach ($root in $msysRoots) {
            $uninst = Join-Path $root "uninstall.exe"
            if (Test-Path -LiteralPath $uninst) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would run MSYS2 silent uninstaller: `"$uninst`" pr --confirm-command" -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Running MSYS2 silent uninstaller ($uninst)..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath $uninst -ArgumentList @("pr", "--confirm-command") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and $proc.ExitCode -eq 0) {
                        Write-DevCleanLog -Level "OK" -Message "MSYS2 uninstalled successfully." -LogCallback $LogCallback
                        $handledApp = $true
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
