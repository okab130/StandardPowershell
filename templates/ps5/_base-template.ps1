<#
.SYNOPSIS
    PowerShell スクリプト共通ベーステンプレート（PS 5.1 対応版）。

.DESCRIPTION
    本テンプレートはすべての PowerShell スクリプトの出発点です。
    以下の共通機能が実装済みです:
      - コメントベースヘルプ
      - #Requires ディレクティブ
      - 標準パラメーターブロック
      - 定数・設定定義
      - Write-Log 関数（INFO/WARN/ERROR/DEBUG）— UTF-8 BOM なし出力
      - Invoke-WithRetry 関数（再試行処理）
      - Test-Prerequisites 関数（事前条件チェック）
      - エラーハンドリング（try/catch/finally）
      - 終了コード規約（0=成功, 1=警告, 2=エラー）

    PS 7.x 版との主な差分:
      - #Requires -Version 5.1
      - ログ書き込みを UTF-8 BOM なし（[System.IO.File]::AppendAllText）に変更

    使い方:
      1. このファイルをコピーして新しいスクリプトを作成する
      2. .SYNOPSIS / .DESCRIPTION / .PARAMETER / .EXAMPLE / .NOTES を更新する
      3. param() ブロックをカスタマイズする
      4. 定数セクションを必要に応じて修正する
      5. Invoke-Main に処理を実装する

.PARAMETER OutputPath
    ログファイルの出力先ディレクトリ。存在しない場合は自動作成されます。

.PARAMETER WhatIf
    実際の処理を行わずに実行内容を確認します（Dry Run）。

.EXAMPLE
    .\Verb-NounTarget.ps1 -OutputPath 'C:\Logs'

.EXAMPLE
    .\Verb-NounTarget.ps1 -OutputPath 'C:\Logs' -WhatIf

.NOTES
    作成者    : （チーム名を記入）
    作成日    : YYYY-MM-DD
    バージョン: 1.0.0
    変更履歴  :
      1.0.0 YYYY-MM-DD 初版作成
#>

#Requires -Version 5.1
# #Requires -RunAsAdministrator  # 管理者権限が必要な場合はコメントを外す

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $false, HelpMessage = 'ログ出力先ディレクトリ')]
    [string]$OutputPath = 'C:\Logs'
)

$ErrorActionPreference = 'Stop'

#region 定数・設定 ---------------------------------------------------------------
Set-Variable -Name SCRIPT_VERSION   -Value '1.0.0' -Option ReadOnly -Scope Script
Set-Variable -Name MAX_RETRY        -Value 3        -Option ReadOnly -Scope Script
Set-Variable -Name RETRY_DELAY_SEC  -Value 5        -Option ReadOnly -Scope Script

$Script:ScriptName  = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.MyCommand.Name)
$Script:StartTime   = Get-Date
$Script:Utf8NoBom   = New-Object System.Text.UTF8Encoding $false
#endregion -----------------------------------------------------------------------

#region ヘルパー関数 ---------------------------------------------------------------

function Initialize-Log {
    <#
    .SYNOPSIS ログ出力先ディレクトリとファイルパスを初期化する。#>
    [CmdletBinding()]
    param(
        [string]$Directory = $OutputPath
    )
    if (-not (Test-Path -Path $Directory -PathType Container)) {
        New-Item -Path $Directory -ItemType Directory -Force | Out-Null
    }
    $Script:LogFilePath = Join-Path $Directory "$($Script:ScriptName)_$(Get-Date -Format 'yyyyMMdd').log"
}

function Write-Log {
    <#
    .SYNOPSIS 構造化ログをコンソールとファイルに出力する（UTF-8 BOM なし）。
    .PARAMETER Level  ログレベル: DEBUG / INFO / WARN / ERROR
    .PARAMETER Message ログメッセージ。
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')]
        [string]$Level,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $timestamp  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $callerName = (Get-PSCallStack)[1].Command
    $logLine    = "[$timestamp] [$Level] [$callerName] $Message"

    switch ($Level) {
        'DEBUG' { Write-Verbose $logLine }
        'INFO'  { Write-Host   $logLine -ForegroundColor Cyan }
        'WARN'  { Write-Host   $logLine -ForegroundColor Yellow }
        'ERROR' { Write-Host   $logLine -ForegroundColor Red }
    }

    if (-not [string]::IsNullOrEmpty($Script:LogFilePath)) {
        [System.IO.File]::AppendAllText($Script:LogFilePath, "$logLine`r`n", $Script:Utf8NoBom)
    }
}

function Invoke-WithRetry {
    <#
    .SYNOPSIS 失敗時に自動リトライするラッパー関数。
    .PARAMETER Action    実行するスクリプトブロック。
    .PARAMETER MaxRetry  最大リトライ回数（デフォルト: $MAX_RETRY）。
    .PARAMETER DelaySeconds リトライ前の待機秒数（デフォルト: $RETRY_DELAY_SEC）。
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Action,

        [int]$MaxRetry = $MAX_RETRY,
        [int]$DelaySeconds = $RETRY_DELAY_SEC
    )

    $attempt = 0
    while ($attempt -lt $MaxRetry) {
        try {
            return & $Action
        }
        catch {
            $attempt++
            if ($attempt -ge $MaxRetry) {
                Write-Log -Level ERROR -Message "最大リトライ回数 ($MaxRetry) に達しました: $_"
                throw
            }
            Write-Log -Level WARN -Message "リトライ $attempt/$MaxRetry (${DelaySeconds}秒後): $_"
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

function Test-Prerequisites {
    <#
    .SYNOPSIS スクリプト実行前の事前条件をチェックする。
              条件を満たさない場合は例外を throw する。
    #>
    [CmdletBinding()]
    param()

    Write-Log -Level INFO -Message '事前条件チェック開始'

    # 例: 出力ディレクトリの書き込み権限確認
    $testFile = Join-Path $OutputPath '.write-test'
    try {
        [System.IO.File]::WriteAllText($testFile, 'test', $Script:Utf8NoBom)
        Remove-Item -Path $testFile -Force
    }
    catch {
        throw "出力ディレクトリへの書き込み権限がありません: $OutputPath"
    }

    # 例: 必須環境変数の確認
    # if ([string]::IsNullOrEmpty($env:REQUIRED_VAR)) {
    #     throw '環境変数 REQUIRED_VAR が設定されていません'
    # }

    Write-Log -Level INFO -Message '事前条件チェック完了'
}

#endregion -----------------------------------------------------------------------

#region Main ---------------------------------------------------------------------

function Invoke-Main {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Initialize-Log

    Write-Log -Level INFO -Message ('=' * 60)
    Write-Log -Level INFO -Message "処理開始: $($Script:ScriptName) v$SCRIPT_VERSION"
    Write-Log -Level INFO -Message "出力先: $OutputPath"

    $exitCode = 0

    try {
        Test-Prerequisites

        # ----------------------------------------------------------------
        # ここにメイン処理を実装してください
        # ----------------------------------------------------------------

        Write-Log -Level INFO -Message '処理正常終了'
    }
    catch {
        Write-Log -Level ERROR -Message "処理失敗: $($_.Exception.Message)"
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
