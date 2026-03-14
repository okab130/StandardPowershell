# PowerShell ベストプラクティスとアンチパターン

> このドキュメントは [コーディング標準](./coding-standards.md) を補完するものです。  
> 「やりがちなミス」と「推奨する代替案」を具体的なコード例で示します。

---

## 目次

1. [エラーハンドリング](#1-エラーハンドリング)
2. [パイプラインとパフォーマンス](#2-パイプラインとパフォーマンス)
3. [文字列操作](#3-文字列操作)
4. [ファイル・パス操作](#4-ファイルパス操作)
5. [型と比較](#5-型と比較)
6. [出力・ロギング](#6-出力ロギング)
7. [スコープと変数](#7-スコープと変数)
8. [セキュリティ](#8-セキュリティ)
9. [コマンドレットの選択](#9-コマンドレットの選択)
10. [並列処理](#10-並列処理)

---

## 1. エラーハンドリング

### ❌ エラーを無視する

```powershell
# 悪い例: エラーを握り潰す
Remove-Item -Path $filePath -ErrorAction SilentlyContinue

# 悪い例: エラー変数を確認しない
$result = Get-Content -Path $filePath -ErrorAction SilentlyContinue
```

### ✅ 明示的にエラーを処理する

```powershell
# 良い例: ファイルの存在確認を先に行う
if (Test-Path $filePath) {
    Remove-Item -Path $filePath -Force
    Write-Log -Level INFO -Message "削除完了: $filePath"
}
else {
    Write-Log -Level WARN -Message "ファイルが存在しません（スキップ）: $filePath"
}

# 良い例: try/catch で明示的に処理
try {
    $content = Get-Content -Path $filePath -ErrorAction Stop
}
catch [System.IO.FileNotFoundException] {
    Write-Log -Level ERROR -Message "ファイルが見つかりません: $filePath"
    exit 2
}
```

---

### ❌ exit を使わずにスクリプトを終了する

```powershell
# 悪い例: return はスクリプトのルートレベルでは機能しない
return

# 悪い例: 終了コードを返さない（呼び出し元が成否を判定できない）
Write-Error "処理失敗"
```

### ✅ 終了コードを明示する

```powershell
# 良い例
Write-Log -Level ERROR -Message "処理失敗: DB接続エラー"
exit 2
```

---

## 2. パイプラインとパフォーマンス

### ❌ ループ内で配列に += を使う

```powershell
# 悪い例: += は毎回新しい配列を生成するため大量データで極端に遅い
$results = @()
foreach ($item in $items) {
    $results += $item  # O(n²)
}
```

### ✅ ArrayList または Generic List を使う

```powershell
# 良い例: System.Collections.Generic.List
$results = [System.Collections.Generic.List[object]]::new()
foreach ($item in $items) {
    $results.Add($item)
}

# 良い例: パイプラインで処理（メモリ効率が高い）
$results = $items | Where-Object { $_.Status -eq 'Active' }
```

---

### ❌ ForEach-Object でオブジェクト全体を先にメモリに展開する

```powershell
# 悪い例: 全件をメモリに読み込んでから処理
$allLines = Get-Content -Path $largeCsvFile  # 大容量ファイルで Out of Memory
foreach ($line in $allLines) { ... }
```

### ✅ ストリームで逐次処理する

```powershell
# 良い例: ストリーミング処理
Get-Content -Path $largeCsvFile | ForEach-Object {
    # 1行ずつ処理（メモリ使用量が一定）
    Process-Line -Line $_
}
```

---

## 3. 文字列操作

### ❌ 文字列結合に + を乱用する

```powershell
# 悪い例
$message = "処理開始: " + $serverName + " (" + $date + ")"
```

### ✅ 展開文字列または -f 演算子を使う

```powershell
# 良い例: 展開文字列
$message = "処理開始: $serverName ($date)"

# 良い例: フォーマット演算子（書式指定が必要な場合）
$message = "処理開始: {0} ({1:yyyy-MM-dd})" -f $serverName, $date
```

---

### ❌ パスをスラッシュで手動結合する

```powershell
# 悪い例
$filePath = $baseDir + '\logs\' + $scriptName + '.log'
$filePath = "$baseDir\logs\$scriptName.log"  # パスの二重スラッシュ等でバグが起きやすい
```

### ✅ Join-Path を使う

```powershell
# 良い例
$filePath = Join-Path $baseDir 'logs' "$scriptName.log"
```

---

## 4. ファイル・パス操作

### ❌ ハードコードされた絶対パスを使う

```powershell
# 悪い例
$configPath = 'C:\App\config\settings.json'  # 環境によって変わる
```

### ✅ $PSScriptRoot を基点にする

```powershell
# 良い例（スクリプトからの相対パス）
$configPath = Join-Path $PSScriptRoot '..\config\settings.json'
```

---

### ❌ ファイルの存在確認なしに操作する

```powershell
# 悪い例
Get-Content -Path $filePath  # ファイルが存在しないとエラー
```

### ✅ 先に Test-Path で確認する

```powershell
# 良い例
if (-not (Test-Path -Path $filePath -PathType Leaf)) {
    Write-Log -Level ERROR -Message "入力ファイルが存在しません: $filePath"
    exit 2
}
$content = Get-Content -Path $filePath
```

---

### ❌ 文字コードを指定せずにファイルを読み書きする

```powershell
# 悪い例（デフォルト文字コードに依存する）
Get-Content -Path $filePath
$content | Out-File -FilePath $outputPath
```

### ✅ 明示的に文字コードを指定する

```powershell
# 良い例
$content = Get-Content -Path $filePath -Encoding UTF8
$content | Out-File -FilePath $outputPath -Encoding UTF8
```

---

## 5. 型と比較

### ❌ $null の比較を左辺に置く（null ガード漏れ）

```powershell
# 悪い例: $variable が配列の場合、要素数が返ることがある
if ($variable -eq $null) { ... }
```

### ✅ $null を左辺に置く

```powershell
# 良い例: $null が左辺にあれば確実に null 比較になる
if ($null -eq $variable) { ... }
```

---

### ❌ -eq で文字列比較（大文字小文字を意識しない）

```powershell
# 悪い例: -eq は大文字小文字を区別しない（意図が不明）
if ($status -eq 'Active') { ... }
```

### ✅ 大文字小文字の区別が必要な場合は明示的な演算子を使う

```powershell
# 区別しない（明示）
if ($status -ieq 'active') { ... }

# 区別する（明示）
if ($status -ceq 'Active') { ... }
```

---

### ❌ 型変換を暗黙的に行う

```powershell
# 悪い例: 文字列 "10" と数値 10 の混在
$count = "10"
$total = $count + 5   # "105"（文字列結合になる）
```

### ✅ 型を明示的に宣言または変換する

```powershell
# 良い例
[int]$count = "10"
$total = $count + 5   # 15

# または
$total = [int]$count + 5
```

---

## 6. 出力・ロギング

### ❌ Write-Host だけを使ってデータを出力する

```powershell
# 悪い例: Write-Host の出力はパイプラインに流れない
Write-Host $result
```

### ✅ 用途に応じた出力コマンドを使い分ける

| コマンド | 用途 |
|----------|------|
| `Write-Output` | パイプラインに流したいデータ（関数の戻り値） |
| `Write-Host` | ユーザー向け表示（色付き等） |
| `Write-Verbose` | デバッグ情報（`-Verbose` 時のみ出力） |
| `Write-Warning` | 警告メッセージ |
| `Write-Error` | エラーメッセージ（エラーストリームへ） |
| `Write-Log` | ファイルへの永続化（本プロジェクト標準関数） |

```powershell
# 関数の戻り値
function Get-ActiveCount {
    $count = ($users | Where-Object IsActive).Count
    Write-Output $count  # または単に $count
}

# ユーザーへの進捗表示
Write-Host "処理中: $i / $total" -ForegroundColor Green

# デバッグ（-Verbose オプション時のみ表示）
Write-Verbose "取得したレコード数: $($records.Count)"
```

---

### ❌ ログに機密情報を出力する

```powershell
# 悪い例
Write-Log -Level INFO -Message "DB接続: Server=$dbServer; Password=$dbPassword"
```

### ✅ 機密情報はマスクする

```powershell
# 良い例
Write-Log -Level INFO -Message "DB接続: Server=$dbServer; Password=***"
```

---

## 7. スコープと変数

### ❌ グローバル変数を乱用する

```powershell
# 悪い例: グローバル変数は意図しない副作用を生む
$global:Counter = 0
function Increment-Counter { $global:Counter++ }
```

### ✅ スクリプトスコープ変数を使う（または引数/戻り値で渡す）

```powershell
# 良い例: Script スコープに留める
$Script:Counter = 0
function Get-Counter { return $Script:Counter }
function Set-Counter { param([int]$Value) $Script:Counter = $Value }
```

---

### ❌ 関数内でスクリプト変数を直接変更する（副作用）

```powershell
# 悪い例: 関数が外部状態を変更する（テスト・デバッグが困難）
function Process-Data {
    $Script:ResultList += $processedItem
}
```

### ✅ 関数は値を返す（純粋関数に近い形にする）

```powershell
# 良い例
function Process-Data {
    param([object]$Item)
    # ...加工処理...
    return $processedItem  # 戻り値で返す
}
$resultList.Add((Process-Data -Item $rawItem))
```

---

## 8. セキュリティ

### ❌ Invoke-Expression（iex）を使う

```powershell
# 悪い例: コードインジェクションのリスクがある
Invoke-Expression "Get-Process $userInput"
```

### ✅ コマンドレットに直接パラメーターを渡す

```powershell
# 良い例
Get-Process -Name $userInput
```

---

### ❌ ConvertTo-SecureString -AsPlainText を本番で使う

```powershell
# 悪い例: パスワードが平文でスクリプト内に残る
$securePass = ConvertTo-SecureString 'P@ssword123' -AsPlainText -Force
```

### ✅ 安全な資格情報管理を使う

```powershell
# 良い例1: Windows Credential Manager
$credential = Get-StoredCredential -Target 'MyApp-Database'

# 良い例2: DPAPI 暗号化ファイル（同一ユーザー/マシンのみ復号可能）
$credential = Import-Clixml -Path 'C:\Secrets\db-cred.xml'

# 良い例3: 環境変数（CI/CD パイプライン用）
$password = $env:DB_PASSWORD
if ([string]::IsNullOrEmpty($password)) {
    throw '環境変数 DB_PASSWORD が設定されていません'
}
```

---

## 9. コマンドレットの選択

### ❌ エイリアスを使う（スクリプト内）

```powershell
# 悪い例: エイリアスはスクリプト内では可読性を下げる
ls .\logs
dir .\logs
? { $_.Length -gt 1MB }
% { $_ * 2 }
```

### ✅ フルコマンドレット名を使う

```powershell
# 良い例
Get-ChildItem -Path .\logs
Where-Object { $_.Length -gt 1MB }
ForEach-Object { $_ * 2 }
```

---

### ❌ Select-String の代わりに文字列比較を自作する

```powershell
# 悪い例
$lines = Get-Content $logFile
foreach ($line in $lines) {
    if ($line -match 'ERROR') { $errorLines += $line }
}
```

### ✅ パイプラインと専用コマンドレットを活用する

```powershell
# 良い例
$errorLines = Select-String -Path $logFile -Pattern 'ERROR' |
    Select-Object -ExpandProperty Line
```

---

## 10. 並列処理

### ❌ 大量処理をシーケンシャルに行う（パフォーマンスが問題になる場合）

```powershell
# 悪い例（ネットワーク I/O 待ちが直列で発生）
foreach ($server in $servers) {
    Test-Connection -ComputerName $server -Count 1
}
```

### ✅ ForEach-Object -Parallel を使う（PowerShell 7.x）

```powershell
# 良い例: 最大10並列でヘルスチェック
$results = $servers | ForEach-Object -Parallel {
    $server = $_
    $ok = Test-Connection -ComputerName $server -Count 1 -Quiet
    [PSCustomObject]@{
        Server = $server
        IsAlive = $ok
    }
} -ThrottleLimit 10

$results | Where-Object { -not $_.IsAlive } |
    ForEach-Object { Write-Log -Level WARN -Message "応答なし: $($_.Server)" }
```

> **注意:** 並列実行内では `$Script:` 変数は共有されない。並列ブロック内で使いたい外部変数は `$using:` 構文で渡す。

```powershell
$logPath = $Script:LogFilePath
$servers | ForEach-Object -Parallel {
    $log = $using:logPath   # $using: で外部変数を参照
    # ...
} -ThrottleLimit 5
```

---

## まとめ：クイックリファレンス

| カテゴリ | 禁止 | 推奨 |
|----------|------|------|
| エラー処理 | `-ErrorAction SilentlyContinue` で無視 | `Test-Path` で事前確認 or `try/catch` |
| 配列追加 | `$arr +=` | `[List]::Add()` |
| パス結合 | 文字列連結 | `Join-Path` |
| スクリプト基点 | ハードコードパス | `$PSScriptRoot` |
| null チェック | `$var -eq $null` | `$null -eq $var` |
| 出力 | `Write-Host` のみ | 用途に応じて使い分け |
| 機密情報 | ハードコード | Credential Manager / DPAPI |
| コマンド呼び出し | `Invoke-Expression` | コマンドレットに直接渡す |
| エイリアス | `ls`, `dir`, `%`, `?` | フルコマンドレット名 |
| 並列処理 | 直列 `foreach` | `ForEach-Object -Parallel` |
