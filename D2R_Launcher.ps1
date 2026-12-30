# ==========================================
# D2R 多開啟動器
# 版本: b2.0.0
# 更新日期: 2026-12-29
# ==========================================

# 檢查啟動參數（必須在第一行）
param(
    [switch]$Debug,  # 使用 -debug 參數啟動可顯示除錯資訊
    [switch]$AlreadyElevated  # 內部參數：標記已經過提權，避免無限循環
)

# 版本資訊
$script:Version = "b2.0.0"

# 設定全域除錯模式
$script:DebugMode = $Debug

# 設定錯誤處理 - 發生錯誤時不要立即終止
$ErrorActionPreference = "Continue"

# 捕獲未處理的錯誤
trap {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Red
    Write-Host "  發生嚴重錯誤！" -ForegroundColor Red
    Write-Host "========================================" -ForegroundColor Red
    Write-Host "錯誤訊息: $_" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "可能的原因:" -ForegroundColor Cyan
    Write-Host "  1. PowerShell 執行策略限制" -ForegroundColor White
    Write-Host "  2. 檔案權限問題" -ForegroundColor White
    Write-Host "  3. 設定檔格式錯誤" -ForegroundColor White
    Write-Host ""
    Write-Host "建議: 請使用 D2R_Launcher_Debug.bat 來啟動除錯模式" -ForegroundColor Green
    Write-Host ""
    Read-Host "按 Enter 鍵退出"
    exit 1
}

# 設定控制台編碼為 UTF-8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

# ==========================================
# 自動提權檢查
# ==========================================
# 修正: 強制使用 Start-Process -Verb RunAs 重新啟動，確保獲得完整管理員權限
# 原因: 即使「右鍵以管理員身分執行」，也可能只有 Filtered Admin Token，無法關閉 handle
# 解決方案: 所有執行都必須通過 Start-Process -Verb RunAs 提權，才能獲得 Full Admin Token
$CurrentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$Principal = New-Object Security.Principal.WindowsPrincipal($CurrentIdentity)
$IsAdmin = $Principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# 如果沒有 -AlreadyElevated 參數，就強制重新提權（即使已經是管理員）
if (-not $AlreadyElevated) {
    if ($IsAdmin) {
        Write-Host "檢測到已有管理員權限，但需要重新提權以獲得完整權限..." -ForegroundColor Yellow
    } else {
        Write-Host "檢測到需要管理員權限，正在重新啟動..." -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "即將彈出 UAC 權限提示，請點擊「是」以繼續" -ForegroundColor Cyan
    Write-Host ""

    # 重新以管理員身分啟動，保留 debug 參數
    $ScriptPath = $MyInvocation.MyCommand.Path
    $Arguments = "-ExecutionPolicy Bypass -File `"$ScriptPath`" -AlreadyElevated"
    if ($Debug) {
        $Arguments += " -Debug"
    }

    try {
        $Process = Start-Process powershell.exe -Verb RunAs -ArgumentList $Arguments -PassThru -ErrorAction Stop
        # 成功啟動，退出當前進程 (退出代碼 0 = 成功)
        exit 0
    }
    catch {
        Write-Host ""
        Write-Host "========================================" -ForegroundColor Red
        Write-Host "  提權失敗！" -ForegroundColor Red
        Write-Host "========================================" -ForegroundColor Red
        Write-Host ""
        Write-Host "可能的原因:" -ForegroundColor Yellow
        Write-Host "  1. 您點擊了「否」拒絕提權" -ForegroundColor White
        Write-Host "  2. 當前用戶不是管理員群組成員" -ForegroundColor White
        Write-Host "  3. UAC 被系統政策鎖定" -ForegroundColor White
        Write-Host ""
        Write-Host "本程式需要管理員權限來:" -ForegroundColor Cyan
        Write-Host "  - 使用 handle64.exe 查看其他進程的 handles" -ForegroundColor White
        Write-Host "  - 關閉 D2R 的多開檢查機制" -ForegroundColor White
        Write-Host ""
        Write-Host "請聯繫系統管理員或使用管理員帳戶執行此程式" -ForegroundColor Yellow
        Write-Host ""
        Read-Host "按 Enter 鍵退出"
        exit 1
    }
}

Write-Host "✓ 已確認管理員權限" -ForegroundColor Green
if ($script:DebugMode) {
    Write-Host "✓ 除錯模式已啟用" -ForegroundColor Magenta
}

# ==========================================
# 讀取設定檔
# ==========================================
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $ScriptDir "config.ini"

# 載入功能模組
foreach ($Module in "Setup", "Secrets", "Token", "Settings", "Report") {
    $ModulePath = Join-Path $ScriptDir "lib\$Module.ps1"
    if (-not (Test-Path -LiteralPath $ModulePath)) {
        Write-Host "錯誤: 找不到 lib\$Module.ps1，請重新下載並解壓縮完整的檔案" -ForegroundColor Red
        Write-Host "      如果是剛剛消失的，請查看防毒軟體的紀錄" -ForegroundColor Red
        Write-Host ""
        Read-Host "按 Enter 鍵退出"
        exit 1
    }
    . $ModulePath
}

# 去除行尾註解（空白後的 #）
function Remove-InlineComment {
    param([string]$Key, [string]$Value)

    # 密碼可能含有 #，一律保留原樣
    if ($Key -match 'Password$') {
        return $Value
    }

    # 名稱與路徑可能含有 #（例如「大號 #1」），# 後面也要有空白才視為註解
    if ($Key -match '(DisplayName|Path)$') {
        return ($Value -replace '(^|\s+)#(\s.*)?$', '')
    }

    return ($Value -replace '(^|\s+)#.*$', '')
}

# 讀取 INI 檔案的函數
function Read-IniFile {
    param([string]$FilePath)

    $Ini = @{}
    $CurrentSection = ""
    $LineNumber = 0
    $script:ConfigLines = @{}  # "區段|鍵" → 行號，供設定檢查指出位置

    Get-Content $FilePath -Encoding UTF8 | ForEach-Object {
        $LineNumber++
        $Line = $_.Trim()

        # 忽略註解和空行
        if ($Line -match '^\s*#' -or $Line -match '^\s*$') {
            return
        }

        # 解析區段 [Section]
        if ($Line -match '^\[([^\]]+)\]\s*(#.*)?$') {
            $CurrentSection = $Matches[1]
            $Ini[$CurrentSection] = @{}
            return
        }

        # 解析鍵值對 Key=Value
        if ($Line -match '^(.+?)\s*=\s*(.*)$') {
            $Key = $Matches[1].Trim()
            $Value = Remove-InlineComment -Key $Key -Value $Matches[2].Trim()

            if ($CurrentSection) {
                $Ini[$CurrentSection][$Key] = $Value
                $script:ConfigLines["$CurrentSection|$Key"] = $LineNumber
            }
        }
    }

    return $Ini
}

if (-not (Test-Path $ConfigPath)) {
    Write-Host "找不到設定檔 config.ini" -ForegroundColor Yellow

    # 常見情況：忘記改名，或 Windows 隱藏副檔名導致實際檔名多了 .txt
    foreach ($WrongName in @("config.ini.txt", "config.ini.sample.txt")) {
        if (Test-Path -LiteralPath (Join-Path $ScriptDir $WrongName)) {
            Write-Host ""
            Write-Host "找到 $WrongName，請把它改名為 config.ini" -ForegroundColor Yellow
            Write-Host "（請先在檔案總管開啟「檢視 → 副檔名」，才看得到完整檔名）" -ForegroundColor Yellow
            Write-Host ""
            Read-Host "按 Enter 鍵退出"
            exit 1
        }
    }
    $Ready = Start-SetupWizard $ConfigPath
    if (-not $Ready) {
        Write-Host ""
        Read-Host "按 Enter 鍵退出"
        exit 1
    }
}

Write-Host "✓ 正在讀取設定檔..." -ForegroundColor Green
$Config = Read-IniFile -FilePath $ConfigPath

# 將明文密碼加密保存（可用 ProtectPasswords=false 停用）
if ("$($Config["General"]["ProtectPasswords"])" -notmatch '^(false|0|no|off)$') {
    Protect-ConfigSecrets -Config $Config -Path $ConfigPath
}

# ==========================================
# 載入路徑設定
# ==========================================
$HandleExePath = $Config["Paths"]["HandleExePath"]
$TempFilePath = $Config["Paths"]["TempFilePath"]

# 驗證必要的路徑設定
if ([string]::IsNullOrWhiteSpace($HandleExePath)) {
    Write-Host "錯誤: config.ini 中未設定 HandleExePath" -ForegroundColor Red
    Write-Host ""
    Read-Host "按 Enter 鍵退出"
    exit 1
}

# 去除路徑前後的空白和引號
$HandleExePath = $HandleExePath.Trim().Trim('"').Trim("'")
$TempFilePath = if ($TempFilePath) { $TempFilePath.Trim().Trim('"').Trim("'") } else { "Handle\handles_temp.txt" }

# 處理相對路徑
if (-not [System.IO.Path]::IsPathRooted($HandleExePath)) {
    $HandleExePath = Join-Path $ScriptDir $HandleExePath
}
if (-not [System.IO.Path]::IsPathRooted($TempFilePath)) {
    $TempFilePath = Join-Path $ScriptDir $TempFilePath
}

# 確保 TempFilePath 的目錄存在
$TempFileDir = Split-Path -Parent $TempFilePath
if ($TempFileDir -and -not (Test-Path $TempFileDir)) {
    New-Item -ItemType Directory -Path $TempFileDir -Force | Out-Null
}

# 日誌路徑
$LogDir = Join-Path $ScriptDir "logs"

# ==========================================
# 載入一般設定
# ==========================================
$DefaultServer = $Config["General"]["DefaultServer"]
$DefaultLaunchArgs = $Config["General"]["DefaultLaunchArgs"]
$WindowInitDelay = $Config["General"]["WindowInitDelay"]
$DefaultD2RGamePath = $Config["General"]["DefaultD2RGamePath"]

# 向後相容：如果 General.DefaultD2RGamePath 沒設定，使用 Paths.D2RGamePath
if ([string]::IsNullOrWhiteSpace($DefaultD2RGamePath)) {
    $DefaultD2RGamePath = $Config["Paths"]["D2RGamePath"]
}

# 驗證 D2RGamePath 是否設定
if ([string]::IsNullOrWhiteSpace($DefaultD2RGamePath)) {
    Write-Host "錯誤: config.ini 中未設定 D2RGamePath" -ForegroundColor Red
    Write-Host "      請在 [General] 區塊設定 DefaultD2RGamePath" -ForegroundColor Red
    Write-Host "      或在 [Paths] 區塊設定 D2RGamePath (向後相容)" -ForegroundColor Red
    Write-Host ""
    Read-Host "按 Enter 鍵退出"
    exit 1
}

# 去除路徑前後的空白和引號
$DefaultD2RGamePath = $DefaultD2RGamePath.Trim().Trim('"').Trim("'")

# 設定預設值
if ([string]::IsNullOrWhiteSpace($WindowInitDelay) -or -not ($WindowInitDelay -match '^\d+$')) {
    $WindowInitDelay = 3  # 預設 3 秒
} else {
    $WindowInitDelay = [int]$WindowInitDelay
}

# 讀取選單返回倒數時間（向後相容：找不到則預設 5 秒）
$MenuReturnDelay = $Config["General"]["MenuReturnDelay"]
if ([string]::IsNullOrWhiteSpace($MenuReturnDelay) -or -not ($MenuReturnDelay -match '^\d+$')) {
    $MenuReturnDelay = 5  # 預設 5 秒
} else {
    $MenuReturnDelay = [int]$MenuReturnDelay
}

# 全部啟動後是否自動關閉最後一個 handle（向後相容：找不到則預設開啟）
$CloseHandleAfterLaunch = "$($Config["General"]["CloseHandleAfterLaunch"])".Trim() -notmatch '^(false|0|no|off)$'

# 讀取日誌保留天數（向後相容：找不到則預設 30 天）
$LogRetentionDays = $Config["General"]["LogRetentionDays"]
if ([string]::IsNullOrWhiteSpace($LogRetentionDays) -or -not ($LogRetentionDays -match '^\d+$')) {
    $LogRetentionDays = 30  # 預設 30 天
} else {
    $LogRetentionDays = [int]$LogRetentionDays
}

# ==========================================
# 載入帳號設定
# ==========================================
$Accounts = @()
$AccountSections = $Config.Keys | Where-Object { $_ -match '^Account\d+$' } | Sort-Object {
    # 數字排序：Account1, Account2, ..., Account10
    [int]($_ -replace 'Account', '')
}

$LoadErrors = @()
$InvalidAccounts = @()  # 記錄無效帳號的索引

foreach ($Section in $AccountSections) {
    $Username = $Config[$Section]["Username"]
    $Password = $Config[$Section]["Password"]
    $DisplayName = $Config[$Section]["DisplayName"]
    $Server = $Config[$Section]["Server"]
    $LaunchArgs = $Config[$Section]["LaunchArgs"]
    $D2RGamePath = $Config[$Section]["D2RGamePath"]
    $WindowsUser = $Config[$Section]["WindowsUser"]
    $WindowsPassword = $Config[$Section]["WindowsPassword"]
    $SettingsProfile = "$($Config[$Section]["SettingsProfile"])".Trim()
    $LoginMethod = "$($Config[$Section]["LoginMethod"])".Trim()
    if (-not $LoginMethod) { $LoginMethod = "$($Config["General"]["DefaultLoginMethod"])".Trim() }
    $LoginMethod = if ($LoginMethod -eq "Token") { "Token" } else { "Password" }   # 填錯時由設定檢查提醒

    # 設定檔沒有明文密碼時，使用加密保存的密碼
    if ([string]::IsNullOrWhiteSpace($Password) -and $Username) { $Password = Get-Secret "password" $Username }
    if ([string]::IsNullOrWhiteSpace($WindowsPassword) -and $WindowsUser) { $WindowsPassword = Get-Secret "windows" $WindowsUser }

    # 驗證必要欄位：Username, Password (Server 改為選填)
    $MissingFields = @()
    if ([string]::IsNullOrWhiteSpace($Username)) { $MissingFields += "Username" }
    # 沒有密碼仍然載入，才能在選單重新輸入（例如換過電腦，保存的密碼無法解密）

    if ($MissingFields.Count -gt 0) {
        $ErrorMsg = "[$Section] 缺少必要欄位: $($MissingFields -join ', ')"
        $LoadErrors += $ErrorMsg

        # 記錄無效帳號的編號（用於選單顯示）
        $AccountNumber = [int]($Section -replace 'Account', '')
        $InvalidAccounts += $AccountNumber

        Write-Host "  ⚠ $ErrorMsg" -ForegroundColor Yellow
        continue
    }

    # DisplayName 留空則使用 Username
    if ([string]::IsNullOrWhiteSpace($DisplayName)) {
        $DisplayName = $Username
    }

    # Server 留空則使用 DefaultServer
    if ([string]::IsNullOrWhiteSpace($Server)) {
        $Server = $DefaultServer
    }

    # LaunchArgs 留空則使用 DefaultLaunchArgs
    if ([string]::IsNullOrWhiteSpace($LaunchArgs)) {
        $LaunchArgs = $DefaultLaunchArgs
    }

    # D2RGamePath 留空則使用 DefaultD2RGamePath
    if ([string]::IsNullOrWhiteSpace($D2RGamePath)) {
        $D2RGamePath = $DefaultD2RGamePath
    } else {
        # 去除路徑前後的空白和引號
        $D2RGamePath = $D2RGamePath.Trim().Trim('"').Trim("'")
    }

    # 建立帳號物件
    $Account = @{
        Section = $Section
        Username = $Username.Trim()
        Password = "$Password".Trim()
        DisplayName = $DisplayName.Trim()
        Server = if ($Server) { $Server.Trim() } else { "" }
        LaunchArgs = if ($LaunchArgs) { $LaunchArgs.Trim() } else { "" }
        D2RGamePath = $D2RGamePath
        WindowsUser = if ($WindowsUser) { $WindowsUser.Trim() } else { "" }
        WindowsPassword = if ($WindowsPassword) { $WindowsPassword.Trim() } else { "" }
        LoginMethod = $LoginMethod
        SettingsProfile = $SettingsProfile
        IsValid = $true
    }
    $Accounts += $Account
}

# 有任何帳號指定畫質檔時，才會替換遊戲設定
$script:UseProfiles = @($Accounts | Where-Object { $_.SettingsProfile }).Count -gt 0

# 將無效帳號資訊存為全域變數供選單使用
$script:InvalidAccounts = $InvalidAccounts

# ==========================================
# 載入群組設定
# ==========================================
$Groups = @()
$GroupSections = $Config.Keys | Where-Object { $_ -match '^Group\d+$' } | Sort-Object {
    # 數字排序：Group1, Group2, ..., Group10
    [int]($_ -replace 'Group', '')
}

foreach ($Section in $GroupSections) {
    $GroupDisplayName = $Config[$Section]["DisplayName"]
    $GroupAccounts = $Config[$Section]["Accounts"]

    # 跳過沒有設定的群組
    if ([string]::IsNullOrWhiteSpace($GroupDisplayName) -or [string]::IsNullOrWhiteSpace($GroupAccounts)) {
        continue
    }

    # 解析帳號編號列表 (例如: "1,3,5" -> [1, 3, 5])
    $AccountIndices = @()
    $GroupAccounts.Split(',') | ForEach-Object {
        $Num = $_.Trim()
        if ($Num -match '^\d+$') {
            $Index = [int]$Num
            # 驗證帳號編號是否存在
            if ($Index -ge 1 -and $Index -le $Accounts.Count) {
                $AccountIndices += $Index
            }
        }
    }

    # 如果群組沒有有效帳號,跳過
    if ($AccountIndices.Count -eq 0) {
        continue
    }

    # 建立群組物件
    $Group = @{
        DisplayName = $GroupDisplayName.Trim()
        AccountIndices = $AccountIndices
    }
    $Groups += $Group
}

# 顯示載入結果
if ($Accounts.Count -eq 0) {
    Write-Host ""
    Write-Host "錯誤: 未載入任何有效帳號！" -ForegroundColor Red
    if ($LoadErrors.Count -gt 0) {
        Write-Host "發現以下問題:" -ForegroundColor Red
        $LoadErrors | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    }
    Write-Host ""
    Write-Host "請檢查 config.ini 中的帳號設定" -ForegroundColor Yellow
    Write-Host ""
    Read-Host "按 Enter 鍵退出"
    exit 1
} else {
    Write-Host "✓ 成功載入 $($Accounts.Count) 個帳號" -ForegroundColor Green
    if ($LoadErrors.Count -gt 0) {
        Write-Host "  (有 $($LoadErrors.Count) 個帳號因設定不完整而被跳過)" -ForegroundColor Yellow
    }
    if ($Groups.Count -gt 0) {
        Write-Host "✓ 成功載入 $($Groups.Count) 個群組" -ForegroundColor Green
    }
}

# ==========================================
# 伺服器地址對應表
# ==========================================
$ServerAddresses = @{
    "us" = "us.actual.battle.net"
    "eu" = "eu.actual.battle.net"
    "kr" = "kr.actual.battle.net"
}

# ==========================================
# 函數: 檢查設定內容，回傳問題清單（不包含帳號密碼內容）
# ==========================================
function Test-IsSampleAccount {
    param([string]$Username)
    return ($Username -match '@example\.com$')
}

# 檢查 -mod 指定的 MOD 是否存在，沒有問題時不回傳內容
# 正確結構: <遊戲資料夾>\mods\<名稱>\<名稱>.mpq（.mpq 可能是檔案或資料夾）
function Get-ModProblem {
    param([string]$LaunchArgs, [string]$D2RGamePath)

    if ($LaunchArgs -notmatch '(?:^|\s)-mod(?=\s|$)(?:\s+(?:"(?<Quoted>[^"]*)"|(?<Plain>[^\s"]+)))?(?<Rest>.*)$') {
        return
    }
    $IsQuoted = $Matches.ContainsKey('Quoted')
    $ModName = if ($IsQuoted) { $Matches['Quoted'].Trim() } else { $Matches['Plain'] }
    $Rest = $Matches['Rest']

    if ([string]::IsNullOrWhiteSpace($ModName) -or (-not $IsQuoted -and $ModName.StartsWith('-'))) {
        return "-mod 後面沒有填 MOD 名稱"
    }
    if ($ModName -match '[\\/:*?<>|]') {
        return "-mod 只能填 mods 底下的資料夾名稱，不能填路徑，目前是「$ModName」"
    }

    $ModsDir = Join-Path (Split-Path -Parent $D2RGamePath) "mods"
    $TestMod = {
        param([string]$Name)
        Test-Path -LiteralPath "$ModsDir\$Name\$Name.mpq"
    }
    if (& $TestMod $ModName) {
        return
    }

    # 名稱含空格卻沒加引號：把後面的字逐一接回去，看是否有符合的 MOD
    if (-not $IsQuoted) {
        $Candidate = $ModName
        foreach ($Word in ($Rest -split '\s+' | Where-Object { $_ })) {
            if ($Word -match '^-|[\\/:*?"<>|]') { break }
            $Candidate += " $Word"
            if (& $TestMod $Candidate) {
                return "MOD 名稱含空格，要加上引號: -mod `"$Candidate`""
            }
        }
    }

    if (Test-Path -LiteralPath "$ModsDir\$ModName\$ModName\$ModName.mpq") {
        return "MOD「$ModName」多包了一層資料夾，請把 $ModsDir\$ModName\$ModName 裡的所有內容，移到 $ModsDir\$ModName"
    }
    if (Test-Path -LiteralPath "$ModsDir\$ModName" -PathType Container) {
        return "MOD「$ModName」的資料夾裡找不到 $ModName.mpq，請確認 MOD 是否完整，且資料夾名稱沒有改過"
    }

    $Available = @(Get-ChildItem -LiteralPath $ModsDir -Directory -ErrorAction SilentlyContinue |
        Where-Object { & $TestMod $_.Name } | ForEach-Object { $_.Name })
    $Hint = if ($Available.Count -gt 0) { "可用的 MOD: $($Available -join '、')" } else { "這個資料夾裡沒有可用的 MOD；不使用 MOD 時，請刪除 -mod 和名稱" }
    return "在 $ModsDir 找不到 MOD「$ModName」，$Hint"
}

function Get-ConfigProblems {
    $Problems = @()

    foreach ($Account in $Accounts) {
        $Section = $Account.Section

        # 找出設定值實際所在的行（帳號未設定時，來自預設值）
        $FindLine = {
            param([string[]]$Candidates)
            foreach ($Candidate in $Candidates) {
                $CandidateSection, $CandidateKey = $Candidate.Split('|')
                if ($script:ConfigLines.ContainsKey($Candidate) -and
                    -not [string]::IsNullOrWhiteSpace($Config[$CandidateSection][$CandidateKey])) {
                    return "第 $($script:ConfigLines[$Candidate]) 行 [$CandidateSection] $CandidateKey"
                }
            }
        }

        if (Test-IsSampleAccount $Account.Username) {
            $Where = & $FindLine @("$Section|Username")
            $Problems += "${Where}: 仍是範例帳號，請改成自己的帳號，或刪除整個 [$Section] 區塊"
        }

        foreach ($Key in @("Password", "WindowsPassword")) {
            if ("$($Config[$Section][$Key])" -match '\s#') {
                $Where = & $FindLine @("$Section|$Key")
                $Problems += "${Where}: 含有「空白 + #」，會整段當成密碼；如果是註解，請移到獨立一行；如果真的是密碼，請在選單按 [N] 輸入"
            }
        }

        $Method = "$($Config[$Section]["LoginMethod"])$(if (-not $Config[$Section]["LoginMethod"]) { $Config["General"]["DefaultLoginMethod"] })".Trim()
        if ($Method -and $Method -notin "Password", "Token") {
            $Where = & $FindLine @("$Section|LoginMethod", "General|DefaultLoginMethod")
            $Problems += "${Where}: 「$Method」無效，只能填 Password 或 Token"
        }
        if ($Account.LoginMethod -eq "Token") {
            $TokenAge = Get-SecretAge "token" $Account.Username
            if ($null -eq $TokenAge) {
                $Problems += "[$Section] 設定用 Token 登入，但還沒有 Token，請在選單按 [T] 取得"
            } elseif ($TokenAge -ge $script:TokenWarnDays) {
                $Problems += "[$Section] 的 Token 已經 $TokenAge 天沒更新，登入失敗時請在選單按 [T] 更新"
            }
        }
        if ($Account.LoginMethod -ne "Token" -and -not $Account.Password) {
            $Problems += "[$Section] 沒有密碼，請在選單按 [N] 輸入，或改用 Token 登入"
        }
        if ($Account.SettingsProfile -and -not (Test-ProfileName $Account.SettingsProfile)) {
            $Where = & $FindLine @("$Section|SettingsProfile")
            $Problems += "${Where}: 畫質檔名稱不能包含 \ / : * ? `" < > | [ ]，也不能以 _ 或 . 開頭"
        }
        if ($Account.WindowsUser -and -not $Account.WindowsPassword) {
            $Where = & $FindLine @("$Section|WindowsUser")
            $Problems += "${Where}: 沒有這個 Windows 用戶的密碼，會改用目前的用戶啟動"
        }

        if ($Account.Server -and -not $ServerAddresses.ContainsKey($Account.Server.ToLower())) {
            $Where = & $FindLine @("$Section|Server", "General|DefaultServer")
            $Problems += "${Where}: 伺服器「$($Account.Server)」無效，只能填 us、eu 或 kr"
        }

        $Where = & $FindLine @("$Section|D2RGamePath", "General|DefaultD2RGamePath", "Paths|D2RGamePath")
        if (-not (Test-Path -LiteralPath $Account.D2RGamePath -PathType Leaf)) {
            $Problems += "${Where}: 找不到檔案「$($Account.D2RGamePath)」，請填 D2R.exe 的完整路徑"
        } elseif ((Split-Path -Leaf $Account.D2RGamePath) -ne "D2R.exe") {
            $Problems += "${Where}: 應指向 D2R.exe，目前是「$(Split-Path -Leaf $Account.D2RGamePath)」"
        } else {
            $ModProblem = Get-ModProblem -LaunchArgs $Account.LaunchArgs -D2RGamePath $Account.D2RGamePath
            if ($ModProblem) {
                $Where = & $FindLine @("$Section|LaunchArgs", "General|DefaultLaunchArgs")
                $Problems += "${Where}: $ModProblem"
            }
        }
    }

    # 多個帳號共用同一個預設值時，只提示一次
    return @($Problems | Select-Object -Unique)
}

# ==========================================
# 函數: 將單一參數加上引號（含空格或引號時才處理）
# ==========================================
function ConvertTo-QuotedArgument {
    param([string]$Value)

    if ($Value -and $Value -notmatch '[\s"]') {
        return $Value
    }

    # 依 Windows 命令列規則：引號前與結尾的反斜線要加倍
    $Escaped = $Value -replace '(\\*)"', '$1$1\"'
    $Escaped = $Escaped -replace '(\\+)$', '$1$1'
    return '"' + $Escaped + '"'
}

# ==========================================
# Windows API 定義 - 用於修改視窗標題
# ==========================================
Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public class WindowAPI {
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern bool SetWindowText(IntPtr hWnd, string lpString);

    [DllImport("user32.dll")]
    public static extern IntPtr GetWindowThreadProcessId(IntPtr hWnd, out int lpdwProcessId);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    public static extern int GetWindowTextLength(IntPtr hWnd);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
}
"@

# ==========================================
# Windows API 定義 - handle64.exe 關不掉時的備援
# ==========================================
Add-Type @"
using System;
using System.Runtime.InteropServices;

public static class HandleAPI {
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int processId);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DuplicateHandle(IntPtr sourceProcess, IntPtr sourceHandle, IntPtr targetProcess, out IntPtr targetHandle, uint access, bool inherit, uint options);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();

    [DllImport("ntdll.dll")]
    static extern int NtQueryObject(IntPtr handle, int infoClass, IntPtr buffer, int length, out int returnLength);

    const uint PROCESS_DUP_HANDLE = 0x40;
    const uint DUPLICATE_CLOSE_SOURCE = 1;
    const uint DUPLICATE_SAME_ACCESS = 2;

    // 最近一次失敗的 Windows 錯誤碼
    public static int LastError = 0;

    // 名稱與類型資訊的開頭都是 UNICODE_STRING
    static string QueryString(IntPtr handle, int infoClass) {
        IntPtr buffer = Marshal.AllocHGlobal(4096);
        try {
            int needed;
            if (NtQueryObject(handle, infoClass, buffer, 4096, out needed) != 0) return "";
            int bytes = (ushort)Marshal.ReadInt16(buffer);
            IntPtr text = Marshal.ReadIntPtr(buffer, IntPtr.Size);
            return (bytes == 0 || text == IntPtr.Zero) ? "" : Marshal.PtrToStringUni(text, bytes / 2);
        } finally {
            Marshal.FreeHGlobal(buffer);
        }
    }

    // 1 = 仍然存在, 0 = 已不存在（或編號已換成別的物件）, -1 = 無法檢查
    public static int Check(int processId, long handleValue, string expectedName) {
        LastError = 0;
        IntPtr process = OpenProcess(PROCESS_DUP_HANDLE, false, processId);
        if (process == IntPtr.Zero) {
            LastError = Marshal.GetLastWin32Error();
            return LastError == 87 ? 0 : -1;    // 87 = 進程已結束
        }
        try {
            IntPtr copy;
            if (!DuplicateHandle(process, new IntPtr(handleValue), GetCurrentProcess(), out copy, 0, false, DUPLICATE_SAME_ACCESS)) {
                LastError = Marshal.GetLastWin32Error();
                return LastError == 6 ? 0 : -1; // 6 = handle 無效
            }
            try {
                // 先確認類型，因為查詢某些類型（例如管道）的名稱可能會卡住
                if (QueryString(copy, 2) != "Event") return 0;
                return QueryString(copy, 1).Contains(expectedName) ? 1 : 0;
            } finally {
                CloseHandle(copy);
            }
        } finally {
            CloseHandle(process);
        }
    }

    // 關閉其他進程的 handle；只關閉名稱相符的，回傳是否真的關掉
    public static bool Close(int processId, long handleValue, string expectedName) {
        int state = Check(processId, handleValue, expectedName);
        if (state != 1) return state == 0;

        IntPtr process = OpenProcess(PROCESS_DUP_HANDLE, false, processId);
        if (process == IntPtr.Zero) {
            LastError = Marshal.GetLastWin32Error();
            return false;
        }
        try {
            IntPtr copy;
            if (DuplicateHandle(process, new IntPtr(handleValue), GetCurrentProcess(), out copy, 0, false, DUPLICATE_CLOSE_SOURCE | DUPLICATE_SAME_ACCESS)) {
                CloseHandle(copy);
            } else {
                LastError = Marshal.GetLastWin32Error();
                return false;
            }
        } finally {
            CloseHandle(process);
        }
        return Check(processId, handleValue, expectedName) == 0;
    }
}
"@

# 以不同 Windows 用戶啟動的遊戲，需要除錯權限才能存取（系統管理員預設擁有，但未啟用）
try { [System.Diagnostics.Process]::EnterDebugMode() } catch { }

# ==========================================
# 函數: 取得所有 D2R 視窗的 Handle (返回 Handle 陣列)
# ==========================================
function Get-D2RWindowHandles {
    # 定義為 script 作用域變數，讓 callback 可以存取
    $script:Handles = New-Object System.Collections.ArrayList

    $Callback = {
        param([IntPtr]$hWnd, [IntPtr]$lParam)

        $IsVisible = [WindowAPI]::IsWindowVisible($hWnd)

        if ($IsVisible) {
            $Length = [WindowAPI]::GetWindowTextLength($hWnd)
            if ($Length -gt 0) {
                $StringBuilder = New-Object System.Text.StringBuilder($Length + 1)
                [WindowAPI]::GetWindowText($hWnd, $StringBuilder, $StringBuilder.Capacity) | Out-Null
                $Title = $StringBuilder.ToString()

                # 檢查是否為 D2R 視窗（包含原始標題和已設定的自訂標題）
                if ($Title -match "Diablo.*Resurrected" -or $Title -eq "Diablo II: Resurrected" -or $Title -match "^D2R:") {
                    [void]$script:Handles.Add($hWnd)
                }
            }
        }
        return $true
    }

    $CallbackDelegate = [WindowAPI+EnumWindowsProc]$Callback
    [WindowAPI]::EnumWindows($CallbackDelegate, [IntPtr]::Zero) | Out-Null

    # 使用逗號強制返回陣列，避免 PowerShell 自動解包單一元素
    return ,$script:Handles
}

# ==========================================
# 函數: 找出新視窗並設定標題
# ==========================================
function Set-NewD2RWindowTitle {
    param(
        [System.Collections.ArrayList]$OldHandles,
        [string]$NewTitle,
        [int]$MaxRetries = 10,
        [int]$RetryDelaySeconds = 1
    )

    Write-Host "  [偵測] 開始尋找新的 D2R 視窗..." -ForegroundColor Gray
    Write-Host "  [偵測] 啟動前已有 $($OldHandles.Count) 個 D2R 視窗" -ForegroundColor Gray

    for ($retry = 1; $retry -le $MaxRetries; $retry++) {
        try {
            # 取得當前所有 D2R 視窗
            $CurrentHandles = Get-D2RWindowHandles

            Write-Host "  [偵測] 第 $retry 次檢查，目前有 $($CurrentHandles.Count) 個 D2R 視窗" -ForegroundColor Gray

            # 找出新視窗（不在舊清單中且存在的 Handle）
            foreach ($Handle in $CurrentHandles) {
                if ($Handle -notin $OldHandles) {
                    # 取得視窗資訊
                    $ProcID = 0
                    [WindowAPI]::GetWindowThreadProcessId($Handle, [ref]$ProcID) | Out-Null

                    $Length = [WindowAPI]::GetWindowTextLength($Handle)
                    if ($Length -gt 0) {
                        $StringBuilder = New-Object System.Text.StringBuilder($Length + 1)
                        [WindowAPI]::GetWindowText($Handle, $StringBuilder, $StringBuilder.Capacity) | Out-Null
                        $OldTitle = $StringBuilder.ToString()
                    } else {
                        $OldTitle = "(無標題)"
                    }

                    Write-Host "  [偵測] 找到新視窗 - Handle: $Handle, PID: $ProcID, 原標題: '$OldTitle'" -ForegroundColor Gray

                    # 設定新標題
                    $Result = [WindowAPI]::SetWindowText($Handle, $NewTitle)
                    if ($Result) {
                        Write-Host "  [成功] 成功設定視窗標題為: '$NewTitle'" -ForegroundColor Gray
                        Write-Log "成功設定視窗標題: '$NewTitle' (Handle: $Handle, PID: $ProcID, 嘗試: $retry)" "SUCCESS"
                        return $true
                    } else {
                        Write-Host "  [警告] SetWindowText 失敗" -ForegroundColor Gray
                        Write-Log "SetWindowText 失敗 (Handle: $Handle)" "WARNING"
                    }
                }
            }

            if ($retry -lt $MaxRetries) {
                Write-Host "  [偵測] 第 $retry 次嘗試：尚未找到新視窗，等待 $RetryDelaySeconds 秒後重試..." -ForegroundColor Gray
                Start-Sleep -Seconds $RetryDelaySeconds
            }
        }
        catch {
            Write-Host "  [錯誤] 發生例外 (嘗試: $retry): $_" -ForegroundColor Gray
            Write-Log "設定視窗標題時發生例外 (嘗試: $retry): $_" "ERROR"
        }
    }

    Write-Log "設定視窗標題失敗：已達最大嘗試次數" "ERROR"
    return $false
}

# ==========================================
# 檢查必要檔案是否存在
# ==========================================
if (-not (Test-Path $HandleExePath)) {
    Write-Host "找不到 handle64.exe，多開需要這個微軟的免費工具" -ForegroundColor Yellow
    if ((Read-Host "要從微軟網站自動下載嗎？使用即表示同意 Sysinternals 授權條款 (Y/N)") -match '^[Yy]') {
        Install-HandleTool $HandleExePath | Out-Null
    }
}
if (-not (Test-Path $HandleExePath)) {
    Write-Host "錯誤: 找不到 handle64.exe，路徑: $HandleExePath" -ForegroundColor Red
    Write-Host ""
    Read-Host "按 Enter 鍵退出"
    exit 1
}

# 注意：D2RGamePath 檢查已移至啟動遊戲時個別驗證
# 因為每個帳號可能使用不同的遊戲路徑

# 建立日誌目錄
if (-not (Test-Path $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir | Out-Null
}

# ==========================================
# 清理過期日誌檔案
# ==========================================
if ($LogRetentionDays -gt 0) {
    try {
        $CutoffDate = (Get-Date).AddDays(-$LogRetentionDays)
        $OldLogs = Get-ChildItem -Path $LogDir -Filter "D2R_Launch_*.log" -ErrorAction SilentlyContinue | 
            Where-Object { $_.LastWriteTime -lt $CutoffDate }
        
        if ($OldLogs.Count -gt 0) {
            Write-Host "✓ 清理 $($OldLogs.Count) 個過期日誌檔案 (超過 $LogRetentionDays 天)" -ForegroundColor Gray
            $OldLogs | Remove-Item -Force -ErrorAction SilentlyContinue
        }
    }
    catch {
        # 忽略清理錯誤，不影響主程式
    }
}

# ==========================================
# 初始化 handle.exe (接受 EULA)
# ==========================================
Write-Host "✓ 正在初始化 handle.exe..." -ForegroundColor Green
try {
    # 使用超時機制避免卡住（預設 5 秒）
    $InitJob = Start-Job -ScriptBlock {
        param($exe)
        & $exe -accepteula 2>&1 | Out-Null
    } -ArgumentList $HandleExePath

    # 等待最多 5 秒，超時則終止
    $JobResult = Wait-Job -Job $InitJob -Timeout 5

    if ($null -eq $JobResult) {
        # 超時發生
        Stop-Job -Job $InitJob | Out-Null
        Remove-Job -Job $InitJob | Out-Null
        Write-Host "✓ handle.exe 初始化逾時（已跳過，不影響功能）" -ForegroundColor Yellow
    } else {
        Remove-Job -Job $InitJob | Out-Null
        Write-Host "✓ handle.exe 初始化完成" -ForegroundColor Green
    }
} catch {
    Write-Host "警告: handle.exe 初始化時發生錯誤 (可能不影響正常使用)" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  初始化完成，準備啟動主選單" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# ==========================================
# 函數: Email 遮罩
# ==========================================
function Mask-Email {
    param([string]$Text)

    # 格式：example@domain.com → e***@domain.com
    # 注意：-replace 搭配 script block 只有 PowerShell 6 以上支援，內建的 5.1 不能使用
    $MaskedText = $Text -replace '([a-zA-Z0-9._%+-])[a-zA-Z0-9._%+-]*@([a-zA-Z0-9.-]+\.[a-zA-Z]{2,})', '$1***@$2'

    return $MaskedText
}

# ==========================================
# 函數: 寫入日誌
# ==========================================
function Write-Log {
    param([string]$Message, [string]$Level = "INFO")

    $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $LogFile = Join-Path $LogDir "D2R_Launch_$(Get-Date -Format 'yyyyMMdd').log"

    # 對訊息中的 email 進行遮罩處理
    $MaskedMessage = Mask-Email -Text $Message
    $LogMessage = "[$Timestamp] [$Level] $MaskedMessage"

    # 使用 mutex 避免多進程同時寫入日誌檔案發生錯誤
    try {
        $Mutex = New-Object System.Threading.Mutex($false, "D2RLauncherLogMutex")
        [void]$Mutex.WaitOne()
        # 使用 UTF8 編碼寫入（確保中文正確顯示）
        [System.IO.File]::AppendAllText($LogFile, "$LogMessage`r`n", [System.Text.Encoding]::UTF8)
        $Mutex.ReleaseMutex()
        $Mutex.Dispose()
    }
    catch {
        # 忽略日誌寫入錯誤
    }
}

# ==========================================
# 記錄啟動環境資訊到日誌
# ==========================================
Write-Log "========== 程式啟動 ==========" "INFO"
Write-Log "版本: $($script:Version)" "INFO"
foreach ($Message in $script:StartupErrors) { Write-Log $Message "ERROR" }
Write-Log "PowerShell 版本: $($PSVersionTable.PSVersion)" "INFO"
Write-Log "作業系統: $([System.Environment]::OSVersion.VersionString)" "INFO"
Write-Log "管理員權限: 是" "INFO"
Write-Log "除錯模式: $(if($script:DebugMode){'啟用'}else{'停用'})" "INFO"
Write-Log "--- 路徑設定 ---" "INFO"
Write-Log "HandleExePath: $HandleExePath (存在: $(Test-Path $HandleExePath))" "INFO"
Write-Log "DefaultD2RGamePath: $DefaultD2RGamePath (存在: $(Test-Path $DefaultD2RGamePath))" "INFO"
Write-Log "TempFilePath: $TempFilePath" "INFO"
Write-Log "LogDir: $LogDir" "INFO"
Write-Log "--- 一般設定 ---" "INFO"
Write-Log "DefaultServer: $(if($DefaultServer){$DefaultServer}else{'未設定'})" "INFO"
Write-Log "DefaultLaunchArgs: $(if($DefaultLaunchArgs){$DefaultLaunchArgs}else{'未設定'})" "INFO"
Write-Log "WindowInitDelay: $WindowInitDelay 秒" "INFO"
Write-Log "MenuReturnDelay: $MenuReturnDelay 秒" "INFO"
Write-Log "CloseHandleAfterLaunch: $CloseHandleAfterLaunch" "INFO"
Write-Log "LogRetentionDays: $LogRetentionDays 天" "INFO"
Write-Log "--- 帳號與群組 ---" "INFO"
Write-Log "已載入帳號數: $($Accounts.Count)" "INFO"
Write-Log "已載入群組數: $($Groups.Count)" "INFO"
if ($script:InvalidAccounts.Count -gt 0) {
    Write-Log "無效帳號數: $($script:InvalidAccounts.Count) (編號: $($script:InvalidAccounts -join ', '))" "WARNING"
}
$ConfigProblems = @(Get-ConfigProblems)
foreach ($Problem in $ConfigProblems) {
    Write-Log "設定檢查: $Problem" "WARNING"
}
Write-Log "================================" "INFO"

if ($ConfigProblems.Count -gt 0) {
    # 選單會清除畫面，因此先停下來讓使用者看完
    Write-Host "⚠ config.ini 有 $($ConfigProblems.Count) 個地方需要確認:" -ForegroundColor Yellow
    foreach ($Problem in $ConfigProblems) {
        Write-Host "  - $Problem" -ForegroundColor Yellow
    }
    Write-Host ""
    Read-Host "按 Enter 繼續進入選單" | Out-Null
} else {
    Start-Sleep -Seconds 1
}

# ==========================================
# 函數: 倒數返回選單
# ==========================================
function Wait-AndReturn {
    param(
        [string]$Message = "返回選單",
        [int]$Seconds = $script:MenuReturnDelay
    )

    # 如果設為 0，則需手動按鍵
    if ($Seconds -le 0) {
        Read-Host "按 Enter $Message"
        return
    }

    Write-Host ""
    for ($i = $Seconds; $i -gt 0; $i--) {
        Write-Host "`r$i 秒後自動$Message... (按任意鍵立即返回)" -NoNewline -ForegroundColor Gray
        
        # 檢查是否有按鍵輸入
        if ([Console]::KeyAvailable) {
            [Console]::ReadKey($true) | Out-Null
            Write-Host "`r                                                  " -NoNewline
            Write-Host ""
            return
        }
        Start-Sleep -Seconds 1
    }
    Write-Host "`r                                                  " -NoNewline
    Write-Host ""
}

# ==========================================
# 函數: 追蹤哪些遊戲的 handle 還沒處理
# 較慢的電腦上，遊戲啟動一段時間後才會建立 handle
# ==========================================
$script:HandleWaitSeconds = 20   # 等待 handle 出現的上限
$script:NewGameSeconds = 60      # 啟動超過這個時間的遊戲不再等待
$script:SettledGames = @{}       # 已關閉 handle，或已經等到逾時的遊戲

function Get-GameKey {
    param($Process)
    # PID 會被系統重複使用，因此加上啟動時間
    return "$($Process.Id)|$($Process.StartTime.Ticks)"
}

function Set-GameSettled {
    param([int]$ProcessID)
    $Process = Get-Process -Id $ProcessID -ErrorAction SilentlyContinue
    if ($Process -and $Process.StartTime) {
        $script:SettledGames[(Get-GameKey $Process)] = $true
    }
}

function Get-PendingGameIds {
    $Cutoff = (Get-Date).AddSeconds(-$script:NewGameSeconds)
    return @(Get-Process -Name "D2R" -ErrorAction SilentlyContinue | Where-Object {
        $_.StartTime -and $_.StartTime -gt $Cutoff -and -not $script:SettledGames.ContainsKey((Get-GameKey $_))
    } | ForEach-Object { $_.Id })
}

# ==========================================
# 函數: 關閉單一 handle，回傳是否成功
# 先用 handle64.exe；失敗或沒有真的關掉時，改用 Windows API
# ==========================================
function Close-GameHandle {
    param([int]$ProcessID, [string]$HandleID)

    $HandleName = "Check For Other Instances"
    $HandleValue = [Convert]::ToInt64($HandleID, 16)

    $CloseResult = & $HandleExePath -accepteula -p $ProcessID -c $HandleID -y 2>&1
    $ToolSucceeded = ($LASTEXITCODE -eq 0)
    $State = [HandleAPI]::Check($ProcessID, $HandleValue, $HandleName)

    if ($State -eq 0 -or ($ToolSucceeded -and $State -eq -1)) {
        Write-Host "  [成功] 已關閉 handle: $HandleID" -ForegroundColor Green
        Write-Log "成功關閉 handle: $HandleID (PID: $ProcessID)" "SUCCESS"
        Set-GameSettled $ProcessID
        return $true
    }

    Write-Host "  [重試] handle64.exe 沒有關掉 handle，改用 Windows API..." -ForegroundColor Yellow
    Write-Log "handle64.exe 沒有關掉 handle: $HandleID - $CloseResult，改用 Windows API" "WARNING"

    if ([HandleAPI]::Close($ProcessID, $HandleValue, $HandleName)) {
        Write-Host "  [成功] 已用 Windows API 關閉 handle: $HandleID" -ForegroundColor Green
        Write-Log "成功用 Windows API 關閉 handle: $HandleID (PID: $ProcessID)" "SUCCESS"
        Set-GameSettled $ProcessID
        return $true
    }

    $ErrorCode = [HandleAPI]::LastError
    Write-Host "  [錯誤] 無法關閉 handle: $HandleID (錯誤: $CloseResult；Windows 錯誤碼: $ErrorCode)" -ForegroundColor Red
    Write-Log "無法關閉 handle: $HandleID - $CloseResult，Windows 錯誤碼: $ErrorCode" "ERROR"
    return $false
}

# ==========================================
# 函數: 關閉 D2R Handles
# 回傳: "NotFound" 沒找到 / "Closed" 已全部關閉 / "Failed" 有 handle 關不掉
# ==========================================
function Close-D2RHandles {
    try {
        # 執行 handle.exe 輸出所有進程資訊
        # 加上 -accepteula 避免首次執行時的授權提示
        # 剛啟動的遊戲可能還沒建立 handle，找不到時每秒重試
        $WaitTimer = [System.Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            $HandleOutput = & $HandleExePath -accepteula -a "Check For Other Instances" -nobanner 2>&1

            $MissingIds = @(Get-PendingGameIds | Where-Object { ($HandleOutput -join "`n") -notmatch "pid:\s*$_\s" })
            if ($MissingIds.Count -eq 0) {
                break
            }

            $Elapsed = [int]$WaitTimer.Elapsed.TotalSeconds
            if ($Elapsed -ge $script:HandleWaitSeconds) {
                Write-Host "  [警告] 等了 $Elapsed 秒仍找不到 handle (PID: $($MissingIds -join ', '))，不再等待" -ForegroundColor Yellow
                Write-Log "等待 handle 逾時 ($Elapsed 秒) - PID: $($MissingIds -join ', ')" "WARNING"
                $MissingIds | ForEach-Object { Set-GameSettled $_ }
                break
            }

            Write-Host "  [等待] 遊戲剛啟動，handle 尚未出現，重試中 ($Elapsed / $($script:HandleWaitSeconds) 秒)..." -ForegroundColor Gray
            Start-Sleep -Seconds 1
        }
        if ($MissingIds.Count -eq 0 -and $WaitTimer.Elapsed.TotalSeconds -ge 5) {
            Write-Log "等待 handle 共 $([int]$WaitTimer.Elapsed.TotalSeconds) 秒" "INFO"
        }

        if ($LASTEXITCODE -ne 0 -and $HandleOutput -notmatch "No matching handles found") {
            Write-Log "警告: handle.exe 執行異常,退出代碼: $LASTEXITCODE" "WARNING"
            if ($script:DebugMode) {
                Write-Host "  [除錯] handle.exe 退出代碼: $LASTEXITCODE" -ForegroundColor DarkGray
                Write-Host "  [除錯] handle.exe 輸出: $HandleOutput" -ForegroundColor DarkGray
            }
        }

        # 儲存輸出到檔案
        $HandleOutput | Out-File -FilePath $TempFilePath -Encoding UTF8

        # 記錄原始輸出到日誌（方便使用者回報問題）
        Write-Log "handle.exe 原始輸出 (共 $($HandleOutput.Count) 行):" "INFO"
        $HandleOutput | ForEach-Object { Write-Log "  $_" "INFO" }

        # 除錯模式顯示 handle.exe 原始輸出
        if ($script:DebugMode) {
            Write-Host "  [除錯] handle.exe 搜尋結果 (共 $($HandleOutput.Count) 行):" -ForegroundColor DarkGray
            $HandleOutput | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
        }

        # 使用多種解析方法來關閉所有 handles
        $CloseCount = 0
        $ParsedCount = 0
        $SkippedCount = 0
        $Lines = @(Get-Content $TempFilePath)

        Write-Log "開始解析 handle.exe 輸出 (共 $($Lines.Count) 行)" "INFO"

        foreach ($Line in $Lines) {
            # 跳過空白行
            if ([string]::IsNullOrWhiteSpace($Line)) {
                continue
            }

            # 只處理包含 D2R.exe 的行（跳過版權資訊等）
            if ($Line -notmatch 'D2R\.exe') {
                continue
            }

            # 方法 1: 使用改進的正則表達式解析（更精確）
            # 格式: D2R.exe            pid: 19880  type: Event          79C: \Sessions\...
            # 確保從行首開始匹配，並明確指定各欄位位置
            if ($Line -match '^D2R\.exe\s+pid:\s*(\d+)\s+type:\s+\w+\s+([0-9A-Fa-f]+):') {
                $ProcessID = $matches[1]
                $HandleID = $matches[2]
                $ParsedCount++

                Write-Log "方法1成功解析 - PID: $ProcessID, HID: $HandleID, 原文: $Line" "INFO"
                Write-Host "  [偵測] 找到 handle: PID=$ProcessID, HID=$HandleID" -ForegroundColor Cyan

                # 關閉 handle
                if (Close-GameHandle -ProcessID $ProcessID -HandleID $HandleID) {
                    $CloseCount++
                }
                continue
            }

            # 方法 2: 使用 tokens 解析（備用方法，更穩健的版本）
            $Tokens = $Line -split '\s+' | Where-Object { $_ -ne '' }

            # 記錄所有 tokens 供診斷
            Write-Log "方法2解析 - Tokens數: $($Tokens.Count), Tokens: [$($Tokens -join '] [')]" "INFO"

            # 檢查必要的 tokens 是否存在
            # Token[0] = D2R.exe
            # Token[1] = pid:
            # Token[2] = PID數字
            # Token[3] = type:
            # Token[4] = Event/Mutex等
            # Token[5] = HandleID:
            if ($Tokens.Count -ge 6 -and $Tokens[0] -eq 'D2R.exe' -and $Tokens[1] -eq 'pid:' -and $Tokens[3] -eq 'type:') {
                $ProcessID = $Tokens[2]
                $HandleIDRaw = $Tokens[5]
                $HandleID = $HandleIDRaw -replace ':',''  # 移除冒號

                Write-Log "方法2嘗試解析 - PID: $ProcessID, HID原始: $HandleIDRaw, HID: $HandleID" "INFO"

                # 確認 ProcessID 是數字、HandleID 是十六進制
                if ($ProcessID -match '^\d+$' -and $HandleID -match '^[0-9A-Fa-f]+$') {
                    $ParsedCount++
                    Write-Log "方法2成功解析 - PID: $ProcessID, HID: $HandleID" "INFO"
                    Write-Host "  [偵測] 找到 handle: PID=$ProcessID, HID=$HandleID" -ForegroundColor Cyan

                    # 關閉 handle
                    if (Close-GameHandle -ProcessID $ProcessID -HandleID $HandleID) {
                        $CloseCount++
                    }
                } else {
                    # 格式不符，記錄詳細資訊
                    $PidMatch = if ($ProcessID -match '^\d+$') { "✓" } else { "✗ ($ProcessID)" }
                    $HidMatch = if ($HandleID -match '^[0-9A-Fa-f]+$') { "✓" } else { "✗ ($HandleID)" }
                    Write-Log "解析失敗 - PID格式: $PidMatch, HID格式: $HidMatch, 原文: $Line" "WARNING"
                    $SkippedCount++
                }
            } else {
                # 結構不符，記錄詳細資訊
                Write-Log "行結構不符 - Tokens數: $($Tokens.Count), Token[0]: $($Tokens[0]), Token[1]: $($Tokens[1]), Token[3]: $($Tokens[3]), 原文: $Line" "WARNING"
                Write-Host "  [警告] handle 輸出格式異常，無法解析" -ForegroundColor Yellow
                if ($script:DebugMode) {
                    Write-Host "    Tokens: $($Tokens -join ' | ')" -ForegroundColor DarkGray
                }
                $SkippedCount++
            }
        }

        # 顯示解析統計
        Write-Log "解析統計 - 總行數: $($Lines.Count), 成功解析: $ParsedCount, 成功關閉: $CloseCount, 跳過: $SkippedCount" "INFO"

        # 找到但沒關掉的 handle（關閉失敗，或該行無法解析）
        $FailedCount = ($ParsedCount - $CloseCount) + $SkippedCount

        if ($FailedCount -gt 0) {
            Write-Host "  [錯誤] 有 $FailedCount 個 handle 無法關閉（已關閉 $CloseCount 個）" -ForegroundColor Red
            Write-Host "  [建議] 請依序嘗試:" -ForegroundColor Yellow
            Write-Host "    1. 再執行一次（遊戲剛開啟或關閉時可能暫時失敗）" -ForegroundColor Yellow
            Write-Host "    2. 確認防毒軟體沒有阻擋 handle64.exe 或 PowerShell" -ForegroundColor Yellow
            Write-Host "    3. 從 Sysinternals 官網重新下載 handle64.exe" -ForegroundColor Yellow
            Write-Host "    4. 仍然失敗時，回報 logs 資料夾中今天的日誌" -ForegroundColor Yellow
            Write-Log "有 $FailedCount 個 handle 無法關閉（已關閉 $CloseCount 個）" "ERROR"
            return "Failed"
        }

        if ($CloseCount -eq 0) {
            Write-Host "  [資訊] 沒有需要關閉的 handles" -ForegroundColor Gray
            Write-Log "沒有發現需要關閉的 handles"

            # 顯示診斷建議
            if ($ParsedCount -eq 0 -and $Lines.Count -gt 0) {
                Write-Host "  [診斷] handle.exe 有輸出但無法解析，請確認:" -ForegroundColor Yellow
                Write-Host "    1. 是否以管理員身分執行" -ForegroundColor Yellow
                Write-Host "    2. handle.exe 版本是否正確" -ForegroundColor Yellow
                Write-Host "    3. 防毒軟體是否阻擋 handle.exe" -ForegroundColor Yellow
                Write-Host "    4. 請查看日誌檔案中的原始輸出" -ForegroundColor Yellow
            }

            # 除錯模式顯示可能的原因
            if ($script:DebugMode) {
                Write-Host "  [除錯] 可能原因:" -ForegroundColor Yellow
                Write-Host "    1. 遊戲尚未建立 handle (啟動太快)" -ForegroundColor DarkGray
                Write-Host "    2. 遊戲啟動失敗或已崩潰" -ForegroundColor DarkGray
                Write-Host "    3. Handle 名稱已改變" -ForegroundColor DarkGray
                Write-Host "    4. 權限不足,無法查看進程 handle" -ForegroundColor DarkGray
                Write-Host "    5. handle.exe 輸出格式與預期不符" -ForegroundColor DarkGray
            }
        } else {
            Write-Host "  [資訊] 成功關閉 $CloseCount 個 handles" -ForegroundColor Green
            Write-Log "總共關閉了 $CloseCount 個 handles" "SUCCESS"
            return "Closed"
        }

        return "NotFound"
    }
    catch {
        Write-Host "  [錯誤] 關閉 handles 時發生錯誤: $_" -ForegroundColor Red
        Write-Log "關閉 handles 時發生錯誤: $_" "ERROR"

        # 沒有遊戲在執行時不會有 handle，不需要擋下第一個遊戲
        if (-not (Get-Process -Name "D2R" -ErrorAction SilentlyContinue)) {
            return "NotFound"
        }
        return "Failed"
    }
}

# ==========================================
# 函數: 啟動 D2R
# 回傳: "Started" 已啟動 / "Failed" 此帳號啟動失敗
#       "HandleFailed" handle 關不掉 / "TokenFailed" 上一個遊戲還沒登入（這兩種後續帳號也無法啟動）
# ==========================================
function Start-D2R {
    param(
        [string]$Username,
        [string]$Password,
        [string]$DisplayName,
        [string]$Server = "",
        [string]$LaunchArgs = "",
        [string]$D2RGamePath = "",
        [string]$WindowsUser = "",
        [string]$WindowsPassword = "",
        [int]$AccountNumber = 0,
        [string]$LoginMethod = "Password",
        [string]$SettingsProfile = ""
    )

    # Token 存放在目前的 Windows 用戶，因此不能用其他用戶啟動
    $UserIgnored = $WindowsUser -and $LoginMethod -eq "Token"
    if ($UserIgnored) { $WindowsUser = ""; $WindowsPassword = "" }

    Write-Host ""
    Write-Host "================================================" -ForegroundColor Cyan
    $WinUserInfo = if ($WindowsUser) { " @$WindowsUser" } else { "" }
    Write-Host "  正在啟動: $DisplayName$WinUserInfo" -ForegroundColor Yellow
    Write-Host "================================================" -ForegroundColor Cyan

    # 驗證遊戲路徑
    if ([string]::IsNullOrWhiteSpace($D2RGamePath)) {
        Write-Host "  [錯誤] 未設定 D2R 遊戲路徑" -ForegroundColor Red
        Write-Log "未設定 D2R 遊戲路徑 - $DisplayName" "ERROR"
        return "Failed"
    }

    if (-not (Test-Path -LiteralPath $D2RGamePath -PathType Leaf)) {
        Write-Host "  [錯誤] 找不到 D2R 遊戲，路徑: $D2RGamePath" -ForegroundColor Red
        Write-Log "找不到 D2R 遊戲 - 路徑: $D2RGamePath" "ERROR"
        return "Failed"
    }

    if (Test-IsSampleAccount $Username) {
        Write-Host "  [錯誤] 這是範例帳號，請先在 config.ini 填入自己的帳號密碼" -ForegroundColor Red
        Write-Log "範例帳號，不啟動 - $DisplayName" "ERROR"
        return "Failed"
    }

    $Token = $null
    if ($LoginMethod -eq "Token") {
        $Token = Get-Secret "token" $Username
        if (-not $Token) {
            Write-Host "  [錯誤] 這個帳號還沒有 Token，請在選單按 [T] 取得" -ForegroundColor Red
            Write-Log "沒有 Token - $DisplayName" "ERROR"
            return "Failed"
        }
    } elseif (-not $Password) {
        Write-Host "  [錯誤] 這個帳號沒有密碼，請在選單按 [N] 輸入，或改用 Token 登入" -ForegroundColor Red
        Write-Log "沒有密碼 - $DisplayName" "ERROR"
        return "Failed"
    }
    if ($UserIgnored) {
        Write-Host "  [提示] Token 登入會使用目前的 Windows 用戶；要獨立畫質請設定 SettingsProfile" -ForegroundColor Yellow
    }

    try {
        # 上一個用 Token 的遊戲要先登入，否則會登入錯帳號
        if (-not (Wait-PendingToken)) { return "TokenFailed" }

        # 先檢查並關閉 handle (允許新實例啟動)
        Write-Host "  [執行] 檢查並關閉 handle..." -ForegroundColor White
        if ((Close-D2RHandles) -eq "Failed") {
            Write-Host "  [停止] 遊戲會偵測到其他實例，因此不啟動 $DisplayName" -ForegroundColor Red
            Write-Log "無法關閉 handles，停止啟動 - $DisplayName" "ERROR"
            return "HandleFailed"
        }

        # 在啟動前，記錄現有視窗的 D2R 視窗
        $WindowsBeforeLaunch = Get-D2RWindowHandles
        Write-Host "  [偵測] 啟動前已有 $($WindowsBeforeLaunch.Count) 個 D2R 視窗" -ForegroundColor Gray

        # 其他 Windows 用戶有自己的遊戲設定，不需要替換
        if ($script:UseProfiles -and -not ($WindowsUser -and $WindowsPassword)) {
            if (-not (Use-SettingsProfile -Name $SettingsProfile -LaunchArgs $LaunchArgs -D2RGamePath $D2RGamePath)) { return "Failed" }
        }

        # 構建遊戲啟動參數列表
        $ArgsList = @()
        if ($Token) {
            Set-GameToken -Token $Token -Server $Server
            $ArgsList += "-uid"
            $ArgsList += "osi"
            Write-Host "  [登入] 使用 Token" -ForegroundColor Cyan
            Write-Log "使用 Token 登入" "INFO"
        } else {
            $ArgsList += "-username"
            $ArgsList += ConvertTo-QuotedArgument $Username
            $ArgsList += "-password"
            $ArgsList += ConvertTo-QuotedArgument $Password
        }

        # 除錯模式才顯示敏感資訊
        if ($script:DebugMode) {
            Write-Host "  [除錯] 使用帳號: $Username" -ForegroundColor DarkGray
            Write-Host "  [除錯] 密碼長度: $($Password.Length) 字元" -ForegroundColor DarkGray
            if ($Password.Length -eq 0) {
                Write-Host "  [警告] 密碼為空！" -ForegroundColor Yellow
            }
        }

        # 加入伺服器地址
        if ($Token) {
            Write-Log "伺服器: $Server" "INFO"
        } elseif ($Server -and $ServerAddresses.ContainsKey($Server.ToLower())) {
            $ServerAddress = $ServerAddresses[$Server.ToLower()]
            $ArgsList += "-address"
            $ArgsList += $ServerAddress
            Write-Host "  [伺服器] $Server ($ServerAddress)" -ForegroundColor Cyan
            Write-Log "伺服器: $Server ($ServerAddress)" "INFO"
        } else {
            if ($script:DebugMode) {
                Write-Host "  [除錯] 伺服器設定: '$Server' (無效或未設定)" -ForegroundColor DarkGray
            }
        }

        # 加入自訂參數
        if ($LaunchArgs) {
            # 原樣傳遞，保留使用者自己加的引號（例如 -mod "My Mod"）
            $ArgsList += $LaunchArgs
            Write-Host "  [啟動參數] $LaunchArgs" -ForegroundColor Cyan
            Write-Log "使用參數: $LaunchArgs" "INFO"
        }

        # 各參數已自行處理引號，直接組成命令列字串
        $ArgsString = $ArgsList -join ' '

        # 啟動遊戲
        Write-Host "  [執行] 正在啟動遊戲..." -ForegroundColor White
        
        # 檢查是否使用不同的 Windows 用戶
        if ($WindowsUser -and $WindowsPassword) {
            Write-Host "  [Windows] 使用 Windows 用戶: $WindowsUser" -ForegroundColor Magenta
            Write-Log "使用 Windows 用戶啟動: $WindowsUser" "INFO"
            
            # 建立 Credential
            $SecurePassword = ConvertTo-SecureString $WindowsPassword -AsPlainText -Force
            $Credential = New-Object System.Management.Automation.PSCredential($WindowsUser, $SecurePassword)
            
            try {
                $ProcessInfo = Start-Process -FilePath $D2RGamePath -ArgumentList $ArgsString -Credential $Credential -PassThru
            }
            catch {
                Write-Host "  [錯誤] 無法以 $WindowsUser 身份啟動: $($_.Exception.Message)" -ForegroundColor Red
                Write-Log "以 $WindowsUser 身份啟動失敗: $($_.Exception.Message)" "ERROR"
                return "Failed"
            }
        } else {
            # 使用當前用戶啟動
            $ProcessInfo = Start-Process -FilePath $D2RGamePath -ArgumentList $ArgsString -PassThru
        }

        if ($ProcessInfo) {
            Write-Host "  [成功] 遊戲已啟動 (PID: $($ProcessInfo.Id))" -ForegroundColor Green
            Write-Log "D2R 進程已啟動 - PID: $($ProcessInfo.Id)" "SUCCESS"
            Write-Log "D2R 已啟動 - $DisplayName$(if($WindowsUser){' @'+$WindowsUser}else{''})" "SUCCESS"
        } else {
            Write-Host "  [警告] 無法取得進程資訊" -ForegroundColor Yellow
            Write-Log "無法取得進程資訊" "WARNING"
        }

        # 等待遊戲視窗初始化
        Write-Host "  [等待] 遊戲視窗初始化中 ($WindowInitDelay 秒)..." -ForegroundColor White
        Start-Sleep -Seconds $WindowInitDelay

        # 設定新視窗的標題
        if ($AccountNumber -gt 0) {
            $WindowTitle = "D2R: $AccountNumber - $DisplayName"
            Write-Host "  [執行] 設定視窗標題: $WindowTitle" -ForegroundColor White
            $TitleResult = Set-NewD2RWindowTitle -OldHandles $WindowsBeforeLaunch -NewTitle $WindowTitle -MaxRetries 10 -RetryDelaySeconds 1
            if ($TitleResult) {
                Write-Host "  [成功] 視窗標題已設定" -ForegroundColor Green
            } else {
                Write-Host "  [警告] 無法設定視窗標題" -ForegroundColor Yellow
            }
        }

        if ($Token -and $ProcessInfo) {
            Set-PendingToken -ProcessID $ProcessInfo.Id -DisplayName $DisplayName
        }

        # 啟動完成
        Write-Host "================================================" -ForegroundColor Cyan
        return "Started"
    }
    catch {
        Write-Host "  [錯誤] 啟動失敗: $($_.Exception.Message)" -ForegroundColor Red
        Write-Log "啟動 D2R 時發生錯誤: $_" "ERROR"
        return "Failed"
    }
}

# ==========================================
# 函數: 依序啟動多個帳號並顯示結果
# ==========================================
function Start-D2RAccounts {
    param([int[]]$AccountNumbers, [string]$Label)

    $StartedCount = 0
    $HandleStatus = ""
    foreach ($AccNum in $AccountNumbers) {
        $Account = $Accounts[$AccNum - 1]
        $Result = Start-D2R -Username $Account.Username -Password $Account.Password -DisplayName $Account.DisplayName -Server $Account.Server -LaunchArgs $Account.LaunchArgs -D2RGamePath $Account.D2RGamePath -WindowsUser $Account.WindowsUser -WindowsPassword $Account.WindowsPassword -AccountNumber $AccNum -LoginMethod (Get-LoginMethod $Account) -SettingsProfile $Account.SettingsProfile
        if ($Result -eq "Started") {
            $StartedCount++
        } elseif ($Result -eq "HandleFailed") {
            Write-Host ""
            Write-Host "handle 無法關閉，其餘帳號不再嘗試" -ForegroundColor Red
            $HandleStatus = "Failed"
            break
        } elseif ($Result -eq "TokenFailed") {
            Write-Host "其餘帳號不再嘗試，登入上一個遊戲後再重新選擇" -ForegroundColor Red
            break
        }
    }

    # 最後一個遊戲的 handle 沒有「下一次啟動」來關閉，不處理的話 Battle.net 會開不了其他帳號
    if ($CloseHandleAfterLaunch -and $StartedCount -gt 0 -and $HandleStatus -ne "Failed") {
        Write-Host ""
        Write-Host "關閉最後一個遊戲的 handle..." -ForegroundColor Magenta
        Write-Log "全部啟動後，關閉最後一個遊戲的 handle" "INFO"
        $HandleStatus = Close-D2RHandles
        if ($HandleStatus -ne "Closed") {
            Write-Host "  [提示] 遊戲已啟動；若 Battle.net 開不了其他帳號，請回選單按 [C]" -ForegroundColor Yellow
        }
    }

    # 還原主設定，之後從 Battle.net 開遊戲才不會用到小號的畫質
    if ($script:ActiveProfile -and $script:ActiveProfile -ne $script:DefaultProfile) {
        Use-SettingsProfile -Name "" -LaunchArgs $Account.LaunchArgs -D2RGamePath $Account.D2RGamePath | Out-Null
    }

    if ($script:PendingToken) {
        Write-Host ""
        Write-Host "請先讓「$($script:PendingToken.DisplayName)」登入到角色畫面，再用其他方式開遊戲" -ForegroundColor Yellow
    }

    Write-Host ""
    if ($StartedCount -eq $AccountNumbers.Count) {
        Write-Host "$Label 已啟動完畢！" -ForegroundColor Green
    } else {
        Write-Host "$Label 只啟動了 $StartedCount / $($AccountNumbers.Count) 個，請查看上方錯誤訊息" -ForegroundColor Yellow
    }

    # 有失敗時停住，避免倒數結束後錯誤訊息被選單清掉
    if ($StartedCount -eq $AccountNumbers.Count -and $HandleStatus -ne "Failed") {
        Wait-AndReturn
    } else {
        Wait-AndReturn -Seconds 0
    }
}

# ==========================================
# 主選單
# ==========================================
function Show-Menu {
    Clear-Host
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "       D2R 多開啟動器" -ForegroundColor Cyan
    Write-Host "      (Version: $($script:Version))" -ForegroundColor Gray
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    # 顯示系統狀態
    $CurrentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $Principal = New-Object Security.Principal.WindowsPrincipal($CurrentIdentity)
    $IsAdmin = $Principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    Write-Host "系統狀態:" -ForegroundColor Cyan
    Write-Host "  權限: " -NoNewline -ForegroundColor White
    if ($IsAdmin) {
        Write-Host "✓ 管理員權限" -ForegroundColor Green
    } else {
        Write-Host "✗ 無管理員權限 (功能可能受限)" -ForegroundColor Red
    }
    if ($script:DebugMode) {
        Write-Host "  模式: " -NoNewline -ForegroundColor White
        Write-Host "除錯模式" -ForegroundColor Magenta
    }

    Write-Host ""
    Write-Host "可用帳號:" -ForegroundColor White
    Write-Host ""

    # 顯示有效帳號
    for ($i = 0; $i -lt $Accounts.Count; $i++) {
        $ServerName = if ($Accounts[$i].Server) { $Accounts[$i].Server.ToUpper() } else { "未設定" }
        $WinUserDisplay = if ($Accounts[$i].WindowsUser) { " @$($Accounts[$i].WindowsUser)" } else { "" }
        Write-Host "  [$($i + 1)] " -NoNewline -ForegroundColor White
        Write-Host "$ServerName" -NoNewline -ForegroundColor Cyan
        Write-Host " - $($Accounts[$i].DisplayName)" -NoNewline -ForegroundColor Yellow
        if ((Get-LoginMethod $Accounts[$i]) -eq "Token") {
            $TokenAge = Get-SecretAge "token" $Accounts[$i].Username
            Write-Host $(if ($null -eq $TokenAge) { " [Token: 未設定]" } else { " [Token: $TokenAge 天前]" }) -NoNewline -ForegroundColor DarkCyan
        }
        if ($WinUserDisplay) {
            Write-Host "$WinUserDisplay" -ForegroundColor Magenta
        } else {
            Write-Host ""
        }
    }

    # 顯示無效帳號警告
    if ($script:InvalidAccounts.Count -gt 0) {
        Write-Host ""
        Write-Host "⚠ 以下帳號資料不完整，已跳過:" -ForegroundColor Red
        foreach ($InvalidNum in $script:InvalidAccounts) {
            Write-Host "  [Account$InvalidNum] 設定不完整（缺少必要欄位）" -ForegroundColor DarkGray
        }
    }

    # 顯示群組
    if ($Groups.Count -gt 0) {
        Write-Host ""
        Write-Host "自訂群組:" -ForegroundColor White
        Write-Host ""
        for ($i = 0; $i -lt $Groups.Count; $i++) {
            $GroupKey = "G$($i + 1)"
            $AccountList = ($Groups[$i].AccountIndices | ForEach-Object { "#$_" }) -join ','
            Write-Host "  [$GroupKey] " -NoNewline -ForegroundColor White
            Write-Host "$($Groups[$i].DisplayName)" -NoNewline -ForegroundColor Green
            Write-Host " ($AccountList)" -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  [A] 啟動所有有效帳號" -ForegroundColor Green
    Write-Host "  [C] 僅關閉 Handles (不啟動遊戲)" -ForegroundColor Magenta
    Write-Host ""
    Write-Host "  [L] 切換登入方式（目前: $(Get-LoginOverrideText)）" -ForegroundColor White
    Write-Host "  [T] 取得或更新 Token" -ForegroundColor White
    Write-Host "  [N] 新增帳號或修改密碼" -ForegroundColor White
    Write-Host "  [K] 查看或刪除已保存的密碼與 Token" -ForegroundColor White
    Write-Host "  [S] 儲存畫質檔" -ForegroundColor White
    Write-Host "  [D] 產生診斷報告" -ForegroundColor White
    Write-Host "  [Q] 退出" -ForegroundColor Red
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
}

# 主迴圈
do {
    Show-Menu
    $Choice = Read-Host "請選擇"

    switch ($Choice.ToUpper()) {
        "A" {
            Write-Host ""
            if ($Accounts.Count -eq 0) {
                Write-Host "沒有可用的帳號！" -ForegroundColor Red
                Wait-AndReturn
                continue
            }

            if ($script:InvalidAccounts.Count -gt 0) {
                Write-Host "注意: 將跳過 $($script:InvalidAccounts.Count) 個設定不完整的帳號" -ForegroundColor Yellow
                Write-Host ""
            }

            Write-Host "開始啟動所有有效帳號..." -ForegroundColor Green
            Start-D2RAccounts -AccountNumbers (1..$Accounts.Count) -Label "所有有效帳號"
        }
        "C" {
            Write-Host ""
            Write-Host "執行 Handle 清理作業..." -ForegroundColor Magenta
            $CloseStatus = Close-D2RHandles
            Write-Host ""
            if ($CloseStatus -eq "Failed") {
                Wait-AndReturn -Seconds 0
            } else {
                Wait-AndReturn
            }
        }
        "L" { Switch-LoginOverride }
        "T" {
            $Number = if ($Accounts.Count -eq 1) { "1" } else { (Read-Host "要更新哪個帳號的 Token（輸入編號，直接按 Enter 取消）").Trim() }
            if ($Number -match '^\d{1,4}$' -and [int]$Number -ge 1 -and [int]$Number -le $Accounts.Count) {
                Update-AccountToken $Accounts[[int]$Number - 1] | Out-Null
                Wait-AndReturn -Seconds 0
            }
        }
        "N" {
            Write-Host ""
            if (Add-AccountInteractive $ConfigPath) {
                Write-Host "重新載入設定..." -ForegroundColor Green
                Write-Log "帳號設定已變更，重新載入" "INFO"
                $ReloadArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $PSCommandPath, "-AlreadyElevated")
                if ($script:DebugMode) { $ReloadArgs += "-Debug" }
                & (Get-Process -Id $PID).Path $ReloadArgs
                exit $LASTEXITCODE
            }
        }
        "K" { Show-SecretMenu; Wait-AndReturn -Seconds 0 }
        "S" { Save-SettingsProfile; Wait-AndReturn -Seconds 0 }
        "D" { New-DiagnosticReport; Wait-AndReturn -Seconds 0 }
        "Q" {
            Write-Log "使用者正常結束程式" "INFO"
            Write-Log "========== 程式結束 ==========" "INFO"
            exit 0
        }
        default {
            # 檢查是否為群組選擇 (G1, G2, G3...)
            if ($Choice -match '^G(\d+)$') {
                $GroupIndex = [int]$Matches[1] - 1
                if ($GroupIndex -ge 0 -and $GroupIndex -lt $Groups.Count) {
                    $SelectedGroup = $Groups[$GroupIndex]
                    Write-Host ""
                    Write-Host "開始啟動群組: $($SelectedGroup.DisplayName)" -ForegroundColor Green
                    Write-Host "包含帳號: $($SelectedGroup.AccountIndices -join ', ')" -ForegroundColor Gray
                    Write-Host ""

                    Start-D2RAccounts -AccountNumbers $SelectedGroup.AccountIndices -Label "群組 '$($SelectedGroup.DisplayName)'"
                } else {
                    Write-Host ""
                    Write-Host "無效的群組編號！" -ForegroundColor Red
                    Start-Sleep -Seconds 1
                }
            }
            # 檢查是否為帳號選擇 (1, 2, 3...)
            elseif ($Choice -match '^\d+$' -and [int]$Choice -ge 1 -and [int]$Choice -le $Accounts.Count) {
                Start-D2RAccounts -AccountNumbers ([int]$Choice) -Label "帳號 $Choice"
            }
            # 無效選擇
            else {
                Write-Host ""
                Write-Host "無效選擇！請重新輸入" -ForegroundColor Red
                Start-Sleep -Seconds 1
            }
        }
    }
} while ($true)
