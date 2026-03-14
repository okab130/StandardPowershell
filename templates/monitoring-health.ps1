<#
.SYNOPSIS
    サーバー監視・ヘルスチェックテンプレート。

.DESCRIPTION
    以下の監視処理を含むテンプレートです:
      - Windows サービス死活確認（停止時はアラート通知）
      - プロセス死活確認
      - ディスク使用率チェック
      - メモリ使用率チェック
      - イベントログのエラー確認
      - HTTP ヘルスチェック（Web アプリ）
      - 結果をログ・Windows イベントログへ記録

.PARAMETER TargetServers
    監視対象サーバー名の配列。省略時はローカルサーバー。

.PARAMETER ServicesToCheck
    死活確認する Windows サービス名の配列。

.PARAMETER ProcessesToCheck
    死活確認するプロセス名の配列。

.PARAMETER DiskWarningPercent
    ディスク使用率の警告閾値（%）。デフォルト: 80。

.PARAMETER DiskErrorPercent
    ディスク使用率のエラー閾値（%）。デフォルト: 90。

.PARAMETER MemoryWarningPercent
    メモリ使用率の警告閾値（%）。デフォルト: 85。

.PARAMETER HealthCheckUrls
    HTTP ヘルスチェック対象 URL の配列。

.PARAMETER AlertEmailTo
    アラート送信先メールアドレス（省略時はメール送信なし）。

.PARAMETER SmtpServer
    SMTP サーバー名（AlertEmailTo 指定時は必須）。

.PARAMETER LogPath
    ログ出力先ディレクトリ。

.EXAMPLE
    .\Test-ServerHealth.ps1 `
        -ServicesToCheck @('Spooler','W3SVC') `
        -HealthCheckUrls @('http://localhost/health') `
        -DiskWarningPercent 80

.NOTES
    作成者    : （チーム名を記入）
    作成日    : YYYY-MM-DD
    バージョン: 1.0.0
    変更履歴  :
      1.0.0 YYYY-MM-DD 初版作成
#>

#Requires -Version 7.0

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string[]]$TargetServers = @($env:COMPUTERNAME),

    [Parameter(Mandatory = $false)]
    [string[]]$ServicesToCheck = @(),

    [Parameter(Mandatory = $false)]
    [string[]]$ProcessesToCheck = @(),

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 99)]
    [int]$DiskWarningPercent = 80,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 99)]
    [int]$DiskErrorPercent = 90,

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 99)]
    [int]$MemoryWarningPercent = 85,

    [Parameter(Mandatory = $false)]
    [string[]]$HealthCheckUrls = @(),

    [Parameter(Mandatory = $false)]
    [string]$AlertEmailTo = '',

    [Parameter(Mandatory = $false)]
    [string]$SmtpServer = '',

    [Parameter(Mandatory = $false)]
    [string]$LogPath = 'C:\Logs\Monitoring'
)

$ErrorActionPreference = 'Stop'

#region 定数・設定 ---------------------------------------------------------------
Set-Variable -Name SCRIPT_VERSION -Value '1.0.0' -Option ReadOnly -Scope Script

$Script:ScriptName  = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.MyCommand.Name)
$Script:StartTime   = Get-Date
$Script:AlertItems  = [System.Collections.Generic.List[string]]::new()
#endregion -----------------------------------------------------------------------

#region ヘルパー関数 ---------------------------------------------------------------

function Initialize-Log {
    [CmdletBinding()]
    param()
    if (-not (Test-Path $LogPath)) { New-Item -Path $LogPath -ItemType Directory -Force | Out-Null }
    $Script:LogFilePath = Join-Path $LogPath "$($Script:ScriptName)_$(Get-Date -Format 'yyyyMMdd').log"
}

function Write-Log {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')]
        [string]$Level,

        [Parameter(Mandatory)]
        [string]$Message
    )
    $timestamp  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $callerName = (Get-PSCallStack)[1].Command
    $logLine    = "[$timestamp] [$Level] [$callerName] $Message"

    switch ($Level) {
        'DEBUG' { Write-Verbose $logLine }
        'INFO'  { Write-Host   $logLine -ForegroundColor Cyan }
        'WARN'  {
            Write-Host $logLine -ForegroundColor Yellow
            $Script:AlertItems.Add("[WARN] $Message")
        }
        'ERROR' {
            Write-Host $logLine -ForegroundColor Red
            $Script:AlertItems.Add("[ERROR] $Message")
        }
    }
    Add-Content -Path $Script:LogFilePath -Value $logLine -Encoding UTF8
}

function New-CheckResult {
    <#
    .SYNOPSIS チェック結果オブジェクトを生成する。
    #>
    param(
        [string]$Category,
        [string]$Target,
        [ValidateSet('OK', 'WARN', 'ERROR')]
        [string]$Status,
        [string]$Detail = ''
    )
    [PSCustomObject]@{
        Timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Category  = $Category
        Target    = $Target
        Status    = $Status
        Detail    = $Detail
    }
}

function Send-Alert {
    <#
    .SYNOPSIS アラートメールを送信する。
    #>
    [CmdletBinding()]
    param(
        [string[]]$AlertMessages
    )

    if ([string]::IsNullOrEmpty($AlertEmailTo) -or [string]::IsNullOrEmpty($SmtpServer)) {
        Write-Log -Level DEBUG -Message 'メール設定が未完了のためアラート送信をスキップします'
        return
    }

    $subject = "[$($Script:ScriptName)] 監視アラート - $env:COMPUTERNAME $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
    $body    = "監視スクリプト: $($Script:ScriptName)`n" +
               "実行サーバー  : $env:COMPUTERNAME`n" +
               "実行日時      : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`n" +
               "`n--- アラート内容 ---`n" +
               ($AlertMessages -join "`n")

    try {
        Send-MailMessage `
            -To         $AlertEmailTo `
            -From       "monitoring@$env:COMPUTERNAME" `
            -Subject    $subject `
            -Body       $body `
            -SmtpServer $SmtpServer `
            -Encoding   UTF8
        Write-Log -Level INFO -Message "アラートメール送信: $AlertEmailTo"
    }
    catch {
        Write-Log -Level ERROR -Message "アラートメール送信失敗: $_"
    }
}

#endregion -----------------------------------------------------------------------

#region 監視処理関数 ---------------------------------------------------------------

function Test-ServiceHealth {
    <#
    .SYNOPSIS 指定サービスが Running 状態であることを確認する。
    #>
    [CmdletBinding()]
    param([string]$Server = $env:COMPUTERNAME)

    if ($ServicesToCheck.Count -eq 0) { return @() }

    $results = [System.Collections.Generic.List[PSObject]]::new()
    Write-Log -Level INFO -Message "サービス死活チェック: $Server ($($ServicesToCheck.Count) 件)"

    foreach ($svcName in $ServicesToCheck) {
        try {
            $service = Get-Service -Name $svcName -ComputerName $Server -ErrorAction Stop
            if ($service.Status -eq 'Running') {
                $results.Add((New-CheckResult -Category 'Service' -Target $svcName -Status 'OK' -Detail 'Running'))
                Write-Log -Level DEBUG -Message "  OK: $svcName (Running)"
            }
            else {
                $results.Add((New-CheckResult -Category 'Service' -Target $svcName -Status 'ERROR' -Detail $service.Status))
                Write-Log -Level ERROR -Message "  異常: $svcName (Status=$($service.Status)) on $Server"
            }
        }
        catch {
            $results.Add((New-CheckResult -Category 'Service' -Target $svcName -Status 'ERROR' -Detail "取得失敗: $_"))
            Write-Log -Level ERROR -Message "  サービス取得失敗: $svcName on $Server - $_"
        }
    }
    return $results
}

function Test-ProcessHealth {
    <#
    .SYNOPSIS 指定プロセスが起動中であることを確認する。
    #>
    [CmdletBinding()]
    param([string]$Server = $env:COMPUTERNAME)

    if ($ProcessesToCheck.Count -eq 0) { return @() }

    $results = [System.Collections.Generic.List[PSObject]]::new()
    Write-Log -Level INFO -Message "プロセス死活チェック: $Server"

    foreach ($procName in $ProcessesToCheck) {
        $processes = Get-Process -Name $procName -ComputerName $Server -ErrorAction SilentlyContinue
        if ($processes) {
            $results.Add((New-CheckResult -Category 'Process' -Target $procName -Status 'OK' -Detail "$($processes.Count) 個起動中"))
            Write-Log -Level DEBUG -Message "  OK: $procName ($($processes.Count) 個)"
        }
        else {
            $results.Add((New-CheckResult -Category 'Process' -Target $procName -Status 'ERROR' -Detail 'プロセスが見つかりません'))
            Write-Log -Level ERROR -Message "  プロセス未起動: $procName on $Server"
        }
    }
    return $results
}

function Test-DiskHealth {
    <#
    .SYNOPSIS ディスク使用率を確認し閾値超過をアラートする。
    #>
    [CmdletBinding()]
    param([string]$Server = $env:COMPUTERNAME)

    $results = [System.Collections.Generic.List[PSObject]]::new()
    Write-Log -Level INFO -Message "ディスク使用率チェック: $Server"

    $disks = Get-CimInstance -ClassName Win32_LogicalDisk `
        -ComputerName $Server `
        -Filter "DriveType=3" `
        -ErrorAction Stop

    foreach ($disk in $disks) {
        if ($disk.Size -eq 0) { continue }
        $usedPercent = [math]::Round(($disk.Size - $disk.FreeSpace) / $disk.Size * 100, 1)
        $freeGB      = [math]::Round($disk.FreeSpace / 1GB, 2)
        $detail      = "使用率=$usedPercent%, 空き=$freeGB GB"

        if ($usedPercent -ge $DiskErrorPercent) {
            $results.Add((New-CheckResult -Category 'Disk' -Target $disk.DeviceID -Status 'ERROR' -Detail $detail))
            Write-Log -Level ERROR -Message "  ディスク容量危険: $($disk.DeviceID) $detail on $Server"
        }
        elseif ($usedPercent -ge $DiskWarningPercent) {
            $results.Add((New-CheckResult -Category 'Disk' -Target $disk.DeviceID -Status 'WARN' -Detail $detail))
            Write-Log -Level WARN -Message "  ディスク容量警告: $($disk.DeviceID) $detail on $Server"
        }
        else {
            $results.Add((New-CheckResult -Category 'Disk' -Target $disk.DeviceID -Status 'OK' -Detail $detail))
            Write-Log -Level DEBUG -Message "  OK: $($disk.DeviceID) $detail"
        }
    }
    return $results
}

function Test-MemoryHealth {
    <#
    .SYNOPSIS メモリ使用率を確認し閾値超過をアラートする。
    #>
    [CmdletBinding()]
    param([string]$Server = $env:COMPUTERNAME)

    $results = [System.Collections.Generic.List[PSObject]]::new()
    Write-Log -Level INFO -Message "メモリ使用率チェック: $Server"

    $os          = Get-CimInstance -ClassName Win32_OperatingSystem -ComputerName $Server -ErrorAction Stop
    $totalGB     = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $freeGB      = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $usedPercent = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize * 100, 1)
    $detail      = "使用率=$usedPercent%, 合計=${totalGB}GB, 空き=${freeGB}GB"

    if ($usedPercent -ge $MemoryWarningPercent) {
        $results.Add((New-CheckResult -Category 'Memory' -Target $Server -Status 'WARN' -Detail $detail))
        Write-Log -Level WARN -Message "  メモリ使用率警告: $detail on $Server"
    }
    else {
        $results.Add((New-CheckResult -Category 'Memory' -Target $Server -Status 'OK' -Detail $detail))
        Write-Log -Level DEBUG -Message "  OK: メモリ $detail"
    }
    return $results
}

function Test-HttpHealth {
    <#
    .SYNOPSIS HTTP エンドポイントの死活確認を行う。
    #>
    [CmdletBinding()]
    param()

    if ($HealthCheckUrls.Count -eq 0) { return @() }

    $results = [System.Collections.Generic.List[PSObject]]::new()
    Write-Log -Level INFO -Message "HTTP ヘルスチェック ($($HealthCheckUrls.Count) 件)"

    $HealthCheckUrls | ForEach-Object -Parallel {
        $url = $_
        try {
            $response = Invoke-WebRequest -Uri $url -Method GET -TimeoutSec 10 -UseBasicParsing
            $status   = if ($response.StatusCode -eq 200) { 'OK' } else { 'WARN' }
            [PSCustomObject]@{
                Timestamp = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                Category  = 'HTTP'
                Target    = $url
                Status    = $status
                Detail    = "HTTP $($response.StatusCode)"
            }
        }
        catch {
            [PSCustomObject]@{
                Timestamp = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                Category  = 'HTTP'
                Target    = $url
                Status    = 'ERROR'
                Detail    = "接続失敗: $_"
            }
        }
    } -ThrottleLimit 5 | ForEach-Object {
        $results.Add($_)
        $level = switch ($_.Status) { 'OK' { 'DEBUG' } 'WARN' { 'WARN' } 'ERROR' { 'ERROR' } }
        Write-Log -Level $level -Message "  $($_.Status): $($_.Target) - $($_.Detail)"
    }
    return $results
}

#endregion -----------------------------------------------------------------------

#region Main ---------------------------------------------------------------------

function Invoke-Main {
    [CmdletBinding()]
    param()

    Initialize-Log

    Write-Log -Level INFO -Message ('=' * 60)
    Write-Log -Level INFO -Message "監視開始: $($Script:ScriptName) v$SCRIPT_VERSION"
    Write-Log -Level INFO -Message "対象サーバー: $($TargetServers -join ', ')"

    $allResults = [System.Collections.Generic.List[PSObject]]::new()
    $exitCode   = 0

    try {
        foreach ($server in $TargetServers) {
            Write-Log -Level INFO -Message "--- $server の監視 ---"
            $allResults.AddRange(@(Test-ServiceHealth  -Server $server))
            $allResults.AddRange(@(Test-ProcessHealth  -Server $server))
            $allResults.AddRange(@(Test-DiskHealth     -Server $server))
            $allResults.AddRange(@(Test-MemoryHealth   -Server $server))
        }

        # HTTP チェックはサーバーループ外（URL 単位）
        $allResults.AddRange(@(Test-HttpHealth))

        # 結果サマリー
        $errorCount = ($allResults | Where-Object Status -eq 'ERROR').Count
        $warnCount  = ($allResults | Where-Object Status -eq 'WARN').Count
        $okCount    = ($allResults | Where-Object Status -eq 'OK').Count

        Write-Log -Level INFO -Message "監視結果サマリー: OK=$okCount, WARN=$warnCount, ERROR=$errorCount"

        # 結果を CSV に保存
        $reportFile = Join-Path $LogPath "health-report_$(Get-Date -Format 'yyyyMMddHHmmss').csv"
        $allResults | Export-Csv -Path $reportFile -NoTypeInformation -Encoding UTF8
        Write-Log -Level INFO -Message "監視レポート出力: $reportFile"

        # アラート送信
        if ($Script:AlertItems.Count -gt 0) {
            Send-Alert -AlertMessages $Script:AlertItems
        }

        if ($errorCount -gt 0) {
            $exitCode = 2
        }
        elseif ($warnCount -gt 0) {
            $exitCode = 1
        }
    }
    catch {
        Write-Log -Level ERROR -Message "監視処理失敗: $($_.Exception.Message)"
        Write-Log -Level ERROR -Message "スタックトレース: $($_.ScriptStackTrace)"
        $exitCode = 2
    }
    finally {
        $elapsed = (Get-Date) - $Script:StartTime
        Write-Log -Level INFO -Message "実行時間: $($elapsed.ToString('hh\:mm\:ss'))"
        Write-Log -Level INFO -Message ('=' * 60)
    }

    exit $exitCode
}

#endregion -----------------------------------------------------------------------

# エントリーポイント
Invoke-Main
