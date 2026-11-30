#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $ProjectRoot "src\Core.ps1")
. (Join-Path $ProjectRoot "src\HandlerRunner.ps1")
. (Join-Path $ProjectRoot "src\Detection.ps1")
. (Join-Path $ProjectRoot "src\Backup.ps1")
. (Join-Path $ProjectRoot "src\RemovalEngine.ps1")

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        $script:Passed++
        Write-Host "  [PASS] $Message" -ForegroundColor Green
    } else {
        $script:Failed++
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
    }
}

Write-Host "=== DevClean Automated Test Suite ===" -ForegroundColor Cyan

# ------------------------------------------------------------------
# 1. Catalog & Handler Schema Tests
# ------------------------------------------------------------------
Write-Host "`n[1] Catalog Schema & Handler Files" -ForegroundColor White
$targets = @(Get-DevCleanTargets -ConfigPath (Join-Path $ProjectRoot "config\targets.json"))
Assert-True ($targets.Count -ge 16) "Catalog contains at least 16 targets (found $($targets.Count))"

$expectedIds = @(
    "wsl", "docker", "nodejs", "git", "vscode", "notepadpp", "github-desktop",
    "python", "java", "dotnet", "rust", "golang", "cursor", "windsurf", "msys2", "mingw",
    "flutter"
)
foreach ($id in $expectedIds) {
    $t = $targets | Where-Object { $_.id -eq $id } | Select-Object -First 1
    Assert-True ($null -ne $t) "Target '$id' exists in targets.json"
    if ($t -and $t.handler) {
        $hPath = Join-Path $ProjectRoot ($t.handler.path -replace '/', '\')
        Assert-True (Test-Path -LiteralPath $hPath) "Handler file exists for '$id': $($t.handler.path)"
    }
}

# ------------------------------------------------------------------
# 2. Protected Path Guardrail Tests
# ------------------------------------------------------------------
Write-Host "`n[2] Protected Path Safety Guardrails" -ForegroundColor White
$unsafePaths = @(
    "",
    "C:\",
    "C:\Windows",
    "C:\Windows\System32",
    "C:\Program Files",
    "C:\ProgramData",
    "C:\Users",
    $env:USERPROFILE,
    $env:APPDATA,
    $env:LOCALAPPDATA,
    (Join-Path $env:USERPROFILE "Desktop"),
    (Join-Path $env:USERPROFILE "Documents"),
    "C:\RandomFolder",
    "C:\Projects",
    "E:\Games",
    "C:\src",
    "C:\src\other-project",
    "D:\Work\flutter",
    "C:\flutter-projects",
    "%UNEXPANDED_VAR%\something"
)
foreach ($up in $unsafePaths) {
    Assert-True (-not (Test-IsSafeDeletePath -Path $up)) "Blocks unsafe path: '$up'"
}

$safePaths = @(
    "C:\Program Files\Docker",
    "C:\ProgramData\DockerDesktop",
    "C:\mingw64",
    "C:\msys64",
    "C:\w64devkit",
    "C:\flutter",
    "C:\src\flutter",
    "C:\tools\flutter",
    (Join-Path $env:USERPROFILE ".docker"),
    (Join-Path $env:LOCALAPPDATA "Docker"),
    (Join-Path $env:LOCALAPPDATA "wsl")
)
foreach ($sp in $safePaths) {
    Assert-True (Test-IsSafeDeletePath -Path $sp) "Allows valid target path: '$sp'"
}

# ------------------------------------------------------------------
# 3. FastDiskScanner & Byte Formatting
# ------------------------------------------------------------------
Write-Host "`n[3] Inline C# Disk Scanner & Formatting" -ForegroundColor White
$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("DevCleanTest_" + [Guid]::NewGuid().ToString("N"))

try {
    New-Item -ItemType Directory -Path $sandbox -Force | Out-Null

    $resDir = Join-Path $sandbox "mock-residuals"
    New-Item -ItemType Directory -Path $resDir -Force | Out-Null
    $dummyBytes = New-Object byte[] 10240
    [System.IO.File]::WriteAllBytes((Join-Path $resDir "cache.bin"), $dummyBytes)

    $measured = Get-PathSizeBytes -Path $resDir
    Assert-True ($measured -eq 10240) "FastDiskScanner measured exact 10,240 bytes (got $measured)"
    Assert-True ((Format-ByteSize -Bytes 10240) -eq "10.0 KB") "Format-ByteSize formats 10240 as '10.0 KB'"

    # ------------------------------------------------------------------
    # 4. Sandboxed E2E: Detection -> DryRun -> Backup -> Removal -> Restore
    # ------------------------------------------------------------------
    Write-Host "`n[4] End-to-End Sandbox (Detect, DryRun, Backup, Remove, Restore)" -ForegroundColor White

    $cfgFile = Join-Path $sandbox ".mockrc"
    Set-Content -LiteralPath $cfgFile -Value "registry=https://example.invalid" -Encoding UTF8

    $mockWtPath = Join-Path $sandbox "settings.json"
    @{
        defaultProfile = "{aaa}"
        profiles = @{
            list = @(
                @{ guid = "{aaa}"; name = "Windows PowerShell"; hidden = $false },
                @{ guid = "{bbb}"; name = "Ubuntu"; source = "Microsoft.WSL"; hidden = $false }
            )
        }
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $mockWtPath -Encoding UTF8

    $mockVsRoot = Join-Path $sandbox "vscode-ext"
    New-Item -ItemType Directory -Path (Join-Path $mockVsRoot "mock.testext-1.0.0") -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $mockVsRoot "mock.testext-1.0.0\package.json") -Value "{}" -Encoding UTF8

    $mockTarget = [PSCustomObject]@{
        id                  = "mocktool"
        name                = "Mock Dev Suite"
        category            = "Test"
        description         = "Sandbox verification target"
        requiresAdminForApp = $false
        app                 = [PSCustomObject]@{
            wingetIds             = @()
            uninstallDisplayNames = @()
            appxPatterns          = @()
            processes             = @()
            services              = @()
        }
        residuals           = @($resDir)
        configs             = @($cfgFile)
        integrations        = [PSCustomObject]@{
            pathPatterns           = @()
            envVars                = @()
            windowsTerminalSources = @("Microsoft.WSL")
            windowsTerminalNames   = @()
            vsCodeExtensions       = @("mock.testext")
        }
    }

    $silentLog = { param($lvl, $line, $msg) }
    $ctx = @{
        WindowsTerminalSettingsPath = $mockWtPath
        VsCodeExtensionsRoot        = $mockVsRoot
    }

    $scanRes = @(Invoke-DevCleanScan -Targets @($mockTarget) -ProjectRoot $ProjectRoot -LogCallback $silentLog -ExtraContext $ctx)
    Assert-True ($scanRes.Count -eq 1) "Sandbox scan returned 1 result"
    Assert-True ($scanRes[0].Status -eq "ResidualsOnly") "Detected status is ResidualsOnly"
    Assert-True ($scanRes[0].Residuals.Count -eq 1 -and $scanRes[0].ResidualBytes -eq 10240) "Detected residual folder & exact size"
    Assert-True ($scanRes[0].Configs.Count -eq 1) "Detected config file .mockrc"
    Assert-True ($scanRes[0].TerminalProfiles.Count -eq 1) "Detected mock Windows Terminal WSL profile"
    Assert-True ($scanRes[0].VsCodeExtensions.Count -eq 1) "Detected mock VS Code extension"

    $selection = @([PSCustomObject]@{
        TargetId = "mocktool"
        Scopes   = @("residuals", "configs", "integrations")
    })
    $backupRoot = Join-Path $sandbox "backups"

    # DryRun must not alter anything
    $drySummary = Invoke-DevCleanRemoval -Selections $selection -ScanResults $scanRes -Options @{
        DryRun             = $true
        CreateRestorePoint = $false
        BackupConfigs      = $true
        BackupRoot         = $backupRoot
    } -ProjectRoot $ProjectRoot -LogCallback $silentLog -ExtraContext $ctx

    Assert-True ($drySummary.DryRun -eq $true) "DryRun flag preserved in summary"
    Assert-True (Test-Path -LiteralPath $resDir) "DryRun did NOT delete residual folder"
    Assert-True (Test-Path -LiteralPath $cfgFile) "DryRun did NOT delete config file"
    Assert-True (-not (Test-Path -LiteralPath $backupRoot)) "DryRun did NOT create backup directory"

    # Live Removal against sandbox
    $liveSummary = Invoke-DevCleanRemoval -Selections $selection -ScanResults $scanRes -Options @{
        DryRun             = $false
        CreateRestorePoint = $false
        BackupConfigs      = $true
        BackupRoot         = $backupRoot
    } -ProjectRoot $ProjectRoot -LogCallback $silentLog -ExtraContext $ctx

    Assert-True (-not (Test-Path -LiteralPath $resDir)) "Live cleanup deleted residual folder"
    Assert-True (-not (Test-Path -LiteralPath $cfgFile)) "Live cleanup deleted .mockrc config"
    Assert-True ($liveSummary.TotalBytesFreed -ge 10240) "Live cleanup reported >= 10,240 bytes freed"

    $updatedWt = Get-Content -LiteralPath $mockWtPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($updatedWt.profiles.list).Count -eq 1 -and $updatedWt.profiles.list[0].name -eq "Windows PowerShell") "Removed Ubuntu profile while keeping Windows PowerShell intact"

    $restoreScript = Join-Path $liveSummary.BackupFolder "Restore-Backup.ps1"
    Assert-True (Test-Path -LiteralPath $restoreScript) "Generated Restore-Backup.ps1 rollback helper"

    # Execute generated rollback script and verify restoration
    & $restoreScript | Out-Null
    Assert-True (Test-Path -LiteralPath $cfgFile) "Restore-Backup.ps1 restored .mockrc"
    $restoredWt = Get-Content -LiteralPath $mockWtPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (@($restoredWt.profiles.list).Count -eq 2) "Restore-Backup.ps1 restored Windows Terminal settings.json"

    # ------------------------------------------------------------------
    # 5. Polyglot HandlerRunner Tests (CMD & PowerShell)
    # ------------------------------------------------------------------
    Write-Host "`n[5] Polyglot HandlerRunner (CMD + PowerShell)" -ForegroundColor White
    $cmdHandlerPath = Join-Path $sandbox "test_handler.cmd"
    Set-Content -LiteralPath $cmdHandlerPath -Value '@echo {"Success":true,"AppInstalled":false,"Details":["CMD handler responded cleanly"]}' -Encoding ASCII

    $cmdTarget = [PSCustomObject]@{
        id      = "cmdtest"
        handler = [PSCustomObject]@{ type = "cmd"; path = $cmdHandlerPath }
    }
    $cmdOut = Invoke-DevCleanHandler -Target $cmdTarget -Action "detect" -ProjectRoot $ProjectRoot -LogCallback $silentLog
    Assert-True ($null -ne $cmdOut -and $cmdOut.Success -eq $true) "CMD polyglot handler executed and returned valid JSON"

    # Dynamic ExtraResiduals handler discovery test
    $dynDir = Join-Path $sandbox "dynamic-portable-root"
    New-Item -ItemType Directory -Path $dynDir -Force | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $dynDir "tool.bin"), (New-Object byte[] 4096))
    $dynHandlerPath = Join-Path $sandbox "dyn_handler.ps1"
    Set-Content -LiteralPath $dynHandlerPath -Value "param(`$Action, `$Target, `$Scopes, [switch]`$DryRun, `$LogCallback, `$ExtraContext)`n[PSCustomObject]@{ AppInstalled = `$true; Details = @('Dynamic root'); ExtraResiduals = @('$dynDir') }" -Encoding UTF8
    $dynTarget = [PSCustomObject]@{
        id                  = "dyntest"
        name                = "Dynamic Portable Test"
        category            = "Test"
        description         = "Tests ExtraResiduals discovery"
        requiresAdminForApp = $false
        handler             = [PSCustomObject]@{ type = "powershell"; path = $dynHandlerPath }
        app                 = [PSCustomObject]@{ wingetIds = @(); uninstallDisplayNames = @(); appxPatterns = @(); processes = @(); services = @() }
        residuals           = @()
        configs             = @()
        integrations        = [PSCustomObject]@{ pathPatterns = @(); envVars = @(); windowsTerminalSources = @(); windowsTerminalNames = @(); vsCodeExtensions = @() }
    }
    $dynScan = @(Invoke-DevCleanScan -Targets @($dynTarget) -ProjectRoot $ProjectRoot -LogCallback $silentLog -ExtraContext $ctx)
    Assert-True ((Get-SafeCount -Collection $dynScan) -eq 1 -and $dynScan[0].ResidualBytes -eq 4096) "Handler ExtraResiduals discovered dynamically and sized accurately (4,096 B)"

    # ------------------------------------------------------------------
    # 6. StrictMode SafeCount, Present-Only Filter & GUI Startup Smoke Test
    # ------------------------------------------------------------------
    Write-Host "`n[6] StrictMode SafeCount & Present-Only Detection" -ForegroundColor White
    Assert-True ((Get-SafeCount -Collection $null) -eq 0) "Get-SafeCount handles `$null safely under StrictMode"
    Assert-True ((Get-SafeCount -Collection @()) -eq 0) "Get-SafeCount handles empty array safely"
    Assert-True ((Get-SafeCount -Collection ([PSCustomObject]@{ a = 1 })) -eq 1) "Get-SafeCount handles single scalar PSCustomObject safely"
    Assert-True ((Get-SafeCount -Collection @("a", "b", "c")) -eq 3) "Get-SafeCount handles multi-element arrays"

    $cleanTarget = [PSCustomObject]@{
        id                  = "absenttool"
        name                = "Absent Tool"
        category            = "Test"
        description         = "Should not be returned when clean"
        requiresAdminForApp = $false
        app                 = [PSCustomObject]@{ wingetIds = @(); uninstallDisplayNames = @(); appxPatterns = @(); processes = @(); services = @() }
        residuals           = @(Join-Path $sandbox "does-not-exist")
        configs             = @()
        integrations        = [PSCustomObject]@{ pathPatterns = @(); envVars = @(); windowsTerminalSources = @(); windowsTerminalNames = @(); vsCodeExtensions = @() }
    }
    $presentOnlyScan = @(Invoke-DevCleanScan -Targets @($cleanTarget) -ProjectRoot $ProjectRoot -LogCallback $silentLog -ExtraContext $ctx)
    Assert-True ((Get-SafeCount -Collection $presentOnlyScan) -eq 0) "Invoke-DevCleanScan omits Clean targets by default"
    $withCleanScan = @(Invoke-DevCleanScan -Targets @($cleanTarget) -ProjectRoot $ProjectRoot -IncludeClean -LogCallback $silentLog -ExtraContext $ctx)
    Assert-True ((Get-SafeCount -Collection $withCleanScan) -eq 1 -and $withCleanScan[0].Status -eq "Clean") "Invoke-DevCleanScan returns Clean targets only when -IncludeClean is passed"

    # Zero-byte ghost component test (e.g. empty directory or stub registry entry using 0 bytes)
    $emptyGhostDir = Join-Path $sandbox "empty-ghost-dir"
    New-Item -ItemType Directory -Path $emptyGhostDir -Force | Out-Null
    $zeroByteTarget = [PSCustomObject]@{
        id                  = "zerobyte"
        name                = "Zero Byte Ghost"
        category            = "Test"
        description         = "Occupies 0 B on disk and should be excluded"
        requiresAdminForApp = $false
        app                 = [PSCustomObject]@{ wingetIds = @(); uninstallDisplayNames = @(); appxPatterns = @(); processes = @(); services = @() }
        residuals           = @($emptyGhostDir)
        configs             = @()
        integrations        = [PSCustomObject]@{ pathPatterns = @(); envVars = @(); windowsTerminalSources = @(); windowsTerminalNames = @(); vsCodeExtensions = @() }
    }
    $zeroByteScan = @(Invoke-DevCleanScan -Targets @($zeroByteTarget) -ProjectRoot $ProjectRoot -LogCallback $silentLog -ExtraContext $ctx)
    Assert-True ((Get-SafeCount -Collection $zeroByteScan) -eq 0) "Invoke-DevCleanScan excludes 0-byte ghost components by default"
    $zeroByteIncluded = @(Invoke-DevCleanScan -Targets @($zeroByteTarget) -ProjectRoot $ProjectRoot -IncludeClean -LogCallback $silentLog -ExtraContext $ctx)
    Assert-True ((Get-SafeCount -Collection $zeroByteIncluded) -eq 1 -and $zeroByteIncluded[0].TotalBytes -eq 0) "Invoke-DevCleanScan returns 0-byte component when -IncludeClean is passed"

    # ------------------------------------------------------------------
    # 7. WPF XAML Load, Build-InspectText & Real ShowDialog Startup Smoke Test
    # ------------------------------------------------------------------
    Write-Host "`n[7] WPF XAML Parsing, Build-InspectText & Live Startup Smoke Test" -ForegroundColor White
    . (Join-Path $ProjectRoot "src\GuiController.ps1")

    $scalarScan = [PSCustomObject]@{
        Apps             = $null
        AppxPackages     = $null
        ExtraDetails     = "Single scalar detail"
        Residuals        = [PSCustomObject]@{ Path = "C:\Fake\Path"; FormattedSize = "1.0 KB" }
        Configs          = @()
        PathEntries      = $null
        EnvVars          = $null
        TerminalProfiles = $null
        VsCodeExtensions = $null
    }
    $inspectOut = Build-InspectText -Scan $scalarScan
    Assert-True ($inspectOut -match "Single scalar detail" -and $inspectOut -match "C:\\Fake\\Path") "Build-InspectText handles `$null and scalar properties under StrictMode"

    $xamlPath = Join-Path $ProjectRoot "ui\MainWindow.xaml"
    $xamlRaw = Get-Content -LiteralPath $xamlPath -Raw -Encoding UTF8
    $xmlReader = New-Object System.Xml.XmlNodeReader ([xml]$xamlRaw)
    $win = [Windows.Markup.XamlReader]::Load($xmlReader)
    Assert-True ($null -ne $win) "MainWindow.xaml loaded cleanly via XamlReader"

    $requiredControls = @(
        "PrivilegeBadge", "PrivilegeBadgeText", "ElevateButton", "RescanButton",
        "SearchBox", "SearchPlaceholder", "DetectedCountLabel", "SelectAllDetectedBtn",
        "ClearSelectionBtn", "TargetsPanel", "SummarySelectedCount", "SummaryScopesCount",
        "SummaryReclaimSize", "RestorePointCheck", "RestorePointHint", "ConfigBackupCheck",
        "PreviewDryRunBtn", "CleanSelectedBtn", "StatusText", "ActionProgress",
        "OpenBackupsBtn", "ClearLogBtn", "LogConsole"
    )
    $missing = @($requiredControls | Where-Object { $null -eq $win.FindName($_) })
    Assert-True ((Get-SafeCount -Collection $missing) -eq 0) "All $($requiredControls.Count) named XAML controls found (missing: $($missing -join ', '))"

    # Real GUI ShowDialog() startup smoke test (boots WPF window, runs async scan + renderCards + updateSummary, verifies button visibility bounds, auto-closes)
    $smoke = Start-DevCleanGui -ProjectRoot $ProjectRoot -ConfigPath (Join-Path $ProjectRoot "config\targets.json") -AutoCloseAfterScan
    Assert-True ($null -ne $smoke) "Start-DevCleanGui ShowDialog() completed startup scan and closed cleanly"
    Assert-True ((Get-SafeCount -Collection $smoke.UiErrors) -eq 0) "Zero UI errors during ShowDialog() startup (errors: $($smoke.UiErrors -join '; '))"
    Assert-True ($smoke.CardCount -eq $smoke.ScanCount) "Rendered card count ($($smoke.CardCount)) matches present detected suites ($($smoke.ScanCount))"
    Assert-True ($null -ne $smoke.LayoutMetrics) "Captured live WPF layout metrics for action buttons"
    if ($smoke.LayoutMetrics) {
        $m = $smoke.LayoutMetrics
        Assert-True ($m.DeleteBtnHeight -ge 36 -and $m.DeleteBtnWidth -ge 200) "Delete button rendered at full size ($($m.DeleteBtnWidth)x$($m.DeleteBtnHeight))"
        Assert-True ($m.PreviewBtnHeight -ge 32) "Preview Dry Run button rendered at full height ($($m.PreviewBtnHeight))"
        Assert-True ($m.DeleteBtnBottom -le $m.WindowHeight) "Delete button bottom ($([math]::Round($m.DeleteBtnBottom,1))) is strictly inside window height ($([math]::Round($m.WindowHeight,1)))"
    }
    if ($smoke.CardCount -gt 0) {
        Assert-True ($smoke.DeleteBtnEnabledOnSelect -eq $true) "Delete button enables automatically when a detected suite is selected"
        Assert-True ($smoke.DeleteBtnLabelOnSelect -eq "Delete Selected (1)") "Delete button updates label dynamically (got '$($smoke.DeleteBtnLabelOnSelect)')"
    }

} finally {
    if (Test-Path -LiteralPath $sandbox) {
        Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "=== Results: $($script:Passed) passed, $($script:Failed) failed ===" -ForegroundColor $(if ($script:Failed -eq 0) { "Green" } else { "Red" })
if ($script:Failed -gt 0) { exit 1 }
exit 0
