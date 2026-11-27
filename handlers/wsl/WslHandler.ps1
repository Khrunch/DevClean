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

function Get-RegisteredWslDistros {
    $wslExe = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if (-not $wslExe) { return @() }

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $wslExe.Source
        $psi.Arguments = "-l -q"
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::Unicode

        $proc = [System.Diagnostics.Process]::Start($psi)
        $out = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(5000) | Out-Null

        if ($proc.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($out)) {
            return @()
        }

        $lines = @($out -split "`r?`n" | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_) -and
            $_ -notmatch "has no installed distributions" -and
            $_ -notmatch "is not installed" -and
            $_ -notmatch "^Use 'wsl"
        })
        return @($lines)
    } catch {
        return @()
    }
}

if ($Action -eq "detect") {
    $distros = @(Get-RegisteredWslDistros)
    $details = New-Object System.Collections.ArrayList

    foreach ($d in $distros) {
        [void]$details.Add("Registered WSL Distro: $d")
    }

    return [PSCustomObject]@{
        AppInstalled = ($distros.Count -gt 0)
        Distros      = $distros
        Details      = @($details)
    }
}

if ($Action -eq "remove") {
    if ($Scopes -contains "app") {
        $distros = @(Get-RegisteredWslDistros)
        $wslExe = Get-Command wsl.exe -ErrorAction SilentlyContinue

        if ($wslExe -and $distros.Count -gt 0) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would run: wsl.exe --shutdown" -LogCallback $LogCallback
            } else {
                Write-DevCleanLog -Level "REMOVE" -Message "Shutting down WSL instances..." -LogCallback $LogCallback
                $null = Start-Process -FilePath $wslExe.Source -ArgumentList "--shutdown" -Wait -NoNewWindow -ErrorAction SilentlyContinue
            }

            foreach ($d in $distros) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would unregister WSL distro: $d (wsl.exe --unregister $d)" -LogCallback $LogCallback
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Unregistering WSL distro: $d..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath $wslExe.Source -ArgumentList @("--unregister", $d) -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and $proc.ExitCode -eq 0) {
                        Write-DevCleanLog -Level "OK" -Message "Unregistered WSL distro: $d" -LogCallback $LogCallback
                    } else {
                        Write-DevCleanLog -Level "WARN" -Message "Could not unregister WSL distro '$d' (exit code: $($proc.ExitCode))." -LogCallback $LogCallback
                    }
                }
            }
        }
    }

    # Allow generic uninstaller to also clean up Store Appx packages & winget entries
    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $false
    }
}
