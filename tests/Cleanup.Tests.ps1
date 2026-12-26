Import-Module (Join-Path $PSScriptRoot '../src/AutodeskCleaner.psm1') -Force

Describe 'T3 remnant selection' {
    BeforeEach {
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        $removed = @(@{ Group = 'Revit'; Year = 2025 })
        $remaining = @([pscustomobject]@{ Group = 'Revit'; Year = 2024; InstallLocation = $null })
    }

    It '01 selects only fully removed 2025 non-user paths while 2024 remains' {
        $items = @(Get-AdskRemnant -Packages $remaining -Removed $removed)
        $items.Count | Should Be 6
        @($items | Where-Object { $_.Year -ne 2025 -or $_.UserData }).Count | Should Be 0
        @($items | Where-Object { $_.Path -eq "$env:ProgramData\Autodesk\RVT 2025" }).Count | Should Be 1
    }

    It '02 includes explicit user data but never Desktop Connector workspaces' {
        $items = @(Get-AdskRemnant -Packages $remaining -Removed $removed -IncludeUserData)
        @($items | Where-Object UserData).Count | Should Be 5
        $catalog = @(Get-AdskRemnantCatalog -Year 2025)
        @($catalog | Where-Object { $_.Path -like "$env:USERPROFILE\DC*" -or $_.Path -like "$env:USERPROFILE\ACCDocs*" }).Count | Should Be 0
        @($catalog | Where-Object { $_.Group -eq 'DesktopConnector' -and $null -ne $_.Year }).Count | Should Be 0
    }

    It '03 protects a remaining install with trailing slash even in another group' {
        $remaining += [pscustomobject]@{ Group = 'Other'; Year = $null; InstallLocation = "$env:ProgramFiles\Autodesk\Revit 2025\" }
        $items = @(Get-AdskRemnant -Packages $remaining -Removed $removed)
        @($items | Where-Object { $_.Path -eq "$env:ProgramFiles\Autodesk\Revit 2025" }).Count | Should Be 0
    }

    It 'protects a child install and does not confuse neighboring folder names' {
        $remaining += [pscustomobject]@{ Group = 'Other'; Year = $null; InstallLocation = "$env:ProgramFiles\Autodesk\Revit 2025\Child" }
        @((Get-AdskRemnant -Packages $remaining -Removed $removed) | Where-Object { $_.Path -eq "$env:ProgramFiles\Autodesk\Revit 2025" }).Count | Should Be 0
        $remaining[-1].InstallLocation = "$env:ProgramFiles\Autodesk\Revit 20250"
        @((Get-AdskRemnant -Packages $remaining -Removed $removed) | Where-Object { $_.Path -eq "$env:ProgramFiles\Autodesk\Revit 2025" }).Count | Should Be 1
    }

    It '04 gates all infrastructure on the flag and an empty inventory' {
        @(Get-AdskRemnant -Removed @(@{ Group = 'Infrastructure'; Year = $null })).Count | Should Be 0
        @(Get-AdskRemnant -InfrastructureRemoved -Packages $remaining).Count | Should Be 0
        @(Get-AdskRemnant -InfrastructureRemoved -RemovedPackages @(
            [pscustomobject]@{ Group = 'Infrastructure'; Kind = 'Exe'; DisplayName = 'Autodesk Licensing' },
            [pscustomobject]@{ Group = 'Infrastructure'; Kind = 'ODIS'; DisplayName = 'Autodesk ODIS' })).Count | Should Be 7
    }

    It 'returns only existing paths' {
        Mock Test-AdskPath { $false } -ModuleName AutodeskCleaner
        @(Get-AdskRemnant -Removed $removed -IncludeUserData).Count | Should Be 0
    }

    It 'expands environment variables when called, not at module import' {
        $original = $env:ProgramData
        try {
            $env:ProgramData = "$TestDrive\dynamic"
            @((Get-AdskRemnantCatalog -Group Revit -Year 2025) | Where-Object { $_.Path -eq "$TestDrive\dynamic\Autodesk\RVT 2025" }).Count | Should Be 1
        } finally { $env:ProgramData = $original }
    }

    It 'covers all required product catalogs' {
        $catalog = @(Get-AdskRemnantCatalog -Year 2025)
        @($catalog | Where-Object Group -eq Revit).Count | Should Be 11
        @($catalog | Where-Object Group -eq AutoCAD).Count | Should Be 4
        @($catalog | Where-Object Group -eq Navisworks).Count | Should Be 6
        @($catalog | Where-Object Group -eq DesktopConnector).Count | Should Be 2
    }
}

Describe 'T3 root guard' {
    BeforeEach { Mock Get-AdskService { @() } -ModuleName AutodeskCleaner }
    It '05 throws if a catalog entry resolves to an Autodesk root' {
        Mock Get-AdskRemnantCatalog { [pscustomobject]@{ Path = "$env:ProgramData\Autodesk"; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false } } -ModuleName AutodeskCleaner
        { Get-AdskRemnant -Removed @(@{ Group = 'Revit'; Year = 2025 }) } | Should Throw
    }
}

Describe 'T3 quarantine writes' {
    BeforeEach {
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $false } -ModuleName AutodeskCleaner
        Mock New-AdskDirectory {} -ModuleName AutodeskCleaner
        Mock Move-AdskItem {} -ModuleName AutodeskCleaner
        Mock Export-AdskRegistryKey {} -ModuleName AutodeskCleaner
        Mock Remove-AdskRegistryKey {} -ModuleName AutodeskCleaner
        $folder = @(Get-AdskRemnantCatalog -Group Revit -Year 2025)[0]
        $registry = Get-AdskRemnantCatalog -Group Revit -Year 2025 | Where-Object Kind -eq RegistryKey
    }

    It '06 dry run invokes no write wrapper including directory creation and export' {
        $results = @(Invoke-AdskRemnantCleanup -Remnant @($folder, $registry) -RunId r1 -DryRun)
        @($results | Where-Object Action -ne DryRun).Count | Should Be 0
        Assert-MockCalled Move-AdskItem -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
        Assert-MockCalled Remove-AdskRegistryKey -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
        Assert-MockCalled Export-AdskRegistryKey -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
        Assert-MockCalled New-AdskDirectory -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }

    It '07 moves into same-drive quarantine preserving the source path' {
        $result = Invoke-AdskRemnantCleanup -Remnant $folder -RunId r1
        $expected = [IO.Path]::GetPathRoot($folder.Path) + 'AutodeskCleaner.Quarantine\r1\' + $folder.Path.Substring(3)
        $result.Action | Should BeExactly 'Moved'
        $result.Destination | Should BeExactly $expected
        Assert-MockCalled Move-AdskItem -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Destination -eq $expected }
    }

    It '08 exports a registry key before deleting it, passing reg.exe native syntax' {
        Mock Export-AdskRegistryKey { $script:t3Exported = $true } -ModuleName AutodeskCleaner
        Mock Remove-AdskRegistryKey { if (-not $script:t3Exported) { throw 'Export must precede deletion' } } -ModuleName AutodeskCleaner
        (Invoke-AdskRemnantCleanup -Remnant $registry -RunId r1).Action | Should BeExactly 'Exported+Deleted'
        Assert-MockCalled Export-AdskRegistryKey -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKCU\Software\Autodesk\Revit\Autodesk Revit 2025' }
        Assert-MockCalled Remove-AdskRegistryKey -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly
    }

    It 'keeps the source and continues after a failed move' {
        Mock Move-AdskItem { throw 'locked' } -ModuleName AutodeskCleaner
        $results = @(Invoke-AdskRemnantCleanup -Remnant @($folder, $registry) -RunId r1)
        $results[0].Action | Should BeExactly 'Failed'
        $results[0].Error | Should BeExactly 'locked'
        $results[1].Action | Should BeExactly 'Exported+Deleted'
        Assert-MockCalled Remove-AdskRegistryKey -ModuleName AutodeskCleaner -Scope It -Times 1 -Exactly -ParameterFilter { $Path -like 'HKCU:*' }
    }

    It 'does not delete after export failure or overwrite an existing quarantine item' {
        Mock Export-AdskRegistryKey { throw 'export failed' } -ModuleName AutodeskCleaner
        (Invoke-AdskRemnantCleanup -Remnant $registry -RunId r1).Action | Should BeExactly 'Failed'
        Assert-MockCalled Remove-AdskRegistryKey -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        (Invoke-AdskRemnantCleanup -Remnant $folder -RunId r1).Action | Should BeExactly 'Failed'
        Assert-MockCalled Move-AdskItem -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }

    It 'rejects roots, arbitrary registry keys, traversal and cross-drive quarantine' {
        foreach ($path in @("$env:ProgramData\Autodesk", "$env:USERPROFILE\DC", 'C:\', 'HKLM:\SOFTWARE\Classes\Installer\Products')) {
            (Invoke-AdskRemnantCleanup -Remnant @([pscustomobject]@{ Path = $path; Kind = 'Folder' }) -RunId r1).Action | Should BeExactly 'Failed'
        }
        (Invoke-AdskRemnantCleanup -Remnant $folder -RunId '..\escape').Action | Should BeExactly 'Failed'
        $otherDrive = if ($folder.Path -like 'Z:*') { 'Y:\quarantine' } else { 'Z:\quarantine' }
        (Invoke-AdskRemnantCleanup -Remnant $folder -RunId r1 -QuarantineRoot $otherDrive).Action | Should BeExactly 'Failed'
        Assert-MockCalled Move-AdskItem -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }
}

Describe 'T6 protected roots on every drive' {
    BeforeEach { Mock Get-AdskService { @() } -ModuleName AutodeskCleaner }
    It 'protects roots after trimming, expanding variables and collapsing separators' {
        foreach ($path in @('D:\Program Files\Autodesk', 'D:\Program Files\Autodesk\',
            'D:\Program Files\Autodesk\\', 'C:\Program Files (x86)\Common Files\Autodesk Shared',
            'E:\', 'D:\Program Files', 'D:\Program Files (x86)', 'D:\ProgramData', 'D:\Users',
            'D:\Users\owner', 'D:\Users\owner\AppData\Roaming', 'D:\Users\owner\AppData\Local',
            'D:\Common Files', '  D:\Program Files\Autodesk\\  ', '%USERPROFILE%')) {
            Test-AdskProtectedRoot -Path $path | Should Be $true
        }
    }

    It 'allows product folders with trailing or doubled separators' {
        foreach ($path in @('D:\Program Files\Autodesk\Revit 2025\',
            'D:\Program Files\Autodesk\\Carbon Insights for Revit 2024\')) {
            Test-AdskProtectedRoot -Path $path | Should Be $false
        }
    }

    It 'keeps the catalog root guard effective on another drive' {
        Mock Get-AdskRemnantCatalog { [pscustomobject]@{ Path = 'D:\Program Files\Autodesk\\'; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false } } -ModuleName AutodeskCleaner
        { Get-AdskRemnant -Removed @(@{ Group = 'Revit'; Year = 2025 }) } | Should Throw
    }
}

Describe 'T6 removed install locations' {
    BeforeEach {
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        $removed = @(@{ Group = 'Revit'; Year = 2025 })
        $package = [pscustomobject]@{ Group = 'Revit'; Year = 2025; InstallLocation = 'D:\Program Files\Autodesk\\Revit 2025\' }
        Mock Test-AdskPath { $Path -eq 'D:\Program Files\Autodesk\Revit 2025' } -ModuleName AutodeskCleaner
    }

    It 'finds one normalized install folder on D with the required metadata' {
        $items = @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package, $package))
        $items.Count | Should Be 1
        $items[0].Path | Should BeExactly 'D:\Program Files\Autodesk\Revit 2025'
        $items[0].Kind | Should BeExactly 'Folder'
        $items[0].Reason | Should BeExactly 'install location of removed package'
        $items[0].UserData | Should Be $false
    }

    It 'ignores protected install roots without throwing' {
        $package.InstallLocation = 'D:\Program Files\Autodesk\\'
        @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package)).Count | Should Be 0
    }

    It 'requires both the removed group-year and an existing folder' {
        @(Get-AdskRemnant -RemovedPackages @($package)).Count | Should Be 0
        Mock Test-AdskPath { $false } -ModuleName AutodeskCleaner
        @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package)).Count | Should Be 0
    }

    It 'protects equal, parent and child locations of remaining packages' {
        foreach ($location in @('D:\Program Files\Autodesk\Revit 2025\',
            'D:\Program Files\Autodesk\\Revit 2025\AddIns\X\')) {
            $remaining = @([pscustomobject]@{ Group = 'Other'; Year = $null; InstallLocation = $location })
            @(Get-AdskRemnant -Packages $remaining -Removed $removed -RemovedPackages @($package)).Count | Should Be 0
        }
    }

    It 'protects a child of a remaining product folder' {
        $package.InstallLocation = 'D:\Program Files\Autodesk\Revit 2025\Product'
        Mock Test-AdskPath { $Path -eq 'D:\Program Files\Autodesk\Revit 2025\Product' } -ModuleName AutodeskCleaner
        $remaining = @([pscustomobject]@{ Group = 'Other'; Year = $null; InstallLocation = 'D:\Program Files\Autodesk\Revit 2025\' })
        @(Get-AdskRemnant -Packages $remaining -Removed $removed -RemovedPackages @($package)).Count | Should Be 0
    }

    It 'ignores protected remaining roots when selecting a removed product folder' {
        foreach ($location in @('D:\Program Files\Autodesk', 'D:\Program Files\Autodesk\\', 'D:\Program Files')) {
            $remaining = @([pscustomobject]@{ Group = 'Revit'; Year = 2024; InstallLocation = $location })
            $items = @(Get-AdskRemnant -Packages $remaining -Removed $removed -RemovedPackages @($package))
            $items.Count | Should Be 1
            $items[0].Path | Should BeExactly 'D:\Program Files\Autodesk\Revit 2025'
        }
    }

    It 'does not confuse neighboring product folder names' {
        $remaining = @([pscustomobject]@{ Group = 'Other'; Year = $null; InstallLocation = 'D:\Program Files\Autodesk\Revit 20250' })
        @(Get-AdskRemnant -Packages $remaining -Removed $removed -RemovedPackages @($package)).Count | Should Be 1
    }

    It 'deduplicates normalized catalog and package locations' {
        Mock Get-AdskRemnantCatalog { [pscustomobject]@{ Path = 'D:\Program Files\Autodesk\\Revit 2025\'; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false; Reason = 'Product fully uninstalled' } } -ModuleName AutodeskCleaner
        @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package)).Count | Should Be 1
    }

    It 'accepts a normalized catalog folder when previewing quarantine' {
        Mock Get-AdskRemnantCatalog { [pscustomobject]@{ Path = 'D:\Program Files\Autodesk\\Revit 2025\'; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false; Reason = 'Product fully uninstalled' } } -ModuleName AutodeskCleaner
        $items = @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package))
        $result = Invoke-AdskRemnantCleanup -Remnant $items -RunId t6 -DryRun
        $result.Action | Should BeExactly 'DryRun'
        $result.Destination | Should BeExactly 'D:\AutodeskCleaner.Quarantine\t6\Program Files\Autodesk\Revit 2025'
        [string]$result.Error | Should BeExactly ''
    }

    It 'previews quarantine on the product drive without any write' {
        $items = @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package))
        Mock New-AdskDirectory {} -ModuleName AutodeskCleaner
        Mock Move-AdskItem {} -ModuleName AutodeskCleaner
        $result = Invoke-AdskRemnantCleanup -Remnant $items -RunId t6 -DryRun
        $result.Action | Should BeExactly 'DryRun'
        $result.Destination | Should BeExactly 'D:\AutodeskCleaner.Quarantine\t6\Program Files\Autodesk\Revit 2025'
        Assert-MockCalled New-AdskDirectory -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
        Assert-MockCalled Move-AdskItem -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }
}

Describe 'T6 third-party and developer-tool remnants' {
    BeforeEach {
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        $removed = @(@{ Group = 'Revit'; Year = 2025 })
        $removedPackage = [pscustomobject]@{ Group = 'Revit'; Year = 2025; InstallLocation = 'D:\Program Files\Autodesk\Revit 2025\' }
        $remainingPackage = [pscustomobject]@{ Group = 'Revit'; Year = 2025; ThirdParty = $true; Role = 'Main'; InstallLocation = 'C:\Program Files\NREL\X\' }
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        Mock Get-AdskRemnantCatalog {
            [pscustomobject]@{ Path = "$env:ProgramData\Autodesk\RVT 2025"; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false; Reason = 'Product fully uninstalled' }
        } -ModuleName AutodeskCleaner
    }

    It 'allows catalog and install-location remnants when a third-party package of the same group-year remains' {
        $items = @(Get-AdskRemnant -Packages @($remainingPackage) -Removed $removed -RemovedPackages @($removedPackage))
        $items.Count | Should Be 2
        @($items | Where-Object { $_.Path -eq "$env:ProgramData\Autodesk\RVT 2025" }).Count | Should Be 1
        @($items | Where-Object { $_.Path -eq 'D:\Program Files\Autodesk\Revit 2025' }).Count | Should Be 1
    }

    It 'also ignores a DevTool without a third-party publisher for the group-year gate' {
        $remainingPackage.ThirdParty = $false
        $remainingPackage.Role = 'DevTool'
        $items = @(Get-AdskRemnant -Packages @($remainingPackage) -Removed $removed -RemovedPackages @($removedPackage))
        $items.Count | Should Be 2
    }

    It 'still blocks the group-year when an Autodesk product remains' {
        $remainingPackage.ThirdParty = $false
        @(Get-AdskRemnant -Packages @($remainingPackage) -Removed $removed -RemovedPackages @($removedPackage)).Count | Should Be 0
    }

    It 'protects third-party and DevTool folders and their parents and children in both candidate sources' {
        Mock Get-AdskRemnantCatalog {
            foreach ($path in @('C:\Program Files\NREL\X', 'C:\Program Files\NREL', 'C:\Program Files\NREL\X\AddIns')) {
                [pscustomobject]@{ Path = $path; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false; Reason = 'Product fully uninstalled' }
            }
        } -ModuleName AutodeskCleaner
        foreach ($role in @('Main', 'DevTool')) {
            $remainingPackage.ThirdParty = $role -eq 'Main'
            $remainingPackage.Role = $role
            foreach ($path in @('C:\Program Files\NREL\X', 'C:\Program Files\NREL', 'C:\Program Files\NREL\X\AddIns')) {
                $removedPackage.InstallLocation = $path
                @(Get-AdskRemnant -Packages @($remainingPackage) -Removed $removed -RemovedPackages @($removedPackage)).Count | Should Be 0
            }
        }
    }
}

Describe 'T8 service-owned folders and Desktop Connector remnants' {
    BeforeEach {
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
    }

    It 'keeps Licensing and ODIS without evidence of an uninstall entry' {
        $items = @(Get-AdskRemnant -InfrastructureRemoved)
        @($items | Where-Object { $_.Path -match '\\(?:AdODIS|ODIS|AdskLicensing|AdskLicensingService)$' }).Count | Should Be 0
    }

    It 'keeps Licensing when its registered service binary is still inside even after uninstall evidence' {
        Mock Get-AdskService {
            [pscustomobject]@{ Name = 'AdskLicensingService'; PathName = ('"' + ${env:ProgramFiles(x86)} + '\Common Files\Autodesk Shared\AdskLicensing\Current\AdskLicensingService\AdskLicensingService.exe" --service') }
        } -ModuleName AutodeskCleaner
        $items = @(Get-AdskRemnant -InfrastructureRemoved -RemovedPackages @([pscustomobject]@{ Group = 'Infrastructure'; Kind = 'Exe'; DisplayName = 'Autodesk Licensing' }))
        @($items | Where-Object { $_.Path -eq "${env:ProgramFiles(x86)}\Common Files\Autodesk Shared\AdskLicensing" }).Count | Should Be 0
    }

    It 'keeps the Desktop Connector catalog folder while its service remains' {
        Mock Get-AdskService {
            [pscustomobject]@{ Name = 'DesktopConnectorService'; PathName = ('"' + $env:ProgramFiles + '\Autodesk\Desktop Connector\DesktopConnectorService.exe" --service') }
        } -ModuleName AutodeskCleaner
        $items = @(Get-AdskRemnant -Removed @(@{ Group = 'DesktopConnector'; Year = $null }) -IncludeUserData)
        @($items | Where-Object Path -eq "$env:ProgramFiles\Autodesk\Desktop Connector").Count | Should Be 0
        @($items | Where-Object UserData).Count | Should Be 1
    }

    It 'protects install-location folders using unquoted service paths with arguments and normalized casing' {
        $global:ServicePath = 'd:\program files\autodesk\desktop connector\bin\service.exe --service'
        Mock Get-AdskService {
            [pscustomobject]@{ Name = 'CustomService'; PathName = $global:ServicePath }
            [pscustomobject]@{ Name = 'EmptyService'; PathName = $null }
        } -ModuleName AutodeskCleaner
        $package = [pscustomobject]@{ Group = 'DesktopConnector'; Year = $null; InstallLocation = 'D:\Program Files\Autodesk\Desktop Connector\' }
        $items = @(Get-AdskRemnant -Removed @(@{ Group = 'DesktopConnector'; Year = $null }) -RemovedPackages @($package))
        @($items | Where-Object Path -eq 'D:\Program Files\Autodesk\Desktop Connector').Count | Should Be 0
        $global:ServicePath = 'd:\program files\autodesk\desktop connector tools\bin\service.exe --service'
        $items = @(Get-AdskRemnant -Removed @(@{ Group = 'DesktopConnector'; Year = $null }) -RemovedPackages @($package))
        @($items | Where-Object Path -eq 'D:\Program Files\Autodesk\Desktop Connector').Count | Should Be 1
    }

    It 'never selects Desktop Connector workspaces even with IncludeUserData' {
        $items = @(Get-AdskRemnant -Removed @(@{ Group = 'DesktopConnector'; Year = $null }) -IncludeUserData)
        $items.Count | Should Be 2
        @($items | Where-Object { $_.Path -like "$env:USERPROFILE\DC*" -or $_.Path -like "$env:USERPROFILE\ACCDocs*" }).Count | Should Be 0
        foreach ($workspace in @('DC', 'ACCDocs')) {
            $package = [pscustomobject]@{ Group = 'DesktopConnector'; Year = $null; InstallLocation = "$env:USERPROFILE\$workspace" }
            { Get-AdskRemnant -Removed @(@{ Group = 'DesktopConnector'; Year = $null }) -RemovedPackages @($package) -IncludeUserData } | Should Throw
        }
    }
}

Describe 'T8 registry export wrapper native paths' {
    BeforeEach {
        $global:T8RegCalls = @()
        Mock reg.exe { $global:T8RegCalls += ,@($args); $global:LASTEXITCODE = 0 } -ModuleName AutodeskCleaner
    }

    It 'normalizes short and long registry provider roots for reg.exe' {
        foreach ($path in @('HKCU:\Software\X', 'HKEY_CURRENT_USER:\Software\X', 'Registry::HKEY_CURRENT_USER\Software\X', 'HKCU\Software\X')) {
            Export-AdskRegistryKey -Path $path -Destination 'X.reg'
        }
        $global:T8RegCalls.Count | Should Be 4
        foreach ($call in $global:T8RegCalls) { ($call -join '|') | Should BeExactly 'export|HKCU\Software\X|X.reg|/y' }
    }

    It 'normalizes HKLM and fully qualified registry provider paths' {
        foreach ($path in @('HKLM:\Software\X', 'HKEY_LOCAL_MACHINE\Software\X', 'Microsoft.PowerShell.Core\Registry::HKEY_LOCAL_MACHINE:\Software\X')) {
            Export-AdskRegistryKey -Path $path -Destination 'X.reg'
        }
        $global:T8RegCalls.Count | Should Be 3
        foreach ($call in $global:T8RegCalls) { ($call -join '|') | Should BeExactly 'export|HKLM\Software\X|X.reg|/y' }
    }
}

Describe 'Install locations must be the own folder of the product' {
    BeforeEach {
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $Path -notmatch 'Quarantine' } -ModuleName AutodeskCleaner
        Mock Get-AdskRemnantCatalog { @() } -ModuleName AutodeskCleaner
        Mock New-AdskDirectory { throw 'unexpected write' } -ModuleName AutodeskCleaner
        Mock Move-AdskItem { throw 'unexpected move' } -ModuleName AutodeskCleaner
        $shared = @('D:\Apps', 'D:\Apps\', 'D:\Projects', 'C:\Windows', 'C:\Windows\System32', 'C:\Program Files\Common Files',
            'D:\Software\CAD', 'D:\Program Files\Autodesk', 'D:\', 'C:\Users\sample-user\Documents\Revit 2025', 'C:\Windows\Revit 2025',
            'D:\Projects\Revit 2025 jobs', 'D:\Projects\Revit', 'D:\Projects\2025', 'D:\Program Files\Autodesk\Revit 2024',
            'D:\Program Files\Autodesk\Revit 20250', 'D:\Program Files\Autodesk\AutoCAD 2025', 'D:\Revit 2025\..\Projects', '\\server\share\Revit 2025')
        $package = [pscustomobject]@{ Group = 'Revit'; Year = 2025; DisplayName = 'Autodesk Revit 2025'; ThirdParty = $false; InstallLocation = $null }
        $removed = @(@{ Group = 'Revit'; Year = 2025 })
    }

    It 'refuses shared, parent, system, profile and other-year folders' {
        foreach ($path in $shared) {
            if (Test-AdskProductFolder -Path $path -Package $package) { throw "Accepted $path" }
        }
    }

    It 'accepts the folders that carry the product name and year' {
        foreach ($case in @(
            @('Revit', 2025, 'Autodesk Revit 2025', 'D:\Program Files\Autodesk\\Revit 2025\'),
            @('Revit', 2025, 'Autodesk Revit 2025', 'E:\Apps\Revit 2025'),
            @('Revit', 2025, 'Batch Print for Autodesk Revit 2025', 'D:\Program Files\Autodesk\Batch Print for Revit 2025'),
            @('Revit', 2025, 'Autodesk Steel Connections Core Content for Revit 2025', 'D:\Program Files\Autodesk\Revit 2025\'),
            @('AutoCAD', 2024, 'AutoCAD 2024 - English', 'D:\Program Files\Autodesk\AutoCAD 2024\'),
            @('Navisworks', 2024, 'Autodesk Navisworks Manage 2024', 'D:\Program Files\Autodesk\Navisworks Manage 2024'),
            @('Maya', 2025, 'Autodesk Maya 2025', 'C:\Program Files\Autodesk\Maya2025'),
            @('DesktopConnector', $null, 'Autodesk Desktop Connector', 'C:\Program Files\Autodesk\Desktop Connector'))) {
            $candidate = [pscustomobject]@{ Group = $case[0]; Year = $case[1]; DisplayName = $case[2]; ThirdParty = $false }
            if (-not (Test-AdskProductFolder -Path $case[3] -Package $candidate)) { throw "Refused $($case[3])" }
        }
    }

    It 'refuses year-less products and third-party entries even when the name matches' {
        $package.Year = $null
        Test-AdskProductFolder -Path 'D:\Program Files\Autodesk\Revit 2025' -Package $package | Should Be $false
        $package.Year = 2025
        $package.ThirdParty = $true
        Test-AdskProductFolder -Path 'D:\Program Files\Autodesk\Revit 2025' -Package $package | Should Be $false
    }

    It 'never selects a shared install location and explains why it stays' {
        foreach ($path in @('D:\Apps', 'D:\Projects', 'C:\Windows', 'D:\Software\CAD')) {
            $package.InstallLocation = $path
            $held = New-Object System.Collections.ArrayList
            @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package) -Held $held).Count | Should Be 0
            $held.Count | Should Be 1
            $held[0].Path | Should BeExactly $path
            $held[0].Reason | Should Match 'not recognized as the own folder'
        }
    }

    It 'accepts an unnormalized own folder and holds back anything that is not a local path' {
        $env:AdskTestRoot = 'D:\Program Files\Autodesk'
        try {
            foreach ($location in @(' D:\Program Files\Autodesk\\Revit 2025\ ', '%AdskTestRoot%\Revit 2025\')) {
                $package.InstallLocation = $location
                $items = @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package))
                $items.Count | Should Be 1
                $items[0].Path | Should BeExactly 'D:\Program Files\Autodesk\Revit 2025'
            }
        } finally { Remove-Item Env:AdskTestRoot }
        foreach ($location in @('\\server\share\Revit 2025', '"D:\Program Files\Autodesk\Revit 2025"', '%NoSuchVariable%\Revit 2025', 'D:\%NoSuchVariable%\Revit 2025')) {
            $package.InstallLocation = $location
            $held = New-Object System.Collections.ArrayList
            @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package) -Held $held).Count | Should Be 0
            $held.Count | Should Be 1
        }
    }

    It 'refuses to move a shared folder even when it is handed over as a remnant' {
        foreach ($path in @('D:\Apps', 'D:\Projects', 'C:\Windows', 'D:\Software\CAD')) {
            $item = [pscustomobject]@{ Path = $path; Kind = 'Folder'; Group = 'Revit'; Year = 2025; UserData = $false
                Reason = 'install location of removed package'; Product = 'Autodesk Revit 2025' }
            (Invoke-AdskRemnantCleanup -Remnant $item -RunId r1).Action | Should BeExactly 'Failed'
        }
        Assert-MockCalled Move-AdskItem -ModuleName AutodeskCleaner -Scope It -Times 0 -Exactly
    }

    It 'still accepts the own folder of an add-on through selection and quarantine preview' {
        $package.DisplayName = 'Batch Print for Autodesk Revit 2025'
        $package.InstallLocation = 'D:\Program Files\Autodesk\Batch Print for Revit 2025\'
        $items = @(Get-AdskRemnant -Removed $removed -RemovedPackages @($package))
        $items.Count | Should Be 1
        (Invoke-AdskRemnantCleanup -Remnant $items -RunId r1 -DryRun).Action | Should BeExactly 'DryRun'
    }
}

Describe 'AutoCAD folder shared with a kept product' {
    BeforeEach {
        Mock Get-AdskService { @() } -ModuleName AutodeskCleaner
        Mock Test-AdskPath { $true } -ModuleName AutodeskCleaner
        $removed = @(@{ Group = 'AutoCAD'; Year = 2024 })
        $autocad = [pscustomobject]@{ Group = 'AutoCAD'; Year = 2024; DisplayName = 'AutoCAD 2024 - English'; Publisher = 'Autodesk'; ThirdParty = $false; Role = 'Main'; InstallLocation = 'D:\Program Files\Autodesk\AutoCAD 2024\' }
        $kept = [pscustomobject]@{ Group = 'Civil3D'; Year = 2024; DisplayName = 'Autodesk Civil 3D 2024'; Publisher = 'Autodesk, Inc.'; ThirdParty = $false; Role = 'Main'; InstallLocation = $null }
        $held = New-Object System.Collections.ArrayList
    }

    It 'keeps every AutoCAD folder when a same-year product has no usable install location' {
        foreach ($location in @($null, '', 'D:\Program Files\Autodesk', 'C:\Program Files\Autodesk\')) {
            $kept.InstallLocation = $location
            $held.Clear()
            @(Get-AdskRemnant -Packages @($kept) -Removed $removed -RemovedPackages @($autocad) -IncludeUserData -Held $held).Count | Should Be 0
            foreach ($path in @('D:\Program Files\Autodesk\AutoCAD 2024', "$env:ProgramFiles\Autodesk\AutoCAD 2024")) {
                @($held | Where-Object { $_.Path -eq $path -and $_.Reason -match 'Civil 3D 2024' }).Count | Should Be 1
            }
        }
    }

    It 'applies to other product groups and to year-less products with an unknown host' {
        foreach ($case in @(@('Other', 2024, 'Autodesk Advance Steel 2024'), @('Revit', 2024, 'Autodesk Revit 2024'),
            @('Civil3D', $null, 'Autodesk Civil 3D Extension'), @('Other', $null, 'Autodesk Sample Toolset'))) {
            $kept.Group = $case[0]; $kept.Year = $case[1]; $kept.DisplayName = $case[2]
            @(Get-AdskRemnant -Packages @($kept) -Removed $removed -RemovedPackages @($autocad)).Count | Should Be 0
        }
    }

    It 'keeps the folder when the kept product is registered inside it' {
        $kept.InstallLocation = 'D:\Program Files\Autodesk\AutoCAD 2024\C3D\'
        $items = @(Get-AdskRemnant -Packages @($kept) -Removed $removed -RemovedPackages @($autocad) -Held $held)
        @($items | Where-Object Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024').Count | Should Be 0
        @($held | Where-Object { $_.Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024' -and $_.Reason -match 'Civil 3D 2024' }).Count | Should Be 1
    }

    It 'still selects the folder when nothing can be using it' {
        $kept.Year = 2025
        @((Get-AdskRemnant -Packages @($kept) -Removed $removed -RemovedPackages @($autocad)) | Where-Object Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024').Count | Should Be 1
        $kept.Year = 2024
        $kept.InstallLocation = 'D:\Program Files\Autodesk\Civil 3D 2024'
        @((Get-AdskRemnant -Packages @($kept) -Removed $removed -RemovedPackages @($autocad)) | Where-Object Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024').Count | Should Be 1
        $kept.Group = 'Shared'; $kept.InstallLocation = $null
        @((Get-AdskRemnant -Packages @($kept) -Removed $removed -RemovedPackages @($autocad)) | Where-Object Path -eq 'D:\Program Files\Autodesk\AutoCAD 2024').Count | Should Be 1
    }

    It 'keeps another product folder only for entries whose owner is unclear' {
        $revit = @(@{ Group = 'Revit'; Year = 2025 })
        $catalogPath = "$env:ProgramData\Autodesk\RVT 2025"
        foreach ($case in @(@('Other', 2025, $null), @('Other', $null, $null), @('Revit', $null, $null), @('Revit', 2025, $null))) {
            $kept.Group = $case[0]; $kept.Year = $case[1]; $kept.Publisher = $case[2]; $kept.ThirdParty = -not $case[2]
            @((Get-AdskRemnant -Packages @($kept) -Removed $revit) | Where-Object Path -eq $catalogPath).Count | Should Be 0
        }
        foreach ($case in @(@('AutoCAD', 2025, 'Main'), @('Other', 2025, 'Main'), @('Other', $null, 'Main'), @('Revit', $null, 'Addon'), @('Revit', $null, 'DevTool'))) {
            $kept.Group = $case[0]; $kept.Year = $case[1]; $kept.Role = $case[2]; $kept.Publisher = 'Autodesk'; $kept.ThirdParty = $false
            @((Get-AdskRemnant -Packages @($kept) -Removed $revit) | Where-Object Path -eq $catalogPath).Count | Should Be 1
        }
    }
}
