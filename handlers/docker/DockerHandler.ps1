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

function Get-DockerWslDistros {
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
        if ($proc.ExitCode -ne 0) { return @() }

        return @($out -split "`r?`n" | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object { $_ -in @("docker-desktop", "docker-desktop-data") })
    } catch {
        return @()
    }
}

$installerPath = "C:\Program Files\Docker\Docker\Docker Desktop Installer.exe"

if ($Action -eq "detect") {
    $dockerDistros = @(Get-DockerWslDistros)
    $details = New-Object System.Collections.ArrayList

    if (Test-Path -LiteralPath $installerPath) {
        [void]$details.Add("Docker Desktop Installer present: $installerPath")
    }
    foreach ($d in $dockerDistros) {
        [void]$details.Add("Docker WSL Distro: $d")
    }

    return [PSCustomObject]@{
        AppInstalled  = ((Test-Path -LiteralPath $installerPath) -or ($dockerDistros.Count -gt 0))
        DockerDistros = $dockerDistros
        Details       = @($details)
    }
}

if ($Action -eq "remove") {
    $handledApp = $false

    if ($Scopes -contains "app") {
        # Stop Docker processes and service first
        foreach ($pName in @("Docker Desktop", "com.docker.backend", "com.docker.proxy", "com.docker.build", "dockerd")) {
            $procs = @(Get-Process -Name $pName -ErrorAction SilentlyContinue)
            foreach ($p in $procs) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would stop Docker process: $($p.ProcessName) (PID $($p.Id))" -LogCallback $LogCallback
                } else {
                    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                    Write-DevCleanLog -Level "REMOVE" -Message "Stopped Docker process: $($p.ProcessName)" -LogCallback $LogCallback
                }
            }
        }

        if (Test-Path -LiteralPath $installerPath) {
            if ($DryRun) {
                Write-DevCleanLog -Level "DRY-RUN" -Message "Would run: `"$installerPath`" uninstall --quiet" -LogCallback $LogCallback
            } else {
                Write-DevCleanLog -Level "REMOVE" -Message "Running Docker Desktop official uninstaller..." -LogCallback $LogCallback
                $proc = Start-Process -FilePath $installerPath -ArgumentList @("uninstall", "--quiet") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                if ($proc -and $proc.ExitCode -eq 0) {
                    Write-DevCleanLog -Level "OK" -Message "Docker Desktop uninstalled successfully." -LogCallback $LogCallback
                    $handledApp = $true
                }
            }
        }

        # Unregister docker-desktop WSL distros if present
        $dockerDistros = @(Get-DockerWslDistros)
        $wslExe = Get-Command wsl.exe -ErrorAction SilentlyContinue
        if ($wslExe -and $dockerDistros.Count -gt 0) {
            foreach ($d in $dockerDistros) {
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would unregister Docker WSL distro: $d" -LogCallback $LogCallback
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Unregistering Docker WSL distro: $d..." -LogCallback $LogCallback
                    $null = Start-Process -FilePath $wslExe.Source -ArgumentList @("--unregister", $d) -Wait -NoNewWindow -ErrorAction SilentlyContinue
                }
            }
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $handledApp
    }
}
