# ==========================================
# 視窗大小：會玩的帳號用大視窗，其他帳號一律用小視窗
# 啟動前只修改遊戲 Settings.json 裡的視窗解析度，其他選項不變
# ==========================================
$script:SavedGamesDir = (Get-ItemProperty "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders" -ErrorAction SilentlyContinue)."{4C5C32FF-BB9D-43B0-B5B4-2D72E54EAAA4}"
if (-not $script:SavedGamesDir) { $script:SavedGamesDir = Join-Path $env:USERPROFILE "Saved Games" }
$script:SettingsBackup = Join-Path $ScriptDir "profiles\Settings_backup.json"
$script:WindowSizePattern = '("Screen Resolution \(Windowed\)"\s*:\s*")([^"]*)(")'
$script:WindowRule = $null        # 沒有設定時不碰遊戲設定
$script:SmallWindowUsed = $false  # 這次啟動是否用過小視窗

function Test-WindowSize {
    param([string]$Size)
    return $Size -match '^\d{3,5}x\d{3,5}$'
}

# 解析「1」「1,3」「2-5」這類帳號編號；有任何一個不正確就回傳 $null
function ConvertTo-AccountNumbers {
    param([string]$Text, [int]$Count)
    $Numbers = @()
    foreach ($Part in ("$Text" -replace '\s*[-~～]\s*', '-') -split '[,，、\s]+' | Where-Object { $_ }) {
        if ($Part -notmatch '^(\d{1,4})(?:-(\d{1,4}))?$') { return $null }
        $First = [int]$Matches[1]; $Last = if ($Matches[2]) { [int]$Matches[2] } else { $First }
        if ([Math]::Min($First, $Last) -lt 1 -or [Math]::Max($First, $Last) -gt $Count) { return $null }
        $Numbers += $First..$Last
    }
    if ($Numbers.Count -eq 0) { return $null }
    return , [int[]]@($Numbers | Select-Object -Unique)
}

# 把「G1」換成群組裡的帳號，例如「G1,4」→「1,2,3,5,4」；沒有這個群組時保留原文，之後會視為錯誤
function Expand-GroupNumbers {
    param([string]$Text)
    $Parts = foreach ($Part in $Text -split '[,，、\s]+') {
        if ($Part -match '^[Gg](\d{1,3})$' -and [int]$Matches[1] -ge 1 -and [int]$Matches[1] -le $Groups.Count) { $Groups[[int]$Matches[1] - 1].AccountIndices -join "," } else { $Part }
    }
    return $Parts -join ","
}

# 從 [General] 讀取設定；沒有設定或內容不正確時回傳 $null
function Get-WindowRule {
    param([hashtable]$General, [int]$Count)
    $Main = ConvertTo-AccountNumbers $General["MainAccounts"] $Count
    if (-not $Main -or -not (Test-WindowSize $General["MainWindowSize"]) -or -not (Test-WindowSize $General["OtherWindowSize"])) { return $null }
    return @{ Main = $Main; MainSize = $General["MainWindowSize"]; OtherSize = $General["OtherWindowSize"] }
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

function Get-GameWindowSize {
    param([string]$LaunchArgs, [string]$D2RGamePath)
    $Path = Get-GameSettingsPath $LaunchArgs $D2RGamePath
    if ((Test-Path -LiteralPath $Path) -and [IO.File]::ReadAllText($Path) -match $script:WindowSizePattern) { return $Matches[2] }
    return ""
}

# 修改視窗大小；失敗時只提示，不影響啟動
function Set-GameWindowSize {
    param([string]$Size, [string]$LaunchArgs, [string]$D2RGamePath)
    try {
        $Path = Get-GameSettingsPath $LaunchArgs $D2RGamePath
        $File = if (Test-Path -LiteralPath $Path) { Read-ConfigText $Path }
        if (-not $File -or $File.Text -notmatch $script:WindowSizePattern) {
            Write-Host "  [提示] 遊戲還沒有視窗大小的紀錄，這次先用遊戲預設值" -ForegroundColor Yellow
            return
        }
        if ($Matches[2] -ne $Size) {
            if (-not (Test-Path -LiteralPath $script:SettingsBackup)) {
                New-Item -ItemType Directory -Path (Split-Path -Parent $script:SettingsBackup) -Force -ErrorAction Stop | Out-Null
                Copy-Item -LiteralPath $Path -Destination $script:SettingsBackup -ErrorAction Stop
            }
            $Text = [regex]::Replace($File.Text, $script:WindowSizePattern, ('${1}' + $Size + '${3}'))
            if (-not (Write-ConfigText -Path $Path -Text $Text -Encoding $File.Encoding)) { return }
        }
        Write-Log "視窗大小: $Size" "INFO"
    } catch {
        Write-Host "  [警告] 無法設定視窗大小: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Log "無法設定視窗大小 - $($_.Exception.Message)" "WARNING"
    }
}

function Select-WindowSize {
    param([string[]]$Sizes, [hashtable]$Notes)
    for ($i = 0; $i -lt $Sizes.Count; $i++) { Write-Host "  [$($i + 1)] $($Sizes[$i])$(if ($Notes[$Sizes[$i]]) { "（$($Notes[$Sizes[$i]])）" })" }
    while ($true) {
        $Choice = (Read-Host "請輸入編號（直接按 Enter 選 1）").Trim()
        if (-not $Choice) { return $Sizes[0] }
        if ($Choice -match '^\d{1,2}$' -and [int]$Choice -ge 1 -and [int]$Choice -le $Sizes.Count) { return $Sizes[[int]$Choice - 1] }
        Write-Host "請輸入 1 到 $($Sizes.Count)" -ForegroundColor Yellow
    }
}

# ==========================================
# 選單: 設定視窗大小
# ==========================================
function Set-WindowRule {
    $Rule = $script:WindowRule
    Write-Host ""
    Write-Host "===== 視窗大小 =====" -ForegroundColor Cyan
    Write-Host "會玩的帳號用大視窗，其他掛著的帳號用小視窗，減少電腦負擔。設定一次就會一直套用。"
    Write-Host ""
    Write-Host "步驟 1  哪些是會玩的帳號？" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Accounts.Count; $i++) {
        $Now = if ($Rule) { if ($Rule.Main -contains ($i + 1)) { "（會玩，$($Rule.MainSize)）" } else { "（$($Rule.OtherSize)）" } }
        Write-Host "  [$($i + 1)] $($Accounts[$i].DisplayName)$Now"
    }
    for ($i = 0; $i -lt $Groups.Count; $i++) { Write-Host "  [G$($i + 1)] $($Groups[$i].DisplayName)（帳號 $($Groups[$i].AccountIndices -join ',')）" }
    if ($Rule) { Write-Host "  [0] 停用，不再調整視窗大小" }
    $Answer = (Read-Host "請輸入編號，例如 1 或 1,3 或 2-5 或 G1（直接按 Enter 取消）").Trim()
    if (-not $Answer) { Write-Host "已取消，沒有變更" -ForegroundColor Gray; return }
    if ($Rule -and $Answer -eq "0") {
        if (Set-IniValue -Path $ConfigPath -Section "General" -Key "MainAccounts" -Value "") {
            $script:WindowRule = $null
            Write-Host "✓ 已停用" -ForegroundColor Green
        }
        return
    }
    $Main = ConvertTo-AccountNumbers (Expand-GroupNumbers $Answer) $Accounts.Count
    if (-not $Main) { Write-Host "[錯誤] 沒有這個編號，沒有變更" -ForegroundColor Red; return }

    # 小號關閉遊戲時會把小視窗寫回遊戲設定，所以已設定過就以設定值為準
    $Current = if ($Rule) { $Rule.MainSize } else { Get-GameWindowSize $DefaultLaunchArgs $DefaultD2RGamePath }
    Write-Host ""
    Write-Host "步驟 2  會玩的帳號，視窗要多大？" -ForegroundColor Cyan
    $Notes = @{ "4096x2160" = "4K"; "2048x1152" = "2K"; "1920x1080" = "1080p"; "1600x900" = "筆電常用"; "1366x768" = "小筆電常用" }
    if ($Current) { $Notes[$Current] = "目前的大小" }
    $MainSize = Select-WindowSize @(@($Current, "4096x2160", "2048x1152", "1920x1080", "1600x900", "1366x768") | Where-Object { Test-WindowSize $_ } | Select-Object -Unique) $Notes
    Write-Host ""
    Write-Host "步驟 3  其他掛著的帳號，視窗要多大？" -ForegroundColor Cyan
    $OtherSize = Select-WindowSize @("1280x720", "1366x768", "1600x900", "1920x1080") @{ "1280x720" = "建議" }

    foreach ($Item in @(@("MainWindowSize", $MainSize), @("OtherWindowSize", $OtherSize), @("MainAccounts", ($Main -join ",")))) {
        if (-not (Set-IniValue -Path $ConfigPath -Section "General" -Key $Item[0] -Value $Item[1])) { return }
    }
    $script:WindowRule = @{ Main = $Main; MainSize = $MainSize; OtherSize = $OtherSize }
    Write-Log "視窗大小設定: 會玩的帳號 $($Main -join ',') = $MainSize，其他 = $OtherSize" "SUCCESS"
    Write-Host ""
    Write-Host "✓ 設定完成，下次啟動遊戲就會套用" -ForegroundColor Green
    for ($i = 0; $i -lt $Accounts.Count; $i++) {
        $Account = $Accounts[$i]
        if ($Account.WindowsUser -and $Account.WindowsPassword -and (Get-LoginMethod $Account) -ne "Token") {
            Write-Host "  $($Account.DisplayName): 不調整（使用 Windows 用戶 $($Account.WindowsUser) 自己的遊戲設定）" -ForegroundColor Gray
        } else {
            Write-Host "  $($Account.DisplayName): $(if ($Main -contains ($i + 1)) { $MainSize } else { $OtherSize })"
        }
    }
}
