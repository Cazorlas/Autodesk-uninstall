# --- side-effect wrappers (T3) ---
function New-AdskDirectory {
    param([Parameter(Mandatory = $true)][string]$Path)
    New-Item -Path $Path -ItemType Directory -Force -ErrorAction Stop
}

function Remove-AdskRegistryValue {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Name)
    Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop
}
# --- end side-effect wrappers (T3) ---

function Get-AdskRemnantCatalog {
    param([string[]]$Group = @('Revit', 'AutoCAD', 'Navisworks', 'DesktopConnector'),
        [int[]]$Year = @(2010..2099), [switch]$InfrastructureRemoved, [object[]]$Packages = @())
    $templates = @(
        @('Revit', '%ProgramFiles%\Autodesk\Revit {Y}', $false),
        @('Revit', '%ProgramData%\Autodesk\RVT {Y}', $false),
        @('Revit', '%ProgramData%\Autodesk\Revit\Addins\{Y}', $true),
        @('Revit', '%ProgramFiles%\Autodesk\Revit Interoperability {Y}', $false),
        @('Revit', '%ProgramData%\Autodesk\Revit Interoperability {Y}', $false),
        @('Revit', '%ProgramData%\Autodesk\Revit Server {Y}', $false),
        @('Revit', '%ProgramData%\Autodesk\Revit Steel Connections {Y}', $false),
        @('Revit', '%APPDATA%\Autodesk\Revit\Autodesk Revit {Y}', $true),
        @('Revit', '%APPDATA%\Autodesk\Revit\Addins\{Y}', $true),
        @('Revit', '%LOCALAPPDATA%\Autodesk\Revit\Autodesk Revit {Y}', $true),
        @('Revit', 'HKCU:\Software\Autodesk\Revit\Autodesk Revit {Y}', $true),
        @('AutoCAD', '%ProgramFiles%\Autodesk\AutoCAD {Y}', $false),
        @('AutoCAD', '%APPDATA%\Autodesk\AutoCAD {Y}', $true),
        @('AutoCAD', '%LOCALAPPDATA%\Autodesk\AutoCAD {Y}', $true),
        @('AutoCAD', '%ProgramData%\Autodesk\AutoCAD {Y}', $false),
        @('Navisworks', '%ProgramFiles%\Autodesk\Navisworks Manage {Y}', $false),
        @('Navisworks', '%ProgramFiles%\Autodesk\Navisworks Simulate {Y}', $false),
        @('Navisworks', '%ProgramFiles%\Autodesk\Navisworks Freedom {Y}', $false),
        @('Navisworks', '%ProgramFiles%\Autodesk\Navisworks Exporters {Y}', $false),
        @('Navisworks', '%APPDATA%\Autodesk Navisworks Manage {Y}', $true),
        @('Navisworks', '%ProgramData%\Autodesk\Navisworks Manage {Y}', $false),
        @('DesktopConnector', '%ProgramFiles%\Autodesk\Desktop Connector', $false),
        @('DesktopConnector', '%LOCALAPPDATA%\Autodesk\Desktop Connector', $true)
    )
    foreach ($template in $templates) {
        if ($Group -notcontains $template[0]) { continue }
        $years = @($null)
        if ($template[1].Contains('{Y}')) { $years = $Year }
        foreach ($y in $years) {
            if ($null -ne $y -and ($y -lt 2010 -or $y -gt 2099)) { throw 'Invalid product year.' }
            [pscustomobject]@{ Path = [Environment]::ExpandEnvironmentVariables($template[1].Replace('{Y}', [string]$y))
                Kind = $(if ($template[1] -like 'HKCU:*') { 'RegistryKey' } else { 'Folder' })
                Group = $template[0]; Year = $y; UserData = $template[2]; Reason = 'Product fully uninstalled' }
        }
    }
    if ($InfrastructureRemoved -and @($Packages).Count -eq 0) {
        foreach ($path in @('%ProgramFiles%\Autodesk\AdODIS', '%ProgramData%\Autodesk\ODIS',
            '%ProgramFiles(x86)%\Common Files\Autodesk Shared\AdskLicensing',
            '%ProgramData%\Autodesk\AdskLicensingService', '%ProgramFiles(x86)%\Autodesk\Genuine Service',
            '%ProgramFiles%\Autodesk\AdskIdentityManager', '%ProgramFiles%\Autodesk\Autodesk Access')) {
            [pscustomobject]@{ Path = [Environment]::ExpandEnvironmentVariables($path); Kind = 'Folder'
                Group = 'Infrastructure'; Year = $null; UserData = $false; Reason = 'No Autodesk package remains' }
        }
    }
}

function ConvertTo-AdskNormalizedPath {
    param([string]$Path)
    $normalized = [Environment]::ExpandEnvironmentVariables($Path.Trim()) -replace '\\+', '\'
    if ($normalized -match '^[A-Za-z]:\\') { $normalized = [IO.Path]::GetFullPath($normalized) }
    $normalized.TrimEnd('\')
}

function Test-AdskProtectedRoot {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $true }
    $normalized = ConvertTo-AdskNormalizedPath -Path $Path
    if ($normalized -match '^[A-Za-z]:$' -or
        $normalized -match '^[A-Za-z]:\\(?:Program Files(?: \(x86\))?|ProgramData|Users(?:\\[^\\]+(?:\\AppData\\(?:Roaming|Local))?)?)$' -or
        $normalized -match '(?:^|\\)(?:Autodesk|Autodesk Shared|Common Files)$') { return $true }
    if ($env:USERPROFILE -and $normalized -eq (ConvertTo-AdskNormalizedPath -Path $env:USERPROFILE)) { return $true }
    return $false
}

function Assert-AdskRemnantPath {
    param([string]$Path)
    if ($Path -match '^HKCU:\\Software\\Autodesk\\Revit\\Autodesk Revit 20\d\d$') { return }
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path -match '[%*?]' -or $Path -match '(?:^|\\)\.\.(?:\\|$)') {
        throw "Unsafe remnant path: $Path"
    }
    $normalized = ConvertTo-AdskNormalizedPath -Path $Path
    if (Test-AdskProtectedRoot -Path $normalized) { throw "Unsafe remnant root: $Path" }
    foreach ($workspace in @('DC', 'ACCDocs')) {
        $protected = "$env:USERPROFILE\$workspace"
        if ($normalized -eq $protected -or $normalized.StartsWith($protected + '\', [StringComparison]::OrdinalIgnoreCase)) {
            throw "Protected workspace: $Path"
        }
    }
}

function Test-AdskProductFolder {
    # An InstallLocation is only what the installer wrote: it can name a shared folder such as D:\Apps. It counts as the
    # product's own folder only when the folder name itself is the product name with its year.
    param([string]$Path, [Parameter(Mandatory = $true)][psobject]$Package)
    if ($Package.ThirdParty -or $Package.Group -in @('Shared', 'Infrastructure')) { return $false }
    if ((Test-AdskProtectedRoot -Path $Path) -or $Path -match '(?:^|[\\/])\.\.(?:[\\/]|$)') { return $false }
    $normalized = ConvertTo-AdskNormalizedPath -Path $Path
    if ($normalized -notmatch '^[A-Za-z]:\\' -or $normalized -match '^[A-Za-z]:\\(?:Windows|Users)(?:\\|$)') { return $false }
    $leaf = $normalized.Substring($normalized.LastIndexOf('\') + 1)
    if ($Package.Group -eq 'DesktopConnector') { return $leaf -eq 'Desktop Connector' }
    if ($null -eq $Package.Year) { return $false }
    $names = switch ($Package.Group) {
        'Revit' { 'Revit {0}' }
        'AutoCAD' { 'AutoCAD {0}' }
        'Navisworks' { 'Navisworks Manage {0}', 'Navisworks Simulate {0}', 'Navisworks Freedom {0}', 'Navisworks Exporters {0}' }
        'Civil3D' { 'Civil 3D {0}' }
        'Inventor' { 'Inventor {0}' }
        '3dsMax' { '3ds Max {0}' }
        'Maya' { 'Maya{0}', 'Maya {0}' }
    }
    $names = @($names | ForEach-Object { $_ -f $Package.Year })
    $displayName = ([string]$Package.DisplayName -replace '\bAutodesk\s+', '').Trim()
    if ($displayName -match '[a-z]' -and $displayName -match "\b$($Package.Year)\b") { $names += $displayName }
    $names -contains $leaf
}

function Get-AdskFolderHolder {
    # Returns why a remaining package may still use the folder, or nothing. A package with no install location, or only an
    # Autodesk root, could be anywhere: AutoCAD verticals such as Civil 3D run from the AutoCAD folder of the same year.
    param([Parameter(Mandatory = $true)][string]$Path, [string]$Group, [AllowNull()][object]$Year,
        [AllowEmptyCollection()][object[]]$Packages = @())
    foreach ($package in $Packages) {
        if (-not (Test-AdskProtectedRoot -Path $package.InstallLocation)) {
            $installed = ConvertTo-AdskNormalizedPath -Path $package.InstallLocation
            if ($installed -eq $Path -or $installed.StartsWith($Path + '\', [StringComparison]::OrdinalIgnoreCase) -or
                $Path.StartsWith($installed + '\', [StringComparison]::OrdinalIgnoreCase)) { return "in use by $($package.DisplayName)" }
            continue
        }
        if ($package.Role -eq 'DevTool' -or ($package.Group -in @('Shared', 'Infrastructure') -and -not $package.ThirdParty)) { continue }
        # Only AutoCAD folders are known to be shared, so any product of that year counts there. Year-less Autodesk products
        # (ReCap) come with most installs and count only for AutoCAD. An entry without a publisher could be anything.
        $sameYear = $null -ne $package.Year -and $package.Year -eq $Year
        $possible = ($Group -eq 'AutoCAD' -and ($sameYear -or ($null -eq $package.Year -and $package.Group -in @('Civil3D', 'Other')))) -or
            ($package.ThirdParty -and [string]::IsNullOrWhiteSpace($package.Publisher) -and
                $package.Group -in @($Group, 'Other') -and ($sameYear -or $null -eq $package.Year))
        if ($possible) { return "may be used by $($package.DisplayName), which has no usable install location" }
    }
}

function Get-AdskRemnant {
    # -Held (an ArrayList) receives the existing folders that stay, each with its reason.
    # -Projection is for a plan that has not run yet: a folder with a service in it is listed with a Condition.
    param([AllowEmptyCollection()][object[]]$Packages = @(), [AllowEmptyCollection()][object[]]$Removed = @(),
        [switch]$IncludeUserData, [switch]$InfrastructureRemoved, [switch]$Projection,
        [AllowEmptyCollection()][object[]]$RemovedPackages = @(),
        [System.Collections.ArrayList]$Held = (New-Object System.Collections.ArrayList))
    $catalog = @(Get-AdskRemnantCatalog -InfrastructureRemoved:$InfrastructureRemoved -Packages $Packages)
    $serviceExecutables = @(foreach ($service in Get-AdskService) {
        $exe = (Split-AdskCommand -Command $service.PathName).Exe
        if (-not [string]::IsNullOrWhiteSpace($exe)) { ConvertTo-AdskNormalizedPath -Path $exe }
    })
    $unrecognized = @()
    foreach ($package in $RemovedPackages) {
        if (-not @($Removed | Where-Object { $_.Group -eq $package.Group -and $_.Year -eq $package.Year }).Count) { continue }
        if (Test-AdskProtectedRoot -Path $package.InstallLocation) { continue }
        $location = ConvertTo-AdskNormalizedPath -Path $package.InstallLocation
        try { Assert-AdskRemnantPath $location }
        catch {
            if ($_.Exception.Message -like 'Protected workspace*') { throw }
            # One malformed or network location must not stop the run.
            $null = $Held.Add([pscustomobject]@{ Path = $location; Group = $package.Group; Year = $package.Year; Reason = 'not a usable local path' })
            continue
        }
        $entry = [pscustomobject]@{ Path = $location
            Kind = 'Folder'; Group = $package.Group; Year = $package.Year; UserData = $false
            Reason = 'install location of removed package'; Product = $package.DisplayName }
        if (Test-AdskProductFolder -Path $package.InstallLocation -Package $package) { $catalog += $entry }
        else { $unrecognized += $entry }
    }
    $seen = @{}
    foreach ($item in $catalog) {
        $reason = $null
        if ($item.Group -eq 'Infrastructure') {
            if (-not $InfrastructureRemoved -or @($Packages).Count -gt 0) { continue }
            # No ARP uninstall evidence means these reinstall-critical components stay in place.
            $component = $null
            if ($item.Path -match '\\(?:AdODIS|ODIS)$') { $component = 'ODIS|Autodesk Installer' }
            elseif ($item.Path -match '\\(?:AdskLicensing|AdskLicensingService)$') { $component = 'Licensing' }
            if ($component -and -not @($RemovedPackages | Where-Object {
                $_.Group -eq 'Infrastructure' -and $_.Kind -ne 'None' -and $_.DisplayName -match $component
            }).Count) { $reason = 'no uninstall entry for this component; needed for a reinstall' }
        } elseif (-not @($Removed | Where-Object { $_.Group -eq $item.Group -and $_.Year -eq $item.Year }).Count) { continue }
        if ($item.UserData -and -not $IncludeUserData) { continue }
        Assert-AdskRemnantPath $item.Path
        $item.Path = ConvertTo-AdskNormalizedPath -Path $item.Path
        if ($seen.ContainsKey($item.Path) -or -not (Test-AdskPath -Path $item.Path)) { continue }
        $seen[$item.Path] = $true
        if (-not $reason -and $item.Group -ne 'Infrastructure') {
            $sibling = @($Packages | Where-Object {
                $_.Group -eq $item.Group -and $_.Year -eq $item.Year -and -not $_.ThirdParty -and $_.Role -ne 'DevTool'
            })
            if ($sibling.Count) { $reason = "same product and year still installed: $($sibling[0].DisplayName)" }
        }
        $condition = $null
        if (-not $reason -and $item.Kind -eq 'Folder' -and @($serviceExecutables | Where-Object {
            $_.StartsWith($item.Path + '\', [StringComparison]::OrdinalIgnoreCase)
        }).Count) {
            if ($Projection) { $condition = 'only if the service in it is gone after the uninstall' }
            else { $reason = 'a registered service still runs from this folder' }
        }
        if (-not $reason) { $reason = Get-AdskFolderHolder -Path $item.Path -Group $item.Group -Year $item.Year -Packages $Packages }
        if (-not $reason) { $item | Add-Member -NotePropertyName Condition -NotePropertyValue $condition -Force -PassThru }
        else { $null = $Held.Add([pscustomobject]@{ Path = $item.Path; Group = $item.Group; Year = $item.Year; Reason = $reason }) }
    }
    foreach ($item in $unrecognized) {
        if ($seen.ContainsKey($item.Path) -or -not (Test-AdskPath -Path $item.Path)) { continue }
        $seen[$item.Path] = $true
        $null = $Held.Add([pscustomobject]@{ Path = $item.Path; Group = $item.Group; Year = $item.Year
            Reason = "not recognized as the own folder of $($item.Product)" })
    }
}

function Get-AdskQuarantineDestination {
    param([string]$Path, [string]$RunId, [string]$QuarantineRoot)
    if ($RunId -notmatch '^[A-Za-z0-9_-]+$') { throw 'Invalid quarantine RunId.' }
    $registry = $Path -match '^HK(?:CU|LM):?\\'
    $drive = if ($registry) { [IO.Path]::GetPathRoot($env:ProgramData) } else { [IO.Path]::GetPathRoot($Path) }
    if ($drive -notmatch '^[A-Za-z]:\\$') { throw 'Quarantine requires a local drive.' }
    $root = $drive + 'AutodeskCleaner.Quarantine'
    if ($QuarantineRoot) {
        $root = [IO.Path]::GetFullPath($QuarantineRoot).TrimEnd('\')
        if ([IO.Path]::GetPathRoot($root) -ne $drive -or $root -eq $drive.TrimEnd('\')) { throw 'Quarantine must be on the same drive, below its root.' }
    }
    $relative = if ($registry) { 'Registry\' + ($Path -replace ':', '') + '.reg' } else { $Path.Substring(3) }
    $destination = "$root\$RunId\$relative"
    if ($destination.StartsWith($Path.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Quarantine cannot be inside the source.' }
    $destination
}

function Invoke-AdskRemnantCleanup {
    param([AllowEmptyCollection()][object[]]$Remnant = @(), [Parameter(Mandatory = $true)][string]$RunId,
        [switch]$DryRun, [string]$QuarantineRoot)
    foreach ($item in $Remnant) {
        $destination = $null
        $action = 'Failed'
        $errorText = $null
        try {
            Assert-AdskRemnantPath $item.Path
            # Accept catalog entries and install locations recognized as the product's own folder; registry keys still require the catalog.
            $allowed = @(Get-AdskRemnantCatalog -InfrastructureRemoved)
            if (-not @($allowed | Where-Object { (ConvertTo-AdskNormalizedPath -Path $_.Path) -eq (ConvertTo-AdskNormalizedPath -Path $item.Path) -and $_.Kind -eq $item.Kind }).Count -and
                -not ($item.Kind -eq 'Folder' -and $item.Reason -eq 'install location of removed package' -and -not $item.UserData -and
                    (Test-AdskProductFolder -Path $item.Path -Package ([pscustomobject]@{ Group = $item.Group; Year = $item.Year; DisplayName = $item.Product })))) { throw 'Path is not a catalog remnant.' }
            $destination = Get-AdskQuarantineDestination -Path $item.Path -RunId $RunId -QuarantineRoot $QuarantineRoot
            if ($DryRun) { $action = 'DryRun' }
            else {
                if (Test-AdskPath -Path $destination) { throw 'Quarantine destination already exists.' }
                $null = New-AdskDirectory -Path ([IO.Path]::GetDirectoryName($destination))
                if ($item.Kind -eq 'RegistryKey') {
                    $null = Export-AdskRegistryKey -Path ($item.Path -replace ':', '') -Destination $destination
                    Remove-AdskRegistryKey -Path $item.Path
                    $action = 'Exported+Deleted'
                } else {
                    Move-AdskItem -Path $item.Path -Destination $destination
                    $action = 'Moved'
                }
            }
        } catch { $errorText = $_.Exception.Message }
        [pscustomobject]@{ Path = $item.Path; Action = $action; Destination = $destination; Error = $errorText }
    }
}
