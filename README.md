# PowerShell コーディング標準

> **対象:** PowerShell 7.x / Windows Server（オンプレミス）  
> **用途:** バッチ処理シェル・非機能スクリプト（デプロイ、監視、定期バッチ、環境構築）

---

## このリポジトリについて

本リポジトリは、PowerShell スクリプトを効率的かつ一貫性をもって開発するための**コーディング標準**と**再利用可能なテンプレート**を提供します。

業務ロジック・アプリ機能は Java / JavaScript / React 等で実装し、PowerShell は以下の用途に限定します:

| PowerShell の担当領域 |
|-----------------------|
| バッチ処理の実行シェル（ジョブ起動、前後処理） |
| デプロイ・リリース管理 |
| 監視・ヘルスチェック |
| 環境構築・設定管理 |

---

## ファイル構成

```
ps_std/
├── docs/
│   ├── coding-standards.md    # コーディング規約（命名・構成・エラー・ログ・セキュリティ等）
│   └── best-practices.md      # ベストプラクティス・アンチパターン集
└── templates/
    ├── _base-template.ps1     # すべてのスクリプトの出発点となるベーステンプレート
    ├── batch-scheduled.ps1    # 定期バッチ処理テンプレート
    ├── deploy-release.ps1     # デプロイ・リリース管理テンプレート
    ├── monitoring-health.ps1  # 監視・ヘルスチェックテンプレート
    └── env-setup.ps1          # 環境構築・設定管理テンプレート
```

---

## クイックスタート

### 1. 新しいスクリプトを作成する

```powershell
# テンプレートをコピーして新しいスクリプトを作成
Copy-Item .\templates\_base-template.ps1 .\scripts\Invoke-MyBatch.ps1
```

以下を編集してください:
1. `.SYNOPSIS` / `.DESCRIPTION` / `.PARAMETER` / `.EXAMPLE` / `.NOTES` を更新
2. `param()` ブロックをカスタマイズ
3. `Invoke-Main` 関数にメイン処理を実装

### 2. ユースケース別テンプレートを選ぶ

| やりたいこと | 使うテンプレート |
|---|---|
| 定期バッチ（CSV集計・ファイル連携・API取得） | `batch-scheduled.ps1` |
| アプリのデプロイ・リリース | `deploy-release.ps1` |
| サーバー監視・ヘルスチェック | `monitoring-health.ps1` |
| 環境構築・初期設定 | `env-setup.ps1` |
| その他 | `_base-template.ps1` |

### 3. スクリプトを実行する

```powershell
# 通常実行
pwsh.exe -File .\scripts\Invoke-MyBatch.ps1 -TargetDirectory 'C:\Data'

# Dry Run（実際の変更なし）
pwsh.exe -File .\scripts\Invoke-MyBatch.ps1 -TargetDirectory 'C:\Data' -WhatIf

# 詳細ログ表示（DEBUGレベル）
pwsh.exe -File .\scripts\Invoke-MyBatch.ps1 -TargetDirectory 'C:\Data' -Verbose
```

### 4. コードレビュー前に静的解析を実行する

```powershell
# PSScriptAnalyzer をインストール（初回のみ）
Install-Module -Name PSScriptAnalyzer -Force -Scope CurrentUser

# 解析実行
Invoke-ScriptAnalyzer -Path .\scripts -Recurse |
    Where-Object Severity -in @('Error', 'Warning')
```

---

## 終了コード規約

| コード | 意味 |
|--------|------|
| `0` | 成功 |
| `1` | 警告あり（処理は完了したが一部スキップ等） |
| `2` | エラー（処理失敗） |

---

## ドキュメント

- [コーディング規約](./docs/coding-standards.md)
- [ベストプラクティス・アンチパターン集](./docs/best-practices.md)
