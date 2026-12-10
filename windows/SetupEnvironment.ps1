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

function Uninstall-WingetPackage {
    param (
        [string]$PackageId
    )

    $listOutput = @(
        & winget.exe list --id $PackageId -e --accept-source-agreements --disable-interactivity 2>&1
    )
    $listExitCode = $LASTEXITCODE

    if ($listExitCode -eq 0x8A150014) {
        $script:LASTEXITCODE = 0
        return $false
    }

    if ($listExitCode -ne 0) {
        $details = @($listOutput | Select-Object -Last 3) -join " "
        throw "Failed to check Winget package '$PackageId' (exit code $listExitCode). $details"
    }

    $uninstallOutput = @(
        & winget.exe uninstall --id $PackageId -e --silent --disable-interactivity 2>&1
    )
    $uninstallExitCode = $LASTEXITCODE
    if ($uninstallExitCode -ne 0) {
        $details = @($uninstallOutput | Select-Object -Last 3) -join " "
        throw "Failed to uninstall Winget package '$PackageId' (exit code $uninstallExitCode). $details"
    }

    $script:LASTEXITCODE = 0
    return $true
}

function Remove-WindowsApp {
    param (
        [string]$PackageName,
        [string]$DisplayName,
        [bool]$ReportMissing = $true
    )

    $installedPackages = @(Get-AppxPackage -AllUsers -Name $PackageName)

    if ($installedPackages.Count -eq 0) {
        if ($ReportMissing) {
            Write-Host "$DisplayName is not installed."
        }
        return $false
    }

    foreach ($package in $installedPackages) {
        Remove-AppxPackage -Package $package.PackageFullName -AllUsers
    }

    return $true
}

function Remove-MicrosoftCopilot {
    $removed = Uninstall-WingetPackage -PackageId "Microsoft.Copilot"
    if (-not $removed) {
        $removed = Uninstall-WingetPackage -PackageId "XP9CXNGPPJ97XX"
    }
    if (-not $removed) {
        $removed = Remove-WindowsApp -PackageName "Microsoft.Copilot" -DisplayName "Microsoft Copilot" -ReportMissing $false
    }

    if (-not $removed) {
        Write-Host "Microsoft Copilot is not installed."
    }
}

function Remove-WindowsMediaPlayer {
    $removed = Uninstall-WingetPackage -PackageId "9WZDNCRFJ3PT"
    if (-not $removed) {
        $removed = Remove-WindowsApp -PackageName "Microsoft.ZuneMusic" -DisplayName "Windows Media Player" -ReportMissing $false
    }

    $mediaPlayerCapabilities = @(
        Get-WindowsCapability -Online |
            Where-Object {
                $_.Name -like "Media.WindowsMediaPlayer*" -and
                $_.State -eq "Installed"
            }
    )
    if ($mediaPlayerCapabilities.Count -gt 0) {
        foreach ($capability in $mediaPlayerCapabilities) {
            Remove-WindowsCapability -Online -Name $capability.Name | Out-Null
        }
        $removed = $true
    }
    else {
        $mediaPlayerFeatures = @(
            Get-WindowsOptionalFeature -Online |
                Where-Object {
                    $_.FeatureName -eq "WindowsMediaPlayer" -and
                    $_.State -eq "Enabled"
                }
        )
        foreach ($feature in $mediaPlayerFeatures) {
            Disable-WindowsOptionalFeature -Online -FeatureName $feature.FeatureName -NoRestart | Out-Null
            $removed = $true
        }
    }

    if (-not $removed) {
        Write-Host "Windows Media Player is not installed."
    }
}

function Initialize-TaskbarPinManager {
    if (-not ("EnvironmentSetup.TaskbarPinManager" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace EnvironmentSetup
{
    public static class TaskbarPinManager
    {
        private static readonly Guid TaskbandPinClassId =
            new Guid("90AA3A4E-1CBA-4233-B8BB-535773D48449");
        private static readonly Guid PinnedListInterfaceId =
            new Guid("0DD79AE2-D156-45D4-9EEB-3B549769E940");

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EnumObjectsDelegate(IntPtr instance, out IntPtr enumIdList);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EnumNextDelegate(
            IntPtr instance,
            uint itemCount,
            out IntPtr itemIdList,
            out uint fetched);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ModifyDelegate(
            IntPtr instance,
            IntPtr unpin,
            IntPtr pin,
            int caller);

        [DllImport("ole32.dll")]
        private static extern int CoCreateInstance(
            ref Guid classId,
            IntPtr outer,
            uint context,
            ref Guid interfaceId,
            out IntPtr instance);

        [DllImport("ole32.dll")]
        private static extern void CoTaskMemFree(IntPtr pointer);

        [DllImport("shell32.dll")]
        private static extern int SHGetNameFromIDList(
            IntPtr itemIdList,
            uint displayNameType,
            out IntPtr name);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SHParseDisplayName(
            string name,
            IntPtr bindingContext,
            out IntPtr itemIdList,
            uint attributesIn,
            out uint attributesOut);

        public static bool IsPinned(string itemIdentity)
        {
            return FindAndOptionallyUnpin(itemIdentity, false);
        }

        public static bool Unpin(string itemIdentity)
        {
            return FindAndOptionallyUnpin(itemIdentity, true);
        }

        public static void PinShortcut(string shortcutPath)
        {
            IntPtr pinnedList = IntPtr.Zero;
            IntPtr itemIdList = IntPtr.Zero;
            uint attributes;

            int result = SHParseDisplayName(
                shortcutPath,
                IntPtr.Zero,
                out itemIdList,
                0,
                out attributes);
            if (result < 0 || itemIdList == IntPtr.Zero)
            {
                Marshal.ThrowExceptionForHR(result);
            }

            Guid classId = TaskbandPinClassId;
            Guid interfaceId = PinnedListInterfaceId;
            try
            {
                result = CoCreateInstance(
                    ref classId,
                    IntPtr.Zero,
                    0x17,
                    ref interfaceId,
                    out pinnedList);
                if (result < 0 || pinnedList == IntPtr.Zero)
                {
                    Marshal.ThrowExceptionForHR(result);
                }

                IntPtr pinnedListVtable = Marshal.ReadIntPtr(pinnedList);
                ModifyDelegate modify = (ModifyDelegate)Marshal.GetDelegateForFunctionPointer(
                    Marshal.ReadIntPtr(pinnedListVtable, 16 * IntPtr.Size),
                    typeof(ModifyDelegate));

                result = modify(
                    pinnedList,
                    IntPtr.Zero,
                    itemIdList,
                    int.MaxValue);
                if (result < 0)
                {
                    Marshal.ThrowExceptionForHR(result);
                }
            }
            finally
            {
                if (pinnedList != IntPtr.Zero)
                {
                    Marshal.Release(pinnedList);
                }
                CoTaskMemFree(itemIdList);
            }
        }

        private static bool FindAndOptionallyUnpin(string itemIdentity, bool unpin)
        {
            IntPtr pinnedList = IntPtr.Zero;
            IntPtr enumerator = IntPtr.Zero;
            Guid classId = TaskbandPinClassId;
            Guid interfaceId = PinnedListInterfaceId;

            int result = CoCreateInstance(
                ref classId,
                IntPtr.Zero,
                0x17,
                ref interfaceId,
                out pinnedList);
            if (result < 0 || pinnedList == IntPtr.Zero)
            {
                Marshal.ThrowExceptionForHR(result);
            }

            try
            {
                IntPtr pinnedListVtable = Marshal.ReadIntPtr(pinnedList);
                EnumObjectsDelegate enumObjects = (EnumObjectsDelegate)Marshal.GetDelegateForFunctionPointer(
                    Marshal.ReadIntPtr(pinnedListVtable, 3 * IntPtr.Size),
                    typeof(EnumObjectsDelegate));
                ModifyDelegate modify = (ModifyDelegate)Marshal.GetDelegateForFunctionPointer(
                    Marshal.ReadIntPtr(pinnedListVtable, 16 * IntPtr.Size),
                    typeof(ModifyDelegate));

                result = enumObjects(pinnedList, out enumerator);
                if (result < 0)
                {
                    Marshal.ThrowExceptionForHR(result);
                }
                if (enumerator == IntPtr.Zero)
                {
                    return false;
                }

                IntPtr enumeratorVtable = Marshal.ReadIntPtr(enumerator);
                EnumNextDelegate next = (EnumNextDelegate)Marshal.GetDelegateForFunctionPointer(
                    Marshal.ReadIntPtr(enumeratorVtable, 3 * IntPtr.Size),
                    typeof(EnumNextDelegate));

                while (true)
                {
                    IntPtr itemIdList;
                    uint fetched;
                    result = next(enumerator, 1, out itemIdList, out fetched);
                    if (result != 0 || fetched == 0 || itemIdList == IntPtr.Zero)
                    {
                        break;
                    }

                    try
                    {
                        string parsingName = GetName(itemIdList, 0x80028000);
                        string filePath = GetName(itemIdList, 0x80058000);
                        if (MatchesIdentity(parsingName, itemIdentity) ||
                            MatchesIdentity(filePath, itemIdentity))
                        {
                            if (unpin)
                            {
                                result = modify(
                                    pinnedList,
                                    itemIdList,
                                    IntPtr.Zero,
                                    int.MaxValue);
                                if (result < 0)
                                {
                                    Marshal.ThrowExceptionForHR(result);
                                }
                            }
                            return true;
                        }
                    }
                    finally
                    {
                        CoTaskMemFree(itemIdList);
                    }
                }

                return false;
            }
            finally
            {
                if (enumerator != IntPtr.Zero)
                {
                    Marshal.Release(enumerator);
                }
                if (pinnedList != IntPtr.Zero)
                {
                    Marshal.Release(pinnedList);
                }
            }
        }

        private static bool MatchesIdentity(string value, string itemIdentity)
        {
            return value != null &&
                value.EndsWith(itemIdentity, StringComparison.OrdinalIgnoreCase);
        }

        private static string GetName(IntPtr itemIdList, uint displayNameType)
        {
            IntPtr namePointer;
            int result = SHGetNameFromIDList(
                itemIdList,
                displayNameType,
                out namePointer);
            if (result < 0 || namePointer == IntPtr.Zero)
            {
                return null;
            }

            try
            {
                return Marshal.PtrToStringUni(namePointer);
            }
            finally
            {
                CoTaskMemFree(namePointer);
            }
        }
    }
}
"@
    }
}

function Unpin-TaskbarApp {
    param (
        [string]$AppUserModelId,
        [string]$DisplayName
    )

    Initialize-TaskbarPinManager
    if (-not [EnvironmentSetup.TaskbarPinManager]::Unpin($AppUserModelId)) {
        Write-Host "$DisplayName is not pinned to the taskbar."
    }
}

function Pin-TaskbarShortcut {
    param (
        [string]$ShortcutName,
        [string]$DisplayName
    )

    $shortcutPath = @(
        Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\$ShortcutName"
        Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$ShortcutName"
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    if (-not $shortcutPath) {
        throw "The $DisplayName Start Menu shortcut was not found."
    }

    Initialize-TaskbarPinManager
    if ([EnvironmentSetup.TaskbarPinManager]::IsPinned($shortcutPath)) {
        Write-Host "$DisplayName is already pinned to the taskbar."
        return
    }

    [EnvironmentSetup.TaskbarPinManager]::PinShortcut($shortcutPath)
}

function Notify-WindowsSettingChange {
    param (
        [string]$SettingName,
        [bool]$PolicyChange = $false
    )

    if (-not ("EnvironmentSetup.NativeMethods" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace EnvironmentSetup
{
    public static class NativeMethods
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool SendNotifyMessage(
            IntPtr hWnd,
            uint message,
            UIntPtr wParam,
            string lParam);

        public static bool NotifySettingChange(string settingName, bool policyChange)
        {
            return SendNotifyMessage(
                new IntPtr(0xffff),
                0x001a,
                new UIntPtr(policyChange ? 1u : 0u),
                settingName);
        }
    }
}
"@
    }

    if (-not [EnvironmentSetup.NativeMethods]::NotifySettingChange($SettingName, $PolicyChange)) {
        $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "Failed to notify Windows about the '$SettingName' setting change (error code $errorCode)."
    }
}

function Restart-WindowsExplorer {
    $currentSessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $explorerProcesses = @(
        Get-Process -Name explorer -ErrorAction SilentlyContinue |
            Where-Object { $_.SessionId -eq $currentSessionId }
    )

    foreach ($process in $explorerProcesses) {
        Stop-Process -Id $process.Id -Force
    }

    if ($explorerProcesses.Count -gt 0) {
        Start-Sleep -Milliseconds 750
    }

    $restartedExplorer = @(
        Get-Process -Name explorer -ErrorAction SilentlyContinue |
            Where-Object { $_.SessionId -eq $currentSessionId }
    )
    if ($restartedExplorer.Count -eq 0) {
        Start-Process -FilePath "$env:WINDIR\explorer.exe"
        Start-Sleep -Milliseconds 750
    }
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
            $selectedByDefault = -not $_.ContainsKey("SelectedByDefault") -or $_.SelectedByDefault
            $selectedByDefault -and -not ($_.ContainsKey("Installed") -and $_.Installed)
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
        Write-Host "Showing $($topIndex + 1)-$($lastVisibleIndex + 1) of $($visibleEntries.Count) visible options. Selected tasks: $(@($selected | Where-Object { $_ }).Count)."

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
    @{ Name = "Uninstall apps - Microsoft Copilot"; Group = "Windows settings"; Subgroup = "Uninstall apps"; SubgroupCollapsedByDefault = $true; Action = {
        Remove-MicrosoftCopilot
    }},
    @{ Name = "Uninstall apps - Windows Media Player"; Group = "Windows settings"; Subgroup = "Uninstall apps"; Action = {
        Remove-WindowsMediaPlayer
    }},
    @{ Name = "Uninstall apps - Microsoft News"; Group = "Windows settings"; Subgroup = "Uninstall apps"; Action = {
        [void](Remove-WindowsApp -PackageName "Microsoft.BingNews" -DisplayName "Microsoft News")
    }},
    @{ Name = "Uninstall apps - Power Automate"; Group = "Windows settings"; Subgroup = "Uninstall apps"; Action = {
        [void](Remove-WindowsApp -PackageName "Microsoft.PowerAutomateDesktop" -DisplayName "Power Automate")
    }},
    @{ Name = "Uninstall apps - Microsoft Solitaire Collection"; Group = "Windows settings"; Subgroup = "Uninstall apps"; Action = {
        [void](Remove-WindowsApp -PackageName "Microsoft.MicrosoftSolitaireCollection" -DisplayName "Microsoft Solitaire Collection")
    }},
    @{ Name = "Uninstall apps - Microsoft Sticky Notes"; Group = "Windows settings"; Subgroup = "Uninstall apps"; Action = {
        [void](Remove-WindowsApp -PackageName "Microsoft.MicrosoftStickyNotes" -DisplayName "Microsoft Sticky Notes")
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
    @{ Name = "Windows Taskbar - hide search, task view, chat, widgets"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "ShowTaskViewButton" -Value 0
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "TaskbarDa" -Value 0 -Type DWord -Force
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Search" -Name "SearchBoxTaskbarMode" -Value 0 -Type DWord -Force
        Notify-WindowsSettingChange -SettingName "TraySettings"
        Restart-WindowsExplorer
        Unpin-TaskbarApp -AppUserModelId "Microsoft.WindowsStore_8wekyb3d8bbwe!App" -DisplayName "Microsoft Store"
    }},
    @{ Name = "Hide desktop icons"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "HideIcons" -Value 1 -Type DWord -Force
        Restart-WindowsExplorer
    }},
    @{ Name = "Enable Hyper-V"; Group = "Windows settings"; SelectedByDefault = $false; Action = {
        Enable-WindowsOptionalFeature -Online -FeatureName "Microsoft-Hyper-V" -All -NoRestart | Out-Null
    }},
    @{ Name = "Enable Windows long paths"; Group = "Windows settings"; Action = {
        Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem" -Name "LongPathsEnabled" -Value 1 -Type DWord -Force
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
    @{ Name = "Obsidian"; Group = "General Apps"; WingetId = "Obsidian.Obsidian"; Action = {
        winget install --id Obsidian.Obsidian -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Adobe Acrobat Reader"; Group = "General Apps"; WingetId = "Adobe.Acrobat.Reader.64-bit"; Action = {
        winget install --id Adobe.Acrobat.Reader.64-bit -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Brave"; Group = "General Apps"; WingetId = "Brave.Brave"; SelectedByDefault = $false; Action = {
        winget install --id Brave.Brave -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Inkscape"; Group = "General Apps"; WingetId = "Inkscape.Inkscape"; SelectedByDefault = $false; Action = {
        winget install --id Inkscape.Inkscape -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "GIMP"; Group = "General Apps"; WingetId = "GIMP.GIMP.3"; SelectedByDefault = $false; Action = {
        winget install --id GIMP.GIMP.3 -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "WhatsApp"; Group = "Social Apps"; WingetId = "9NKSQGP7F2NH"; Action = {
        winget install --id 9NKSQGP7F2NH -e --source msstore --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Viber"; Group = "Social Apps"; WingetId = "Rakuten.Viber"; Action = {
        winget install --id Rakuten.Viber -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Discord"; Group = "Social Apps"; WingetId = "Discord.Discord"; Action = {
        winget install --id Discord.Discord -e --accept-package-agreements --accept-source-agreements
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
    @{ Name = "GitHub Copilot"; Group = "Dev Apps"; WingetId = "GitHub.CopilotApp"; Action = {
        winget install --id GitHub.CopilotApp -e --accept-package-agreements --accept-source-agreements
        Pin-TaskbarShortcut -ShortcutName "GitHub Copilot.lnk" -DisplayName "GitHub Copilot"
    }},
    @{ Name = "VS Code"; Group = "Dev Apps"; WingetId = "Microsoft.VisualStudioCode"; Action = {
        winget install --id Microsoft.VisualStudioCode -e --scope machine --accept-package-agreements --accept-source-agreements --override '/SILENT /mergetasks="!runcode,addcontextmenufiles,addcontextmenufolders"'
    }},
    @{ Name = "Visual Studio Enterprise 2026"; Group = "Dev Apps"; WingetId = "Microsoft.VisualStudio.Enterprise"; SelectedByDefault = $false; Action = {
        winget install --id Microsoft.VisualStudio.Enterprise -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "Raspberry Pi Imager"; Group = "Dev Apps"; WingetId = "RaspberryPiFoundation.RaspberryPiImager"; SelectedByDefault = $false; Action = {
        winget install --id RaspberryPiFoundation.RaspberryPiImager -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "SQL Server Management Studio 21"; Group = "Dev Apps"; WingetId = "Microsoft.SQLServerManagementStudio.21"; SelectedByDefault = $false; Action = {
        winget install --id Microsoft.SQLServerManagementStudio.21 -e --accept-package-agreements --accept-source-agreements
    }},
    @{ Name = "LINQPad 9"; Group = "Dev Apps"; WingetId = "LINQPad.LINQPad.9"; Action = {
        winget install --id LINQPad.LINQPad.9 -e --accept-package-agreements --accept-source-agreements
    }},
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

$setupIssues = @()
$wingetTasks = @($tasks | Where-Object { $_.ContainsKey("WingetId") })
$wingetCommand = Get-Command winget.exe -ErrorAction SilentlyContinue
if ($wingetCommand) {
    Write-Host "Checking installed applications..." -ForegroundColor Cyan
    try {
        $installedWingetPackageIds = Get-WingetInstalledPackageIds -PackageIds @(
            $wingetTasks | ForEach-Object { $_.WingetId }
        )
        foreach ($task in $wingetTasks) {
            $task["Installed"] = $installedWingetPackageIds.ContainsKey($task.WingetId)
        }
    }
    catch {
        $setupIssues += [pscustomobject]@{
            Task = "Installed application detection"
            Message = $_.Exception.Message
        }
    }
}
else {
    $setupIssues += [pscustomobject]@{
        Task = "Installed application detection"
        Message = "Winget was not found. Application installation status could not be detected."
    }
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
    try {
        $LASTEXITCODE = 0
        & $task.Action
        if ($LASTEXITCODE -ne 0) {
            throw "A command exited with code $LASTEXITCODE."
        }
    }
    catch {
        $setupIssues += [pscustomobject]@{
            Task = $task.Name
            Message = $_.Exception.Message
        }
    }
}
Write-Progress -Id 1 -Activity "Setting up environment" -Completed

if ($setupIssues.Count -gt 0) {
    Write-Host ""
    Write-Host "Setup completed with issues:" -ForegroundColor Yellow
    foreach ($issue in $setupIssues) {
        Write-Host "  - $($issue.Task): $($issue.Message)" -ForegroundColor Yellow
    }
    Write-Host ""
}
else {
    Write-Host "Setup completed successfully." -ForegroundColor Green
    Write-Host ""
}

$restartResponse = Read-Host "Restart Windows now? [y/N]"
if ($restartResponse -match "^(?i:y|yes)$") {
    shutdown /r /t 0
}
else {
    Write-Host "Restart skipped."
}
