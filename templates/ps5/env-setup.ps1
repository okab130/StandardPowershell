<#
.SYNOPSIS
    環境構築・設定管理テンプレート（インストール、レジストリ、IIS 設定）PS 5.1 対応版。

.DESCRIPTION
    以下の処理を含む環境構築スクリプトのテンプレートです:
      - 冪等性（繰り返し実行しても安全）を保った構成管理
      - Windows 機能の有効化
      - ソフトウェアのインストール（Winget / MSI）
      - レジストリ設定の適用
      - IIS サイト / アプリケーションプールの構成
      - 環境変数の設定
      - Hosts ファイルへのエントリ追加

    PS 7.x 版との主な差分:
      - #Requires -Version 5.1
      - ?? 演算子（Null 合体）→ if/else による代替
      - ログ書き込みを UTF-8 BOM なし（[System.IO.File]::AppendAllText）に変更

.PARAMETER EnvironmentName
    構築対象の環境名（dev / stg / prd）。

.PARAMETER ConfigFile
    環境設定 JSON ファイルのパス（省略時はスクリプトと同階層の config/{EnvironmentName}.json）。

.PARAMETER LogPath
    ログ出力先ディレクトリ。

.EXAMPLE
    .\Set-EnvironmentConfig.ps1 -EnvironmentName dev

.EXAMPLE
    .\Set-EnvironmentConfig.ps1 -EnvironmentName prd -ConfigFile 'C:\Config\prd-settings.json' -WhatIf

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
    [Parameter(Mandatory = $true, HelpMessage = '環境名（dev/stg/prd）')]
    [ValidateSet('dev', 'stg', 'prd')]
    [string]$EnvironmentName,

    [Parameter(Mandatory = $false)]
    [string]$ConfigFile = '',

    [Parameter(Mandatory = $false)]
    [string]$LogPath = 'C:\Logs\Setup'
)

$ErrorActionPreference = 'Stop'

#region 定数・設定 ---------------------------------------------------------------
Set-Variable -Name SCRIPT_VERSION -Value '1.0.0' -Option ReadOnly -Scope Script

$Script:ScriptName = [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.MyCommand.Name)
$Script:StartTime  = Get-Date
$Script:Utf8NoBom  = New-Object System.Text.UTF8Encoding $false

# 設定ファイルのデフォルトパスを解決
if ([string]::IsNullOrEmpty($ConfigFile)) {
    $ConfigFile = Join-Path $PSScriptRoot "config\$EnvironmentName.json"
}
#endregion -----------------------------------------------------------------------

#region ヘルパー関数 ---------------------------------------------------------------

function Initialize-Log {
    [CmdletBinding()]
    param()
    if (-not (Test-Path $LogPath)) { New-Item -Path $LogPath -ItemType Directory -Force | Out-Null }
    $Script:LogFilePath = Join-Path $LogPath "$($Script:ScriptName)_${EnvironmentName}_$(Get-Date -Format 'yyyyMMddHHmmss').log"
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
    [System.IO.File]::AppendAllText($Script:LogFilePath, "$logLine`r`n", $Script:Utf8NoBom)
}

function Get-Config {
    <#
    .SYNOPSIS 設定 JSON ファイルを読み込む。
    #>
    [CmdletBinding()]
    param()
    if (-not (Test-Path $ConfigFile)) {
        throw "設定ファイルが見つかりません: $ConfigFile"
    }
    $cfg = Get-Content -Path $ConfigFile -Encoding UTF8 | ConvertFrom-Json
    Write-Log -Level INFO -Message "設定ファイル読み込み: $ConfigFile"
    return $cfg
}

function Get-PropertyOrDefault {
    <#
    .SYNOPSIS オブジェクトのプロパティを返す。プロパティが null の場合はデフォルト値を返す。
    .NOTES   PS 7.x の ?? 演算子（Null 合体演算子）の代替。
    #>
    param(
        [object]$InputObject,
        [object]$Default
    )
    if ($null -ne $InputObject) { return $InputObject }
    return $Default
}

#endregion -----------------------------------------------------------------------

#region 環境構築処理関数 -----------------------------------------------------------

function Enable-WindowsFeatures {
    <#
    .SYNOPSIS 必要な Windows 機能を有効化する（冪等性あり）。
    .PARAMETER Features Windows 機能名の配列。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string[]]$Features
    )

    if ($Features.Count -eq 0) {
        Write-Log -Level INFO -Message 'Windows 機能: 設定なし（スキップ）'
        return
    }

    Write-Log -Level INFO -Message "Windows 機能 有効化: $($Features -join ', ')"

    foreach ($feature in $Features) {
        $current = Get-WindowsOptionalFeature -Online -FeatureName $feature -ErrorAction SilentlyContinue
        if ($null -eq $current) {
            Write-Log -Level WARN -Message "  機能が見つかりません（スキップ）: $feature"
            continue
        }
        if ($current.State -eq 'Enabled') {
            Write-Log -Level INFO -Message "  既に有効: $feature"
            continue
        }

        if ($PSCmdlet.ShouldProcess($feature, 'Windows 機能を有効化')) {
            Enable-WindowsOptionalFeature -Online -FeatureName $feature -All -NoRestart | Out-Null
            Write-Log -Level INFO -Message "  有効化完了: $feature"
        }
    }
}

function Install-RequiredSoftware {
    <#
    .SYNOPSIS ソフトウェアをインストールする（既にインストール済みの場合はスキップ）。
    .PARAMETER Packages パッケージ情報の配列（Name, WingetId, MsiPath, Args プロパティを持つオブジェクト）。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSObject[]]$Packages
    )

    if ($Packages.Count -eq 0) {
        Write-Log -Level INFO -Message 'ソフトウェアインストール: 設定なし（スキップ）'
        return
    }

    foreach ($pkg in $Packages) {
        Write-Log -Level INFO -Message "パッケージ確認: $($pkg.Name)"

        # インストール済み確認
        $installed = Get-Package -Name $pkg.Name -ErrorAction SilentlyContinue
        if ($installed) {
            Write-Log -Level INFO -Message "  既にインストール済み: $($pkg.Name) ($($installed.Version))"
            continue
        }

        if (-not [string]::IsNullOrEmpty($pkg.WingetId)) {
            # Winget でインストール
            if ($PSCmdlet.ShouldProcess($pkg.Name, 'Winget でインストール')) {
                Write-Log -Level INFO -Message "  Winget インストール: $($pkg.WingetId)"
                & winget install --id $pkg.WingetId --silent --accept-package-agreements --accept-source-agreements
                if ($LASTEXITCODE -ne 0) {
                    throw "Winget インストール失敗: $($pkg.Name) (終了コード: $LASTEXITCODE)"
                }
                Write-Log -Level INFO -Message "  インストール完了: $($pkg.Name)"
            }
        }
        elseif (-not [string]::IsNullOrEmpty($pkg.MsiPath)) {
            # MSI でインストール
            if (-not (Test-Path $pkg.MsiPath)) {
                throw "MSI ファイルが見つかりません: $($pkg.MsiPath)"
            }
            $msiArgs = if (-not [string]::IsNullOrEmpty($pkg.Args)) { $pkg.Args } else { '/quiet /norestart' }

            if ($PSCmdlet.ShouldProcess($pkg.Name, 'MSI でインストール')) {
                Write-Log -Level INFO -Message "  MSI インストール: $($pkg.MsiPath)"
                $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList "/i `"$($pkg.MsiPath)`" $msiArgs" -Wait -PassThru
                if ($proc.ExitCode -notin @(0, 3010)) {
                    throw "MSI インストール失敗: $($pkg.Name) (終了コード: $($proc.ExitCode))"
                }
                Write-Log -Level INFO -Message "  インストール完了: $($pkg.Name)"
            }
        }
        else {
            Write-Log -Level WARN -Message "  インストール方法が不明（スキップ）: $($pkg.Name)"
        }
    }
}

function Set-RegistrySettings {
    <#
    .SYNOPSIS レジストリ設定を適用する（冪等性あり）。
    .PARAMETER Settings レジストリ設定の配列（Path, Name, Value, Type プロパティを持つオブジェクト）。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSObject[]]$Settings
    )

    if ($Settings.Count -eq 0) {
        Write-Log -Level INFO -Message 'レジストリ設定: 設定なし（スキップ）'
        return
    }

    Write-Log -Level INFO -Message "レジストリ設定 適用 ($($Settings.Count) 件)"

    foreach ($setting in $Settings) {
        # キーが存在しない場合は作成
        if (-not (Test-Path $setting.Path)) {
            if ($PSCmdlet.ShouldProcess($setting.Path, 'レジストリキーを作成')) {
                New-Item -Path $setting.Path -Force | Out-Null
            }
        }

        $currentValue = Get-ItemProperty -Path $setting.Path -Name $setting.Name -ErrorAction SilentlyContinue
        if ($null -ne $currentValue -and $currentValue.($setting.Name) -eq $setting.Value) {
            Write-Log -Level DEBUG -Message "  変更不要: $($setting.Path)\$($setting.Name) = $($setting.Value)"
            continue
        }

        if ($PSCmdlet.ShouldProcess("$($setting.Path)\$($setting.Name)", "レジストリ値を設定 ($($setting.Value))")) {
            $type = if (-not [string]::IsNullOrEmpty($setting.Type)) { $setting.Type } else { 'String' }
            Set-ItemProperty -Path $setting.Path -Name $setting.Name -Value $setting.Value -Type $type
            Write-Log -Level INFO -Message "  設定: $($setting.Path)\$($setting.Name) = $($setting.Value) [$type]"
        }
    }
}

function Set-EnvironmentVariables {
    <#
    .SYNOPSIS 環境変数を設定する（マシンレベル）。
    .PARAMETER EnvVars 環境変数の配列（Name, Value プロパティを持つオブジェクト）。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSObject[]]$EnvVars
    )

    if ($EnvVars.Count -eq 0) {
        Write-Log -Level INFO -Message '環境変数: 設定なし（スキップ）'
        return
    }

    Write-Log -Level INFO -Message "環境変数 設定 ($($EnvVars.Count) 件)"

    foreach ($envVar in $EnvVars) {
        $currentValue = [System.Environment]::GetEnvironmentVariable($envVar.Name, 'Machine')
        if ($currentValue -eq $envVar.Value) {
            Write-Log -Level DEBUG -Message "  変更不要: $($envVar.Name)"
            continue
        }

        if ($PSCmdlet.ShouldProcess($envVar.Name, '環境変数を設定')) {
            [System.Environment]::SetEnvironmentVariable($envVar.Name, $envVar.Value, 'Machine')
            Write-Log -Level INFO -Message "  設定: $($envVar.Name) = $($envVar.Value)"
        }
    }
}

function Set-IisConfiguration {
    <#
    .SYNOPSIS IIS サイト・アプリケーションプールを構成する（冪等性あり）。
    .PARAMETER IisConfig IIS 設定オブジェクト（AppPools, Sites プロパティ）。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSObject]$IisConfig
    )

    if ($null -eq $IisConfig) {
        Write-Log -Level INFO -Message 'IIS 設定: 設定なし（スキップ）'
        return
    }

    Import-Module WebAdministration -ErrorAction Stop
    Write-Log -Level INFO -Message 'IIS 設定 開始'

    # アプリケーションプールの構成
    foreach ($pool in $IisConfig.AppPools) {
        $existing = Get-WebConfiguration -Filter "system.applicationHost/applicationPools/add[@name='$($pool.Name)']"
        if ($null -eq $existing) {
            if ($PSCmdlet.ShouldProcess($pool.Name, 'アプリプールを作成')) {
                New-WebAppPool -Name $pool.Name | Out-Null
                Write-Log -Level INFO -Message "  アプリプール作成: $($pool.Name)"
            }
        }
        else {
            Write-Log -Level DEBUG -Message "  アプリプール既存: $($pool.Name)"
        }

        # アプリプール設定（.NET CLR バージョン、マネージドパイプラインモード等）
        if ($PSCmdlet.ShouldProcess($pool.Name, 'アプリプール設定を適用')) {
            $poolPath = "IIS:\AppPools\$($pool.Name)"
            if (-not [string]::IsNullOrEmpty($pool.ManagedRuntimeVersion)) {
                Set-ItemProperty -Path $poolPath -Name managedRuntimeVersion -Value $pool.ManagedRuntimeVersion
            }
            if (-not [string]::IsNullOrEmpty($pool.ManagedPipelineMode)) {
                Set-ItemProperty -Path $poolPath -Name managedPipelineMode -Value $pool.ManagedPipelineMode
            }
        }
    }

    # Web サイトの構成
    foreach ($site in $IisConfig.Sites) {
        $existing = Get-Website -Name $site.Name -ErrorAction SilentlyContinue
        if ($null -eq $existing) {
            if ($PSCmdlet.ShouldProcess($site.Name, 'Web サイトを作成')) {
                New-Website `
                    -Name $site.Name `
                    -PhysicalPath $site.PhysicalPath `
                    -ApplicationPool $site.AppPool `
                    -Port $site.Port | Out-Null
                Write-Log -Level INFO -Message "  Web サイト作成: $($site.Name) (Port=$($site.Port))"
            }
        }
        else {
            Write-Log -Level DEBUG -Message "  Web サイト既存: $($site.Name)"
        }
    }

    Write-Log -Level INFO -Message 'IIS 設定 完了'
}

function Add-HostsEntries {
    <#
    .SYNOPSIS hosts ファイルにエントリを追加する（冪等性あり）。
    .PARAMETER HostsEntries エントリの配列（IpAddress, Hostname プロパティを持つオブジェクト）。
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [PSObject[]]$HostsEntries
    )

    if ($HostsEntries.Count -eq 0) {
        Write-Log -Level INFO -Message 'Hosts エントリ: 設定なし（スキップ）'
        return
    }

    $hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
    $content   = Get-Content -Path $hostsFile -Encoding UTF8

    foreach ($entry in $HostsEntries) {
        $newLine = "$($entry.IpAddress)`t$($entry.Hostname)"
        if ($content | Where-Object { $_ -match [regex]::Escape($entry.Hostname) }) {
            Write-Log -Level DEBUG -Message "  hosts 既存: $newLine"
            continue
        }

        if ($PSCmdlet.ShouldProcess($hostsFile, "hosts エントリを追加: $newLine")) {
            [System.IO.File]::AppendAllText($hostsFile, "`r`n$newLine", $Script:Utf8NoBom)
            Write-Log -Level INFO -Message "  hosts 追加: $newLine"
        }
    }
}

#endregion -----------------------------------------------------------------------

#region Main ---------------------------------------------------------------------

function Invoke-Main {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    Initialize-Log

    Write-Log -Level INFO -Message ('=' * 60)
    Write-Log -Level INFO -Message "環境構築開始: $($Script:ScriptName) v$SCRIPT_VERSION"
    Write-Log -Level INFO -Message "対象環境: $EnvironmentName"
    Write-Log -Level INFO -Message "設定ファイル: $ConfigFile"
    if ($WhatIfPreference) {
        Write-Log -Level WARN -Message '[WhatIf モード: 実際の変更は行いません]'
    }

    $exitCode = 0

    try {
        $config = Get-Config

        # PS 5.1 では ?? 演算子が使えないため Get-PropertyOrDefault で代替
        $windowsFeatures = Get-PropertyOrDefault $config.windowsFeatures    @()
        $packages        = Get-PropertyOrDefault $config.packages            @()
        $registrySettings = Get-PropertyOrDefault $config.registrySettings  @()
        $environmentVars = Get-PropertyOrDefault $config.environmentVariables @()
        $iisConfig       = Get-PropertyOrDefault $config.iis                $null
        $hostsEntries    = Get-PropertyOrDefault $config.hostsEntries        @()

        # 1. Windows 機能の有効化
        Enable-WindowsFeatures -Features $windowsFeatures

        # 2. ソフトウェアインストール
        Install-RequiredSoftware -Packages $packages

        # 3. レジストリ設定
        Set-RegistrySettings -Settings $registrySettings

        # 4. 環境変数設定
        Set-EnvironmentVariables -EnvVars $environmentVars

        # 5. IIS 設定
        Set-IisConfiguration -IisConfig $iisConfig

        # 6. Hosts エントリ追加
        Add-HostsEntries -HostsEntries $hostsEntries

        Write-Log -Level INFO -Message '環境構築正常完了'
    }
    catch {
        Write-Log -Level ERROR -Message "環境構築失敗: $($_.Exception.Message)"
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
