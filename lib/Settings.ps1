# ==========================================
# 各帳號獨立畫質：啟動前替換遊戲的 Settings.json
# 畫質檔存在 profiles\<名稱>.json；沒有指定的帳號使用 _default.json
# ==========================================
$script:ProfileDir = Join-Path $ScriptDir "profiles"
$script:SavedGamesDir = (Get-ItemProperty "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders" -ErrorAction SilentlyContinue)."{4C5C32FF-BB9D-43B0-B5B4-2D72E54EAAA4}"
if (-not $script:SavedGamesDir) { $script:SavedGamesDir = Join-Path $env:USERPROFILE "Saved Games" }
$script:DefaultProfile = "_default"
$script:ActiveProfile = ""

function Test-ProfileName {
    param([string]$Name)
    return ($Name -match '^[^\\/:*?"<>|\[\]]{1,60}$' -and $Name -notmatch '^[_.\s]|[.\s]$')
}

function Get-ProfilePath {
    param([string]$Name)
    return Join-Path $script:ProfileDir "$Name.json"
}

# 遊戲設定檔位置；部分 MOD 會指定自己的存檔資料夾
function Get-GameSettingsPath {
    param([string]$LaunchArgs = "", [string]$D2RGamePath = "")
    $Dir = Join-Path $script:SavedGamesDir "Diablo II Resurrected"
    if ($D2RGamePath -and $LaunchArgs -match '(?:^|\s)-mod\s+(?:"([^"]+)"|(\S+))') {
        $ModName = "$($Matches[1])$($Matches[2])"
        $ModDir = Join-Path (Split-Path -Parent $D2RGamePath) "mods\$ModName"
        foreach ($Info in "$ModDir\$ModName.mpq\modinfo.json", "$ModDir\modinfo.json") {
            if (Test-Path -LiteralPath $Info -PathType Leaf) {
                try { $SavePath = ([IO.File]::ReadAllText($Info) | ConvertFrom-Json).savepath } catch { $SavePath = "" }
                $SavePath = "$SavePath".Trim('/', '\', ' ')
                if ($SavePath -and $SavePath -notmatch '\.\.|:') { $Dir = Join-Path $Dir "mods\$SavePath" }
                break
            }
        }
    }
    return Join-Path $Dir "Settings.json"
}

function Test-SettingsFile {
    param([string]$Path)
    try { return [bool]([IO.File]::ReadAllText($Path) | ConvertFrom-Json) } catch { return $false }
}

# 套用畫質檔，回傳是否成功；找不到遊戲設定檔（第一次玩）時不處理
function Use-SettingsProfile {
    param([string]$Name, [string]$LaunchArgs, [string]$D2RGamePath)
    if (-not $Name) { $Name = $script:DefaultProfile }
    $Target = Get-GameSettingsPath $LaunchArgs $D2RGamePath
    $DefaultPath = Get-ProfilePath $script:DefaultProfile
    try {
        if (-not (Test-Path -LiteralPath $script:ProfileDir)) { New-Item -ItemType Directory -Path $script:ProfileDir -ErrorAction Stop | Out-Null }

        # 第一次使用時，先備份原本的設定
        if (-not (Test-Path -LiteralPath $DefaultPath)) {
            if (-not (Test-SettingsFile $Target)) {
                Write-Host "  [畫質] 還沒有遊戲設定檔，這次使用遊戲預設值" -ForegroundColor Yellow
                return $true
            }
            Copy-Item -LiteralPath $Target -Destination $DefaultPath -ErrorAction Stop
            Write-Host "  [畫質] 已備份目前的遊戲設定" -ForegroundColor Gray
        }
        $Source = Get-ProfilePath $Name
        if (-not (Test-Path -LiteralPath $Source)) {
            Copy-Item -LiteralPath $DefaultPath -Destination $Source -ErrorAction Stop
            Write-Host "  [畫質] 還沒有保存「$Name」，先使用預設畫質；可在選單按 [S] 保存" -ForegroundColor Yellow
        }
        if (-not (Test-SettingsFile $Source)) {
            Write-Host "  [錯誤] 畫質檔「$Name」內容損壞，沒有套用" -ForegroundColor Red
            Write-Log "畫質檔損壞: $Name" "ERROR"
            return $false
        }
        $TargetDir = Split-Path -Parent $Target
        if (-not (Test-Path -LiteralPath $TargetDir)) { New-Item -ItemType Directory -Path $TargetDir -Force -ErrorAction Stop | Out-Null }
        Copy-Item -LiteralPath $Source -Destination $Target -Force -ErrorAction Stop
        $script:ActiveProfile = $Name
        if ($Name -ne $script:DefaultProfile) { Write-Host "  [畫質] 使用「$Name」" -ForegroundColor Cyan }
        Write-Log "套用畫質檔: $Name" "INFO"
        return $true
    } catch {
        Write-Host "  [錯誤] 無法套用畫質檔: $($_.Exception.Message)" -ForegroundColor Red
        Write-Log "無法套用畫質檔 $Name - $($_.Exception.Message)" "ERROR"
        return $false
    }
}

# ==========================================
# 選單: 儲存畫質檔
# ==========================================
function Save-SettingsProfile {
    $Sources = @(@{ Text = "你現在的遊戲畫質"; Path = Get-GameSettingsPath $DefaultLaunchArgs $DefaultD2RGamePath })
    foreach ($UserDir in Get-ChildItem (Split-Path -Parent $env:USERPROFILE) -Directory -ErrorAction SilentlyContinue) {
        $Path = Join-Path $UserDir.FullName "Saved Games\Diablo II Resurrected\Settings.json"
        if ($UserDir.FullName -ne $env:USERPROFILE -and (Test-Path -LiteralPath $Path -ErrorAction SilentlyContinue)) {
            $Sources += @{ Text = "Windows 用戶 $($UserDir.Name) 的遊戲畫質"; Path = $Path }
        }
    }
    $Existing = @(Get-ChildItem -LiteralPath $script:ProfileDir -Filter "*.json" -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -ne $script:DefaultProfile } | ForEach-Object { $_.BaseName })
    Write-Host ""
    Write-Host "===== 讓帳號使用不同畫質 =====" -ForegroundColor Cyan
    Write-Host "例如主帳號用高畫質、小號用低畫質。設定一次後，啟動帳號時會自動換成它的畫質。"
    Write-Host "音效等其他遊戲選項也會一起保存。"
    if ($Existing) { Write-Host "已經存過的畫質: $($Existing -join '、')" }
    Write-Host ""

    Write-Host "步驟 1  要保存哪一份畫質？" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Sources.Count; $i++) { Write-Host "  [$($i + 1)] $($Sources[$i].Text)" }
    Write-Host "  想保存別的畫質，請先進遊戲調好並關閉遊戲，再回來選 [1]" -ForegroundColor Gray
    $Choice = (Read-Host "請輸入編號（直接按 Enter 取消）").Trim()
    if ($Choice -notmatch '^\d{1,3}$' -or [int]$Choice -lt 1 -or [int]$Choice -gt $Sources.Count) { Write-Host "已取消，沒有變更任何設定" -ForegroundColor Gray; return }
    $Source = $Sources[[int]$Choice - 1].Path
    if (-not (Test-SettingsFile $Source)) { Write-Host "[錯誤] 讀不到這份畫質，請先開一次遊戲再試" -ForegroundColor Red; return }

    Write-Host ""
    Write-Host "步驟 2  幫這份畫質取個名字，例如「低畫質」" -ForegroundColor Cyan
    Write-Host "  直接按 Enter 會存成「預設畫質」，給沒有另外指定的帳號使用" -ForegroundColor Gray
    $Name = (Read-Host "名字").Trim()
    if (-not $Name) { $Name = $script:DefaultProfile }
    elseif (-not (Test-ProfileName $Name)) { Write-Host "[錯誤] 名字不能包含 \ / : * ? `" < > | [ ]，也不能以 _ 或 . 開頭" -ForegroundColor Red; return }
    if (-not (Test-Path -LiteralPath $script:ProfileDir)) { New-Item -ItemType Directory -Path $script:ProfileDir | Out-Null }
    Copy-Item -LiteralPath $Source -Destination (Get-ProfilePath $Name) -Force
    Write-Log "已儲存畫質檔: $Name" "SUCCESS"
    if ($Name -eq $script:DefaultProfile) { Write-Host "✓ 已存成預設畫質" -ForegroundColor Green; return }
    Write-Host "✓ 已保存「$Name」" -ForegroundColor Green

    Write-Host ""
    Write-Host "步驟 3  哪些帳號要用「$Name」？" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Accounts.Count; $i++) {
        Write-Host "  [$($i + 1)] $($Accounts[$i].DisplayName)（目前: $(if ($Accounts[$i].SettingsProfile) { $Accounts[$i].SettingsProfile } else { '預設畫質' })）"
    }
    $Answer = (Read-Host "請輸入編號，多個用逗號分開，例如 2,3（直接按 Enter 先不指定）").Trim()
    if (-not $Answer) { Write-Host "沒有指定帳號，之後可以再按 [S] 設定" -ForegroundColor Gray; return }
    $Numbers = @($Answer -split '[,，、\s]+' | Where-Object { $_ } | Select-Object -Unique)
    if (@($Numbers | Where-Object { $_ -notmatch '^\d{1,4}$' -or [int]$_ -lt 1 -or [int]$_ -gt $Accounts.Count }).Count -gt 0) {
        Write-Host "[錯誤] 編號不正確，畫質已保存，但沒有指定給任何帳號" -ForegroundColor Red
        return
    }
    foreach ($Number in $Numbers) {
        $Account = $Accounts[[int]$Number - 1]
        if (-not (Set-IniValue -Path $ConfigPath -Section $Account.Section -Key "SettingsProfile" -Value $Name)) { return }
        $Account.SettingsProfile = $Name
        $script:UseProfiles = $true
        Write-Host "✓ $($Account.DisplayName) 以後會用「$Name」啟動" -ForegroundColor Green
        if ($Account.WindowsUser -and (Get-LoginMethod $Account) -ne "Token") {
            Write-Host "  ⚠ 但它用密碼登入時會切換到 Windows 用戶 $($Account.WindowsUser)，仍使用那個用戶的畫質" -ForegroundColor Yellow
        }
    }
}
