[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Install', 'Uninstall', 'Start', 'Stop', 'Status')]
    [string]$Action,
    [string]$RimeUserDir,
    [string]$TestTaskName,
    [string]$TestLegacyTaskName
)

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$taskName = if ($TestTaskName) {
    if ($TestTaskName -notmatch '^RimeCloudPinyinAsync-test-[a-f0-9]{32}$') {
        throw 'Invalid isolated test task name.'
    }
    $TestTaskName
} else { 'RimeCloudPinyinAsync-' + $identity.User.Value }
if ($TestLegacyTaskName -and (-not $TestTaskName -or
    $TestLegacyTaskName -notmatch '^RimeCloudPinyinAsync-legacy-test-[a-f0-9]{32}$')) {
    throw 'Invalid isolated legacy test task name.'
}
$task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue

if ($Action -eq 'Status') {
    if (-not $task) { throw "Scheduled task not found: $taskName" }
    $info = Get-ScheduledTaskInfo -TaskName $taskName
    $heartbeat = $null
    if ($task.Actions[0].Arguments -match '^"([^"]+)"') {
        $heartbeat = Get-Item -LiteralPath (Join-Path $Matches[1] 'cloud_pinyin_async.heartbeat') -ErrorAction SilentlyContinue
    }
    [pscustomobject]@{
        TaskName = $taskName
        State = $task.State
        LastRunTime = $info.LastRunTime
        LastTaskResult = $info.LastTaskResult
        Heartbeat = if ($heartbeat) { $heartbeat.LastWriteTime } else { $null }
    }
    return
}
if ($Action -in @('Stop', 'Uninstall')) {
    if ($task) {
        Disable-ScheduledTask -TaskName $taskName | Out-Null
        if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName }
        if ($Action -eq 'Uninstall') { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false }
    }
    return
}
if ($Action -eq 'Start') {
    if (-not $task) { throw "Scheduled task not found: $taskName" }
    Enable-ScheduledTask -TaskName $taskName | Out-Null
    Start-ScheduledTask -TaskName $taskName
    return
}

if (-not $RimeUserDir) {
    $weasel = Get-ItemProperty 'HKCU:\Software\Rime\Weasel' -ErrorAction SilentlyContinue
    if ($weasel -and $weasel.RimeUserDir) { $RimeUserDir = $weasel.RimeUserDir }
    else { $RimeUserDir = Join-Path $env:APPDATA 'Rime' }
}
$directory = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($RimeUserDir))
$helper = Join-Path $directory 'cloud_pinyin_async_helper.exe'
if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
    throw "Helper does not exist: $helper"
}

if (-not ('RimeCloudFileIdentity' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
public static class RimeCloudFileIdentity {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern uint GetFinalPathNameByHandle(SafeFileHandle handle, StringBuilder path, uint length, uint flags);
}
'@
}
function Get-FinalPath([string]$path) {
    $file = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
        ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $buffer = New-Object Text.StringBuilder 32768
        $length = [RimeCloudFileIdentity]::GetFinalPathNameByHandle($file.SafeFileHandle, $buffer, $buffer.Capacity, 0)
        if ($length -eq 0 -or $length -ge $buffer.Capacity) {
            throw "Cannot resolve file path: $path"
        }
        return $buffer.ToString()
    } finally { $file.Dispose() }
}
$resolvedHelper = Get-FinalPath $helper
if (-not $TestTaskName -or $TestLegacyTaskName) {
    $legacyName = if ($TestLegacyTaskName) { $TestLegacyTaskName } else { 'RimeCloudPinyinHelper' }
    $legacy = Get-ScheduledTask -TaskName $legacyName -ErrorAction SilentlyContinue
    if ($legacy) {
        $owner = (New-Object Security.Principal.NTAccount($legacy.Principal.UserId)).Translate([Security.Principal.SecurityIdentifier])
        if ($owner.Value -ne $identity.User.Value -or $legacy.Actions.Count -ne 1 -or
            -not (Test-Path -LiteralPath $legacy.Actions[0].Execute -PathType Leaf) -or
            -not [string]::Equals((Get-FinalPath $legacy.Actions[0].Execute), $resolvedHelper, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'The existing RimeCloudPinyinHelper task does not match this user and helper; inspect it before migration.'
        }
        Disable-ScheduledTask -TaskName $legacy.TaskName | Out-Null
        if ($legacy.State -eq 'Running') { Stop-ScheduledTask -TaskName $legacy.TaskName }
        Unregister-ScheduledTask -TaskName $legacy.TaskName -Confirm:$false
    }
}
if ($task -and $task.State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName }
if (-not $TestTaskName) {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    foreach ($process in Get-CimInstance Win32_Process -Filter "Name = 'cloud_pinyin_async_helper.exe'") {
        if ($process.SessionId -eq $session -and $process.ExecutablePath -and
            [string]::Equals((Get-FinalPath $process.ExecutablePath), $resolvedHelper, [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Process -Id $process.ProcessId -Force
            Wait-Process -Id $process.ProcessId -Timeout 10 -ErrorAction SilentlyContinue
        }
    }
}

$arguments = '"' + $directory + '"'
if ($TestTaskName) { $arguments += ' --test-mode' }
$actionDefinition = New-ScheduledTaskAction -Execute $helper -Argument $arguments
$logon = New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
$periodic = New-ScheduledTaskTrigger -Daily -At '00:00'
$interval = if ($TestTaskName) { 'PT1M' } else { 'PT5M' }
$periodic.Repetition = New-CimInstance -Namespace 'root/Microsoft/Windows/TaskScheduler' `
    -ClassName MSFT_TaskRepetitionPattern -ClientOnly -Property @{ Interval = $interval }
$principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
Register-ScheduledTask -TaskName $taskName -Action $actionDefinition -Trigger @($logon, $periodic) `
    -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
Write-Output "Started scheduled task: $taskName"
