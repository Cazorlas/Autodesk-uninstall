function Write-AdskRemnantList {
    # One line per item: a table would cut long paths in a narrow console.
    param([string]$Title, [AllowEmptyCollection()][object[]]$Remnant = @(), [AllowEmptyCollection()][object[]]$Held = @())
    Write-Host $Title
    if (-not $Remnant.Count) { Write-Host '(không có)' }
    foreach ($item in $Remnant) {
        Write-Host ('{0} | {1}{2}{3}' -f $item.Path, $item.Kind, $(if ($item.UserData) { ' | dữ liệu người dùng' }), $(if ($item.Condition) { " | $($item.Condition)" }))
    }
    if ($Held.Count) { Write-Host 'Giữ lại:' }
    foreach ($item in $Held) { Write-Host ('{0} | {1}' -f $item.Path, $item.Reason) }
}

function Invoke-AdskCleanerFlow {
    param(
        [string[]]$Group,
        [int[]]$Year,
        [switch]$All,
        [switch]$Execute,
        [switch]$IncludeUserData,
        [switch]$IncludeThirdParty,
        [string]$LogRoot = "$env:ProgramData\AutodeskCleaner\Logs",
        [scriptblock]$Confirm = { param($message) (Read-Host "$message (y/N)") -eq 'y' }
    )
    $runId = Get-Date -Format 'yyyyMMdd-HHmmss'
    $logDir = Join-Path $LogRoot $runId
    $null = New-AdskDirectory -Path $logDir
    $null = Start-Transcript -LiteralPath (Join-Path $logDir ('console-' + [guid]::NewGuid().ToString('N') + '.txt')) -ErrorAction Stop
    try {
    $packages = @(Get-AdskPackage)
    $planOptions = @{ Packages = $packages; All = $All; IncludeThirdParty = $IncludeThirdParty }
    if ($Group) { $planOptions.Group = $Group }
    if ($Year) { $planOptions.Year = $Year }
    $plan = New-AdskRemovalPlan @planOptions
    Write-Host 'Kế hoạch gỡ cài đặt (Steps):'
    foreach ($step in $plan.Steps) { Write-Host ('{0}. {1} | {2} | {3}' -f $step.Order, $step.Action, $step.Package.DisplayName, $step.Reason) }
    foreach ($section in @('Kept', 'Skipped')) {
        Write-Host "${section}:"
        foreach ($entry in $plan.$section) {
            Write-Host ('{0} | {1}' -f $entry.Package.DisplayName, $entry.Reason)
        }
    }
    Write-Host "SharedRemoved: $($plan.SharedRemoved) | DryRun: $(-not $Execute)"
    if (@($plan.SharedBlockedBy).Count) {
        Write-Host "Giữ lại Licensing/ODIS và thành phần dùng chung vì phải gỡ tay: $($plan.SharedBlockedBy -join '; ')"
    } elseif ($plan.SharedRemoved) {
        Write-Host 'Licensing/ODIS và thành phần dùng chung chỉ được gỡ sau khi mọi sản phẩm ở trên đã gỡ xong; còn mục bị bỏ qua hoặc gỡ lỗi thì giữ lại.'
    }
    $result = $null
    $remnants = @()
    $cleanup = @()
    $held = New-Object System.Collections.ArrayList
    $aborted = $false
    # Selected packages without a usable command: hidden ones go with their bundle, the others stay until removed by hand.
    $selectedNoCommand = @($plan.Skipped | ForEach-Object { $_.Package })
    $goesWithBundle = @($plan.Skipped | Where-Object { $_.RemovedWithBundle } | ForEach-Object { $_.Package.Id })
    $selectedPackages = @($plan.Steps | ForEach-Object { $_.Package }) + $selectedNoCommand
    # Only the product's own folder: a shared InstallLocation (D:\Apps, C:\Windows) would match unrelated processes.
    $keptPackages = @($plan.Kept | ForEach-Object { $_.Package })
    $possibleUsers = @($keptPackages | Where-Object { (Test-AdskProtectedRoot -Path $_.InstallLocation) -and $_.Group -in @('Civil3D', 'Other') })
    $locatedUsers = @($keptPackages | Where-Object { -not (Test-AdskProtectedRoot -Path $_.InstallLocation) })
    $probePaths = @()
    $candidates = @($selectedPackages | Where-Object { Test-AdskProductFolder -Path $_.InstallLocation -Package $_ } |
        ForEach-Object { [pscustomobject]@{ Path = (ConvertTo-AdskNormalizedPath -Path $_.InstallLocation); Group = $_.Group; Year = $_.Year } } |
        Sort-Object Path -Unique)
    foreach ($candidate in $candidates) {
        $folder = @{ Path = $candidate.Path; Group = $candidate.Group; Year = $candidate.Year }
        if (Get-AdskFolderHolder @folder -Packages $locatedUsers) { continue }
        # Civil 3D and unknown products can run from the AutoCAD folder: show what is open there, but never close it.
        $holder = Get-AdskFolderHolder @folder -Packages $possibleUsers
        if (-not $holder) { $probePaths += $candidate.Path; continue }
        foreach ($process in @(Get-AdskProcessByPath -Path $candidate.Path)) {
            Write-Host ('Đang chạy, công cụ không tự đóng: {0} | {1} | {2}' -f $process.Id, $process.Path, $holder)
        }
    }
    $running = @($probePaths | ForEach-Object { Get-AdskProcessByPath -Path $_ } | Sort-Object Id -Unique)
    if ($running.Count) {
        Write-Host 'Tiến trình đang chạy trong thư mục sản phẩm được chọn:'
        foreach ($process in $running) { Write-Host ('{0} | {1}' -f $process.Id, $process.Path) }
    }
    if ($Execute) {
        # Everything the run may change is on screen before the question; -Confirm (or -Yes) never answers it.
        $leaving = @($plan.Steps | ForEach-Object { $_.Package }) + @($selectedNoCommand | Where-Object { $goesWithBundle -contains $_.Id })
        $staying = $keptPackages + @($selectedNoCommand | Where-Object { $goesWithBundle -notcontains $_.Id })
        $planned = @(Get-AdskRemnant -Projection -Packages $staying -Removed @($leaving | Select-Object Group, Year -Unique) -RemovedPackages $leaving -IncludeUserData:$IncludeUserData -InfrastructureRemoved:($plan.SharedRemoved -and $staying.Count -eq 0) -Held $held)
        Write-AdskRemnantList -Title 'Thư mục và khóa sẽ dọn sau khi gỡ (chỉ khi vẫn còn và không còn ai dùng):' -Remnant $planned -Held $held
        $held.Clear()
        if ((Read-Host 'Nhập GO để chạy thật đúng kế hoạch ở trên') -cne 'GO') {
            Write-Host 'Đã hủy; chưa gỡ sản phẩm nào.'
            $aborted = $true
        }
    }
    if ($running.Count -and -not $aborted) {
        if (-not (& $Confirm 'Đóng các tiến trình trong thư mục sản phẩm được chọn?')) {
            Write-Host 'Đã hủy; chưa gỡ sản phẩm nào.'
            $aborted = $true
        } elseif ($Execute) {
            # Some may have closed while the question was open, and a process that was not listed is left alone.
            $listed = @($running | ForEach-Object { '{0}|{1}' -f $_.Id, $_.Path })
            $probePaths | ForEach-Object { Get-AdskProcessByPath -Path $_ } | Sort-Object Id -Unique |
                Where-Object { $listed -contains ('{0}|{1}' -f $_.Id, $_.Path) } | ForEach-Object { Stop-AdskProcess -Id $_.Id }
        }
    }
    if (-not $aborted) {
        $result = Invoke-AdskRemovalPlan -Plan $plan -LogDir $logDir -DryRun:(-not $Execute)
        foreach ($step in @($result.Steps | Where-Object { $_.Status -in @('Skipped', 'Failed', 'TimedOut') })) {
            Write-Host ('{0}: {1} | {2}' -f $step.Status, $step.Step.Package.DisplayName, $step.Reason)
        }
        $remaining = @(Get-AdskPackage)
        $removed = @($selectedPackages | Select-Object Group, Year -Unique | Where-Object {
            $pair = $_
            -not @($result.FailedGroups | Where-Object { $_.Group -eq $pair.Group -and $_.Year -eq $pair.Year }).Count
        })
        $removedPackages = @()
        $removedNoCommand = @($selectedNoCommand | Where-Object {
            $package = $_
            $groupSucceeded = @($removed | Where-Object { $_.Group -eq $package.Group -and $_.Year -eq $package.Year }).Count -gt 0
            $gone = if ($Execute) { @($remaining | Where-Object { $_.Id -eq $package.Id }).Count -eq 0 } else { $goesWithBundle -contains $package.Id }
            $groupSucceeded -and $gone
        })
        if (-not $Execute) {
            $removedPackages = @($plan.Steps.Package) + $removedNoCommand
            # Preview the inventory after the planned removals, without changing the host.
            $remaining = @($plan.Kept | ForEach-Object { $_.Package }) + @($plan.Skipped | Where-Object {
                $removedNoCommand.Id -notcontains $_.Package.Id
            } | ForEach-Object { $_.Package })
        } else {
            $removedPackages = @($result.Steps | Where-Object {
                $stepResult = $_
                $package = $stepResult.Step.Package
                $stepResult.Status -in @('Succeeded', 'AlreadyGone') -and
                    @($removed | Where-Object { $_.Group -eq $package.Group -and $_.Year -eq $package.Year }).Count -gt 0
            } | ForEach-Object { $_.Step.Package }) + $removedNoCommand
        }
        # A timed-out installer may still be running; do not move its files.
        if (-not $result.Stopped) {
            $infra = $plan.SharedRemoved -and @($result.FailedGroups).Count -eq 0 -and $remaining.Count -eq 0
            $remnants = @(Get-AdskRemnant -Packages $remaining -Removed $removed -RemovedPackages $removedPackages -IncludeUserData:$IncludeUserData -InfrastructureRemoved:$infra -Projection:(-not $Execute) -Held $held)
            if ($Execute) {
                foreach ($item in @($remnants | Where-Object { $planned.Path -notcontains $_.Path })) {
                    $null = $held.Add([pscustomobject]@{ Path = $item.Path; Group = $item.Group; Year = $item.Year; Reason = 'not in the plan that was shown before GO' })
                }
                $remnants = @($remnants | Where-Object { $planned.Path -contains $_.Path })
            }
            Write-AdskRemnantList -Title 'Phần dư có thể chuyển vào quarantine:' -Remnant $remnants -Held $held
            if ($remnants.Count -and (& $Confirm 'Chuyển phần dư đã liệt kê vào quarantine?')) {
                $cleanup = @(Invoke-AdskRemnantCleanup -Remnant $remnants -RunId $runId -DryRun:(-not $Execute))
                $cleanup | Format-Table -AutoSize | Out-Host
            }
        }
    }
    $findings = @()
    if (-not $aborted) {
        $findings = @(Test-AdskReinstallReadiness)
        Write-Host 'Kiểm tra sẵn sàng cài lại:'
        $findings | Format-List Severity, Code, Message, Target, Fix | Out-Host
    }
    $summary = [pscustomobject]@{
        RunId = $runId; LogDir = $logDir; Plan = $plan; Result = $result
        Remnants = $remnants; Held = @($held); Cleanup = $cleanup; Findings = $findings
        RebootRequired = [bool]($result.RebootRequired -or @($findings | Where-Object Code -eq 'PendingReboot').Count)
    }
    $report = @(
        "RunId: $runId", "LogDir: $logDir", "DryRun: $(-not $Execute)", "Aborted: $aborted",
        "RebootRequired: $($summary.RebootRequired)", "SharedRemoved: $($plan.SharedRemoved)",
        "SharedBlockedBy: $($plan.SharedBlockedBy -join '; ')",
        'Steps:', ($plan.Steps | Select-Object Order, @{n='Product';e={$_.Package.DisplayName}}, Action, Reason | Format-Table -AutoSize | Out-String -Width 240),
        'Kept:', ($plan.Kept | Format-List * | Out-String -Width 240),
        'Skipped:', ($plan.Skipped | Format-List * | Out-String -Width 240),
        'Result:', ($result | Format-List * | Out-String -Width 240),
        'Remnants:', ($remnants | Format-List * | Out-String -Width 240),
        'Held:', ($held | Format-List * | Out-String -Width 240),
        'Cleanup:', ($cleanup | Format-List * | Out-String -Width 240),
        'Findings:', ($findings | Format-List * | Out-String -Width 240)
    )
    Set-Content -LiteralPath (Join-Path $logDir 'summary.txt') -Value $report -Encoding UTF8 -ErrorAction Stop
    $summary
    } finally { $null = Stop-Transcript }
}
