$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Show-ProgressBar {
    param (
        [int]$ActivityId,
        [string]$Activity,
        [string]$Status,
        [int]$PercentComplete
    )
    Write-Progress -Id $ActivityId -Activity $Activity -Status $Status -PercentComplete $PercentComplete
}

function Get-WingetInstalledPackageIds {
    param (
        [string[]]$PackageIds
    )

    $output = @(
        & winget.exe list --accept-source-agreements --disable-interactivity 2>&1
    )
    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0) {
        $details = @($output | Select-Object -Last 3) -join " "
        throw "Failed to get the installed Winget packages (exit code $exitCode). $details"
    }

    $packageList = $output -join "`n"
    $installedPackageIds = @{}
    foreach ($packageId in $PackageIds) {
        $packageIdPattern = "(?im)(?:^|\s)$([regex]::Escape($packageId))(?:\s|$)"
        if ($packageList -match $packageIdPattern) {
            $installedPackageIds[$packageId] = $true
        }
    }

    return $installedPackageIds
}

function Select-Tasks {
    param (
        [object[]]$Tasks,
        [ref]$Cancelled
    )

    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw "This script must be run in an interactive console."
    }

    [bool[]]$selected = @(
        $Tasks | ForEach-Object {
            -not ($_.ContainsKey("Installed") -and $_.Installed)
        }
    )
    $entries = @()
    $addedGroups = @{}
    $addedSubgroups = @{}
    $expandedContainers = @{}

    for ($i = 0; $i -lt $Tasks.Count; $i++) {
        $task = $Tasks[$i]
        $group = if ($task.ContainsKey("Group")) { $task.Group } else { $null }
        $subgroup = if ($task.ContainsKey("Subgroup")) { $task.Subgroup } else { $null }

        if ($subgroup -and -not $group) {
            throw "Task '$($task.Name)' defines a subgroup without a group."
        }

        $groupId = if ($group) { "Group::$group" } else { $null }
        $subgroupId = if ($subgroup) { "Subgroup::$group::$subgroup" } else { $null }

        if ($group -and -not $addedGroups.ContainsKey($group)) {
            $collapsedByDefault = $task.ContainsKey("GroupCollapsedByDefault") -and $task.GroupCollapsedByDefault
            $entries += [pscustomobject]@{
                Type = "Group"
                Name = $group
                Group = $group
                Subgroup = $null
                Id = $groupId
                AncestorIds = @()
                TaskIndex = -1
            }
            $addedGroups[$group] = $true
            $expandedContainers[$groupId] = -not $collapsedByDefault
        }

        if ($subgroup -and -not $addedSubgroups.ContainsKey($subgroupId)) {
            $collapsedByDefault = $task.ContainsKey("SubgroupCollapsedByDefault") -and $task.SubgroupCollapsedByDefault
            $entries += [pscustomobject]@{
                Type = "Subgroup"
                Name = $subgroup
                Group = $group
                Subgroup = $subgroup
                Id = $subgroupId
                AncestorIds = @($groupId)
                TaskIndex = -1
            }
            $addedSubgroups[$subgroupId] = $true
            $expandedContainers[$subgroupId] = -not $collapsedByDefault
        }

        $ancestorIds = @()
        if ($groupId) {
            $ancestorIds += $groupId
        }
        if ($subgroupId) {
            $ancestorIds += $subgroupId
        }

        $entries += [pscustomobject]@{
            Type = "Task"
            Name = $task.Name
            Group = $group
            Subgroup = $subgroup
            Id = $null
            AncestorIds = $ancestorIds
            Installed = $task.ContainsKey("Installed") -and $task.Installed
            TaskIndex = $i
        }
    }

    $getTaskIndexes = {
        param ($Entry)

        if ($Entry.Type -eq "Group") {
            return @(
                $entries |
                    Where-Object { $_.Type -eq "Task" -and $_.Group -eq $Entry.Group } |
                    ForEach-Object { $_.TaskIndex }
            )
        }

        if ($Entry.Type -eq "Subgroup") {
            return @(
                $entries |
                    Where-Object {
                        $_.Type -eq "Task" -and
                        $_.Group -eq $Entry.Group -and
                        $_.Subgroup -eq $Entry.Subgroup
                    } |
                    ForEach-Object { $_.TaskIndex }
            )
        }

        return @($Entry.TaskIndex)
    }

    $currentIndex = 0
    $topIndex = 0

    while ($true) {
        $visibleEntries = @(
            $entries | Where-Object {
                $entry = $_
                @(
                    $entry.AncestorIds |
                        Where-Object { -not $expandedContainers[$_] }
                ).Count -eq 0
            }
        )

        try {
            $visibleRows = [Math]::Max(1, [Console]::WindowHeight - 7)
        }
        catch {
            throw "This console does not support interactive task selection."
        }

        if ($currentIndex -lt $topIndex) {
            $topIndex = $currentIndex
        }
        elseif ($currentIndex -ge ($topIndex + $visibleRows)) {
            $topIndex = $currentIndex - $visibleRows + 1
        }

        $lastVisibleIndex = [Math]::Min($visibleEntries.Count - 1, $topIndex + $visibleRows - 1)

        Clear-Host
        Write-Host "Environment setup" -ForegroundColor Cyan
        Write-Host "Use Up/Down to navigate, Left/Right to collapse or expand a group, Space to select, Enter to start, and Esc to exit."
        Write-Host ""

        for ($i = $topIndex; $i -le $lastVisibleIndex; $i++) {
            $entry = $visibleEntries[$i]
            $cursor = if ($i -eq $currentIndex) { ">" } else { " " }
            $isSelected = $false
            $expandMarker = " "
            $indent = "".PadLeft($entry.AncestorIds.Count * 2)

            if ($entry.Type -ne "Task") {
                $entryTaskIndexes = @(& $getTaskIndexes $entry)
                $selectedEntryTaskCount = @($entryTaskIndexes | Where-Object { $selected[$_] }).Count
                $checkbox = if ($selectedEntryTaskCount -eq $entryTaskIndexes.Count) {
                    "[x]"
                }
                elseif ($selectedEntryTaskCount -eq 0) {
                    "[ ]"
                }
                else {
                    "[-]"
                }
                $isSelected = $selectedEntryTaskCount -gt 0
                $expandMarker = if ($expandedContainers[$entry.Id]) { "v" } else { ">" }
                $name = $entry.Name
            }
            else {
                $isSelected = $selected[$entry.TaskIndex]
                $checkbox = if ($isSelected) { "[x]" } else { "[ ]" }
                $displayName = $entry.Name
                if ($entry.Subgroup) {
                    $subgroupPrefix = "$($entry.Subgroup) - "
                    if ($displayName.StartsWith($subgroupPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $displayName = $displayName.Substring($subgroupPrefix.Length)
                    }
                }
                if ($entry.Installed) {
                    $displayName = "$displayName (installed)"
                }
                $name = $displayName
            }

            $color = if ($i -eq $currentIndex) { "Cyan" } elseif ($isSelected) { "Gray" } else { "DarkGray" }
            Write-Host "$cursor $checkbox $indent$expandMarker $name" -ForegroundColor $color
        }

        Write-Host ""
        Write-Host "Showing $($topIndex + 1)-$($lastVisibleIndex + 1) of $($visibleEntries.Count) visible options. Selected tasks: $(($selected | Where-Object { $_ }).Count)."

        $key = [Console]::ReadKey($true)
        switch ($key.Key) {
            "UpArrow" {
                if ($currentIndex -gt 0) {
                    $currentIndex--
                }
            }
            "DownArrow" {
                if ($currentIndex -lt ($visibleEntries.Count - 1)) {
                    $currentIndex++
                }
            }
            "LeftArrow" {
                $entry = $visibleEntries[$currentIndex]
                if ($entry.Type -ne "Task") {
                    $expandedContainers[$entry.Id] = $false
                }
            }
            "RightArrow" {
                $entry = $visibleEntries[$currentIndex]
                if ($entry.Type -ne "Task") {
                    $expandedContainers[$entry.Id] = $true
                }
            }
            "Home" {
                $currentIndex = 0
            }
            "End" {
                $currentIndex = $visibleEntries.Count - 1
            }
            "Spacebar" {
                $entry = $visibleEntries[$currentIndex]
                if ($entry.Type -ne "Task") {
                    $entryTaskIndexes = @(& $getTaskIndexes $entry)
                    $selectEntry = @($entryTaskIndexes | Where-Object { -not $selected[$_] }).Count -gt 0
                    foreach ($taskIndex in $entryTaskIndexes) {
                        $selected[$taskIndex] = $selectEntry
                    }
                }
                else {
                    $selected[$entry.TaskIndex] = -not $selected[$entry.TaskIndex]
                }
            }
            "Enter" {
                return @(
                    for ($i = 0; $i -lt $Tasks.Count; $i++) {
                        if ($selected[$i]) {
                            $Tasks[$i]
                        }
                    }
                )
            }
            "Escape" {
                $Cancelled.Value = $true
                return @()
            }
        }
    }
}

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

$tasks = @(
    ####################
    # Windows Settings #
    ####################
    @{ Name = "File Explorer settings - hidden files"; Group = "Windows settings"; Subgroup = "File Explorer settings"; GroupCollapsedByDefault = $true; SubgroupCollapsedByDefault = $true; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "Hidden" -Value 1
    }},
    @{ Name = "File Explorer settings - file extensions"; Group = "Windows settings"; Subgroup = "File Explorer settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "HideFileExt" -Value 0
    }},
    @{ Name = "File Explorer settings - show full path"; Group = "Windows settings"; Subgroup = "File Explorer settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\CabinetState" -Name "FullPath" -Value 1
    }},
    @{ Name = "File Explorer settings - show status bar"; Group = "Windows settings"; Subgroup = "File Explorer settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "Statusbar" -Value 1
    }},
    @{ Name = "File Explorer settings - show file size"; Group = "Windows settings"; Subgroup = "File Explorer settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "ShowSuperHidden" -Value 1
    }},
    @{ Name = "File Explorer settings - this PC"; Group = "Windows settings"; Subgroup = "File Explorer settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "LaunchTo" -Value 1
    }},
    @{ Name = "Disable admin prompt on windows"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name "ConsentPromptBehaviorAdmin" -Value 0
    }},
    @{ Name = "Enable dark mode on windows"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "AppsUseLightTheme" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "SystemUsesLightTheme" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "ColorPrevalence" -Value 0
    }},
    @{ Name = "Restore old context menu on windows"; Group = "Windows settings"; Action = {
        reg.exe add "HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" /f /ve
    }},
    @{ Name = "Disable bing search in windows search"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search" -Name "BingSearchEnabled" -Value 0
    }},
    @{ Name = "Windows Taskbar - hide search, task view, chat"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "ShowTaskViewButton" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search" -Name "SearchBoxTaskbarMode" -Value 0 -Type DWord -Force
    }},
    @{ Name = "Date & time format"; Group = "Windows settings"; Action = {
        Set-TimeZone -Id "Central Europe Standard Time"
        Set-ItemProperty -Path "HKCU:\Control Panel\International" -Name "iFirstDayOfWeek" -Value 0
        Set-ItemProperty -Path "HKCU:\Control Panel\International" -Name "sShortDate" -Value "dd-MMM-yy"
        Set-ItemProperty -Path "HKCU:\Control Panel\International" -Name "sLongDate" -Value "dd MMMM, yyyy"
        Set-ItemProperty -Path "HKCU:\Control Panel\International" -Name "sShortTime" -Value "HH:mm"
        Set-ItemProperty -Path "HKCU:\Control Panel\International" -Name "sTimeFormat" -Value "HH:mm:ss"
    }},


    ####################
    # Install Software #
    ####################
    #@{ Name = "Notepad++"; Action = {
    #    winget install --id Notepad++.Notepad++ -e --accept-package-agreements --accept-source-agreements
    #    $notepadPlusPlusConfigFile = "$env:APPDATA\Notepad++\config.xml"
    #    $myNotepadPlusPlusConfig = "$repoRoot\app_settings\Notepad++\config.xml"
    #    Copy-Item -Path $myNotepadPlusPlusConfig -Destination $notepadPlusPlusConfigFile -Force
    #}},
    @{ Name = "VideoLAN VLC"; Group = "General Apps"; WingetId = "VideoLAN.VLC"; Action = {
        winget install --id VideoLAN.VLC -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Mozilla Firefox"; Group = "General Apps"; WingetId = "Mozilla.Firefox"; Action = {
        winget install --id Mozilla.Firefox -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "7-Zip"; Group = "Util Apps"; WingetId = "7zip.7zip"; Action = {
        winget install --id 7zip.7zip -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Everything"; Group = "Util Apps"; WingetId = "voidtools.Everything.Alpha"; Action = {
        winget install --id voidtools.Everything.Alpha -e --accept-package-agreements --accept-source-agreements
        $everythingConfigFile = "C:\Program Files\Everything 1.5a\Everything-1.5a.ini"
        $myEverythingSettings = "$repoRoot\app_settings\Everything\Everything.ini"
        Copy-Item -Path $myEverythingSettings -Destination $everythingConfigFile -Force
    }},
    @{ Name = "Beyond Compare"; Group = "Util Apps"; WingetId = "ScooterSoftware.BeyondCompare"; Action = {
        winget install --id ScooterSoftware.BeyondCompare -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "LockHunter"; Group = "Util Apps"; WingetId = "CrystalRich.LockHunter"; Action = {
        winget install --id CrystalRich.LockHunter -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "ProcMon"; Group = "Util Apps"; WingetId = "Microsoft.Sysinternals.ProcessMonitor"; Action = {
        winget install --id Microsoft.Sysinternals.ProcessMonitor -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "ConEmu"; Group = "Dev Apps"; WingetId = "Maximus5.ConEmu"; Action = {
        winget install --id Maximus5.ConEmu -e --accept-package-agreements --accept-source-agreements
        $conEmuConfigFile = "$env:APPDATA\ConEmu.xml"
        $myConEmuSettings = "$repoRoot\app_settings\ConEmu\ConEmu.xml"
        Copy-Item -Path $myConEmuSettings -Destination $conEmuConfigFile -Force
    }},
    #@{ Name = "VS Code"; Action = {
    #    winget install --id Microsoft.VisualStudioCode -e --scope machine --accept-package-agreements --accept-source-agreements --override '/SILENT /mergetasks="!runcode,addcontextmenufiles,addcontextmenufolders"'
    #    $extensions = @(
    #        "GitHub.copilot",
    #        "GitHub.copilot-chat",
    #        "ms-vscode.cpptools",
    #        "ms-vscode.cpptools-extension-pack",
    #        "ms-vscode.cpptools-themes",
    #        "ms-vscode.cmake",
    #        "ms-vscode.cmake-tools",
    #        "ms-toolsai.jupyter",
    #        "ms-toolsai.jupyter-renderers",
    #        "ms-toolsai.jupyter-slideshow",
    #        "ms-vscode.powershell",
    #        "ms-python.vscode-pylance",
    #        "ms-python.python",
    #        "ms-python.debugpy"
    #    )
    #    #foreach ($extension in $extensions) {
    #    #    Start-Process -FilePath "C:\Program Files\Microsoft VS Code\Code.exe" -ArgumentList "--install-extension $extension --force" -NoNewWindow -Wait
    #    #}
    #}},
    @{ Name = "GitButler"; Group = "Dev Apps"; WingetId = "GitButler.GitButler"; Action = {
        winget install --id GitButler.GitButler -e --accept-package-agreements --accept-source-agreements

        $gitButlerDirectory = Join-Path $env:ProgramFiles "GitButler"
        $butExecutable = Join-Path $gitButlerDirectory "but.exe"
        if (-not (Test-Path -LiteralPath $butExecutable -PathType Leaf)) {
            throw "GitButler CLI was not found at '$butExecutable'."
        }

        $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
        $machinePathEntries = @($machinePath -split ";" | Where-Object { $_ })
        if ($gitButlerDirectory -notin $machinePathEntries) {
            [Environment]::SetEnvironmentVariable("Path", (($machinePathEntries + $gitButlerDirectory) -join ";"), "Machine")
        }

        $processPathEntries = @($env:Path -split ";" | Where-Object { $_ })
        if ($gitButlerDirectory -notin $processPathEntries) {
            $env:Path = ($processPathEntries + $gitButlerDirectory) -join ";"
        }
    }},
    @{ Name = "Git"; Group = "Dev Apps"; WingetId = "Git.Git"; Action = {
        winget install --id Git.Git -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Python 3"; Group = "Dev Apps"; WingetId = "Python.Python.3.13"; Action = {
        winget install --id Python.Python.3.13 -e --accept-package-agreements --accept-source-agreements
    }},
    #@{ Name = "Visual Studio 2022"; Action = {
    #    winget install --id Microsoft.VisualStudio.2022.Enterprise -e --accept-package-agreements --accept-source-agreements
    #}},
    #@{ Name = "GitHub Desktop"; Action = {
    #    winget install --id GitHub.GitHubDesktop -e --accept-package-agreements --accept-source-agreements
    #}},
    #@{ Name = "Windows App"; Action = {
    #    winget install --id Microsoft.WindowsApp -e --accept-package-agreements --accept-source-agreements
    #}},
    @{ Name = "WhatSprintIsIt"; WingetId = "nikolapeja6.WhatSprintIsItWallpaper"; Action = {
        winget install --id nikolapeja6.WhatSprintIsItWallpaper
    }}
)

$wingetTasks = @($tasks | Where-Object { $_.ContainsKey("WingetId") })
$wingetCommand = Get-Command winget.exe -ErrorAction SilentlyContinue
if ($wingetCommand) {
    Write-Host "Checking installed applications..." -ForegroundColor Cyan
    $installedWingetPackageIds = Get-WingetInstalledPackageIds -PackageIds @(
        $wingetTasks | ForEach-Object { $_.WingetId }
    )
    foreach ($task in $wingetTasks) {
        $task["Installed"] = $installedWingetPackageIds.ContainsKey($task.WingetId)
    }
}
else {
    Write-Warning "Winget was not found. Application installation status could not be detected."
}

$selectionCancelled = $false
$selectedTasks = @(Select-Tasks -Tasks $tasks -Cancelled ([ref]$selectionCancelled))
Clear-Host

if ($selectionCancelled) {
    Write-Host "Setup cancelled."
    return
}

if ($selectedTasks.Count -eq 0) {
    Write-Host "No tasks selected. Nothing to do."
    return
}

Write-Host "The following tasks will be run:" -ForegroundColor Cyan
foreach ($task in $selectedTasks) {
    Write-Host "  - $($task.Name)"
}
Write-Host ""

$totalTasks = $selectedTasks.Count
for ($i = 0; $i -lt $totalTasks; $i++) {
    $task = $selectedTasks[$i]
    Show-ProgressBar -ActivityId 1 -Activity "Setting up environment" -Status $task.Name -PercentComplete (($i / $totalTasks) * 100)
    & $task.Action
}
Write-Progress -Id 1 -Activity "Setting up environment" -Completed

$restartResponse = Read-Host "Restart Windows now? [y/N]"
if ($restartResponse -match "^(?i:y|yes)$") {
    shutdown /r /t 0
}
else {
    Write-Host "Restart skipped."
}
