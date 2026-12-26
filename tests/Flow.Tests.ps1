Import-Module (Join-Path $PSScriptRoot '../src/AutodeskCleaner.psm1') -Force

$script:t8OriginalRemnant = (Get-Command Get-AdskRemnant -Module AutodeskCleaner).ScriptBlock

Describe 'T4 flow contract' {
    BeforeEach {
        $global:FlowPackages = @(
            [pscustomobject]@{ Group = 'Revit'; Year = 2024; DisplayName = 'Revit 2024'; InstallLocation = 'C:\Autodesk\Revit 2024' },
            [pscustomobject]@{ Group = 'Revit'; Year = 2025; DisplayName = 'Revit 2025'; InstallLocation = 'C:\Autodesk\Revit 2025' })
        $global:FlowRemaining = @()
        $global:FlowKept = @()
        $global:FlowStatuses = @('Succeeded', 'Succeeded')
        $global:FlowReads = 0
        $global:FlowFailed = @()
        $global:FlowShared = $false
        $global:FlowReboot = $false
        Mock Start-Transcript {} -ModuleName AutodeskCleaner
        Mock Stop-Transcript {} -ModuleName AutodeskCleaner
        Mock Read-Host { 'GO' } -ModuleName AutodeskCleaner
        Mock Get-AdskPackage { $global:FlowReads++; if ($global:FlowReads -eq 1) { $global:FlowPackages } else { $global:FlowRemaining } } -ModuleName AutodeskCleaner
        Mock New-AdskRemovalPlan {
            [pscustomobject]@{ Steps = @($global:FlowPackages | ForEach-Object { [pscustomobject]@{ Order = 1; Package = $_; Action = 'Uninstall'; Reason = 'test' } }); Kept = $global:FlowKept; Skipped = @(); SharedRemoved = $global:FlowShared }
        } -ModuleName AutodeskCleaner
        Mock Get-AdskProcessByPath { @() } -ModuleName AutodeskCleaner
        Mock Stop-AdskProcess {} -ModuleName AutodeskCleaner
        Mock Invoke-AdskRemovalPlan {
            $steps = @(for ($i = 0; $i -lt $Plan.Steps.Count; $i++) {
                [pscustomobject]@{ Step = $Plan.Steps[$i]; Status = $global:FlowStatuses[$i] }
            })
            [pscustomobject]@{ FailedGroups = $global:FlowFailed; RebootRequired = $global:FlowReboot; Steps = $steps; Stopped = $false }
        } -ModuleName AutodeskCleaner
        Mock Get-AdskRemnant { [pscustomobject]@{ Path = 'C:\Autodesk\Revit 2024'; Kind = 'Folder'; Group = 'Revit'; Year = 2024 } } -ModuleName AutodeskCleaner
        Mock Invoke-AdskRemnantCleanup { [pscustomobject]@{ Action = 'DryRun' } } -ModuleName AutodeskCleaner
        Mock Test-AdskReinstallReadiness { @() } -ModuleName AutodeskCleaner
    }

    It '01 defaults both executors to DryRun and writes a summary' {
        $summary = Invoke-AdskCleanerFlow -Group Revit -LogRoot $TestDrive -Confirm { $true }
        Assert-MockCalled Invoke-AdskRemovalPlan -ModuleName AutodeskCleaner -Times 1 -Exactly -Scope It -ParameterFilter { $DryRun }
        Assert-MockCalled Invoke-AdskRemnantCleanup -ModuleName AutodeskCleaner -Times 1 -Exactly -Scope It -ParameterFilter { $DryRun }
        (Test-Path (Join-Path $summary.LogDir 'summary.txt')) | Should Be $true
    }
    It '02 aborts before uninstall or stopping a process when declined' {
        Mock Get-AdskProcessByPath { [pscustomobject]@{ Id = 123; Path = 'C:\Autodesk\Revit 2025\Revit.exe' } } -ModuleName AutodeskCleaner
        $summary = Invoke-AdskCleanerFlow -Group Revit -Execute -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Invoke-AdskRemovalPlan -ModuleName AutodeskCleaner -Times 0 -Exactly -Scope It
        Assert-MockCalled Stop-AdskProcess -ModuleName AutodeskCleaner -Times 0 -Exactly -Scope It
        ($null -eq $summary.Result) | Should Be $true
    }
    It '03 excludes failed group-year pairs from remnant selection' {
        $global:FlowFailed = @([pscustomobject]@{ Group = 'Revit'; Year = 2025 })
        $null = Invoke-AdskCleanerFlow -Group Revit -Execute -LogRoot $TestDrive -Confirm { $true }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Times 1 -Exactly -Scope It -ParameterFilter { @($Removed).Count -eq 1 -and $Removed[0].Year -eq 2024 -and $Removed[0].Group -eq 'Revit' -and @($RemovedPackages).Count -eq 1 -and $RemovedPackages[0].Year -eq 2024 }
    }
    It '04 enables infrastructure cleanup only after complete removal' {
        $global:FlowShared = $true
        $null = Invoke-AdskCleanerFlow -All -Execute -LogRoot $TestDrive -Confirm { $true }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Times 1 -Exactly -Scope It -ParameterFilter { $InfrastructureRemoved -and -not $Projection }
    }
    It '05 keeps infrastructure when any package remains' {
        $global:FlowShared = $true
        $global:FlowRemaining = @($global:FlowPackages[0])
        $null = Invoke-AdskCleanerFlow -All -Execute -LogRoot $TestDrive -Confirm { $true }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Times 1 -Exactly -Scope It -ParameterFilter { -not $InfrastructureRemoved }
    }
    It '06 does not clean remnants when declined' {
        $null = Invoke-AdskCleanerFlow -Group Revit -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Invoke-AdskRemnantCleanup -ModuleName AutodeskCleaner -Times 0 -Exactly -Scope It
    }
    It '07 preserves the executor reboot requirement' {
        $global:FlowReboot = $true
        (Invoke-AdskCleanerFlow -Group Revit -LogRoot $TestDrive -Confirm { $true }).RebootRequired | Should Be $true
    }
    It 'never stops a process during preview even when accepted' {
        Mock Get-AdskProcessByPath { [pscustomobject]@{ Id = 123; Path = 'C:\Autodesk\Revit 2025\Revit.exe' } } -ModuleName AutodeskCleaner
        $null = Invoke-AdskCleanerFlow -Group Revit -LogRoot $TestDrive -Confirm { $true }
        Assert-MockCalled Stop-AdskProcess -ModuleName AutodeskCleaner -Times 0 -Exactly -Scope It
    }
}

Describe 'T6 flow path and remnant scope' {
    BeforeEach {
        $global:T6Packages = @(
            [pscustomobject]@{ Group = 'Revit'; Year = 2025; DisplayName = 'Autodesk Revit 2025'; InstallLocation = 'D:\Program Files\Autodesk' },
            [pscustomobject]@{ Group = 'Revit'; Year = 2025; DisplayName = 'Revit 2025'; InstallLocation = 'D:\Program Files\Autodesk\\Revit 2025\' })
        $global:T6Kept = @()
        $global:T6Failed = @()
        $global:T6Statuses = @('Succeeded', 'AlreadyGone')
        Mock Start-Transcript {} -ModuleName AutodeskCleaner
        Mock Stop-Transcript {} -ModuleName AutodeskCleaner
        Mock Read-Host { 'GO' } -ModuleName AutodeskCleaner
        Mock Get-AdskPackage { $global:T6Packages } -ModuleName AutodeskCleaner
        Mock New-AdskRemovalPlan {
            [pscustomobject]@{ Steps = @($global:T6Packages | ForEach-Object { [pscustomobject]@{ Order = 1; Package = $_; Action = 'Uninstall'; Reason = 'test' } }); Kept = $global:T6Kept; Skipped = @(); SharedRemoved = $false }
        } -ModuleName AutodeskCleaner
        Mock Get-AdskProcessByPath { @() } -ModuleName AutodeskCleaner
        Mock Invoke-AdskRemovalPlan {
            $steps = @(for ($i = 0; $i -lt $Plan.Steps.Count; $i++) {
                [pscustomobject]@{ Step = $Plan.Steps[$i]; Status = $global:T6Statuses[$i] }
            })
            [pscustomobject]@{ Steps = $steps; FailedGroups = $global:T6Failed; Stopped = $false; RebootRequired = $false }
        } -ModuleName AutodeskCleaner
        Mock Get-AdskRemnant { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskReinstallReadiness { @() } -ModuleName AutodeskCleaner
    }

    It 'probes only the normalized product folder, deduplicated, never the root' {
        $global:T6Packages += [pscustomobject]@{ Group = 'Revit'; Year = 2025; DisplayName = 'duplicate'; InstallLocation = ' D:\Program Files\Autodesk\Revit 2025\ ' }
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Path -eq 'D:\Program Files\Autodesk\Revit 2025' }
    }

    It 'never looks for processes to close under a shared install location' {
        foreach ($location in @('D:\Apps', 'D:\Projects', 'C:\Windows')) {
            $global:T6Packages[1].InstallLocation = $location
            $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -LogRoot $TestDrive -Confirm { $false }
        }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }

    It 'never probes an equal kept location or its parent' {
        $global:T6Packages[1].InstallLocation = 'D:\Program Files\Autodesk\Revit 2024\'
        foreach ($location in @('D:\Program Files\Autodesk\\Revit 2024\', 'D:\Program Files\Autodesk\Revit 2024\AddIns\X\')) {
            $global:T6Kept = @([pscustomobject]@{ Package = [pscustomobject]@{ InstallLocation = $location }; Reason = 'kept' })
            $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -LogRoot $TestDrive -Confirm { $false }
        }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }

    It 'ignores a kept Autodesk root and still prompts for the selected product process' {
        $global:T6Kept = @([pscustomobject]@{ Package = [pscustomobject]@{ Group = 'Revit'; Year = 2024; InstallLocation = 'D:\Program Files\Autodesk\\' }; Reason = 'kept' })
        $global:T6ConfirmSeen = $false
        Mock Get-AdskProcessByPath { [pscustomobject]@{ Id = 123; Path = 'D:\Program Files\Autodesk\Revit 2025\Revit.exe' } } -ModuleName AutodeskCleaner
        Mock Stop-AdskProcess {} -ModuleName AutodeskCleaner
        $summary = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -LogRoot $TestDrive -Confirm { $global:T6ConfirmSeen = $true; $false }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Path -eq 'D:\Program Files\Autodesk\Revit 2025' }
        $global:T6ConfirmSeen | Should Be $true
        ($null -eq $summary.Result) | Should Be $true
        Assert-MockCalled Invoke-AdskRemovalPlan -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
        Assert-MockCalled Stop-AdskProcess -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }

    It 'passes planned packages and the projected remaining inventory in preview' {
        $global:T6Kept = @([pscustomobject]@{ Package = [pscustomobject]@{ Group = 'Revit'; Year = 2024; InstallLocation = 'D:\Program Files\Autodesk\Revit 2024' }; Reason = 'kept' })
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter {
            @($RemovedPackages).Count -eq 2 -and @($Packages).Count -eq 1 -and $Packages[0].Year -eq 2024
        }
    }

    It 'passes succeeded and already-gone packages after execution' {
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { @($RemovedPackages).Count -eq 2 -and -not $Projection }
    }

    It 'excludes every package in a failed group even if its own step succeeded' {
        $global:T6Failed = @([pscustomobject]@{ Group = 'Revit'; Year = 2025 })
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { @($RemovedPackages).Count -eq 0 }
    }

    It 'excludes skipped, failed, timed-out and DryRun step statuses during execution' {
        foreach ($status in @('Skipped', 'Failed', 'TimedOut', 'DryRun')) {
            $global:T6Statuses = @($status, $status)
            $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $false }
        }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 4 -Exactly -ParameterFilter { @($RemovedPackages).Count -eq 0 }
    }
}

Describe 'T8 selected no-command packages in flow' {
    BeforeEach {
        $rows = Get-Content (Join-Path $PSScriptRoot 'fixtures/arp-host.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $global:T8Packages = @($rows | ForEach-Object { $_ } | ConvertTo-AdskPackage)
        $global:T8Remaining = @()
        $global:T8Reads = 0
        $global:T8Failed = @()
        $global:T8RemnantImplementation = $script:t8OriginalRemnant
        Mock Start-Transcript {} -ModuleName AutodeskCleaner
        Mock Stop-Transcript {} -ModuleName AutodeskCleaner
        Mock Read-Host { 'GO' } -ModuleName AutodeskCleaner
        Mock Get-AdskPackage {
            $global:T8Reads++
            if ($global:T8Reads -eq 1) { $global:T8Packages } else { $global:T8Remaining }
        } -ModuleName AutodeskCleaner
        Mock Get-AdskProcessByPath { @() } -ModuleName AutodeskCleaner
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        # Pester 3 keeps It-defined mocks in the Describe scope; restore the real selection on every case.
        Mock Get-AdskRemnant {
            & $global:T8RemnantImplementation -Packages $Packages -Removed $Removed -RemovedPackages $RemovedPackages -IncludeUserData:$IncludeUserData -InfrastructureRemoved:$InfrastructureRemoved
        } -ModuleName AutodeskCleaner
        Mock Invoke-AdskRemovalPlan {
            [pscustomobject]@{
                Steps = @($Plan.Steps | ForEach-Object { [pscustomobject]@{ Step = $_; Status = 'Succeeded' } })
                FailedGroups = $global:T8Failed; Stopped = $false; RebootRequired = $false
            }
        } -ModuleName AutodeskCleaner
        Mock Test-AdskReinstallReadiness { @() } -ModuleName AutodeskCleaner
    }

    It 'probes AutoCAD from skipped registrations and never probes the Autodesk root or Revit' {
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024' }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly -ParameterFilter { $Path -eq 'D:\Program Files\Autodesk' -or $Path -match 'Revit' }
    }

    It 'probes both skipped Navisworks product locations' {
        $null = Invoke-AdskCleanerFlow -Group Navisworks -Year 2024 -LogRoot $TestDrive -Confirm { $false }
        foreach ($folder in @('Navisworks Manage 2024', 'Navisworks Exporters 2024')) {
            Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Path -eq ('D:\Program Files\Autodesk\' + $folder) }
        }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly -ParameterFilter { $Path -eq 'D:\Program Files\Autodesk' -or $Path -match 'Revit' }
    }

    It 'passes a disappeared no-command registration as removed after execution' {
        Mock Get-AdskRemnant { @() } -ModuleName AutodeskCleaner
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -Execute -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter {
            -not $Projection -and @($RemovedPackages | Where-Object { $_.DisplayName -eq 'AutoCAD 2024 - English' -and $_.Kind -eq 'None' }).Count -eq 1
        }
    }

    It 'returns the disappeared AutoCAD registration install location as a remnant' {
        # Only AutoCAD is installed: a kept product of the same year without its own folder would hold this one back.
        $global:T8Packages = @($global:T8Packages | Where-Object Group -eq 'AutoCAD')
        $summary = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -Execute -LogRoot $TestDrive -Confirm { $false }
        @($summary.Remnants | Where-Object Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024').Count | Should Be 1
    }

    It 'keeps a no-command registration that survives a real uninstall' {
        $global:T8Remaining = @($global:T8Packages | Where-Object DisplayName -eq 'AutoCAD 2024 - English')
        $summary = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -Execute -LogRoot $TestDrive -Confirm { $false }
        @($summary.Remnants | Where-Object Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024').Count | Should Be 0
    }

    It 'projects selected no-command packages as removed in preview' {
        Mock Get-AdskRemnant { @() } -ModuleName AutodeskCleaner
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter {
            @($RemovedPackages | Where-Object DisplayName -eq 'AutoCAD 2024 - English').Count -eq 1 -and
            @($Packages | Where-Object DisplayName -eq 'AutoCAD 2024 - English').Count -eq 0
        }
    }

    It 'keeps failed group no-command registrations in preview' {
        $global:T8Failed = @([pscustomobject]@{ Group = 'AutoCAD'; Year = 2024 })
        Mock Get-AdskRemnant { @() } -ModuleName AutodeskCleaner
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskRemnant -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter {
            @($RemovedPackages | Where-Object DisplayName -eq 'AutoCAD 2024 - English').Count -eq 0 -and
            @($Packages | Where-Object DisplayName -eq 'AutoCAD 2024 - English').Count -eq 1
        }
    }

    It 'does not probe a skipped location shared with a kept package or its parent' {
        $global:T8Packages += [pscustomobject]@{ Id = 'kept-child'; DisplayName = 'Other product'; Kind = 'MSI'; Group = 'Other'; Year = 2025; Role = 'Main'; ThirdParty = $false; InstallLocation = 'D:\Program Files\Autodesk\AutoCAD 2024\AddIns\X' }
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Get-AdskProcessByPath -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly -ParameterFilter { $Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024' }
    }

    It 'prints skipped display names and reasons to the host' {
        Mock Write-Host {} -ModuleName AutodeskCleaner
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -LogRoot $TestDrive -Confirm { $false }
        Assert-MockCalled Write-Host -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Object -like '*AutoCAD 2024 - English*No uninstall command*' }
    }
}

Describe 'Preview of products that must be removed by hand' {
    BeforeEach {
        foreach ($name in @('Invoke-AdskProcess', 'Stop-AdskProcess', 'Move-AdskItem', 'Remove-AdskRegistryKey', 'Export-AdskRegistryKey')) {
            Mock $name { throw 'unexpected change' } -ModuleName AutodeskCleaner
        }
        $global:HostLines = @()
        Mock Write-Host { $global:HostLines += [string]$Object } -ModuleName AutodeskCleaner
        Mock Start-Transcript {} -ModuleName AutodeskCleaner
        Mock Stop-Transcript {} -ModuleName AutodeskCleaner
        Mock Get-AdskProcessByPath { @() } -ModuleName AutodeskCleaner
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        Mock Test-AdskReinstallReadiness { @() } -ModuleName AutodeskCleaner
        Mock Get-AdskRegistryRows {
            foreach ($entry in @(@('p1', 'Autodesk Inventor 2025', 'C:\Program Files\Autodesk\Inventor 2025\setup.exe /uninstall', 'C:\Program Files\Autodesk\Inventor 2025'),
                @('p2', 'Autodesk Licensing', 'C:\Program Files\Autodesk\AdODIS\V1\Installer.exe -i uninstall', $null))) {
                [pscustomobject]@{ Hive = 'HKLM'; View = '64'; KeyName = $entry[0]; DisplayName = $entry[1]; DisplayVersion = '1'; Publisher = 'Autodesk'
                    UninstallString = $entry[2]; QuietUninstallString = $null; SystemComponent = $null; WindowsInstaller = $null; InstallLocation = $entry[3]; ParentKeyName = $null }
            }
        } -ModuleName AutodeskCleaner
    }

    It 'says that Licensing, ODIS and shared components stay, and keeps the product folder' {
        $summary = Invoke-AdskCleanerFlow -All -LogRoot $TestDrive -Confirm { $true }
        @($global:HostLines | Where-Object { $_ -match 'Licensing/ODIS' -and $_ -match 'Autodesk Inventor 2025' }).Count | Should Be 1
        $summary.Plan.SharedRemoved | Should Be $false
        @($summary.Plan.Steps).Count | Should Be 0
        @($summary.Remnants).Count | Should Be 0
        (Get-Content (Join-Path $summary.LogDir 'summary.txt') -Raw -Encoding UTF8) | Should Match 'SharedBlockedBy: Autodesk Inventor 2025'
    }
}

Describe 'The full plan is shown before GO' {
    BeforeEach {
        foreach ($name in @('Remove-AdskRegistryKey', 'Export-AdskRegistryKey')) { Mock $name { throw 'unexpected change' } -ModuleName AutodeskCleaner }
        $global:GoEvents = @()
        $global:GoAnswer = 'GO'
        $global:GoRows = @(foreach ($entry in @(
            @('p1', 'Autodesk Revit 2025', 'MsiExec.exe /X{00000001-0000-4000-8000-000000000001}', 'D:\Program Files\Autodesk\Revit 2025\'),
            @('p2', ('Sample add-on with a very long name ' + ('x' * 180) + ' for Revit 2025'), 'MsiExec.exe /X{00000002-0000-4000-8000-000000000002}', $null),
            @('p3', 'Autodesk Revit 2025 Manual Tool', 'C:\Tool\setup.exe', $null),
            @('p4', 'Autodesk Navisworks Manage 2024', 'MsiExec.exe /X{00000004-0000-4000-8000-000000000004}', 'D:\Program Files\Autodesk\Navisworks Manage 2024'))) {
            [pscustomobject]@{ Hive = 'HKLM'; View = '64'; KeyName = $entry[0]; DisplayName = $entry[1]; DisplayVersion = '1'; Publisher = 'Autodesk'
                UninstallString = $entry[2]; QuietUninstallString = $null; SystemComponent = $null; WindowsInstaller = $null; InstallLocation = $entry[3]; ParentKeyName = $null }
        })
        $global:GoServices = @()
        $global:GoExtraProcess = $false
        $global:GoExistingPaths = @('D:\Program Files\Autodesk\Revit 2025')
        Mock Write-Host { $global:GoEvents += "print $Object" } -ModuleName AutodeskCleaner
        Mock Read-Host { $global:GoEvents += 'ask GO'; $global:GoAnswer } -ModuleName AutodeskCleaner
        Mock Start-Transcript {} -ModuleName AutodeskCleaner
        Mock Stop-Transcript {} -ModuleName AutodeskCleaner
        Mock Get-AdskRegistryRows { $global:GoRows } -ModuleName AutodeskCleaner
        Mock Get-AdskService { $global:GoServices } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $global:GoExistingPaths -contains $Path } -ModuleName AutodeskCleaner
        Mock Test-AdskMsiBusy { $false } -ModuleName AutodeskCleaner
        Mock Test-AdskReinstallReadiness { $global:GoEvents += 'readiness' } -ModuleName AutodeskCleaner
        Mock Get-AdskProcessByPath {
            [pscustomobject]@{ Id = 11; Path = "$Path\Revit.exe" }
            if ($global:GoExtraProcess -and $global:GoEvents -contains 'ask GO') { [pscustomobject]@{ Id = 12; Path = "$Path\Late.exe" } }
        } -ModuleName AutodeskCleaner
        Mock Stop-AdskProcess { $global:GoEvents += "stop $Id" } -ModuleName AutodeskCleaner
        Mock Invoke-AdskProcess {
            $global:GoEvents += "run $Arguments"
            $global:GoRows = @($global:GoRows | Where-Object { -not $Arguments.Contains($_.UninstallString.Substring($_.UninstallString.IndexOf('X') + 1)) })
            $global:GoServices = @()
            [pscustomobject]@{ ExitCode = 0; TimedOut = $false }
        } -ModuleName AutodeskCleaner
        Mock New-AdskDirectory { if ($Path -like "$TestDrive*") { New-Item -Path $Path -ItemType Directory -Force } } -ModuleName AutodeskCleaner
        Mock Move-AdskItem { $global:GoEvents += "move $Path" } -ModuleName AutodeskCleaner
        function Get-BeforeGo { @($global:GoEvents)[0..([array]::IndexOf($global:GoEvents, 'ask GO'))] }
    }

    It 'prints steps, kept, skipped, processes and folders in full, then asks, then runs' {
        $rows = $global:GoRows
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $true }
        @($global:GoEvents | Where-Object { $_ -eq 'ask GO' }).Count | Should Be 1
        $before = Get-BeforeGo
        foreach ($text in @($rows.DisplayName) + @('D:\Program Files\Autodesk\Revit 2025\Revit.exe')) {
            if (-not @($before | Where-Object { $_.Contains($text) }).Count) { throw "Not shown before GO: $text" }
        }
        @($before | Where-Object { $_ -match 'D:\\Program Files\\Autodesk\\Revit 2025( |$)' }).Count | Should Be 1
        @($before | Where-Object { $_ -match '^(run|stop|move) ' }).Count | Should Be 0
        @($global:GoEvents | Where-Object { $_ -match '^stop ' }).Count | Should Be 1
        @($global:GoEvents | Where-Object { $_ -eq 'move D:\Program Files\Autodesk\Revit 2025' }).Count | Should Be 0
    }

    It 'runs exactly the printed steps in the printed order' {
        $summary = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $true }
        $printed = @(Get-BeforeGo | Where-Object { $_ -match '^print \d+\. Uninstall' })
        $printed.Count | Should Be 2
        $ran = @($global:GoEvents | Where-Object { $_ -match '^run ' })
        $ran.Count | Should Be 2
        for ($i = 0; $i -lt 2; $i++) {
            $printed[$i].Contains($summary.Plan.Steps[$i].Package.DisplayName) | Should Be $true
            $ran[$i].Contains($summary.Plan.Steps[$i].Package.ProductCode) | Should Be $true
        }
    }

    It 'changes nothing without the exact GO, even when every other question is answered yes' {
        foreach ($answer in @('go', '', 'y', 'GO ')) {
            $global:GoAnswer = $answer
            $global:GoEvents = @()
            $summary = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $true }
            ($null -eq $summary.Result) | Should Be $true
            @($global:GoEvents | Where-Object { $_ -eq 'ask GO' }).Count | Should Be 1
            @($global:GoEvents | Where-Object { $_ -match '^(run|stop|move) |^readiness' }).Count | Should Be 0
        }
    }

    It 'asks after the plan for -All as well' {
        $global:GoAnswer = 'no'
        $null = Invoke-AdskCleanerFlow -All -Execute -LogRoot $TestDrive -Confirm { $true }
        @(Get-BeforeGo | Where-Object { $_ -match '^print \d+\. Uninstall' }).Count | Should Be 3
        @(Get-BeforeGo | Where-Object { $_ -match 'Licensing/ODIS' }).Count | Should Be 1
        @($global:GoEvents | Where-Object { $_ -match '^run ' }).Count | Should Be 0
    }

    It 'never asks for GO in a preview' {
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -LogRoot $TestDrive -Confirm { $true }
        @($global:GoEvents | Where-Object { $_ -match '^(ask|run|stop|move) ' }).Count | Should Be 0
    }

    It 'closes only the processes that were listed' {
        $global:GoExtraProcess = $true
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $true }
        (@($global:GoEvents | Where-Object { $_ -match '^stop ' }) -join ',') | Should BeExactly 'stop 11'
    }

    It 'still offers to close Revit when another product of that year has no install folder' {
        $global:GoRows = @($global:GoRows | Where-Object KeyName -in @('p1', 'p4'))
        $global:GoRows[1].DisplayName = 'Autodesk Sample Viewer 2025'
        $global:GoRows[1].InstallLocation = 'D:\Program Files\Autodesk'
        $global:GoQuestions = @()
        $null = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { param($message) $global:GoQuestions += $message; $true }
        @(Get-BeforeGo | Where-Object { $_ -match 'Revit 2025\\Revit\.exe' }).Count | Should Be 1
        $global:GoQuestions.Count | Should BeGreaterThan 0
        @($global:GoEvents | Where-Object { $_ -eq 'stop 11' }).Count | Should Be 1
    }

    It 'lists but never closes a process in an AutoCAD folder that a kept Civil 3D may use' {
        $global:GoRows = @($global:GoRows | Where-Object KeyName -in @('p1', 'p4'))
        $global:GoRows[0].DisplayName = 'Autodesk AutoCAD 2024'
        $global:GoRows[0].InstallLocation = 'D:\Program Files\Autodesk\AutoCAD 2024'
        $global:GoRows[1].DisplayName = 'Autodesk Civil 3D 2024'
        $global:GoRows[1].InstallLocation = $null
        $null = Invoke-AdskCleanerFlow -Group AutoCAD -Year 2024 -Execute -LogRoot $TestDrive -Confirm { $true }
        @(Get-BeforeGo | Where-Object { $_ -match 'AutoCAD 2024\\Revit\.exe' }).Count | Should Be 1
        @(Get-BeforeGo | Where-Object { $_ -match 'Civil 3D 2024, which' }).Count | Should BeGreaterThan 0
        @($global:GoEvents | Where-Object { $_ -match '^(stop|move) ' }).Count | Should Be 0
        @($global:GoEvents | Where-Object { $_ -match '^run ' }).Count | Should Be 1
    }

    It 'moves a listed folder whose service went away and leaves a folder that was not listed' {
        $global:GoRows = @($global:GoRows | Where-Object KeyName -ne 'p3')
        $global:GoServices = @([pscustomobject]@{ Name = 'S'; PathName = '"D:\Program Files\Autodesk\Revit 2025\svc.exe"' })
        Mock Invoke-AdskRemovalPlan {
            $global:GoRows = @($global:GoRows | Where-Object KeyName -eq 'p4')
            $global:GoServices = @()
            $global:GoExistingPaths += "$env:ProgramData\Autodesk\RVT 2025"
            [pscustomobject]@{ Steps = @($Plan.Steps | ForEach-Object { [pscustomobject]@{ Step = $_; Status = 'Succeeded'; Reason = $null } }); FailedGroups = @(); Stopped = $false; RebootRequired = $false }
        } -ModuleName AutodeskCleaner
        $summary = Invoke-AdskCleanerFlow -Group Revit -Year 2025 -Execute -LogRoot $TestDrive -Confirm { $true }
        @(Get-BeforeGo | Where-Object { $_ -match 'Revit 2025 .*service' }).Count | Should Be 1
        (@($global:GoEvents | Where-Object { $_ -match '^move ' }) -join ',') | Should BeExactly 'move D:\Program Files\Autodesk\Revit 2025'
        @($summary.Held | Where-Object { $_.Path -eq "$env:ProgramData\Autodesk\RVT 2025" -and $_.Reason -match 'not in the plan' }).Count | Should Be 1
        (Get-Content (Join-Path $summary.LogDir 'summary.txt') -Raw -Encoding UTF8) | Should Match 'not in the plan'
    }
}

Describe 'Console script leaves GO to the flow' {
    BeforeEach {
        # Only the function text is loaded; the script itself is never started here.
        $tokens = $null; $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path (Join-Path $PSScriptRoot '../AutodeskCleaner.ps1')).Path, [ref]$tokens, [ref]$errors)
        $definition = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-SelectedFlow' }, $true)
    }

    It 'calls the flow without asking first, for a group and for everything' {
        $script:asked = 0
        $script:flowCalls = @()
        function Read-Host { $script:asked++; 'no' }
        function Write-Host {}
        function Invoke-AdskCleanerFlow {
            param($Group, $Year, [switch]$All, [switch]$Execute, [switch]$IncludeUserData, [switch]$IncludeThirdParty, $LogRoot, $Confirm)
            $script:flowCalls += [pscustomobject]@{ All = [bool]$All; Execute = [bool]$Execute }
            [pscustomobject]@{ LogDir = 'x'; RebootRequired = $false }
        }
        . ([scriptblock]::Create($definition.Extent.Text))
        $script:preview = $false
        $script:confirmAction = { $true }
        Invoke-SelectedFlow -SelectedGroup Revit -SelectedYear 2025
        Invoke-SelectedFlow -Everything
        $script:asked | Should Be 0
        $script:flowCalls.Count | Should Be 2
        @($script:flowCalls | Where-Object Execute).Count | Should Be 2
        $script:flowCalls[1].All | Should Be $true
    }

    It 'has one way into the flow for parameters and menu' {
        $calls = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
        @($calls | Where-Object { $_ -eq 'Invoke-AdskCleanerFlow' }).Count | Should Be 1
        @($calls | Where-Object { $_ -eq 'Invoke-AdskRemovalPlan' }).Count | Should Be 0
        @($calls | Where-Object { $_ -eq 'Invoke-SelectedFlow' }).Count | Should Be 3
    }
}
