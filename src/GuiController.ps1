#Requires -Version 5.1
Set-StrictMode -Version Latest

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

function New-BrushFromHex {
    param([string]$Hex)
    return (New-Object System.Windows.Media.BrushConverter).ConvertFromString($Hex)
}

function Build-InspectText {
    param([object]$Scan)

    $sb = New-Object System.Text.StringBuilder

    $appsCount = Get-SafeCount -Collection $Scan.Apps
    $appxCount = Get-SafeCount -Collection $Scan.AppxPackages
    $extraCount = Get-SafeCount -Collection $Scan.ExtraDetails
    if ($appsCount -gt 0 -or $appxCount -gt 0 -or $extraCount -gt 0) {
        [void]$sb.AppendLine("[Applications & Runtimes]")
        foreach ($a in @($Scan.Apps)) {
            if ($null -ne $a) { [void]$sb.AppendLine("  * $($a.DisplayName) $($a.DisplayVersion)") }
        }
        foreach ($pkg in @($Scan.AppxPackages)) {
            if ($null -ne $pkg) { [void]$sb.AppendLine("  * Store App: $($pkg.Name)") }
        }
        foreach ($d in @($Scan.ExtraDetails)) {
            if ($null -ne $d) { [void]$sb.AppendLine("  * $d") }
        }
        [void]$sb.AppendLine("")
    }

    if ((Get-SafeCount -Collection $Scan.Residuals) -gt 0) {
        [void]$sb.AppendLine("[AppData, Caches & Residual Files]")
        foreach ($r in @($Scan.Residuals)) {
            if ($null -ne $r) { [void]$sb.AppendLine("  * $($r.Path)  ($($r.FormattedSize))") }
        }
        [void]$sb.AppendLine("")
    }

    if ((Get-SafeCount -Collection $Scan.Configs) -gt 0) {
        [void]$sb.AppendLine("[User Configs & Dotfiles]")
        foreach ($c in @($Scan.Configs)) {
            if ($null -ne $c) { [void]$sb.AppendLine("  * $($c.Path)  ($($c.FormattedSize))") }
        }
        [void]$sb.AppendLine("")
    }

    $intTotal = (Get-SafeCount -Collection $Scan.PathEntries) +
                (Get-SafeCount -Collection $Scan.EnvVars) +
                (Get-SafeCount -Collection $Scan.TerminalProfiles) +
                (Get-SafeCount -Collection $Scan.VsCodeExtensions)
    if ($intTotal -gt 0) {
        [void]$sb.AppendLine("[PATH, Env Vars & Integrations]")
        foreach ($pe in @($Scan.PathEntries)) {
            if ($null -ne $pe) { [void]$sb.AppendLine("  * PATH [$($pe.Scope)]: $($pe.Value)") }
        }
        foreach ($ev in @($Scan.EnvVars)) {
            if ($null -ne $ev) { [void]$sb.AppendLine("  * ENV [$($ev.Scope)]: $($ev.Name)=$($ev.Value)") }
        }
        foreach ($tp in @($Scan.TerminalProfiles)) {
            if ($null -ne $tp) { [void]$sb.AppendLine("  * Windows Terminal Profile: $($tp.Name)") }
        }
        foreach ($vx in @($Scan.VsCodeExtensions)) {
            if ($null -ne $vx) { [void]$sb.AppendLine("  * VS Code Extension: $($vx.ExtensionId)") }
        }
    }

    $text = $sb.ToString().Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return "No installed components, residuals, configs, or integrations detected on this system."
    }
    return $text
}

function Start-DevCleanGui {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectRoot,
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath,
        [switch]$AutoCloseAfterScan
    )

    $xamlPath = Join-Path $ProjectRoot "ui\MainWindow.xaml"
    if (-not (Test-Path -LiteralPath $xamlPath)) {
        throw "UI layout file not found: $xamlPath"
    }

    $xamlRaw = Get-Content -LiteralPath $xamlPath -Raw -Encoding UTF8
    $xmlReader = New-Object System.Xml.XmlNodeReader ([xml]$xamlRaw)
    $window = [Windows.Markup.XamlReader]::Load($xmlReader)

    # Named controls
    $versionBadgeText     = $window.FindName("VersionBadgeText")
    $privilegeBadge       = $window.FindName("PrivilegeBadge")
    $privilegeBadgeText   = $window.FindName("PrivilegeBadgeText")
    $elevateButton        = $window.FindName("ElevateButton")
    $rescanButton         = $window.FindName("RescanButton")
    $searchBox            = $window.FindName("SearchBox")
    $searchPlaceholder    = $window.FindName("SearchPlaceholder")
    $detectedCountLabel   = $window.FindName("DetectedCountLabel")
    $selectAllDetectedBtn = $window.FindName("SelectAllDetectedBtn")
    $clearSelectionBtn    = $window.FindName("ClearSelectionBtn")
    $targetsPanel         = $window.FindName("TargetsPanel")
    $summarySelectedCount = $window.FindName("SummarySelectedCount")
    $summaryScopesCount   = $window.FindName("SummaryScopesCount")
    $summaryReclaimSize   = $window.FindName("SummaryReclaimSize")
    $restorePointCheck    = $window.FindName("RestorePointCheck")
    $restorePointHint     = $window.FindName("RestorePointHint")
    $configBackupCheck    = $window.FindName("ConfigBackupCheck")
    $previewDryRunBtn     = $window.FindName("PreviewDryRunBtn")
    $cleanSelectedBtn     = $window.FindName("CleanSelectedBtn")
    $statusText           = $window.FindName("StatusText")
    $actionProgress       = $window.FindName("ActionProgress")
    $openBackupsBtn       = $window.FindName("OpenBackupsBtn")
    $clearLogBtn          = $window.FindName("ClearLogBtn")
    $logConsole           = $window.FindName("LogConsole")

    # Shared UI state
    $state = [hashtable]::Synchronized(@{
        ProjectRoot = $ProjectRoot
        ConfigPath  = $ConfigPath
        ScanResults = @()
        CardRefs    = @()
        UiErrors    = (New-Object System.Collections.ArrayList)
        IsBusy      = $false
        LogQueue    = (New-Object "System.Collections.Concurrent.ConcurrentQueue[string]")
        EventQueue  = (New-Object "System.Collections.Concurrent.ConcurrentQueue[hashtable]")
        ActivePS    = $null
        ActiveAsync = $null
    })

    # Version badge sync
    if ($null -ne $versionBadgeText) {
        $versionBadgeText.Text = "v" + (Get-DevCleanVersion)
    }

    # Privilege indicator setup
    $isAdmin = Test-IsAdministrator
    if ($isAdmin) {
        $privilegeBadge.Background = New-BrushFromHex "#14291E"
        $privilegeBadgeText.Foreground = New-BrushFromHex "#86EFAC"
        $privilegeBadgeText.Text = "Administrator"
        $elevateButton.Visibility = [System.Windows.Visibility]::Collapsed
        $restorePointHint.Text = "Protects system files & registry (Admin active)."
    } else {
        $privilegeBadge.Background = New-BrushFromHex "#451A03"
        $privilegeBadgeText.Foreground = New-BrushFromHex "#FCD34D"
        $privilegeBadgeText.Text = "Standard User"
        $elevateButton.Visibility = [System.Windows.Visibility]::Visible
        $restorePointHint.Text = "Requires Admin. Click 'Restart as Admin' above to enable."
    }

    $appendLog = {
        param([string]$Line)
        $logConsole.AppendText($Line + [Environment]::NewLine)
        $logConsole.ScrollToEnd()
    }

    $setBusyState = {
        param([bool]$Busy, [string]$StatusMsg)
        $state.IsBusy = $Busy
        $rescanButton.IsEnabled = (-not $Busy)
        $selectAllDetectedBtn.IsEnabled = (-not $Busy)
        $clearSelectionBtn.IsEnabled = (-not $Busy)
        if ($StatusMsg) { $statusText.Text = $StatusMsg }
        if ($Busy) {
            $previewDryRunBtn.IsEnabled = $false
            $cleanSelectedBtn.IsEnabled = $false
        }
    }

    $getSelections = {
        $sels = New-Object System.Collections.ArrayList
        foreach ($card in @($state.CardRefs)) {
            $scopes = New-Object System.Collections.ArrayList
            if ($card.AppCheck.IsChecked)          { [void]$scopes.Add("app") }
            if ($card.ResidualsCheck.IsChecked)    { [void]$scopes.Add("residuals") }
            if ($card.ConfigsCheck.IsChecked)      { [void]$scopes.Add("configs") }
            if ($card.IntegrationsCheck.IsChecked) { [void]$scopes.Add("integrations") }

            if ($scopes.Count -gt 0) {
                [void]$sels.Add([PSCustomObject]@{
                    TargetId = $card.Scan.TargetId
                    Name     = $card.Scan.Name
                    Scopes   = @($scopes)
                    Scan     = $card.Scan
                })
            }
        }
        return @($sels)
    }

    $updateSummary = {
        $sels = @(& $getSelections)
        $selCount = Get-SafeCount -Collection $sels
        $scopeTotal = 0
        [long]$bytesTotal = 0

        foreach ($s in $sels) {
            if ($null -eq $s) { continue }
            $scopesArr = @($s.Scopes)
            $scopeTotal += Get-SafeCount -Collection $scopesArr
            if ($scopesArr -contains "residuals") { $bytesTotal += $s.Scan.ResidualBytes }
            if ($scopesArr -contains "configs")   { $bytesTotal += $s.Scan.ConfigBytes }
        }

        $summarySelectedCount.Text = [string]$selCount
        $summaryScopesCount.Text = [string]$scopeTotal
        $summaryReclaimSize.Text = Format-ByteSize -Bytes $bytesTotal

        $canRun = (-not $state.IsBusy) -and ($selCount -gt 0)
        $previewDryRunBtn.IsEnabled = $canRun
        $cleanSelectedBtn.IsEnabled = $canRun
        $cleanSelectedBtn.Content = if ($selCount -gt 0) {
            "Delete Selected ($selCount)"
        } else {
            "Delete Selected Items"
        }
    }

    $applyFilter = {
        $q = if ($searchBox.Text) { $searchBox.Text.Trim().ToLowerInvariant() } else { "" }
        $searchPlaceholder.Visibility = if ([string]::IsNullOrEmpty($searchBox.Text)) {
            [System.Windows.Visibility]::Visible
        } else {
            [System.Windows.Visibility]::Collapsed
        }

        $visibleCount = 0
        $totalPresent = Get-SafeCount -Collection $state.CardRefs
        foreach ($card in @($state.CardRefs)) {
            if ($null -eq $card) { continue }
            $scan = $card.Scan
            $matchesText = [string]::IsNullOrEmpty($q) -or
                ($scan.Name.ToLowerInvariant().Contains($q)) -or
                ($scan.TargetId.ToLowerInvariant().Contains($q)) -or
                ($scan.Category.ToLowerInvariant().Contains($q)) -or
                ($scan.Description.ToLowerInvariant().Contains($q))

            if ($matchesText) {
                $card.RootBorder.Visibility = [System.Windows.Visibility]::Visible
                $visibleCount++
            } else {
                $card.RootBorder.Visibility = [System.Windows.Visibility]::Collapsed
            }
        }

        if ([string]::IsNullOrEmpty($q)) {
            $detectedCountLabel.Text = "$totalPresent present"
        } else {
            $detectedCountLabel.Text = "$visibleCount of $totalPresent shown"
        }
    }

    $renderCards = {
        param([object[]]$ScanResults)
        $targetsPanel.Children.Clear()
        $cardList = New-Object System.Collections.ArrayList
        $presentResults = @($ScanResults | Where-Object { $null -ne $_ -and $_.Status -ne "Clean" -and $_.TotalBytes -gt 0 })

        if ((Get-SafeCount -Collection $presentResults) -eq 0) {
            $emptyCard = New-Object System.Windows.Controls.Border
            $emptyCard.Background = New-BrushFromHex "#1E293B"
            $emptyCard.BorderBrush = New-BrushFromHex "#334155"
            $emptyCard.BorderThickness = New-Object System.Windows.Thickness(1)
            $emptyCard.CornerRadius = New-Object System.Windows.CornerRadius(8)
            $emptyCard.Padding = New-Object System.Windows.Thickness(24, 28, 24, 28)

            $emptyStack = New-Object System.Windows.Controls.StackPanel
            $emptyStack.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center

            $emptyTitle = New-Object System.Windows.Controls.TextBlock
            $emptyTitle.Text = "System Clean"
            $emptyTitle.FontSize = 16
            $emptyTitle.FontWeight = [System.Windows.FontWeights]::SemiBold
            $emptyTitle.Foreground = New-BrushFromHex "#86EFAC"
            $emptyTitle.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center

            $emptySub = New-Object System.Windows.Controls.TextBlock
            $emptySub.Text = "No supported development tools or residual files were detected on this machine."
            $emptySub.FontSize = 12.5
            $emptySub.Foreground = New-BrushFromHex "#94A3B8"
            $emptySub.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
            $emptySub.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $emptySub.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center

            $emptyStack.Children.Add($emptyTitle) | Out-Null
            $emptyStack.Children.Add($emptySub) | Out-Null
            $emptyCard.Child = $emptyStack
            $targetsPanel.Children.Add($emptyCard) | Out-Null

            $state.CardRefs = @()
            & $applyFilter
            & $updateSummary
            return
        }

        foreach ($scan in $presentResults) {
            $cardBorder = New-Object System.Windows.Controls.Border
            $cardBorder.Background = New-BrushFromHex "#1E293B"
            $cardBorder.BorderBrush = New-BrushFromHex "#334155"
            $cardBorder.BorderThickness = New-Object System.Windows.Thickness(1)
            $cardBorder.CornerRadius = New-Object System.Windows.CornerRadius(8)
            $cardBorder.Padding = New-Object System.Windows.Thickness(14, 12, 14, 12)
            $cardBorder.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)

            $rootStack = New-Object System.Windows.Controls.StackPanel

            # Header Row
            $headerGrid = New-Object System.Windows.Controls.Grid
            $colLeft = New-Object System.Windows.Controls.ColumnDefinition
            $colLeft.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
            $colRight = New-Object System.Windows.Controls.ColumnDefinition
            $colRight.Width = [System.Windows.GridLength]::Auto
            $headerGrid.ColumnDefinitions.Add($colLeft)
            $headerGrid.ColumnDefinitions.Add($colRight)

            $leftHeader = New-Object System.Windows.Controls.StackPanel
            $leftHeader.Orientation = [System.Windows.Controls.Orientation]::Horizontal
            [System.Windows.Controls.Grid]::SetColumn($leftHeader, 0)

            $masterCheck = New-Object System.Windows.Controls.CheckBox
            $masterCheck.Content = $scan.Name
            $masterCheck.FontSize = 14
            $masterCheck.FontWeight = [System.Windows.FontWeights]::SemiBold
            $masterCheck.IsEnabled = ($scan.Status -ne "Clean")

            $catBadge = New-Object System.Windows.Controls.Border
            $catBadge.Background = New-BrushFromHex "#162032"
            $catBadge.BorderBrush = New-BrushFromHex "#334155"
            $catBadge.BorderThickness = New-Object System.Windows.Thickness(1)
            $catBadge.CornerRadius = New-Object System.Windows.CornerRadius(4)
            $catBadge.Padding = New-Object System.Windows.Thickness(6, 1, 6, 2)
            $catBadge.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
            $catBadge.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $catText = New-Object System.Windows.Controls.TextBlock
            $catText.Text = $scan.Category
            $catText.FontSize = 11
            $catText.Foreground = New-BrushFromHex "#94A3B8"
            $catBadge.Child = $catText

            $leftHeader.Children.Add($masterCheck) | Out-Null
            $leftHeader.Children.Add($catBadge) | Out-Null

            $rightHeader = New-Object System.Windows.Controls.StackPanel
            $rightHeader.Orientation = [System.Windows.Controls.Orientation]::Horizontal
            $rightHeader.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            [System.Windows.Controls.Grid]::SetColumn($rightHeader, 1)

            $sizeBlock = New-Object System.Windows.Controls.TextBlock
            $sizeBlock.Text = $scan.FormattedSize
            $sizeBlock.FontSize = 12
            $sizeBlock.FontWeight = [System.Windows.FontWeights]::SemiBold
            $sizeBlock.Foreground = if ($scan.TotalBytes -gt 0) { New-BrushFromHex "#CBD5E1" } else { New-BrushFromHex "#64748B" }
            $sizeBlock.Margin = New-Object System.Windows.Thickness(0, 0, 10, 0)
            $sizeBlock.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

            $statusBadge = New-Object System.Windows.Controls.Border
            $statusBadge.CornerRadius = New-Object System.Windows.CornerRadius(4)
            $statusBadge.Padding = New-Object System.Windows.Thickness(8, 2, 8, 3)
            $statusLabel = New-Object System.Windows.Controls.TextBlock
            $statusLabel.FontSize = 11
            $statusLabel.FontWeight = [System.Windows.FontWeights]::SemiBold

            switch ($scan.Status) {
                "Installed" {
                    $statusBadge.Background = New-BrushFromHex "#1E3A5F"
                    $statusLabel.Foreground = New-BrushFromHex "#93C5FD"
                    $statusLabel.Text = "Installed"
                }
                "ResidualsOnly" {
                    $statusBadge.Background = New-BrushFromHex "#451A03"
                    $statusLabel.Foreground = New-BrushFromHex "#FCD34D"
                    $statusLabel.Text = "Residuals Only"
                }
                default {
                    $statusBadge.Background = New-BrushFromHex "#14291E"
                    $statusLabel.Foreground = New-BrushFromHex "#86EFAC"
                    $statusLabel.Text = "Clean"
                }
            }
            $statusBadge.Child = $statusLabel

            $rightHeader.Children.Add($sizeBlock) | Out-Null
            $rightHeader.Children.Add($statusBadge) | Out-Null

            $headerGrid.Children.Add($leftHeader) | Out-Null
            $headerGrid.Children.Add($rightHeader) | Out-Null
            $rootStack.Children.Add($headerGrid) | Out-Null

            # Description
            $descText = New-Object System.Windows.Controls.TextBlock
            $descText.Text = $scan.Description
            $descText.FontSize = 12
            $descText.Foreground = New-BrushFromHex "#94A3B8"
            $descText.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $descText.Margin = New-Object System.Windows.Thickness(25, 4, 0, 10)
            $rootStack.Children.Add($descText) | Out-Null

            # 4 Scope CheckBoxes
            $scopeWrap = New-Object System.Windows.Controls.WrapPanel
            $scopeWrap.Margin = New-Object System.Windows.Thickness(25, 0, 0, 8)

            $appsCount = Get-SafeCount -Collection $scan.Apps
            $appxCount = Get-SafeCount -Collection $scan.AppxPackages
            $appCount = $appsCount + $appxCount + $(if ($scan.HasApp -and $appsCount -eq 0 -and $appxCount -eq 0) { 1 } else { 0 })
            $resCount = Get-SafeCount -Collection $scan.Residuals
            $cfgCount = Get-SafeCount -Collection $scan.Configs
            $intCount = (Get-SafeCount -Collection $scan.PathEntries) +
                        (Get-SafeCount -Collection $scan.EnvVars) +
                        (Get-SafeCount -Collection $scan.TerminalProfiles) +
                        (Get-SafeCount -Collection $scan.VsCodeExtensions)

            $appCheck = New-Object System.Windows.Controls.CheckBox
            $appCheck.Content = "Uninstall App ($appCount)"
            $appCheck.FontSize = 12
            $appCheck.Margin = New-Object System.Windows.Thickness(0, 0, 16, 4)
            $appCheck.IsEnabled = $scan.HasApp

            $resCheck = New-Object System.Windows.Controls.CheckBox
            $resCheck.Content = "Residuals & AppData ($resCount)"
            $resCheck.FontSize = 12
            $resCheck.Margin = New-Object System.Windows.Thickness(0, 0, 16, 4)
            $resCheck.IsEnabled = $scan.HasResiduals

            $cfgCheck = New-Object System.Windows.Controls.CheckBox
            $cfgCheck.Content = "User Configs ($cfgCount)"
            $cfgCheck.FontSize = 12
            $cfgCheck.Margin = New-Object System.Windows.Thickness(0, 0, 16, 4)
            $cfgCheck.IsEnabled = $scan.HasConfigs
            $cfgCheck.ToolTip = "Personal dotfiles & configs (unchecked by default for safety)."

            $intCheck = New-Object System.Windows.Controls.CheckBox
            $intCheck.Content = "PATH & Integrations ($intCount)"
            $intCheck.FontSize = 12
            $intCheck.Margin = New-Object System.Windows.Thickness(0, 0, 0, 4)
            $intCheck.IsEnabled = $scan.HasIntegrations

            $scopeWrap.Children.Add($appCheck) | Out-Null
            $scopeWrap.Children.Add($resCheck) | Out-Null
            $scopeWrap.Children.Add($cfgCheck) | Out-Null
            $scopeWrap.Children.Add($intCheck) | Out-Null
            $rootStack.Children.Add($scopeWrap) | Out-Null

            # Inspect Found Items Expander
            $expander = New-Object System.Windows.Controls.Expander
            $expander.Header = "Inspect Detected Items"
            $expander.Foreground = New-BrushFromHex "#93C5FD"
            $expander.FontSize = 12
            $expander.Margin = New-Object System.Windows.Thickness(23, 2, 0, 0)

            $detailBox = New-Object System.Windows.Controls.TextBox
            $detailBox.Text = Build-InspectText -Scan $scan
            $detailBox.IsReadOnly = $true
            $detailBox.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $detailBox.Background = New-BrushFromHex "#0B1220"
            $detailBox.Foreground = New-BrushFromHex "#CBD5E1"
            $detailBox.BorderBrush = New-BrushFromHex "#334155"
            $detailBox.BorderThickness = New-Object System.Windows.Thickness(1)
            $detailBox.FontFamily = New-Object System.Windows.Media.FontFamily("Consolas")
            $detailBox.FontSize = 11.5
            $detailBox.Padding = New-Object System.Windows.Thickness(8)
            $detailBox.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
            $detailBox.MaxHeight = 170
            $detailBox.VerticalScrollBarVisibility = [System.Windows.Controls.ScrollBarVisibility]::Auto
            $expander.Content = $detailBox
            $rootStack.Children.Add($expander) | Out-Null

            $cardBorder.Child = $rootStack
            $targetsPanel.Children.Add($cardBorder) | Out-Null

            $cardObj = [PSCustomObject]@{
                Scan              = $scan
                RootBorder        = $cardBorder
                MasterCheck       = $masterCheck
                AppCheck          = $appCheck
                ResidualsCheck    = $resCheck
                ConfigsCheck      = $cfgCheck
                IntegrationsCheck = $intCheck
                Syncing           = $false
            }
            [void]$cardList.Add($cardObj)

            # Event wiring using Tag to avoid PowerShell loop closure pitfalls
            $masterCheck.Tag = $cardObj
            $appCheck.Tag = $cardObj
            $resCheck.Tag = $cardObj
            $cfgCheck.Tag = $cardObj
            $intCheck.Tag = $cardObj

            $masterToggleHandler = {
                param($sender, $e)
                $c = $sender.Tag
                if ($c.Syncing) { return }
                $c.Syncing = $true
                try {
                    $checked = [bool]$c.MasterCheck.IsChecked
                    if ($checked) {
                        if ($c.AppCheck.IsEnabled)          { $c.AppCheck.IsChecked = $true }
                        if ($c.ResidualsCheck.IsEnabled)    { $c.ResidualsCheck.IsChecked = $true }
                        if ($c.IntegrationsCheck.IsEnabled) { $c.IntegrationsCheck.IsChecked = $true }
                        # If ONLY configs exist on this target, enable configs so the master check does something useful
                        if (-not $c.AppCheck.IsEnabled -and -not $c.ResidualsCheck.IsEnabled -and -not $c.IntegrationsCheck.IsEnabled -and $c.ConfigsCheck.IsEnabled) {
                            $c.ConfigsCheck.IsChecked = $true
                        }
                        $c.RootBorder.BorderBrush = New-BrushFromHex "#3B82F6"
                    } else {
                        $c.AppCheck.IsChecked = $false
                        $c.ResidualsCheck.IsChecked = $false
                        $c.ConfigsCheck.IsChecked = $false
                        $c.IntegrationsCheck.IsChecked = $false
                        $c.RootBorder.BorderBrush = New-BrushFromHex "#334155"
                    }
                } finally {
                    $c.Syncing = $false
                }
                & $updateSummary
            }
            $masterCheck.Add_Checked($masterToggleHandler)
            $masterCheck.Add_Unchecked($masterToggleHandler)

            $scopeToggleHandler = {
                param($sender, $e)
                $c = $sender.Tag
                if ($c.Syncing) { return }
                $c.Syncing = $true
                try {
                    $any = [bool]$c.AppCheck.IsChecked -or [bool]$c.ResidualsCheck.IsChecked -or [bool]$c.ConfigsCheck.IsChecked -or [bool]$c.IntegrationsCheck.IsChecked
                    $c.MasterCheck.IsChecked = $any
                    $c.RootBorder.BorderBrush = if ($any) { New-BrushFromHex "#3B82F6" } else { New-BrushFromHex "#334155" }
                } finally {
                    $c.Syncing = $false
                }
                & $updateSummary
            }
            foreach ($cb in @($appCheck, $resCheck, $cfgCheck, $intCheck)) {
                $cb.Add_Checked($scopeToggleHandler)
                $cb.Add_Unchecked($scopeToggleHandler)
            }
        }

        $state.CardRefs = @($cardList)
        & $applyFilter
        & $updateSummary
    }

    # Async Worker Launcher (Deadlock-free via ConcurrentQueue + DispatcherTimer)
    $startAsyncScan = {
        if ($state.IsBusy) { return }
        & $setBusyState $true "Scanning system for dev environments..."
        $actionProgress.IsIndeterminate = $true

        $ps = [PowerShell]::Create()
        $rs = [RunspaceFactory]::CreateRunspace()
        $rs.Open()
        $ps.Runspace = $rs

        $null = $ps.AddScript({
            param($root, $cfgPath, $logQ, $evtQ)
            try {
                . (Join-Path $root "src\Core.ps1")
                . (Join-Path $root "src\HandlerRunner.ps1")
                . (Join-Path $root "src\Detection.ps1")

                $cb = {
                    param($lvl, $line, $msg)
                    $logQ.Enqueue($line)
                }

                $targets = @(Get-DevCleanTargets -ConfigPath $cfgPath)
                $res = @(Invoke-DevCleanScan -Targets $targets -ProjectRoot $root -LogCallback $cb)
                $evtQ.Enqueue(@{ Type = "ScanComplete"; Results = $res })
            } catch {
                $logQ.Enqueue("[ERR] Scan failed: $($_.Exception.Message)")
                $evtQ.Enqueue(@{ Type = "Error"; Message = $_.Exception.Message })
            }
        }).AddArgument($ProjectRoot).AddArgument($ConfigPath).AddArgument($state.LogQueue).AddArgument($state.EventQueue)

        $state.ActivePS = $ps
        $state.ActiveAsync = $ps.BeginInvoke()
    }

    $startAsyncRemoval = {
        param([bool]$IsDryRun)
        if ($state.IsBusy) { return }

        $sels = @(& $getSelections)
        if ((Get-SafeCount -Collection $sels) -eq 0) { return }

        if (-not $IsDryRun) {
            $summaryLines = New-Object System.Collections.ArrayList
            foreach ($s in $sels) {
                [void]$summaryLines.Add("  - $($s.Name): $($s.Scopes -join ', ')")
            }
            $confirmMsg = "You are about to clean the following selected items:`n`n" +
                          ($summaryLines -join "`n") +
                          "`n`nEstimated space to free: $($summaryReclaimSize.Text)" +
                          "`nCreate Restore Point: $(if ($restorePointCheck.IsChecked) { 'Yes' } else { 'No' })" +
                          "`nBackup PATH & Configs: $(if ($configBackupCheck.IsChecked) { 'Yes' } else { 'No' })" +
                          "`n`nProceed with live cleanup?"
            $choice = [System.Windows.MessageBox]::Show($confirmMsg, "Confirm DevClean Action", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
            if ($choice -ne [System.Windows.MessageBoxResult]::Yes) {
                return
            }
        }

        $label = if ($IsDryRun) { "Running Dry Run preview..." } else { "Cleaning selected items..." }
        & $setBusyState $true $label
        $actionProgress.IsIndeterminate = $false
        $actionProgress.Value = 5

        $plainSelections = @($sels | ForEach-Object { [PSCustomObject]@{ TargetId = $_.TargetId; Scopes = @($_.Scopes) } })
        $opts = @{
            DryRun             = $IsDryRun
            CreateRestorePoint = [bool]$restorePointCheck.IsChecked
            BackupConfigs      = [bool]$configBackupCheck.IsChecked
        }

        $ps = [PowerShell]::Create()
        $rs = [RunspaceFactory]::CreateRunspace()
        $rs.Open()
        $ps.Runspace = $rs

        $null = $ps.AddScript({
            param($root, $selections, $scanRes, $options, $logQ, $evtQ)
            try {
                . (Join-Path $root "src\Core.ps1")
                . (Join-Path $root "src\HandlerRunner.ps1")
                . (Join-Path $root "src\Detection.ps1")
                . (Join-Path $root "src\Backup.ps1")
                . (Join-Path $root "src\RemovalEngine.ps1")

                $logCb = { param($lvl, $line, $msg) $logQ.Enqueue($line) }
                $progCb = { param($pct, $msg) $evtQ.Enqueue(@{ Type = "Progress"; Percent = $pct; Message = $msg }) }

                $summary = Invoke-DevCleanRemoval -Selections @($selections) -ScanResults @($scanRes) -Options $options -ProjectRoot $root -LogCallback $logCb -ProgressCallback $progCb
                $evtQ.Enqueue(@{ Type = "RemovalComplete"; Summary = $summary })
            } catch {
                $logQ.Enqueue("[ERR] Execution failed: $($_.Exception.Message)")
                $evtQ.Enqueue(@{ Type = "Error"; Message = $_.Exception.Message })
            }
        }).AddArgument($ProjectRoot).AddArgument($plainSelections).AddArgument($state.ScanResults).AddArgument($opts).AddArgument($state.LogQueue).AddArgument($state.EventQueue)

        $state.ActivePS = $ps
        $state.ActiveAsync = $ps.BeginInvoke()
    }

    # UI Polling Timer (drains background queues safely on UI thread)
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(80)
    $timer.Add_Tick({
        try {
            $line = $null
            while ($state.LogQueue.TryDequeue([ref]$line)) {
                & $appendLog $line
            }

            $evt = $null
            while ($state.EventQueue.TryDequeue([ref]$evt)) {
                switch ($evt.Type) {
                    "Progress" {
                        $actionProgress.IsIndeterminate = $false
                        $actionProgress.Value = $evt.Percent
                        $statusText.Text = $evt.Message
                    }
                    "ScanComplete" {
                        if ($state.ActivePS) {
                            try { $state.ActivePS.EndInvoke($state.ActiveAsync) | Out-Null } catch { }
                            try { $state.ActivePS.Runspace.Close(); $state.ActivePS.Dispose() } catch { }
                            $state.ActivePS = $null
                        }
                        $state.ScanResults = @($evt.Results)
                        $actionProgress.IsIndeterminate = $false
                        $actionProgress.Value = 100
                        $presentCount = Get-SafeCount -Collection $state.ScanResults
                        $doneMsg = if ($presentCount -eq 0) {
                            "Scan complete. System is clean."
                        } else {
                            "Scan complete. $presentCount present suite(s) detected."
                        }
                        & $setBusyState $false $doneMsg
                        & $renderCards $state.ScanResults
                        if ($AutoCloseAfterScan) {
                            $window.UpdateLayout()
                            $delHeight = $cleanSelectedBtn.ActualHeight
                            $delWidth = $cleanSelectedBtn.ActualWidth
                            $prevHeight = $previewDryRunBtn.ActualHeight
                            $delOrigin = $cleanSelectedBtn.TransformToAncestor($window).Transform((New-Object System.Windows.Point(0, 0)))
                            $state["LayoutMetrics"] = [PSCustomObject]@{
                                WindowHeight     = $window.ActualHeight
                                DeleteBtnHeight  = $delHeight
                                DeleteBtnWidth   = $delWidth
                                DeleteBtnBottom  = ($delOrigin.Y + $delHeight)
                                PreviewBtnHeight = $prevHeight
                            }

                            # Exercise selecting first card to verify delete button enables and updates label
                            $firstCard = @($state.CardRefs) | Select-Object -First 1
                            if ($null -ne $firstCard) {
                                $firstCard.MasterCheck.IsChecked = $true
                                $state["DeleteBtnEnabledOnSelect"] = [bool]$cleanSelectedBtn.IsEnabled
                                $state["DeleteBtnLabelOnSelect"] = [string]$cleanSelectedBtn.Content
                            }
                            $window.Close()
                        }
                    }
                    "RemovalComplete" {
                        if ($state.ActivePS) {
                            try { $state.ActivePS.EndInvoke($state.ActiveAsync) | Out-Null } catch { }
                            try { $state.ActivePS.Runspace.Close(); $state.ActivePS.Dispose() } catch { }
                            $state.ActivePS = $null
                        }
                        $sum = $evt.Summary
                        $actionProgress.IsIndeterminate = $false
                        $actionProgress.Value = 100
                        if ($sum.DryRun) {
                            & $setBusyState $false "Dry run complete ($($sum.TotalRemovedCount) items previewed, $($sum.FormattedBytes))."
                            & $updateSummary
                        } else {
                            & $setBusyState $false "Cleanup finished ($($sum.FormattedBytes) freed). Rescanning..."
                            & $startAsyncScan
                        }
                    }
                    "Error" {
                        if ($state.ActivePS) {
                            try { $state.ActivePS.Runspace.Close(); $state.ActivePS.Dispose() } catch { }
                            $state.ActivePS = $null
                        }
                        $actionProgress.IsIndeterminate = $false
                        $actionProgress.Value = 0
                        & $setBusyState $false "Operation encountered an error. Check log below."
                        & $updateSummary
                        if ($AutoCloseAfterScan) {
                            [void]$state.UiErrors.Add($evt.Message)
                            $window.Close()
                        }
                    }
                }
            }
        } catch {
            $errMsg = $_.Exception.Message
            [void]$state.UiErrors.Add($errMsg)
            & $appendLog "[ERR] UI update failed: $errMsg"
            if ($AutoCloseAfterScan) {
                $window.Close()
            }
        }
    })
    $timer.Start()

    # Wire Top/Toolbar/Sidebar Buttons
    $elevateButton.Add_Click({
        try {
            Start-DevCleanElevated -ScriptPath (Join-Path $ProjectRoot "DevClean.ps1")
            $window.Close()
        } catch {
            & $appendLog "[WARN] Elevation cancelled or failed: $($_.Exception.Message)"
        }
    })

    $rescanButton.Add_Click({ & $startAsyncScan })
    $searchBox.Add_TextChanged({ & $applyFilter })

    $selectAllDetectedBtn.Add_Click({
        foreach ($c in @($state.CardRefs)) {
            if ($null -ne $c -and $c.RootBorder.Visibility -eq [System.Windows.Visibility]::Visible -and $c.MasterCheck.IsEnabled) {
                $c.MasterCheck.IsChecked = $true
            }
        }
    })

    $clearSelectionBtn.Add_Click({
        foreach ($c in @($state.CardRefs)) {
            if ($null -ne $c) { $c.MasterCheck.IsChecked = $false }
        }
    })

    $previewDryRunBtn.Add_Click({ & $startAsyncRemoval $true })
    $cleanSelectedBtn.Add_Click({ & $startAsyncRemoval $false })

    $openBackupsBtn.Add_Click({
        $bRoot = Join-Path $env:LOCALAPPDATA "DevClean\Backups"
        if (-not (Test-Path -LiteralPath $bRoot)) {
            New-Item -ItemType Directory -Path $bRoot -Force | Out-Null
        }
        Start-Process explorer.exe -ArgumentList "`"$bRoot`""
    })

    $clearLogBtn.Add_Click({ $logConsole.Clear() })

    $window.Add_Closed({
        $timer.Stop()
        if ($state.ActivePS) {
            try { $state.ActivePS.Stop(); $state.ActivePS.Runspace.Close(); $state.ActivePS.Dispose() } catch { }
        }
    })

    $window.Add_ContentRendered({
        & $startAsyncScan
    })

    $null = $window.ShowDialog()

    if ($AutoCloseAfterScan) {
        return [PSCustomObject]@{
            ScanCount                = Get-SafeCount -Collection $state.ScanResults
            CardCount                = Get-SafeCount -Collection $state.CardRefs
            UiErrors                 = @($state.UiErrors)
            LayoutMetrics            = Get-OptionalProperty -Object $state -Name "LayoutMetrics"
            DeleteBtnEnabledOnSelect = [bool](Get-OptionalProperty -Object $state -Name "DeleteBtnEnabledOnSelect" -Default $false)
            DeleteBtnLabelOnSelect   = [string](Get-OptionalProperty -Object $state -Name "DeleteBtnLabelOnSelect" -Default "")
        }
    }
}
