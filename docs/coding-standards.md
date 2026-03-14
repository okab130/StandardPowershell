# PowerShell コーディング標準

> **対象バージョン:** PowerShell 7.x  
> **対象環境:** Windows Server（オンプレミス）  
> **適用範囲:** バッチ処理シェル・非機能スクリプト（デプロイ、監視、定期バッチ、環境構築/設定管理）  
> **除外範囲:** 業務ロジック・アプリ機能（Java / JavaScript / React 等で実装）

---

## 目次

1. [スコープと前提](#1-スコープと前提)
2. [命名規則](#2-命名規則)
3. [スクリプト構成（ファイル構造標準）](#3-スクリプト構成ファイル構造標準)
4. [エラーハンドリング](#4-エラーハンドリング)
5. [ロギング標準](#5-ロギング標準)
6. [パラメーター設計](#6-パラメーター設計)
7. [コードフォーマット](#7-コードフォーマット)
8. [コメント規約](#8-コメント規約)
9. [セキュリティ考慮事項](#9-セキュリティ考慮事項)
10. [モジュール・関数の分割指針](#10-モジュール関数の分割指針)
11. [テスト・品質](#11-テスト品質)

---

## 1. スコープと前提

### 1.1 PowerShell の役割定義

本プロジェクトにおける PowerShell の役割を明確に定義する。

| 区分 | 担当 | 説明 |
|------|------|------|
| 業務ロジック・アプリ機能 | Java / JavaScript / React 等 | 画面、API、業務フロー |
| バッチ実行シェル | **PowerShell** | ジョブ起動、前処理・後処理、スケジュール実行 |
| デプロイ・リリース | **PowerShell** | ファイル配置、サービス制御、ロールバック |
| 監視・ヘルスチェック | **PowerShell** | プロセス/サービス死活、リソース監視 |
| 環境構築・設定管理 | **PowerShell** | インストール、レジストリ、IIS 設定 |

### 1.2 前提環境

- PowerShell 7.x（`pwsh.exe`）を使用する
- Windows Server 上で実行する
- スクリプトは UTF-8 BOM なし で保存する（`pwsh` は BOM なし UTF-8 を標準サポート）
- 改行コードは `LF`（CRLF ではなく）を推奨（Git での差分を減らすため）

---

## 2. 命名規則

### 2.1 スクリプトファイル名

**形式:** `Verb-Noun.ps1` または `Verb-NounTarget.ps1`  
PowerShell 承認済み動詞（[Approved Verbs](https://learn.microsoft.com/ja-jp/powershell/scripting/developer/cmdlet/approved-verbs-for-windows-powershell-commands)）に準拠する。

```
# 良い例
Invoke-DailyBatch.ps1
Deploy-ApplicationRelease.ps1
Test-ServiceHealth.ps1
Set-EnvironmentConfig.ps1

# 悪い例（動詞なし、日本語、不明確）
batch.ps1
デプロイ.ps1
script1.ps1
```

### 2.2 関数名

**形式:** `Verb-Noun`（PascalCase、承認済み動詞を使用）

```powershell
# 良い例
function Get-ServerStatus { ... }
function Invoke-FileArchive { ... }
function Write-Log { ... }
function Test-Prerequisites { ... }

# 悪い例
function checkServer { ... }      # camelCase、承認済み動詞なし
function DoArchive { ... }        # 非標準動詞
function ログ出力 { ... }          # 日本語
```

### 2.3 変数名

| 種別 | 形式 | 例 |
|------|------|----|
| ローカル変数 | `$camelCase` | `$filePath`, `$retryCount` |
| スクリプトスコープ変数 | `$PascalCase` | `$LogFilePath`, `$ScriptName` |
| 定数 | `$UPPER_SNAKE_CASE` | `$MAX_RETRY`, `$DEFAULT_TIMEOUT` |
| パラメーター | `PascalCase`（`$` なしで宣言） | `TargetServer`, `OutputPath` |

```powershell
# 定数（Set-Variable で readonly 指定）
Set-Variable -Name MAX_RETRY    -Value 3    -Option ReadOnly -Scope Script
Set-Variable -Name DEFAULT_TIMEOUT -Value 30 -Option ReadOnly -Scope Script

# スクリプトスコープ変数
$Script:LogFilePath = "C:\Logs\$ScriptName.log"

# ローカル変数
$filePath = Join-Path $OutputPath "result.csv"
$retryCount = 0
```

### 2.4 パラメーター名

英語、PascalCase、意味が明確な名前を使用する。省略形は禁止。

```powershell
# 良い例
param(
    [string]$TargetServer,
    [string]$OutputPath,
    [int]$RetryCount = 3
)

# 悪い例
param(
    [string]$svr,     # 省略形
    [string]$path,    # camelCase
    [int]$cnt         # 不明確
)
```

---

## 3. スクリプト構成（ファイル構造標準）

すべてのスクリプトは以下の順序で構成する。

```
[1] ファイルヘッダー（コメントベースヘルプ）
[2] #Requires ディレクティブ
[3] [CmdletBinding()] + param() ブロック
[4] 定数・設定定義
[5] ヘルパー関数定義
[6] Main 関数定義
[7] エントリーポイント（Main 関数の呼び出し）
```

### 3.1 標準ファイルスケルトン

```powershell
<#
.SYNOPSIS
    スクリプトの一行要約。

.DESCRIPTION
    スクリプトの詳細説明。
    複数行で記述可能。

.PARAMETER TargetServer
    処理対象サーバー名。

.PARAMETER OutputPath
    出力先ディレクトリパス。

.EXAMPLE
    .\Invoke-DailyBatch.ps1 -TargetServer "SVR01" -OutputPath "C:\Output"

.NOTES
    作成者    : 開発チーム名
    作成日    : YYYY-MM-DD
    バージョン: 1.0.0
    変更履歴  :
      1.0.0 YYYY-MM-DD 初版作成
#>

#Requires -Version 7.0
#Requires -RunAsAdministrator   # 管理者権限が必要な場合のみ記載

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory, HelpMessage = '処理対象サーバー名')]
    [ValidateNotNullOrEmpty()]
    [string]$TargetServer,

    [Parameter(Mandatory = $false)]
    [ValidateScript({ Test-Path $_ -PathType Container })]
    [string]$OutputPath = 'C:\Output'
)

#region 定数・設定
Set-Variable -Name SCRIPT_VERSION -Value '1.0.0' -Option ReadOnly -Scope Script
Set-Variable -Name MAX_RETRY      -Value 3        -Option ReadOnly -Scope Script

$Script:ScriptName   = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.MyCommand.Name)
$Script:LogFilePath  = Join-Path $OutputPath "$($Script:ScriptName)_$(Get-Date -Format 'yyyyMMdd').log"
#endregion

#region ヘルパー関数
function Write-Log {
    # ... (ロギング標準を参照)
}

function Test-Prerequisites {
    # ... 事前条件チェック
}
#endregion

#region Main
function Invoke-Main {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Write-Log -Level INFO -Message "処理開始: $($Script:ScriptName) v$SCRIPT_VERSION"
    Write-Log -Level INFO -Message "対象サーバー: $TargetServer"

    try {
        Test-Prerequisites

        # --- メイン処理 ---

        Write-Log -Level INFO -Message '処理正常終了'
        exit 0
    }
    catch {
        Write-Log -Level ERROR -Message "処理失敗: $_"
        exit 2
    }
}
#endregion

# エントリーポイント
Invoke-Main
```

---

## 4. エラーハンドリング

### 4.1 エラーアクションの設定

スクリプト先頭（`param()` ブロックの後）で必ず設定する。

```powershell
$ErrorActionPreference = 'Stop'
```

これにより、非終了エラーも例外として捕捉できるようになる。

### 4.2 try / catch / finally の使い方

```powershell
try {
    # 処理
    $result = Invoke-SomeOperation -Path $filePath
}
catch [System.IO.FileNotFoundException] {
    # 特定例外を先に記述
    Write-Log -Level ERROR -Message "ファイルが見つかりません: $filePath"
    exit 2
}
catch [System.UnauthorizedAccessException] {
    Write-Log -Level ERROR -Message "アクセス権限がありません: $filePath"
    exit 2
}
catch {
    # 汎用例外は最後
    Write-Log -Level ERROR -Message "予期しないエラー: $($_.Exception.Message)"
    Write-Log -Level ERROR -Message "スタックトレース: $($_.ScriptStackTrace)"
    exit 2
}
finally {
    # 必ずリソース解放（DB接続クローズ等）
    if ($null -ne $connection) {
        $connection.Close()
    }
}
```

### 4.3 終了コード規約

| コード | 意味 | 説明 |
|--------|------|------|
| `0` | 成功 | 処理が正常に完了 |
| `1` | 警告 | 処理は完了したが注意事項あり（一部スキップ等） |
| `2` | エラー | 処理が失敗（再実行や調査が必要） |

```powershell
# 正常終了
exit 0

# 警告付き終了（全件処理したが一部スキップ）
Write-Log -Level WARN -Message "3件のレコードをスキップしました"
exit 1

# 異常終了
Write-Log -Level ERROR -Message "DB接続失敗のため処理を中断します"
exit 2
```

### 4.4 再試行処理

一時的なネットワーク障害等に対応する再試行パターン。

```powershell
function Invoke-WithRetry {
    param(
        [scriptblock]$Action,
        [int]$MaxRetry = $MAX_RETRY,
        [int]$DelaySeconds = 5
    )

    $attempt = 0
    while ($attempt -lt $MaxRetry) {
        try {
            return & $Action
        }
        catch {
            $attempt++
            if ($attempt -ge $MaxRetry) { throw }
            Write-Log -Level WARN -Message "リトライ $attempt/$MaxRetry: $_"
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

# 使用例
Invoke-WithRetry -Action { Invoke-WebRequest -Uri $apiUrl } -MaxRetry 3
```

---

## 5. ロギング標準

### 5.1 Write-Log 関数（標準実装）

```powershell
function Write-Log {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')]
        [string]$Level,

        [Parameter(Mandatory)]
        [string]$Message,

        [string]$LogPath = $Script:LogFilePath
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $callerName = (Get-PSCallStack)[1].Command
    $logLine = "[$timestamp] [$Level] [$callerName] $Message"

    # コンソール出力（レベルに応じた色付き）
    switch ($Level) {
        'DEBUG' { Write-Verbose $logLine }
        'INFO'  { Write-Host   $logLine -ForegroundColor Cyan }
        'WARN'  { Write-Warning $Message }
        'ERROR' { Write-Error  $Message }
    }

    # ファイル出力
    if ($LogPath) {
        $logLine | Out-File -FilePath $LogPath -Append -Encoding UTF8
    }
}
```

### 5.2 ログレベルの使い分け

| レベル | 用途 |
|--------|------|
| `DEBUG` | 開発・デバッグ時のみ。`-Verbose` オプション実行時に出力。本番では出力しない |
| `INFO` | 処理の節目（開始、終了、件数報告等） |
| `WARN` | 処理は継続するが注意が必要な状況（スキップ、リトライ等） |
| `ERROR` | 処理が失敗した、または失敗のリスクがある状況 |

### 5.3 ログファイル命名規則

```
# 形式: {スクリプト名}_{実行日}.log
Invoke-DailyBatch_20240115.log
Deploy-ApplicationRelease_20240115.log
```

### 5.4 ローテーション指針

```powershell
function Remove-OldLogs {
    param(
        [string]$LogDirectory,
        [int]$RetentionDays = 30
    )
    $cutoffDate = (Get-Date).AddDays(-$RetentionDays)
    Get-ChildItem -Path $LogDirectory -Filter '*.log' |
        Where-Object { $_.LastWriteTime -lt $cutoffDate } |
        Remove-Item -Force
    Write-Log -Level INFO -Message "$RetentionDays 日以上前のログを削除しました"
}
```

---

## 6. パラメーター設計

### 6.1 バリデーション属性の活用

```powershell
param(
    # 必須パラメーター
    [Parameter(Mandatory, HelpMessage = '対象環境名（dev/stg/prd）')]
    [ValidateSet('dev', 'stg', 'prd')]
    [string]$Environment,

    # NULL/空文字禁止
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$TargetServer,

    # 範囲バリデーション
    [ValidateRange(1, 100)]
    [int]$BatchSize = 10,

    # パスの存在確認
    [ValidateScript({ Test-Path $_ -PathType Container })]
    [string]$OutputPath = 'C:\Output',

    # 正規表現バリデーション
    [ValidatePattern('^[A-Z]{3}\d{2}$')]
    [string]$ServerCode
)
```

### 6.2 機密情報の取り扱い

パスワード等の機密情報は `[SecureString]` で受け取る。平文文字列での受け取りは禁止。

```powershell
param(
    [Parameter(Mandatory)]
    [System.Security.SecureString]$DbPassword
)

# 使用時は必要最小限のスコープで平文に変換
$plainPassword = [System.Net.NetworkCredential]::new('', $DbPassword).Password
# $plainPassword を使用後すぐにクリア
$plainPassword = $null
```

### 6.3 -WhatIf / -Confirm 対応

ファイル削除・サービス再起動等の破壊的操作には `SupportsShouldProcess` を付与する。

```powershell
[CmdletBinding(SupportsShouldProcess)]
param()

function Remove-OldFiles {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Path)

    if ($PSCmdlet.ShouldProcess($Path, 'ファイルを削除')) {
        Remove-Item -Path $Path -Force
        Write-Log -Level INFO -Message "削除: $Path"
    }
}
```

---

## 7. コードフォーマット

### 7.1 インデント

- スペース **4つ** を使用する。タブは禁止。

### 7.2 1行の文字数

- **120文字以内** を目安とする。超える場合はバッククォート（`` ` ``）またはパイプラインで改行する。

```powershell
# 良い例（パイプラインで改行）
Get-ChildItem -Path $targetDir -Filter '*.log' -Recurse |
    Where-Object { $_.LastWriteTime -lt $cutoffDate } |
    Sort-Object LastWriteTime |
    Remove-Item -Force

# 良い例（バッククォートで改行）
Copy-Item `
    -Path $sourcePath `
    -Destination $destPath `
    -Recurse `
    -Force
```

### 7.3 波括弧の位置（K&R スタイル）

開き波括弧は行末に置く。`else` は閉じ波括弧と同じ行に置く。

```powershell
# 良い例
if ($condition) {
    Do-Something
}
else {
    Do-Other
}

# 悪い例
if ($condition)
{
    Do-Something
}
```

### 7.4 演算子・比較演算子

スペースを前後に入れる。C スタイル演算子（`!=`, `==`）ではなく PowerShell 演算子を使用する。

```powershell
# 良い例
if ($count -gt 0 -and $isEnabled -eq $true) { ... }
$total = $count * $unitPrice

# 悪い例
if($count>0&&$isEnabled==true){ ... }
```

### 7.5 文字列

- 変数展開が不要な場合は **シングルクォート** を使用する
- 変数展開が必要な場合は **ダブルクォート** を使用する
- ヒアストリングは複数行文字列に使用する

```powershell
# シングルクォート（変数展開なし）
$logDir = 'C:\Logs'
$extension = '.log'

# ダブルクォート（変数展開あり）
$message = "処理対象: $TargetServer"
$logFile = "$logDir\${ScriptName}.log"

# ヒアストリング
$sqlQuery = @"
SELECT *
FROM   users
WHERE  status = 'active'
  AND  created_at >= '$cutoffDate'
"@
```

### 7.6 region タグ

長いスクリプトはセクションを `#region` / `#endregion` で区切り、IDE での折りたたみを可能にする。

```powershell
#region 定数・設定
# ...
#endregion

#region ヘルパー関数
# ...
#endregion

#region Main
# ...
#endregion
```

---

## 8. コメント規約

### 8.1 コメントベースヘルプ（必須）

すべてのスクリプトファイルの先頭に記述する。

```powershell
<#
.SYNOPSIS
    一行の要約（100文字以内）。

.DESCRIPTION
    詳細な説明。目的・背景・注意事項を記述する。

.PARAMETER ParameterName
    パラメーターの説明。

.EXAMPLE
    .\Script-Name.ps1 -Param1 Value1 -Param2 Value2
    実行例の説明。

.NOTES
    作成者    : チーム名
    作成日    : YYYY-MM-DD
    バージョン: 1.0.0
    変更履歴  :
      1.0.0 YYYY-MM-DD 初版作成
      1.1.0 YYYY-MM-DD XXX機能追加
#>
```

### 8.2 関数のコメントベースヘルプ

再利用される関数（`psm1` に定義するもの等）には関数レベルのヘルプを記述する。

```powershell
function Invoke-FileArchive {
    <#
    .SYNOPSIS
        指定ディレクトリ内のファイルをアーカイブする。
    .PARAMETER SourcePath
        アーカイブ元ディレクトリ。
    .PARAMETER ArchivePath
        アーカイブ先ディレクトリ。
    #>
    param(
        [string]$SourcePath,
        [string]$ArchivePath
    )
    # ...
}
```

### 8.3 インラインコメント

- 「何をしているか」ではなく **「なぜそうしているか」** を書く
- コードを読めばわかることは書かない

```powershell
# 良い例（理由を説明）
# IIS のリサイクルに最大30秒かかるため待機する
Start-Sleep -Seconds 30

# 悪い例（コードの繰り返し）
# 30秒待機する
Start-Sleep -Seconds 30
```

---

## 9. セキュリティ考慮事項

### 9.1 実行ポリシー

```powershell
# 推奨設定（スクリプトはサインなし、リモートはサインが必要）
Set-ExecutionPolicy RemoteSigned -Scope LocalMachine

# CI/CD パイプラインから呼び出す場合（セッション内のみバイパス）
pwsh.exe -ExecutionPolicy Bypass -File .\Deploy-ApplicationRelease.ps1
```

### 9.2 資格情報の取り扱い

| 禁止事項 | 推奨代替案 |
|----------|-----------|
| スクリプト内にパスワードをハードコード | `Windows Credential Manager` または環境変数 |
| パスワードを平文ファイルに保存 | `Export-Clixml`（DPAPI 暗号化）または Secrets Manager |
| ログにパスワードを出力 | パスワード含む変数のログ出力を禁止 |

```powershell
# Windows Credential Manager から取得
$credential = Get-StoredCredential -Target 'MyApp-DbServer'

# DPAPI で暗号化した認証情報ファイルを使用（同一ユーザー/マシンのみ復号可能）
$credential = Import-Clixml -Path 'C:\Secrets\db-credential.xml'
```

### 9.3 ハードコード禁止項目

以下は絶対にスクリプト内にハードコードしない。

- パスワード、APIキー、トークン、接続文字列
- IPアドレス、ホスト名（設定ファイルまたはパラメーターで渡す）
- 本番環境固有の値

### 9.4 入力値のサニタイズ

外部から渡されるパスはパストラバーサル対策を行う。

```powershell
# パスの正規化と検証
$resolvedPath = [System.IO.Path]::GetFullPath($UserInputPath)
if (-not $resolvedPath.StartsWith($AllowedBaseDir)) {
    throw "不正なパスが指定されました: $UserInputPath"
}
```

---

## 10. モジュール・関数の分割指針

### 10.1 ファイル分割の基準

| 状況 | 対応 |
|------|------|
| 同じ関数を複数スクリプトで使用する | `.psm1` モジュールに切り出す |
| スクリプトが 300行を超える | 関数に分割、または処理を複数スクリプトに分割 |
| 設定値が多い | 設定を JSON / PSD1 ファイルに外出しする |

### 10.2 モジュール構成例

```
lib/
├── Common.psm1       # ログ・リトライ・通知等の共通ユーティリティ
├── FileUtil.psm1     # ファイル操作ユーティリティ
└── ServiceUtil.psm1  # Windows サービス操作ユーティリティ
```

```powershell
# スクリプト内でのモジュールインポート
Import-Module -Name (Join-Path $PSScriptRoot '..\lib\Common.psm1') -Force
```

### 10.3 関数の単一責任原則

1つの関数は1つのことだけを行う。関数が50行を超えたら分割を検討する。

```powershell
# 良い例（役割が明確）
function Get-ActiveUsers    { ... }   # データ取得
function Format-UserReport  { ... }   # データ加工
function Export-UserReport  { ... }   # 出力

# 悪い例（DB取得・加工・メール送信・ログ出力を1関数で実施）
function ProcessUsers       { ... }
```

### 10.4 設定の外出し（JSON 設定ファイル例）

```json
// config/batch-config.json
{
  "retentionDays": 30,
  "batchSize": 100,
  "outputPath": "C:\\Output",
  "targetServers": ["SVR01", "SVR02"]
}
```

```powershell
$config = Get-Content -Path (Join-Path $PSScriptRoot 'config\batch-config.json') |
    ConvertFrom-Json
$batchSize = $config.batchSize
```

---

## 11. テスト・品質

### 11.1 PSScriptAnalyzer（静的解析）

コミット前に必ず実行する。

```powershell
# インストール
Install-Module -Name PSScriptAnalyzer -Force

# 単一ファイル解析
Invoke-ScriptAnalyzer -Path .\Invoke-DailyBatch.ps1

# ディレクトリ全体解析
Invoke-ScriptAnalyzer -Path .\scripts -Recurse

# 重大度 Error のみ表示
Invoke-ScriptAnalyzer -Path .\scripts -Recurse |
    Where-Object Severity -eq 'Error'
```

### 11.2 Pester によるユニットテスト

```powershell
# インストール
Install-Module -Name Pester -Force

# テストファイル命名規則: {スクリプト名}.Tests.ps1
# tests/Invoke-DailyBatch.Tests.ps1

Describe 'Invoke-DailyBatch' {
    BeforeAll {
        . "$PSScriptRoot\..\scripts\Invoke-DailyBatch.ps1" -SkipMain
    }

    Context 'Write-Log 関数' {
        It 'INFO レベルのログをファイルに出力する' {
            $logFile = Join-Path $TestDrive 'test.log'
            Write-Log -Level INFO -Message 'テストメッセージ' -LogPath $logFile
            $logFile | Should -Exist
            Get-Content $logFile | Should -Match '\[INFO\]'
        }
    }

    Context 'Test-Prerequisites 関数' {
        It '必要条件が満たされている場合は例外を throw しない' {
            { Test-Prerequisites } | Should -Not -Throw
        }
    }
}
```

### 11.3 品質チェックリスト

コードレビューおよびマージ前に以下を確認する。

- [ ] `PSScriptAnalyzer` でエラー・警告がないこと
- [ ] `$ErrorActionPreference = 'Stop'` が設定されていること
- [ ] すべての `catch` ブロックで適切なログ出力と `exit` コードが設定されていること
- [ ] パスワード等の機密情報がハードコードされていないこと
- [ ] スクリプト先頭にコメントベースヘルプがあること
- [ ] `-WhatIf` に対応すべき操作（ファイル削除・サービス再起動等）に `SupportsShouldProcess` が付与されていること
- [ ] 本番環境での動作確認（`-WhatIf` で dry run）が完了していること
