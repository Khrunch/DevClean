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
    $installed = $false

    $nodeCmd = Get-Command node.exe -ErrorAction SilentlyContinue
    if ($nodeCmd) {
        $installed = $true
        $ver = ""
        try { $ver = (& $nodeCmd.Source -v 2>$null) } catch { }
        [void]$details.Add("Node.js executable: $($nodeCmd.Source) ($ver)")
    }

    foreach ($mgr in @("nvm", "fnm", "volta", "pnpm", "yarn")) {
        $cmd = Get-Command $mgr -ErrorAction SilentlyContinue
        if ($cmd) {
            [void]$details.Add("Detected manager/tool: $mgr ($($cmd.Source))")
        }
    }

    return [PSCustomObject]@{
        AppInstalled = $installed
        Details      = @($details)
    }
}

if ($Action -eq "remove") {
    $handledApp = $false
    $scan = Get-OptionalProperty -Object $ExtraContext -Name "ScanResult"

    if ($Scopes -contains "app" -and $scan) {
        # Check for MSI uninstall strings if present
        foreach ($app in @($scan.Apps)) {
            $uStr = if ($app.QuietUninstallString) { $app.QuietUninstallString } else { $app.UninstallString }
            if ($uStr -match "msiexec\.exe.*(\{[0-9A-Fa-f\-]+\})") {
                $guid = $Matches[1]
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Would uninstall '$($app.DisplayName)' via: msiexec.exe /x $guid /qn /norestart" -LogCallback $LogCallback
                    $handledApp = $true
                } else {
                    Write-DevCleanLog -Level "REMOVE" -Message "Uninstalling '$($app.DisplayName)' via MSI..." -LogCallback $LogCallback
                    $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList @("/x", $guid, "/qn", "/norestart") -Wait -PassThru -NoNewWindow -ErrorAction SilentlyContinue
                    if ($proc -and ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)) {
                        Write-DevCleanLog -Level "OK" -Message "Uninstalled '$($app.DisplayName)'." -LogCallback $LogCallback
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
