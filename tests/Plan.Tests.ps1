Import-Module (Join-Path $PSScriptRoot '../src/AutodeskCleaner.psm1') -Force
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Removal plan contract' {
    BeforeEach {
        $packages = @(Get-FixtureRows | ConvertTo-AdskPackage)
    }

    It '11 selects Revit 2025 only, orders addons before main and hidden children after main' {
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit -Year 2025
        $main = $plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Autodesk Revit 2025' }
        $addon = $plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Carbon Insights for Revit 2025' }
        $main.Action | Should BeExactly 'Uninstall'
        $addon.Action | Should BeExactly 'Uninstall'
        ($addon.Order -lt $main.Order) | Should Be $true
        foreach ($name in @('Revit 2025', 'Batch Print for Autodesk Revit 2025')) {
            $child = @($plan.Steps | Where-Object { $_.Package.DisplayName -eq $name })
            $child.Count | Should Be 1
            $child[0].Action | Should BeExactly 'UninstallIfPresent'
            ($child[0].Order -gt $main.Order) | Should Be $true
        }
        @($plan.Steps | Where-Object { $_.Package.Year -ne 2025 }).Count | Should Be 0
        @($plan.Steps | Where-Object { $_.Package.Group -ne 'Revit' }).Count | Should Be 0
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Generative Design For Revit' }).Count | Should Be 0
        $plan.SharedRemoved | Should Be $false
        @($plan.Kept | Where-Object { $_.Package.DisplayName -eq 'Autodesk Access 1.0.0.1' -and $_.Reason }).Count | Should Be 1
    }

    It '12 selects every Revit year and year-less members while keeping other groups' {
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit
        foreach ($year in 2023..2026) {
            @($plan.Steps | Where-Object { $_.Package.DisplayName -eq "Autodesk Revit $year" }).Count | Should Be 1
        }
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Generative Design For Revit' }).Count | Should Be 4
        @($plan.Steps | Where-Object { $_.Package.Group -ne 'Revit' }).Count | Should Be 0
        @($plan.Kept | Where-Object { $_.Package.Group -eq 'AutoCAD' }).Count | Should BeGreaterThan 0
        @($plan.Kept | Where-Object { $_.Package.Group -eq 'Navisworks' }).Count | Should BeGreaterThan 0
        $plan.SharedRemoved | Should Be $false
    }

    It '13 selects All with material and shared packages after products and infrastructure last' {
        $plan = New-AdskRemovalPlan -Packages $packages -All
        $plan.SharedRemoved | Should Be $true
        @($plan.Steps | Where-Object { $_.Package.ThirdParty -or $_.Package.Role -eq 'DevTool' }).Count | Should Be 0
        @($plan.Skipped | Where-Object { $_.Package.DisplayName -eq 'ACAD Private' -and $_.Reason }).Count | Should Be 1
        $products = @($plan.Steps | Where-Object { $_.Package.Group -notin @('Shared', 'Infrastructure') })
        $material = @($plan.Steps | Where-Object { $_.Package.Role -eq 'MaterialLibrary' })
        $shared = @($plan.Steps | Where-Object { $_.Package.Group -eq 'Shared' -and $_.Package.Role -ne 'MaterialLibrary' })
        $infrastructure = @($plan.Steps | Where-Object { $_.Package.Group -eq 'Infrastructure' })
        $material.Count | Should BeGreaterThan 0
        $shared.Count | Should BeGreaterThan 0
        ($material[0].Order -gt $products[-1].Order) | Should Be $true
        ($shared[0].Order -gt $material[-1].Order) | Should Be $true
        ($infrastructure[0].Order -gt $shared[-1].Order) | Should Be $true
        $access = $infrastructure | Where-Object { $_.Package.DisplayName -like 'Autodesk Access*' }
        $genuine = $infrastructure | Where-Object { $_.Package.DisplayName -eq 'Autodesk Genuine Service' }
        ($access.Order -lt $genuine.Order) | Should Be $true
        ($plan.Steps.Order -join ',') | Should BeExactly ((1..$plan.Steps.Count) -join ',')
    }

    It '14 includes pyRevit and RevitLookup only with IncludeThirdParty' {
        $plan = New-AdskRemovalPlan -Packages $packages -All -IncludeThirdParty
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'pyRevit version 1.2.3.4' }).Count | Should Be 1
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'RevitLookup' }).Count | Should Be 2
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Revit 2027 SDK' }).Count | Should Be 1
    }

    It '15 computes shared eligibility from every remaining Autodesk product' {
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit,AutoCAD,Navisworks
        $selectedIds = @($plan.Steps | ForEach-Object { $_.Package.Id }) + @($plan.Skipped | ForEach-Object { $_.Package.Id })
        $remaining = @($packages | Where-Object {
            $_.Group -notin @('Shared', 'Infrastructure') -and $_.Role -ne 'DevTool' -and
            -not $_.ThirdParty -and $selectedIds -notcontains $_.Id
        })
        $remaining.Count | Should Be 0
        $plan.SharedRemoved | Should Be ($remaining.Count -eq 0)
        $plan.SharedRemoved | Should Be $true
        @($plan.Steps | Where-Object { $_.Package.Group -eq 'Shared' }).Count | Should BeGreaterThan 0
        @($plan.Steps | Where-Object { $_.Package.Group -eq 'Infrastructure' }).Count | Should BeGreaterThan 0
    }

    It 'keeps year-less members until every eligible year is explicitly selected' {
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit -Year 2023,2024,2025,2026
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Generative Design For Revit' }).Count | Should Be 4
    }

    It 'protects shared components when an unselected Autodesk product is added' {
        $row = @(Get-FixtureRows)[0]
        $row.KeyName = 'new-inventor'
        $row.DisplayName = 'Autodesk Inventor 2025'
        $packages += ConvertTo-AdskPackage $row
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit,AutoCAD,Navisworks
        $plan.SharedRemoved | Should Be $false
        @($plan.Steps | Where-Object { $_.Package.Group -in @('Shared', 'Infrastructure') }).Count | Should Be 0
    }

    It 'does not let explicit Infrastructure or Shared groups bypass retained products' {
        $plan = New-AdskRemovalPlan -Packages $packages -Group Shared,Infrastructure
        $plan.Steps.Count | Should Be 0
        $plan.SharedRemoved | Should Be $false
    }

    It 'requires an explicit scope and rejects contradictory All filters' {
        { New-AdskRemovalPlan -Packages $packages } | Should Throw
        { New-AdskRemovalPlan -Packages $packages -All -Group Revit } | Should Throw
        { New-AdskRemovalPlan -Packages $packages -All -Year 2025 } | Should Throw
    }
}

Describe 'T8 Desktop Connector removal plan' {
    It 'selects Desktop Connector without Shared or Infrastructure while another product stays' {
        $rows = Get-Content (Join-Path $PSScriptRoot 'fixtures/arp-host.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $packages = @($rows | ForEach-Object { $_ } | ConvertTo-AdskPackage)
        $row = [pscustomobject]@{ Hive = 'HKLM'; View = '64'; KeyName = '{11111111-2222-3333-4444-555555555555}'; DisplayName = 'Autodesk Desktop Connector'; DisplayVersion = '16.0'; Publisher = 'Autodesk'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = $null; SystemComponent = 0; InstallLocation = 'C:\Program Files\Autodesk\Desktop Connector' }
        $packages += ConvertTo-AdskPackage $row
        $plan = New-AdskRemovalPlan -Packages $packages -Group DesktopConnector
        $plan.Steps.Count | Should Be 1
        $plan.Steps[0].Package.DisplayName | Should BeExactly 'Autodesk Desktop Connector'
        ($null -eq $plan.Steps[0].Package.Year) | Should Be $true
        @($plan.Steps | Where-Object { $_.Package.Group -in @('Shared', 'Infrastructure') }).Count | Should Be 0
        $plan.SharedRemoved | Should Be $false
    }
}

Describe 'Packages without a publisher' {
    BeforeEach {
        $packages = @(Get-FixtureRows | ConvertTo-AdskPackage)
        $row = @(Get-FixtureRows)[0]
        $row.KeyName = 'company-tools'
        $row.DisplayName = 'Company tools for Revit 2025'
        $row.Publisher = $null
        $packages += ConvertTo-AdskPackage $row
    }

    It 'are kept by default and selected only with IncludeThirdParty' {
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit -Year 2025
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Company tools for Revit 2025' }).Count | Should Be 0
        @($plan.Kept | Where-Object { $_.Package.DisplayName -eq 'Company tools for Revit 2025' -and $_.Reason -match 'no publisher' }).Count | Should Be 1
        $plan = New-AdskRemovalPlan -Packages $packages -Group Revit -Year 2025 -IncludeThirdParty
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Company tools for Revit 2025' }).Count | Should Be 1
    }

    It 'still protect shared components, because the owner of the entry is unknown' {
        $plan = New-AdskRemovalPlan -Packages $packages -All
        $plan.SharedRemoved | Should Be $false
        @($plan.Steps | Where-Object { $_.Package.Group -in @('Shared', 'Infrastructure') }).Count | Should Be 0
    }
}

Describe 'Products that cannot be removed automatically' {
    BeforeEach {
        $packages = @(Get-FixtureRows | ConvertTo-AdskPackage)
        $row = @(Get-FixtureRows)[0]
        $row.KeyName = 'manual-product'
        $row.DisplayName = 'Autodesk Inventor 2025'
        $row.QuietUninstallString = $null
        $row.UninstallString = '"C:\Program Files\Autodesk\Inventor 2025\setup.exe" /uninstall'
    }

    It 'skips an uninstaller without a silent mode and keeps the shared components' {
        $plan = New-AdskRemovalPlan -Packages ($packages + (ConvertTo-AdskPackage $row)) -All
        @($plan.Steps | Where-Object { $_.Package.DisplayName -eq 'Autodesk Inventor 2025' }).Count | Should Be 0
        @($plan.Skipped | Where-Object { $_.Package.DisplayName -eq 'Autodesk Inventor 2025' -and $_.Reason -match 'silent' -and -not $_.RemovedWithBundle }).Count | Should Be 1
        $plan.SharedRemoved | Should Be $false
        ($plan.SharedBlockedBy -join ',') | Should BeExactly 'Autodesk Inventor 2025'
        @($plan.Steps | Where-Object { $_.Package.Group -in @('Shared', 'Infrastructure') }).Count | Should Be 0
        @($plan.Kept | Where-Object { $_.Package.Group -eq 'Infrastructure' -and $_.Reason -match 'Autodesk Inventor 2025' }).Count | Should BeGreaterThan 0
    }

    It 'does the same for a product without any uninstall command' {
        $row.UninstallString = $null
        foreach ($hidden in @($null, 1)) {
            $row.SystemComponent = $hidden
            $plan = New-AdskRemovalPlan -Packages ($packages + (ConvertTo-AdskPackage $row)) -All
            $plan.SharedRemoved | Should Be $false
            ($plan.SharedBlockedBy -join ',') | Should BeExactly 'Autodesk Inventor 2025'
        }
    }

    It 'expects a hidden registration to go with the visible bundle of the same product' {
        $plan = New-AdskRemovalPlan -Packages $packages -All
        $plan.SharedRemoved | Should Be $true
        @($plan.SharedBlockedBy).Count | Should Be 0
        @($plan.Skipped | Where-Object { -not $_.RemovedWithBundle }).Count | Should Be 0
    }
}
