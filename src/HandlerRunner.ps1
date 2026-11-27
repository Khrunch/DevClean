#Requires -Version 5.1
Set-StrictMode -Version Latest

function Invoke-DevCleanHandler {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Target,
        [Parameter(Mandatory = $true)]
        [ValidateSet("detect", "remove")]
        [string]$Action,
        [string[]]$Scopes = @(),
        [switch]$DryRun,
        [Parameter(Mandatory = $true)]
        [string]$ProjectRoot,
        [scriptblock]$LogCallback,
        [hashtable]$ExtraContext = @{}
    )

    $handlerDef = Get-OptionalProperty -Object $Target -Name "handler"
    if ($null -eq $handlerDef) { return $null }

    $handlerType = (Get-OptionalProperty -Object $handlerDef -Name "type" -Default "powershell").ToLowerInvariant()
    $handlerRelPath = Get-OptionalProperty -Object $handlerDef -Name "path"
    if ([string]::IsNullOrWhiteSpace($handlerRelPath)) { return $null }

    $handlerFullPath = if ([System.IO.Path]::IsPathRooted($handlerRelPath)) {
        $handlerRelPath
    } else {
        Join-Path $ProjectRoot ($handlerRelPath -replace '/', '\')
    }

    if (-not (Test-Path -LiteralPath $handlerFullPath)) {
        Write-DevCleanLog -Level "WARN" -Message "Handler not found for '$($Target.id)': $handlerFullPath" -LogCallback $LogCallback
        return $null
    }

    if ($handlerType -eq "powershell") {
        try {
            return (& $handlerFullPath -Action $Action -Target $Target -Scopes $Scopes -DryRun:$DryRun -LogCallback $LogCallback -ExtraContext $ExtraContext)
        } catch {
            Write-DevCleanLog -Level "ERR" -Message "PowerShell handler '$($Target.id)' failed ($Action): $($_.Exception.Message)" -LogCallback $LogCallback
            return [PSCustomObject]@{
                Success = $false
                Errors  = @($_.Exception.Message)
            }
        }
    }

    # External polyglot handlers (cmd, python, dotnet/executable) communicate via JSON payload + stdout JSON
    $payloadObj = [PSCustomObject]@{
        action       = $Action
        dryRun       = [bool]$DryRun
        targetId     = $Target.id
        scopes       = @($Scopes)
        target       = $Target
        extraContext = $ExtraContext
    }

    $tempPayload = Join-Path ([System.IO.Path]::GetTempPath()) ("devclean-payload-{0}.json" -f ([Guid]::NewGuid().ToString("N")))
    try {
        $payloadObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tempPayload -Encoding UTF8

        $exePath = $null
        $argList = @()

        switch ($handlerType) {
            "cmd" {
                $exePath = "cmd.exe"
                $dryStr = ([string]([bool]$DryRun)).ToLowerInvariant()
                $innerCmd = "`"$handlerFullPath`" --action $Action --dry-run $dryStr --payload `"$tempPayload`""
                $argList = @("/d", "/c", "`"$innerCmd`"")
            }
            "python" {
                $pyCmd = Get-Command python -ErrorAction SilentlyContinue
                if (-not $pyCmd) { $pyCmd = Get-Command py -ErrorAction SilentlyContinue }
                if (-not $pyCmd) {
                    throw "Python runtime not found in PATH for handler: $handlerFullPath"
                }
                $exePath = $pyCmd.Source
                $argList = @("`"$handlerFullPath`"", "--action", $Action, "--dry-run", ([string]([bool]$DryRun)).ToLowerInvariant(), "--payload", "`"$tempPayload`"")
            }
            { $_ -in @("executable", "dotnet", "csharp", "cpp") } {
                $exePath = $handlerFullPath
                $argList = @("--action", $Action, "--dry-run", ([string]([bool]$DryRun)).ToLowerInvariant(), "--payload", "`"$tempPayload`"")
            }
            default {
                throw "Unsupported handler type '$handlerType' for target '$($Target.id)'."
            }
        }

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exePath
        $psi.Arguments = ($argList -join " ")
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()

        if (-not [string]::IsNullOrWhiteSpace($stderr)) {
            Write-DevCleanLog -Level "WARN" -Message "Handler [$handlerType] stderr: $($stderr.Trim())" -LogCallback $LogCallback
        }

        $trimmed = if ($stdout) { $stdout.Trim() } else { "" }
        if ($trimmed.StartsWith("{") -or $trimmed.StartsWith("[")) {
            try {
                return ($trimmed | ConvertFrom-Json)
            } catch {
                Write-DevCleanLog -Level "WARN" -Message "Handler [$handlerType] returned non-JSON output." -LogCallback $LogCallback
            }
        }

        return [PSCustomObject]@{
            Success  = ($proc.ExitCode -eq 0)
            ExitCode = $proc.ExitCode
            Output   = $trimmed
            Errors   = if ($proc.ExitCode -ne 0) { @("Exit code $($proc.ExitCode): $stderr") } else { @() }
        }
    } catch {
        Write-DevCleanLog -Level "ERR" -Message "External handler '$($Target.id)' ($handlerType) failed: $($_.Exception.Message)" -LogCallback $LogCallback
        return [PSCustomObject]@{
            Success = $false
            Errors  = @($_.Exception.Message)
        }
    } finally {
        if (Test-Path -LiteralPath $tempPayload) {
            Remove-Item -LiteralPath $tempPayload -Force -ErrorAction SilentlyContinue
        }
    }
}
