[CmdletBinding()]
param(
    [ValidateRange(1, 100)]
    [int]$ThresholdPercent = 80,

    [switch]$DryRun,

    [switch]$Log
)

$ErrorActionPreference = 'Stop'

if (-not ('WorkingSetRefresher.NativeMethods' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace WorkingSetRefresher
{
    [StructLayout(LayoutKind.Sequential)]
    public struct MEMORYSTATUSEX
    {
        public uint dwLength;
        public uint dwMemoryLoad;
        public ulong ullTotalPhys;
        public ulong ullAvailPhys;
        public ulong ullTotalPageFile;
        public ulong ullAvailPageFile;
        public ulong ullTotalVirtual;
        public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
    }

    public static class NativeMethods
    {
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX buffer);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr OpenProcess(uint desiredAccess, bool inheritHandle, uint processId);

        [DllImport("psapi.dll", SetLastError = true)]
        public static extern bool EmptyWorkingSet(IntPtr processHandle);

        [DllImport("kernel32.dll")]
        public static extern bool CloseHandle(IntPtr handle);
    }
}
'@ -ErrorAction Stop
}

function Get-MemorySnapshot {
    $status = New-Object WorkingSetRefresher.MEMORYSTATUSEX
    $status.dwLength = [uint32][Runtime.InteropServices.Marshal]::SizeOf([type][WorkingSetRefresher.MEMORYSTATUSEX])

    if (-not [WorkingSetRefresher.NativeMethods]::GlobalMemoryStatusEx([ref]$status)) {
        $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "GlobalMemoryStatusEx failed with Win32 error $errorCode."
    }

    [pscustomobject]@{
        TotalBytes     = [double]$status.ullTotalPhys
        AvailableBytes = [double]$status.ullAvailPhys
        UsedPercent    = (($status.ullTotalPhys - $status.ullAvailPhys) / [double]$status.ullTotalPhys) * 100
    }
}

function Get-RefreshTargets {
    $protectedNames = @(
        'csrss', 'lsass', 'services', 'smss', 'wininit', 'system', 'idle',
        'winlogon', 'svchost', 'registry', 'memory compression', 'secure system'
    )

    @(
        Get-Process -ErrorAction Stop | Where-Object {
            try {
                $processId = $_.Id
                $processName = $_.ProcessName
                ($processId -gt 4) -and
                    ($processId -ne $PID) -and
                    ($protectedNames -notcontains $processName.ToLowerInvariant())
            }
            catch {
                $false
            }
        }
    )
}

function Invoke-WorkingSetTrim {
    param(
        [Parameter(Mandatory = $true)]
        [int]$ProcessId
    )

    $processSetQuota = 0x0100
    $processQueryInformation = 0x0400
    $access = [uint32]($processSetQuota -bor $processQueryInformation)
    $handle = [WorkingSetRefresher.NativeMethods]::OpenProcess($access, $false, [uint32]$ProcessId)

    if ($handle -eq [IntPtr]::Zero) {
        return [pscustomobject]@{
            Success   = $false
            ErrorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        }
    }

    try {
        $success = [WorkingSetRefresher.NativeMethods]::EmptyWorkingSet($handle)
        $errorCode = 0
        if (-not $success) {
            $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        }

        [pscustomobject]@{
            Success   = $success
            ErrorCode = $errorCode
        }
    }
    finally {
        [void][WorkingSetRefresher.NativeMethods]::CloseHandle($handle)
    }
}

function Show-MemorySnapshot {
    param(
        [string]$Label,
        [object]$Snapshot
    )

    $availableGb = $Snapshot.AvailableBytes / 1GB
    Write-Host ('{0}: 使用率 {1:N1}% / 空き容量 {2:N2} GB' -f $Label, $Snapshot.UsedPercent, $availableGb)
}

$before = Get-MemorySnapshot
$shouldRun = $before.UsedPercent -ge $ThresholdPercent
$result = ''
$targets = @()
$trimmedCount = 0
$failedCount = 0
$failureDetails = @()
$didTrim = $false

Show-MemorySnapshot -Label '処理前' -Snapshot $before
Write-Host ('しきい値: {0}%（{1}）' -f $ThresholdPercent, $(if ($shouldRun) { '対象' } else { '未満' }))

if (-not $shouldRun) {
    $result = 'しきい値未満のため、解放処理は実行しませんでした。'
    Write-Host $result
}
else {
    $targets = @(Get-RefreshTargets)
    Write-Host ('解放対象候補: {0} プロセス' -f $targets.Count)

    if ($DryRun) {
        $result = 'DryRun: 条件を満たしましたが、解放処理は実行していません。'
        Write-Host $result
    }
    else {
        foreach ($process in $targets) {
            $targetId = $process.Id
            $targetName = $process.ProcessName
            try {
                $trimResult = Invoke-WorkingSetTrim -ProcessId $targetId
                if ($trimResult.Success) {
                    $trimmedCount++
                }
                else {
                    $failedCount++
                    $failureDetails += ('{0} (PID {1}, Win32 error {2})' -f $targetName, $targetId, $trimResult.ErrorCode)
                }
            }
            catch {
                $failedCount++
                $failureDetails += ('{0} (PID {1}): {2}' -f $targetName, $targetId, $_.Exception.Message)
            }
        }

        $didTrim = $true
        $result = '解放処理完了: 成功 {0} / スキップまたは失敗 {1} プロセス' -f $trimmedCount, $failedCount
        Write-Host $result
        if ($failureDetails.Count -gt 0) {
            Write-Warning ('処理できなかったプロセス: {0}' -f ($failureDetails -join '; '))
        }
    }
}

$after = Get-MemorySnapshot
Show-MemorySnapshot -Label '処理後' -Snapshot $after

if ($didTrim) {
    $availableDelta = $after.AvailableBytes - $before.AvailableBytes
    Write-Host (
        '空き物理メモリの純増減（解放量の目安）: {0:+0.0;-0.0;0.0} MB / {1:+0.000;-0.000;0.000} GB' -f
        ($availableDelta / 1MB), ($availableDelta / 1GB)
    )
}
else {
    Write-Host '解放量: 未実行'
}

if ($Log) {
    $logPath = Join-Path -Path $PSScriptRoot -ChildPath 'MemoryRefresh.log'
    $logLine = '{0} | 前: {1:N1}% / 後: {2:N1}% | 結果: {3}' -f `
        (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $before.UsedPercent, $after.UsedPercent, $result

    try {
        Add-Content -LiteralPath $logPath -Value $logLine -Encoding UTF8 -ErrorAction Stop
        Write-Host ('ログ保存先: {0}' -f $logPath)
    }
    catch {
        Write-Warning ('ログを保存できませんでした: {0}' -f $_.Exception.Message)
    }
}
