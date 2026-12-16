$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ('rime service test ' + [guid]::NewGuid().ToString('N'))
$name = 'RimeCloudPinyinAsync-test-' + [guid]::NewGuid().ToString('N')
$legacyName = 'RimeCloudPinyinAsync-legacy-test-' + [guid]::NewGuid().ToString('N')
$alias = $root + '-junction'
$manager = Join-Path $PSScriptRoot '..\manage-helper.ps1'
$helper = Join-Path $PSScriptRoot '..\dist\cloud_pinyin_async_helper.exe'
$installedHelper = Join-Path $root 'cloud_pinyin_async_helper.exe'
New-Item -ItemType Directory -Path $root | Out-Null
function Wait-Helper([int]$exclude, [int]$seconds) {
    $deadline = [DateTime]::UtcNow.AddSeconds($seconds)
    do {
        $process = Get-CimInstance Win32_Process -Filter "Name = 'cloud_pinyin_async_helper.exe'" |
            Where-Object { $_.ExecutablePath -eq $installedHelper -and $_.ProcessId -ne $exclude } |
            Select-Object -First 1
        if ($process) { return $process }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'Scheduled helper did not start or recover.'
}
try {
    Copy-Item -LiteralPath $helper -Destination $root
    New-Item -ItemType Junction -Path $alias -Target $root | Out-Null
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $oldAction = New-ScheduledTaskAction -Execute (Join-Path $alias 'cloud_pinyin_async_helper.exe') -Argument ('"' + $alias + '"')
    $oldTrigger = New-ScheduledTaskTrigger -AtLogOn -User $identity
    $oldPrincipal = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $legacyName -Action $oldAction -Trigger $oldTrigger -Principal $oldPrincipal | Out-Null
    & $manager -Action Install -RimeUserDir $root -TestTaskName $name -TestLegacyTaskName $legacyName
    if (Get-ScheduledTask -TaskName $legacyName -ErrorAction SilentlyContinue) { throw 'Legacy task survived migration.' }
    & $manager -Action Stop -TestTaskName $name
    if (Get-CimInstance Win32_Process -Filter "Name = 'cloud_pinyin_async_helper.exe'" |
        Where-Object { $_.ExecutablePath -eq $installedHelper }) {
        throw 'Immediate stop returned before the helper exited.'
    }
    & $manager -Action Start -TestTaskName $name
    $first = Wait-Helper 0 20
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    $heartbeat = Join-Path $root 'cloud_pinyin_async.heartbeat'
    while (-not (Test-Path -LiteralPath $heartbeat) -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 200
    }
    if (-not (Test-Path -LiteralPath $heartbeat)) { throw 'Scheduled helper did not write a heartbeat.' }
    $task = Get-ScheduledTask -TaskName $name
    if ($task.Settings.DisallowStartIfOnBatteries -or $task.Settings.StopIfGoingOnBatteries) {
        throw 'Scheduled helper is restricted on battery power.'
    }
    Stop-Process -Id $first.ProcessId -Force
    $second = Wait-Helper $first.ProcessId 80
    & $manager -Action Stop -TestTaskName $name
    if ((Get-ScheduledTask -TaskName $name).Settings.Enabled) { throw 'Stop did not disable automatic recovery.' }
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ((Get-Process -Id $second.ProcessId -ErrorAction SilentlyContinue) -and [DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 200
    }
    if (Get-Process -Id $second.ProcessId -ErrorAction SilentlyContinue) { throw 'Stopped helper is still running.' }
    & $manager -Action Start -TestTaskName $name
    $null = Wait-Helper $second.ProcessId 20
    & $manager -Action Uninstall -TestTaskName $name
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { throw 'Task survived uninstall.' }
    Write-Output 'Windows helper service regression: PASS'
} finally {
    & $manager -Action Uninstall -TestTaskName $name
    if (Get-ScheduledTask -TaskName $legacyName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $legacyName -Confirm:$false
    }
    if (Test-Path -LiteralPath $alias) { [IO.Directory]::Delete($alias) }
    Remove-Item -LiteralPath $root -Recurse -Force
}
