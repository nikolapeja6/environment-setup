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

function Select-Tasks {
    param (
        [object[]]$Tasks,
        [ref]$Cancelled
    )

    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw "This script must be run in an interactive console."
    }

    [bool[]]$selected = @($Tasks | ForEach-Object { $true })
    $currentIndex = 0
    $topIndex = 0

    while ($true) {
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

        $lastVisibleIndex = [Math]::Min($Tasks.Count - 1, $topIndex + $visibleRows - 1)

        Clear-Host
        Write-Host "Environment setup" -ForegroundColor Cyan
        Write-Host "Use Up/Down to navigate, Space to include or exclude, Enter to start, and Esc to exit."
        Write-Host ""

        for ($i = $topIndex; $i -le $lastVisibleIndex; $i++) {
            $cursor = if ($i -eq $currentIndex) { ">" } else { " " }
            $checkbox = if ($selected[$i]) { "[x]" } else { "[ ]" }
            $color = if ($i -eq $currentIndex) { "Cyan" } elseif ($selected[$i]) { "Gray" } else { "DarkGray" }
            Write-Host "$cursor $checkbox $($Tasks[$i].Name)" -ForegroundColor $color
        }

        Write-Host ""
        Write-Host "Showing $($topIndex + 1)-$($lastVisibleIndex + 1) of $($Tasks.Count) tasks. Selected: $(($selected | Where-Object { $_ }).Count)."

        $key = [Console]::ReadKey($true)
        switch ($key.Key) {
            "UpArrow" {
                if ($currentIndex -gt 0) {
                    $currentIndex--
                }
            }
            "DownArrow" {
                if ($currentIndex -lt ($Tasks.Count - 1)) {
                    $currentIndex++
                }
            }
            "Home" {
                $currentIndex = 0
            }
            "End" {
                $currentIndex = $Tasks.Count - 1
            }
            "Spacebar" {
                $selected[$currentIndex] = -not $selected[$currentIndex]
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
    @{ Name = "Disable admin prompt on windows"; Action = { 
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name "ConsentPromptBehaviorAdmin" -Value 0
    }},
    @{ Name = "Enable dark mode on windows"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "AppsUseLightTheme" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "SystemUsesLightTheme" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "ColorPrevalence" -Value 0
    }},
    @{ Name = "Restore old context menu on windows"; Action = {
        reg.exe add "HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32" /f /ve 
    }},
    @{ Name = "File Explorer settings - hidden files"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "Hidden" -Value 1
    }},
    @{ Name = "File Explorer settings - file extensions"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "HideFileExt" -Value 0
    }},
    @{ Name = "File Explorer settings - show full path"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\CabinetState" -Name "FullPath" -Value 1
    }},
    @{ Name = "File Explorer settings - show status bar"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "Statusbar" -Value 1
    }},
    @{ Name = "File Explorer settings - show file size"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "ShowSuperHidden" -Value 1
    }},
    @{ Name = "File Explorer settings - this PC"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "LaunchTo" -Value 1
    }},
    @{ Name = "Disable bing search in windows search"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search" -Name "BingSearchEnabled" -Value 0
    }},
    @{ Name = "Windows Taskbar - hide search, task view, chat"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "ShowTaskViewButton" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search" -Name "SearchBoxTaskbarMode" -Value 0 -Type DWord -Force
    }},
    @{ Name = "Date & time format"; Action = {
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
    @{ Name = "7-Zip"; Action = {
        winget install --id 7zip.7zip -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "VideoLAN VLC"; Action = {
        winget install --id VideoLAN.VLC -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Python 3"; Action = {
        winget install --id Python.Python.3.13 -e --accept-package-agreements --accept-source-agreements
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
    #@{ Name = "Git"; Action = {
    #    winget install --id Git.Git -e --accept-package-agreements --accept-source-agreements
    #}},
    @{ Name = "GitButler"; Action = {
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
    @{ Name = "ConEmu"; Action = {
        winget install --id Maximus5.ConEmu -e --accept-package-agreements --accept-source-agreements
        $conEmuConfigFile = "$env:APPDATA\ConEmu.xml"
        $myConEmuSettings = "$repoRoot\app_settings\ConEmu\ConEmu.xml"
        Copy-Item -Path $myConEmuSettings -Destination $conEmuConfigFile -Force
    }},
    @{ Name = "Everything"; Action = {
        winget install --id voidtools.Everything.Alpha -e --accept-package-agreements --accept-source-agreements
        $everythingConfigFile = "C:\Program Files\Everything 1.5a\Everything-1.5a.ini"
        $myEverythingSettings = "$repoRoot\app_settings\Everything\Everything.ini"
        Copy-Item -Path $myEverythingSettings -Destination $everythingConfigFile -Force
    }},
    @{ Name = "Beyond Compare"; Action = {
        winget install --id ScooterSoftware.BeyondCompare -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "LockHunter"; Action = {
        winget install --id CrystalRich.LockHunter -e --accept-package-agreements --accept-source-agreements
    }},
    #@{ Name = "Visual Studio 2022"; Action = {
    #    winget install --id Microsoft.VisualStudio.2022.Enterprise -e --accept-package-agreements --accept-source-agreements
    #}},
    @{ Name = "ProcMon"; Action = {
        winget install --id Microsoft.Sysinternals.ProcessMonitor -e --accept-package-agreements --accept-source-agreements
    }},
    #@{ Name = "GitHub Desktop"; Action = {
    #    winget install --id GitHub.GitHubDesktop -e --accept-package-agreements --accept-source-agreements
    #}},
    #@{ Name = "Windows App"; Action = {
    #    winget install --id Microsoft.WindowsApp -e --accept-package-agreements --accept-source-agreements
    #}},
    @{ Name = "WhatSprintIsIt"; Action = {
        winget install --id nikolapeja6.WhatSprintIsItWallpaper
    }},
    @{ Name = "Restart Windows in 5 minutes"; Action = {
        shutdown /r /t 300
    }}
)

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
Show-ProgressBar -ActivityId 1 -Activity "Setting up environment" -Status "Completed" -PercentComplete 100
