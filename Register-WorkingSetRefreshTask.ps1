[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 100)]
    [int]$ThresholdPercent = 80,

    [switch]$Log,

    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'WorkingSetRefresh-CurrentUser',

    [switch]$ReplaceExisting
)

$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path -Path $PSScriptRoot -ChildPath 'Refresh-WorkingSet.ps1'
if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
    throw "対象スクリプトが見つかりません: $scriptPath"
}

$powerShellCommand = Get-Command -Name 'powershell.exe' -ErrorAction Stop
$powerShellPath = $powerShellCommand.Source
$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$taskPath = '\'

$existingTask = Get-ScheduledTask -TaskName $TaskName -TaskPath $taskPath -ErrorAction SilentlyContinue
if ($existingTask -and -not $ReplaceExisting) {
    throw "同名のタスクが既にあります: $TaskName 。置き換える場合は -ReplaceExisting を指定してください。"
}

$arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "{0}" -ThresholdPercent {1}' -f `
    $scriptPath, $ThresholdPercent
if ($Log) {
    $arguments += ' -Log'
}

$action = New-ScheduledTaskAction `
    -Execute $powerShellPath `
    -Argument $arguments `
    -WorkingDirectory $PSScriptRoot

$trigger = New-ScheduledTaskTrigger `
    -Once `
    -At (Get-Date).AddMinutes(15) `
    -RepetitionInterval (New-TimeSpan -Minutes 15)

$settings = New-ScheduledTaskSettingsSet `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
    -MultipleInstances IgnoreNew `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries

$principal = New-ScheduledTaskPrincipal `
    -UserId $currentUser `
    -LogonType Interactive `
    -RunLevel Limited

$description = '15分ごとに物理メモリ使用率を確認し、設定しきい値以上ならプロセスのワーキングセットを解放します。'

if ($PSCmdlet.ShouldProcess("$TaskName ($currentUser)", 'タスクを登録')) {
    Register-ScheduledTask `
        -TaskName $TaskName `
        -TaskPath $taskPath `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Principal $principal `
        -Description $description `
        -Force:$ReplaceExisting | Out-Null

    Write-Host ('タスクを登録しました: {0}' -f $TaskName)
    Write-Host ('初回実行: 約15分後 / 以降: 15分ごと / 実行ユーザー: {0}' -f $currentUser)
    Write-Host ('しきい値: {0}% / ログ: {1}' -f $ThresholdPercent, $(if ($Log) { '有効' } else { '無効' }))
    Write-Host 'このタスクは現在のユーザーがサインインしている間にバックグラウンド実行されます。'
}
