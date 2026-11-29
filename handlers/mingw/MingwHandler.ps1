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

function Get-PortableMingwRoots {
    $found = New-Object System.Collections.ArrayList
    $seen = @{}

    $addCandidate = {
        param([string]$Candidate)
        if ([string]::IsNullOrWhiteSpace($Candidate)) { return }
        $clean = $Candidate.Trim().TrimEnd('\')
        $lower = $clean.ToLowerInvariant()
        if ($seen.ContainsKey($lower)) { return }

        # Explicitly ignore IDE-bundled or MSYS2/Git MinGW copies
        if ($lower -like "*\program files\*" -or $lower -like "*\program files (x86)\*" -or $lower -like "*\msys64*" -or $lower -like "*\msys32*" -or $lower -like "*\git\*") {
            return
        }

        if (Test-Path -LiteralPath $clean -PathType Container -ErrorAction SilentlyContinue) {
            $gccPath = Join-Path $clean "bin\gcc.exe"
            if (Test-Path -LiteralPath $gccPath) {
                $seen[$lower] = $true
                [void]$found.Add($clean)
            }
        }
    }

    foreach ($known in @("C:\mingw64", "C:\mingw32", "C:\w64devkit", "C:\llvm-mingw", "C:\winlibs")) {
        & $addCandidate $known
    }

    # Discover standalone portable MinGW roots added manually to User or Machine PATH
    foreach ($scope in @("User", "Machine")) {
        $rawPath = try { [Environment]::GetEnvironmentVariable("Path", $scope) } catch { "" }
        if ([string]::IsNullOrWhiteSpace($rawPath)) { continue }
        foreach ($entry in ($rawPath.Split(';') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            $cleanEntry = $entry.Trim().TrimEnd('\')
            if ($cleanEntry -match '\\bin$') {
                $parentDir = Split-Path -Parent $cleanEntry
                if ($parentDir) {
                    $leaf = Split-Path -Leaf $parentDir
                    if ($leaf -match '^(mingw64|mingw32|w64devkit|llvm-mingw|winlibs)') {
                        & $addCandidate $parentDir
                    }
                }
            }
        }
    }

    return @($found)
}

if ($Action -eq "detect") {
    $roots = @(Get-PortableMingwRoots)
    $details = New-Object System.Collections.ArrayList
    $installed = ($roots.Count -gt 0)

    foreach ($root in $roots) {
        $gccExe = Join-Path $root "bin\gcc.exe"
        $verInfo = Join-Path $root "version_info.txt"
        $verLabel = ""

        if (Test-Path -LiteralPath $verInfo) {
            try {
                $firstLine = (Get-Content -LiteralPath $verInfo -TotalCount 1 -ErrorAction SilentlyContinue)
                if (-not [string]::IsNullOrWhiteSpace($firstLine)) { $verLabel = $firstLine.Trim() }
            } catch { }
        }
        if ([string]::IsNullOrWhiteSpace($verLabel) -and (Test-Path -LiteralPath $gccExe)) {
            $gccOut = Invoke-QuickProcess -FilePath $gccExe -Arguments "--version" -TimeoutMs 2500
            if (-not [string]::IsNullOrWhiteSpace($gccOut)) {
                $verLabel = ($gccOut -split "`r?`n" | Select-Object -First 1).Trim()
            }
        }

        $suffix = if (-not [string]::IsNullOrWhiteSpace($verLabel)) { " [$verLabel]" } else { "" }
        [void]$details.Add("Portable MinGW-w64 (no installer): $root$suffix")
    }

    return [PSCustomObject]@{
        AppInstalled   = $installed
        Details        = @($details)
        ExtraResiduals = @($roots)
    }
}

if ($Action -eq "remove") {
    $allScopes = @(Get-OptionalProperty -Object $ExtraContext -Name "AllSelectedScopes" -Default $Scopes)

    if ($Scopes -contains "app") {
        $roots = @(Get-PortableMingwRoots)
        foreach ($root in $roots) {
            if ($allScopes -contains "residuals") {
                # Residuals scope will delete the folder cleanly without duplicating DryRun log lines
                if ($DryRun) {
                    Write-DevCleanLog -Level "DRY-RUN" -Message "Portable MinGW-w64 ($root) has no installer; folder removal queued in Residuals scope." -LogCallback $LogCallback
                }
            } else {
                $null = Remove-DevCleanPathItem -Path $root -DryRun:$DryRun -LogCallback $LogCallback
            }
        }
    }

    return [PSCustomObject]@{
        Success             = $true
        HandledAppUninstall = $true
    }
}
