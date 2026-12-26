Import-Module (Join-Path $PSScriptRoot '../src/AutodeskCleaner.psm1') -Force
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Inventory contract' {
    It 'records whether the selected command came from QuietUninstallString' {
        $row = @(Get-FixtureRows)[0]
        $row.UninstallString = '"C:\Vendor\uninstall.exe"'
        $row.QuietUninstallString = '"C:\Vendor\uninstall.exe" --silent'
        (ConvertTo-AdskPackage $row).HasQuietCommand | Should Be $true
        $row.QuietUninstallString = $null
        (ConvertTo-AdskPackage $row).HasQuietCommand | Should Be $false
    }

    It '01 splits an unquoted executable path with spaces' {
        $result = Split-AdskCommand 'C:\Program Files\Autodesk\AdODIS\V1\Installer.exe -i uninstall --trigger_point system -m C:\ProgramData\x.xml'
        $result.Exe | Should BeExactly 'C:\Program Files\Autodesk\AdODIS\V1\Installer.exe'
        $result.Arguments | Should BeExactly '-i uninstall --trigger_point system -m C:\ProgramData\x.xml'
    }

    It '02 splits a quoted executable path' {
        $result = Split-AdskCommand '"C:\a b\un.exe" --mode unattended'
        $result.Exe | Should BeExactly 'C:\a b\un.exe'
        $result.Arguments | Should BeExactly '--mode unattended'
    }

    It '03 identifies MSI product codes for both X and I commands' {
        foreach ($verb in @('X', 'I')) {
            $row = @(Get-FixtureRows)[0]
            $row.UninstallString = "MsiExec.exe /$verb{11111111-2222-3333-4444-555555555555}"
            $row.QuietUninstallString = $null
            $result = ConvertTo-AdskPackage $row
            $result.Kind | Should BeExactly 'MSI'
            $result.ProductCode | Should BeExactly '{11111111-2222-3333-4444-555555555555}'
        }
    }

    It '04 identifies the visible Revit 2025 ODIS main bundle' {
        $package = Get-FixturePackage 'Autodesk Revit 2025'
        $package.Group | Should BeExactly 'Revit'
        $package.Year | Should Be 2025
        $package.Kind | Should BeExactly 'ODIS'
        $package.Role | Should BeExactly 'Main'
        $package.Hidden | Should Be $false
    }

    It '05 identifies the Revit 2024 update' {
        $package = Get-FixturePackage 'Autodesk Revit 2024.0.1 Update'
        $package.Group | Should BeExactly 'Revit'
        $package.Year | Should Be 2024
        $package.Role | Should BeExactly 'Update'
    }

    It '06 identifies a hidden Navisworks language pack' {
        $package = Get-FixturePackage 'Autodesk Navisworks Exporters 2024 - English Language Pack'
        $package.Group | Should BeExactly 'Navisworks'
        $package.Year | Should Be 2024
        $package.Role | Should BeExactly 'LanguagePack'
        $package.Hidden | Should Be $true
    }

    It '07 separates developer tools and third-party publishers' {
        $pyRevit = Get-FixturePackage 'pyRevit version 1.2.3.4'
        $pyRevit.Role | Should BeExactly 'DevTool'
        $pyRevit.ThirdParty | Should Be $true
        ($null -eq $pyRevit.Year) | Should Be $true
        $sdk = Get-FixturePackage 'Revit 2027 SDK'
        $sdk.Role | Should BeExactly 'DevTool'
        $sdk.Year | Should Be 2027
        foreach ($lookup in @(Get-FixturePackage 'RevitLookup')) {
            $lookup.Role | Should BeExactly 'DevTool'
            if ($lookup.Publisher -eq 'Example Tools Foundation') {
                $lookup.ThirdParty | Should Be $true
            } else {
                $lookup.Publisher | Should BeExactly 'Autodesk'
                $lookup.ThirdParty | Should Be $false
            }
        }
    }

    It '08 identifies Access infrastructure without deriving a year from its version' {
        $package = Get-FixturePackage 'Autodesk Access 1.0.0.1'
        $package.Group | Should BeExactly 'Infrastructure'
        $package.Role | Should BeExactly 'Infrastructure'
        ($null -eq $package.Year) | Should Be $true
    }

    It '09 identifies Material Library and RealDWG as shared packages' {
        $material = Get-FixturePackage 'Autodesk Material Library 2023'
        $material.Group | Should BeExactly 'Shared'
        $material.Role | Should BeExactly 'MaterialLibrary'
        $realDwg = Get-FixturePackage 'Autodesk RealDWG Shared 2024'
        $realDwg.Group | Should BeExactly 'Shared'
        $realDwg.Role | Should BeExactly 'Shared'
    }

    It '10 leaves a registration without a command as Kind None' {
        (Get-FixturePackage 'ACAD Private').Kind | Should BeExactly 'None'
    }

    It 'prefers QuietUninstallString and supports helper and generic exe commands' {
        $row = @(Get-FixtureRows)[0]
        $row.QuietUninstallString = '"C:\Vendor\AdskUninstallHelper.exe" -q'
        $package = ConvertTo-AdskPackage $row
        $package.Kind | Should BeExactly 'Helper'
        $package.Arguments | Should BeExactly '-q'
        $row.QuietUninstallString = '"C:\Vendor\uninstall.exe" --silent'
        (ConvertTo-AdskPackage $row).Kind | Should BeExactly 'Exe'
    }

    It 'uses the MSI key fallback only for a valid MSI command' {
        $row = @(Get-FixtureRows)[0]
        $row.UninstallString = 'MsiExec.exe /x'
        $row.QuietUninstallString = $null
        $package = ConvertTo-AdskPackage $row
        $package.Kind | Should BeExactly 'MSI'
        $package.ProductCode | Should BeExactly $row.KeyName
        $row.UninstallString = $null
        $package = ConvertTo-AdskPackage $row
        $package.Kind | Should BeExactly 'None'
        ($null -eq $package.ProductCode) | Should Be $true
    }

    It 'gets every fixture row through a mocked registry boundary without deduplicating names' {
        Mock Get-AdskRegistryRows {
            $moduleDir = Split-Path (Get-Module AutodeskCleaner).Path
            $rows = Get-Content -LiteralPath (Join-Path $moduleDir '../tests/fixtures/arp-host.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $rows
        } -ModuleName AutodeskCleaner
        $expected = @(Get-FixtureRows).Count
        $packages = @(Get-AdskPackage)
        $packages.Count | Should Be $expected
        @($packages.Id | Select-Object -Unique).Count | Should Be $expected
        @($packages | Where-Object { $_.DisplayName -eq 'Autodesk Navisworks Manage 2024' }).Count | Should Be 2
        Assert-MockCalled Get-AdskRegistryRows -ModuleName AutodeskCleaner -Times 1 -Exactly
    }

    It 'exports all ten side-effect wrappers without invoking any of them' {
        foreach ($name in @('Get-AdskRegistryRows', 'Invoke-AdskProcess', 'Test-AdskPath',
            'Move-AdskItem', 'Export-AdskRegistryKey', 'Remove-AdskRegistryKey', 'Get-AdskService',
            'Get-AdskProcessByPath', 'Stop-AdskProcess', 'Test-AdskMsiBusy')) {
            $command = Get-Command $name -Module AutodeskCleaner
            $command.Name | Should BeExactly $name
        }
    }
}

Describe 'T8 Desktop Connector inventory' {
    It 'classifies a synthetic Autodesk Desktop Connector MSI without a year' {
        $row = [pscustomobject]@{ Hive = 'HKLM'; View = '64'; KeyName = '{11111111-2222-3333-4444-555555555555}'; DisplayName = 'Autodesk Desktop Connector'; DisplayVersion = '16.0'; Publisher = 'Autodesk'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = $null; SystemComponent = 0; InstallLocation = 'C:\Program Files\Autodesk\Desktop Connector' }
        $package = ConvertTo-AdskPackage $row
        $package.Group | Should BeExactly 'DesktopConnector'
        ($null -eq $package.Year) | Should Be $true
        $package.Kind | Should BeExactly 'MSI'
    }
}

Describe 'Fixture privacy' {
    It 'contains only invented profile names, publishers and product codes' {
        $path = Join-Path $PSScriptRoot 'fixtures/arp-host.json'
        $text = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        # The JSON text escapes each path separator as two backslashes.
        $profiles = @([regex]::Matches($text, '(?i)\\Users\\+([^\\"]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        ($profiles -join ',') | Should BeExactly 'sample-user'
        foreach ($row in Get-FixtureRows) {
            if ($row.Publisher -notmatch '^(Autodesk(, Inc\.)?|Example .+)$') { throw "Unexpected publisher: $($row.Publisher)" }
            if ($row.KeyName -notmatch '^\{?[0-9A-F]{8}-0000-4000-8000-[0-9A-F]{12}(\}|_is1)$') { throw "Product code is not invented: $($row.KeyName)" }
        }
    }
}

Describe 'Publisher and group recognition' {
    BeforeEach {
        $row = @(Get-FixtureRows)[0]
        $row.QuietUninstallString = $null
    }

    It 'treats a missing publisher as third party' {
        $row.DisplayName = 'Company tools for Revit 2025'
        foreach ($publisher in @($null, '', '   ')) {
            $row.Publisher = $publisher
            (ConvertTo-AdskPackage $row).ThirdParty | Should Be $true
        }
        $row.Publisher = 'Autodesk, Inc.'
        (ConvertTo-AdskPackage $row).ThirdParty | Should Be $false
    }

    It 'does not find a product name inside a longer word' {
        foreach ($name in @('Inventory Manager', 'Autodesk Inventory Manager 2025', 'Mayan Calendar', 'Academy Tools', 'Certificate Viewer', 'Versa Tools', 'Periodisation Kit')) {
            $row.DisplayName = $name
            (ConvertTo-AdskPackage $row).Group | Should BeExactly 'Other'
        }
    }

    It 'still recognizes the real product names' {
        $expected = @{ 'Autodesk Inventor Professional 2025' = 'Inventor'; 'Autodesk Maya 2025' = 'Maya'; 'Maya2025' = 'Maya'
            'ACAD Private' = 'AutoCAD'; 'Autodesk CER' = 'Shared'; 'RSA COM' = 'Revit'; 'REX Framework' = 'Revit'; 'Autodesk AdODIS' = 'Infrastructure' }
        foreach ($name in $expected.Keys) {
            $row.DisplayName = $name
            (ConvertTo-AdskPackage $row).Group | Should BeExactly $expected[$name]
        }
    }

    It 'reads only Autodesk rows from the registry and drops unrelated look-alike names' {
        Test-AdskRegistryRow -DisplayName 'Inventory Manager' -Publisher $null | Should Be $false
        Test-AdskRegistryRow -DisplayName 'Mayan Calendar' -Publisher 'Example Vendor' | Should Be $false
        Test-AdskRegistryRow -DisplayName 'Inventor 2025' -Publisher $null | Should Be $true
        Test-AdskRegistryRow -DisplayName 'pyRevit version 1.2.3.4' -Publisher 'Example Publisher' | Should Be $true
        Test-AdskRegistryRow -DisplayName 'Anything' -Publisher 'Autodesk, Inc.' | Should Be $true
    }
}
