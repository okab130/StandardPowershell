<#
.SYNOPSIS
    定期バッチ処理テンプレート（ファイル集計・アーカイブ・外部連携）PS 5.1 対応版。

.DESCRIPTION
    以下のユースケースに対応した定期バッチのテンプレートです:
      - CSV ファイルの集計・変換処理
      - 古いファイルのアーカイブ（圧縮・退避）
      - 外部 API / Web サービスへのデータ連携

    PS 7.x 版との主な差分:
      - #Requires -Version 5.1
      - ログ書き込みを UTF-8 BOM なし（[System.IO.File]::AppendAllText）に変更

    使い方:
      1. param() ブロックの TargetDirectory / ArchiveDirectory 等を環境に合わせて調整する
      2. Invoke-CsvAggregation / Invoke-FileArchive / Invoke-ApiDataFetch を必要な処理に置き換える
      3. タスクスケジューラに登録して定期実行する

.PARAMETER TargetDirectory
    処理対象ファイルが存在するディレクトリ。

.PARAMETER ArchiveDirectory
    アーカイブ（退避）先のディレクトリ。

.PARAMETER OutputDirectory
    集計結果の出力先ディレクトリ。

.PARAMETER RetentionDays
    アーカイブ保持日数。これより古いアーカイブは削除されます（デフォルト: 30）。

.PARAMETER ApiBaseUrl
    外部 API のベース URL（使用する場合）。

.EXAMPLE
    .\Invoke-ScheduledBatch.ps1 `
        -TargetDirectory  'C:\Data\Input' `
        -ArchiveDirectory 'C:\Data\Archive' `
        -OutputDirectory  'C:\Data\Output'

.EXAMPLE
    # Dry Run（実際の処理は行わず確認のみ）
    .\Invoke-ScheduledBatch.ps1 -TargetDirectory 'C:\Data\Input' -WhatIf

.NOTES
    作成者    : （チーム名を記入）
    作成日    : YYYY-MM-DD
    バージョン: 1.0.0
    変更履歴  :
      1.0.0 YYYY-MM-DD 初版作成
#>

#Requires -Version 5.1

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true, HelpMessage = '処理対象ディレクトリ')]
    [ValidateScript({ Test-Path $_ -PathType Container })]
    [string]$TargetDirectory,

    [Parameter(Mandatory = $true, HelpMessage = 'アーカイブ先ディレクトリ')]
    [string]$ArchiveDirectory,

    [Parameter(Mandatory = $false)]
    [string]$OutputDirectory = 'C:\Data\Output',

    [Parameter(Mandatory = $false)]
    [ValidateRange(1, 365)]
    [int]$RetentionDays = 30,

    [Parameter(Mandatory = $false)]
    [string]$ApiBaseUrl = ''
)

$ErrorActionPreference = 'Stop'

#region 定数・設定 ---------------------------------------------------------------
Set-Variable -Name SCRIPT_VERSION  -Value '1.0.0' -Option ReadOnly -Scope Script
Set-Variable -Name MAX_RETRY       -Value 3        -Option ReadOnly -Scope Script
Set-Variable -Name RETRY_DELAY_SEC -Value 5        -Option ReadOnly -Scope Script

$Script:ScriptName   = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.MyCommand.Name)
$Script:StartTime    = Get-Date
$Script:WarningCount = 0
$Script:Utf8NoBom    = New-Object System.Text.UTF8Encoding $false
#endregion -----------------------------------------------------------------------

#region ヘルパー関数 ---------------------------------------------------------------

function Initialize-Log {
    [CmdletBinding()]
    param([string]$Directory = $OutputDirectory)

    foreach ($dir in @($ArchiveDirectory, $OutputDirectory)) {
        if (-not (Test-Path -Path $dir -PathType Container)) {
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
        }
    }
    $Script:LogFilePath = Join-Path $Directory "$($Script:ScriptName)_$(Get-Date -Format 'yyyyMMdd').log"
}

function Write-Log {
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
        'WARN'  {
            Write-Host $logLine -ForegroundColor Yellow
            $Script:WarningCount++
        }
        'ERROR' { Write-Host   $logLine -ForegroundColor Red }
    }

    if (-not [string]::IsNullOrEmpty($Script:LogFilePath)) {
        [System.IO.File]::AppendAllText($Script:LogFilePath, "$logLine`r`n", $Script:Utf8NoBom)
    }
}

function Invoke-WithRetry {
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
            if ($attempt -ge $MaxRetry) { throw }
            Write-Log -Level WARN -Message "リトライ $attempt/$MaxRetry (${DelaySeconds}秒後): $_"
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

#endregion -----------------------------------------------------------------------

#region バッチ処理関数 -------------------------------------------------------------

function Invoke-CsvAggregation {
    <#
    .SYNOPSIS TargetDirectory 内の CSV ファイルを集計し OutputDirectory に出力する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Write-Log -Level INFO -Message 'CSV 集計処理 開始'

    $csvFiles = Get-ChildItem -Path $TargetDirectory -Filter '*.csv' -File
    if ($csvFiles.Count -eq 0) {
        Write-Log -Level WARN -Message "CSV ファイルが見つかりません: $TargetDirectory"
        return
    }
    Write-Log -Level INFO -Message "対象ファイル数: $($csvFiles.Count)"

    $allRecords = New-Object 'System.Collections.Generic.List[PSObject]'

    foreach ($csvFile in $csvFiles) {
        Write-Log -Level INFO -Message "読み込み: $($csvFile.Name)"
        try {
            $records = Import-Csv -Path $csvFile.FullName -Encoding UTF8
            foreach ($record in $records) {
                $allRecords.Add($record)
            }
        }
        catch {
            Write-Log -Level WARN -Message "読み込みスキップ: $($csvFile.Name) - $_"
        }
    }

    if ($allRecords.Count -eq 0) {
        Write-Log -Level WARN -Message '集計対象レコードが 0 件です'
        return
    }

    # ---- 集計処理（例: 件数集計。実際のロジックに置き換えてください） ----
    $summary = $allRecords |
        Group-Object -Property 'Category' |     # 'Category' を実際の列名に変更
        Select-Object @{Name = 'Category'; Expression = { $_.Name }},
                      @{Name = 'Count';    Expression = { $_.Count }}

    $outputFile = Join-Path $OutputDirectory "summary_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"

    if ($PSCmdlet.ShouldProcess($outputFile, 'CSV 出力')) {
        $summary | Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8
        Write-Log -Level INFO -Message "集計結果出力: $outputFile ($($allRecords.Count) 件 → $($summary.Count) グループ)"
    }

    Write-Log -Level INFO -Message 'CSV 集計処理 完了'
}

function Invoke-FileArchive {
    <#
    .SYNOPSIS TargetDirectory 内の処理済みファイルを ArchiveDirectory に圧縮・退避する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$FilePattern = '*.csv',
        [int]$OlderThanDays = 1
    )

    Write-Log -Level INFO -Message 'ファイルアーカイブ処理 開始'

    $cutoffDate  = (Get-Date).AddDays(-$OlderThanDays)
    $targetFiles = Get-ChildItem -Path $TargetDirectory -Filter $FilePattern -File |
        Where-Object { $_.LastWriteTime -lt $cutoffDate }

    if ($targetFiles.Count -eq 0) {
        Write-Log -Level INFO -Message 'アーカイブ対象ファイルなし'
        return
    }
    Write-Log -Level INFO -Message "アーカイブ対象: $($targetFiles.Count) 件"

    $archiveZip = Join-Path $ArchiveDirectory "archive_$(Get-Date -Format 'yyyyMMdd_HHmmss').zip"

    if ($PSCmdlet.ShouldProcess($archiveZip, 'ZIP アーカイブ作成')) {
        Compress-Archive -Path $targetFiles.FullName -DestinationPath $archiveZip -CompressionLevel Optimal
        Write-Log -Level INFO -Message "ZIP 作成: $archiveZip"

        # 元ファイルを削除
        foreach ($file in $targetFiles) {
            Remove-Item -Path $file.FullName -Force
            Write-Log -Level DEBUG -Message "元ファイル削除: $($file.Name)"
        }
    }

    # 古いアーカイブを削除（保持期間超過分）
    Invoke-OldArchiveCleanup

    Write-Log -Level INFO -Message 'ファイルアーカイブ処理 完了'
}

function Invoke-OldArchiveCleanup {
    <#
    .SYNOPSIS RetentionDays より古いアーカイブファイルを削除する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $cutoffDate = (Get-Date).AddDays(-$RetentionDays)
    $oldFiles   = Get-ChildItem -Path $ArchiveDirectory -Filter '*.zip' -File |
        Where-Object { $_.LastWriteTime -lt $cutoffDate }

    foreach ($file in $oldFiles) {
        if ($PSCmdlet.ShouldProcess($file.FullName, '古いアーカイブを削除')) {
            Remove-Item -Path $file.FullName -Force
            Write-Log -Level INFO -Message "アーカイブ削除（保持期間超過）: $($file.Name)"
        }
    }
}

function Invoke-ApiDataFetch {
    <#
    .SYNOPSIS 外部 API からデータを取得して CSV に保存する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Endpoint = '/api/v1/data',
        [hashtable]$QueryParams = @{}
    )

    if ([string]::IsNullOrEmpty($ApiBaseUrl)) {
        Write-Log -Level INFO -Message 'ApiBaseUrl が未設定のため API 取得をスキップします'
        return
    }

    Write-Log -Level INFO -Message "API データ取得 開始: $ApiBaseUrl$Endpoint"

    $uri = "$ApiBaseUrl$Endpoint"
    if ($QueryParams.Count -gt 0) {
        $query = ($QueryParams.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '&'
        $uri = "${uri}?${query}"
    }

    $response = Invoke-WithRetry -Action {
        Invoke-RestMethod -Uri $uri -Method GET -ContentType 'application/json' -TimeoutSec 30
    }

    if ($null -eq $response -or $response.Count -eq 0) {
        Write-Log -Level WARN -Message 'API からデータが取得できませんでした'
        return
    }

    $outputFile = Join-Path $OutputDirectory "api-data_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"

    if ($PSCmdlet.ShouldProcess($outputFile, 'API データを CSV 出力')) {
        $response | Export-Csv -Path $outputFile -NoTypeInformation -Encoding UTF8
        Write-Log -Level INFO -Message "API データ出力: $outputFile ($($response.Count) 件)"
    }

    Write-Log -Level INFO -Message 'API データ取得 完了'
}

#endregion -----------------------------------------------------------------------

#region Main ---------------------------------------------------------------------

function Invoke-Main {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Initialize-Log

    Write-Log -Level INFO -Message ('=' * 60)
    Write-Log -Level INFO -Message "処理開始: $($Script:ScriptName) v$SCRIPT_VERSION"
    Write-Log -Level INFO -Message "対象ディレクトリ: $TargetDirectory"
    Write-Log -Level INFO -Message "アーカイブ先: $ArchiveDirectory"
    Write-Log -Level INFO -Message "出力先: $OutputDirectory"
    if ($WhatIfPreference) {
        Write-Log -Level WARN -Message '[WhatIf モード: 実際の変更は行いません]'
    }

    $exitCode = 0

    try {
        # 1. CSV 集計処理
        Invoke-CsvAggregation

        # 2. ファイルアーカイブ
        Invoke-FileArchive -FilePattern '*.csv' -OlderThanDays 1

        # 3. API データ取得（ApiBaseUrl が設定されている場合）
        Invoke-ApiDataFetch

        if ($Script:WarningCount -gt 0) {
            Write-Log -Level WARN -Message "処理完了（警告 $($Script:WarningCount) 件）"
            $exitCode = 1
        }
        else {
            Write-Log -Level INFO -Message '処理正常終了'
        }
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
