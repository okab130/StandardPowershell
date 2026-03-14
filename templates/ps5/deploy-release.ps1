<#
.SYNOPSIS
    アプリケーションのデプロイ・リリース管理テンプレート（PS 5.1 対応版）。

.DESCRIPTION
    以下の処理を含むデプロイ・リリーススクリプトのテンプレートです:
      - デプロイ前チェック（ディスク容量、サービス状態）
      - バックアップ（ロールバック用）
      - ファイルコピー（アプリケーションの配置）
      - Windows サービスの停止・起動
      - IIS アプリケーションプールのリサイクル
      - デプロイ後の動作確認（ヘルスチェック）
      - ロールバック処理

    PS 7.x 版との主な差分:
      - #Requires -Version 5.1
      - ログ書き込みを UTF-8 BOM なし（[System.IO.File]::AppendAllText）に変更

.PARAMETER SourcePath
    デプロイするファイルのソースディレクトリ（ビルド成果物）。

.PARAMETER DeployPath
    デプロイ先ディレクトリ。

.PARAMETER BackupPath
    バックアップ先ディレクトリ。

.PARAMETER ServiceName
    制御対象の Windows サービス名（不要な場合は省略可）。

.PARAMETER AppPoolName
    制御対象の IIS アプリケーションプール名（不要な場合は省略可）。

.PARAMETER HealthCheckUrl
    デプロイ後のヘルスチェック URL（不要な場合は省略可）。

.EXAMPLE
    .\Deploy-ApplicationRelease.ps1 `
        -SourcePath   'C:\Build\Release' `
        -DeployPath   'C:\App\MyApp' `
        -BackupPath   'C:\Backup\MyApp' `
        -ServiceName  'MyAppService' `
        -AppPoolName  'MyAppPool' `
        -HealthCheckUrl 'http://localhost/health'

.EXAMPLE
    # Dry Run
    .\Deploy-ApplicationRelease.ps1 -SourcePath 'C:\Build\Release' -DeployPath 'C:\App\MyApp' -WhatIf

.NOTES
    作成者    : （チーム名を記入）
    作成日    : YYYY-MM-DD
    バージョン: 1.0.0
    変更履歴  :
      1.0.0 YYYY-MM-DD 初版作成
#>

#Requires -Version 5.1
#Requires -RunAsAdministrator

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true, HelpMessage = 'デプロイソースディレクトリ')]
    [ValidateScript({ Test-Path $_ -PathType Container })]
    [string]$SourcePath,

    [Parameter(Mandatory = $true, HelpMessage = 'デプロイ先ディレクトリ')]
    [string]$DeployPath,

    [Parameter(Mandatory = $true, HelpMessage = 'バックアップ先ディレクトリ')]
    [string]$BackupPath,

    [Parameter(Mandatory = $false)]
    [string]$ServiceName = '',

    [Parameter(Mandatory = $false)]
    [string]$AppPoolName = '',

    [Parameter(Mandatory = $false)]
    [string]$HealthCheckUrl = '',

    [Parameter(Mandatory = $false)]
    [int]$ServiceStartTimeoutSec = 60,

    [Parameter(Mandatory = $false)]
    [int]$HealthCheckTimeoutSec = 30
)

$ErrorActionPreference = 'Stop'

#region 定数・設定 ---------------------------------------------------------------
Set-Variable -Name SCRIPT_VERSION      -Value '1.0.0' -Option ReadOnly -Scope Script
Set-Variable -Name MIN_FREE_DISK_GB    -Value 1       -Option ReadOnly -Scope Script

$Script:ScriptName   = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.MyCommand.Name)
$Script:StartTime    = Get-Date
$Script:BackupDir    = ''
$Script:RollbackDone = $false
$Script:Utf8NoBom    = New-Object System.Text.UTF8Encoding $false
#endregion -----------------------------------------------------------------------

#region ヘルパー関数 ---------------------------------------------------------------

function Initialize-Log {
    [CmdletBinding()]
    param()
    $logDir = Join-Path $BackupPath 'logs'
    if (-not (Test-Path $logDir)) { New-Item -Path $logDir -ItemType Directory -Force | Out-Null }
    $Script:LogFilePath = Join-Path $logDir "$($Script:ScriptName)_$(Get-Date -Format 'yyyyMMddHHmmss').log"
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
        'WARN'  { Write-Host   $logLine -ForegroundColor Yellow }
        'ERROR' { Write-Host   $logLine -ForegroundColor Red }
    }
    if (-not [string]::IsNullOrEmpty($Script:LogFilePath)) {
        [System.IO.File]::AppendAllText($Script:LogFilePath, "$logLine`r`n", $Script:Utf8NoBom)
    }
}

#endregion -----------------------------------------------------------------------

#region デプロイ処理関数 -----------------------------------------------------------

function Test-DeployPrerequisites {
    <#
    .SYNOPSIS デプロイ前チェック（ディスク容量、ソースファイル存在確認等）。
    #>
    [CmdletBinding()]
    param()

    Write-Log -Level INFO -Message 'デプロイ前チェック開始'

    # ディスク空き容量チェック
    $drive     = [System.IO.Path]::GetPathRoot($DeployPath)
    $diskFree  = (Get-PSDrive -Name $drive.TrimEnd(':\') -ErrorAction Stop).Free / 1GB
    if ($diskFree -lt $MIN_FREE_DISK_GB) {
        throw "ディスク空き容量不足: $([math]::Round($diskFree, 2)) GB (最小 $MIN_FREE_DISK_GB GB 必要)"
    }
    Write-Log -Level INFO -Message "ディスク空き容量: $([math]::Round($diskFree, 2)) GB - OK"

    # ソースファイル確認
    $sourceFiles = Get-ChildItem -Path $SourcePath -Recurse -File
    if ($sourceFiles.Count -eq 0) {
        throw "ソースディレクトリにファイルが存在しません: $SourcePath"
    }
    Write-Log -Level INFO -Message "ソースファイル数: $($sourceFiles.Count) 件 - OK"

    Write-Log -Level INFO -Message 'デプロイ前チェック完了'
}

function Invoke-Backup {
    <#
    .SYNOPSIS 現在のデプロイ先をバックアップする（ロールバック用）。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (-not (Test-Path $DeployPath)) {
        Write-Log -Level INFO -Message "デプロイ先が存在しないためバックアップをスキップします: $DeployPath"
        return
    }

    $Script:BackupDir = Join-Path $BackupPath "backup_$(Get-Date -Format 'yyyyMMddHHmmss')"

    if ($PSCmdlet.ShouldProcess($Script:BackupDir, 'バックアップ作成')) {
        Copy-Item -Path $DeployPath -Destination $Script:BackupDir -Recurse -Force
        Write-Log -Level INFO -Message "バックアップ作成: $($Script:BackupDir)"
    }
}

function Stop-TargetService {
    <#
    .SYNOPSIS 対象 Windows サービスを停止する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ([string]::IsNullOrEmpty($ServiceName)) { return }

    $service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) {
        Write-Log -Level WARN -Message "サービスが見つかりません（スキップ）: $ServiceName"
        return
    }

    if ($service.Status -eq 'Stopped') {
        Write-Log -Level INFO -Message "サービスは既に停止しています: $ServiceName"
        return
    }

    if ($PSCmdlet.ShouldProcess($ServiceName, 'サービス停止')) {
        Write-Log -Level INFO -Message "サービス停止中: $ServiceName"
        Stop-Service -Name $ServiceName -Force
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
        Write-Log -Level INFO -Message "サービス停止完了: $ServiceName"
    }
}

function Stop-TargetAppPool {
    <#
    .SYNOPSIS IIS アプリケーションプールを停止する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ([string]::IsNullOrEmpty($AppPoolName)) { return }

    Import-Module WebAdministration -ErrorAction Stop

    $appPool = Get-WebConfiguration -Filter "system.applicationHost/applicationPools/add[@name='$AppPoolName']"
    if ($null -eq $appPool) {
        Write-Log -Level WARN -Message "アプリプールが見つかりません（スキップ）: $AppPoolName"
        return
    }

    if ($PSCmdlet.ShouldProcess($AppPoolName, 'アプリプール停止')) {
        Stop-WebAppPool -Name $AppPoolName
        Write-Log -Level INFO -Message "アプリプール停止: $AppPoolName"
        Start-Sleep -Seconds 3
    }
}

function Copy-DeployFiles {
    <#
    .SYNOPSIS ソースディレクトリからデプロイ先にファイルをコピーする。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Write-Log -Level INFO -Message "ファイルコピー: $SourcePath → $DeployPath"

    if ($PSCmdlet.ShouldProcess($DeployPath, 'ファイルコピー')) {
        if (-not (Test-Path $DeployPath)) {
            New-Item -Path $DeployPath -ItemType Directory -Force | Out-Null
        }
        # Robocopy を使用（差分コピー、より堅牢）
        $robocopyArgs = @($SourcePath, $DeployPath, '/MIR', '/NP', '/NFL', '/NDL', '/LOG+:' + $Script:LogFilePath)
        & robocopy @robocopyArgs
        # Robocopy の終了コード 0-7 は成功（8以上はエラー）
        if ($LASTEXITCODE -ge 8) {
            throw "Robocopy によるファイルコピーが失敗しました (終了コード: $LASTEXITCODE)"
        }
        Write-Log -Level INFO -Message "ファイルコピー完了 (Robocopy 終了コード: $LASTEXITCODE)"
    }
}

function Start-TargetService {
    <#
    .SYNOPSIS 対象 Windows サービスを起動する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ([string]::IsNullOrEmpty($ServiceName)) { return }

    $service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($null -eq $service) { return }

    if ($PSCmdlet.ShouldProcess($ServiceName, 'サービス起動')) {
        Write-Log -Level INFO -Message "サービス起動中: $ServiceName"
        Start-Service -Name $ServiceName
        $service.WaitForStatus('Running', [TimeSpan]::FromSeconds($ServiceStartTimeoutSec))
        Write-Log -Level INFO -Message "サービス起動完了: $ServiceName"
    }
}

function Start-TargetAppPool {
    <#
    .SYNOPSIS IIS アプリケーションプールを起動する。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ([string]::IsNullOrEmpty($AppPoolName)) { return }

    if ($PSCmdlet.ShouldProcess($AppPoolName, 'アプリプール起動')) {
        Start-WebAppPool -Name $AppPoolName
        Write-Log -Level INFO -Message "アプリプール起動: $AppPoolName"
        Start-Sleep -Seconds 5
    }
}

function Test-HealthCheck {
    <#
    .SYNOPSIS デプロイ後のヘルスチェックを実施する。
    #>
    [CmdletBinding()]
    param()

    if ([string]::IsNullOrEmpty($HealthCheckUrl)) {
        Write-Log -Level INFO -Message 'HealthCheckUrl が未設定のためヘルスチェックをスキップします'
        return
    }

    Write-Log -Level INFO -Message "ヘルスチェック: $HealthCheckUrl"

    $elapsed = [System.Diagnostics.Stopwatch]::StartNew()
    while ($elapsed.Elapsed.TotalSeconds -lt $HealthCheckTimeoutSec) {
        try {
            $response = Invoke-WebRequest -Uri $HealthCheckUrl -Method GET -TimeoutSec 10 -UseBasicParsing
            if ($response.StatusCode -eq 200) {
                Write-Log -Level INFO -Message "ヘルスチェック OK (HTTP $($response.StatusCode))"
                return
            }
        }
        catch {
            Write-Log -Level DEBUG -Message "ヘルスチェック待機中: $_"
        }
        Start-Sleep -Seconds 3
    }
    throw "ヘルスチェックがタイムアウトしました ($HealthCheckTimeoutSec 秒): $HealthCheckUrl"
}

function Invoke-Rollback {
    <#
    .SYNOPSIS バックアップからデプロイ前の状態に戻す。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if ([string]::IsNullOrEmpty($Script:BackupDir) -or -not (Test-Path $Script:BackupDir)) {
        Write-Log -Level WARN -Message 'バックアップが存在しないためロールバックをスキップします'
        return
    }

    Write-Log -Level WARN -Message "ロールバック開始: $($Script:BackupDir) → $DeployPath"

    if ($PSCmdlet.ShouldProcess($DeployPath, 'ロールバック')) {
        if (Test-Path $DeployPath) { Remove-Item -Path $DeployPath -Recurse -Force }
        Copy-Item -Path $Script:BackupDir -Destination $DeployPath -Recurse -Force
        Write-Log -Level INFO -Message 'ロールバック完了'
        $Script:RollbackDone = $true
    }
}

#endregion -----------------------------------------------------------------------

#region Main ---------------------------------------------------------------------

function Invoke-Main {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Initialize-Log

    Write-Log -Level INFO -Message ('=' * 60)
    Write-Log -Level INFO -Message "デプロイ開始: $($Script:ScriptName) v$SCRIPT_VERSION"
    Write-Log -Level INFO -Message "ソース : $SourcePath"
    Write-Log -Level INFO -Message "デプロイ先: $DeployPath"
    if ($WhatIfPreference) {
        Write-Log -Level WARN -Message '[WhatIf モード: 実際の変更は行いません]'
    }

    $exitCode = 0

    try {
        # 1. 事前チェック
        Test-DeployPrerequisites

        # 2. バックアップ
        Invoke-Backup

        # 3. サービス / アプリプール停止
        Stop-TargetService
        Stop-TargetAppPool

        # 4. ファイルコピー
        Copy-DeployFiles

        # 5. サービス / アプリプール起動
        Start-TargetService
        Start-TargetAppPool

        # 6. ヘルスチェック
        Test-HealthCheck

        Write-Log -Level INFO -Message 'デプロイ正常完了'
    }
    catch {
        Write-Log -Level ERROR -Message "デプロイ失敗: $($_.Exception.Message)"
        Write-Log -Level ERROR -Message "スタックトレース: $($_.ScriptStackTrace)"

        # 自動ロールバック
        if (-not $Script:RollbackDone) {
            Write-Log -Level WARN -Message 'ロールバックを開始します...'
            try {
                Stop-TargetService
                Stop-TargetAppPool
                Invoke-Rollback
                Start-TargetService
                Start-TargetAppPool
            }
            catch {
                Write-Log -Level ERROR -Message "ロールバック失敗: $_"
            }
        }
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
