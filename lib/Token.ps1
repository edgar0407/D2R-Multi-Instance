# ==========================================
# Token 登入：支援有綁驗證器的帳號
# 做法參考 Diablo2RLoader (MIT License, Copyright (c) 2023 shupershuff)
# https://github.com/shupershuff/Diablo2RLoader
# ==========================================
$script:TokenRegistryPath = "HKCU:\SOFTWARE\Blizzard Entertainment\Battle.net\Launch Options\OSI"
$script:TokenLoginUrl = "https://us.battle.net/login/en/?externalChallenge=login&app=OSI"
$script:TokenWaitSeconds = 180   # 等待上一個遊戲登入的上限
$script:PendingToken = $null     # 已啟動、但可能還沒用掉 Token 的遊戲

Add-Type -AssemblyName System.Security

# 從貼上的網址或文字取出 Token，格式不符時不回傳內容
function Get-TokenFromText {
    param([string]$Text)
    $Text = "$Text".Trim()
    if ($Text -match '[?&]ST=([^&\s#]+)') {
        $Text = [Uri]::UnescapeDataString($Matches[1])
    }
    if ($Text -match '^[A-Za-z]{2}-[A-Za-z0-9-]{16,}$') {
        return $Text
    }
}

# 寫入遊戲讀取 Token 的位置；遊戲要求以固定的附加值加密
function Set-GameToken {
    param([string]$Token, [string]$Server)
    $Entropy = [byte[]](0xc8, 0x76, 0xf4, 0xae, 0x4c, 0x95, 0x2e, 0xfe, 0xf2, 0xfa, 0x0f, 0x54, 0x19, 0xc0, 0x9c, 0x43)
    $Data = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Token), $Entropy, "CurrentUser")
    if (-not (Test-Path $script:TokenRegistryPath)) {
        New-Item -Path $script:TokenRegistryPath -Force -ErrorAction Stop | Out-Null
    }
    if ($Server) {
        Set-ItemProperty -Path $script:TokenRegistryPath -Name "REGION" -Value $Server.ToUpper() -ErrorAction Stop
    }
    Set-ItemProperty -Path $script:TokenRegistryPath -Name "WEB_TOKEN" -Value $Data -Type Binary -ErrorAction Stop
}

function Get-GameTokenState {
    $Value = (Get-ItemProperty -Path $script:TokenRegistryPath -Name "WEB_TOKEN" -ErrorAction SilentlyContinue).WEB_TOKEN
    if ($Value) { return [Convert]::ToBase64String([byte[]]$Value) }
    return ""
}

# 遊戲視窗出現後才記錄，因為啟動時也可能改寫一次
function Set-PendingToken {
    param([int]$ProcessID, [string]$DisplayName)
    $script:PendingToken = @{ ProcessID = $ProcessID; DisplayName = $DisplayName; State = Get-GameTokenState }
}

# 同時只能放一個 Token，要等上一個遊戲登入後才能啟動下一個；回傳是否可以繼續
function Wait-PendingToken {
    if (-not $script:PendingToken) { return $true }
    $Pending = $script:PendingToken
    $Timer = [Diagnostics.Stopwatch]::StartNew()
    $Shown = $false
    while ($true) {
        if (-not (Get-Process -Id $Pending.ProcessID -ErrorAction SilentlyContinue)) { break }
        if ((Get-GameTokenState) -ne $Pending.State) {
            Write-Host "  [成功] $($Pending.DisplayName) 已登入" -ForegroundColor Green
            break
        }
        if (-not $Shown) {
            Write-Host "  [等待] 請切換到「$($Pending.DisplayName)」的遊戲視窗，按任意鍵直到出現角色畫面" -ForegroundColor Yellow
            Write-Host "         Token 一次只能給一個遊戲使用，登入後會自動繼續（最多等 $script:TokenWaitSeconds 秒）" -ForegroundColor Yellow
            $Shown = $true
        }
        if ($Timer.Elapsed.TotalSeconds -ge $script:TokenWaitSeconds) {
            Write-Host "  [停止] 等不到 $($Pending.DisplayName) 登入，為避免登入錯帳號，不啟動其他遊戲" -ForegroundColor Red
            Write-Log "等待 Token 登入逾時 - $($Pending.DisplayName)" "ERROR"
            return $false
        }
        Start-Sleep -Milliseconds 500
    }
    $script:PendingToken = $null
    return $true
}

# 目前帳號實際使用的登入方式（選單可暫時切換全部帳號）
$script:LoginOverride = ""
function Get-LoginMethod {
    param($Account)
    if ($script:LoginOverride) { return $script:LoginOverride }
    return $Account.LoginMethod
}

function Switch-LoginOverride {
    $script:LoginOverride = @{ "" = "Token"; "Token" = "Password"; "Password" = "" }[$script:LoginOverride]
    Write-Log "登入方式切換為: $(Get-LoginOverrideText)" "INFO"
}

function Get-LoginOverrideText {
    return @{ "" = "依各帳號設定"; "Token" = "全部使用 Token"; "Password" = "全部使用密碼" }[$script:LoginOverride]
}

function Open-LoginPage {
    # 使用無痕視窗，避免沿用瀏覽器已登入的其他帳號
    try {
        Start-Process "msedge.exe" -ArgumentList "-inprivate", "`"$script:TokenLoginUrl`"" -ErrorAction Stop
    } catch {
        Write-Host "  無法自動開啟 Edge，請用瀏覽器的無痕視窗開啟以下網址:" -ForegroundColor Yellow
    }
    Write-Host "  $script:TokenLoginUrl" -ForegroundColor Gray
}

# ==========================================
# 選單: 取得並保存 Token
# ==========================================
function Update-AccountToken {
    param($Account)
    Write-Host ""
    Write-Host "更新「$($Account.DisplayName)」的 Token" -ForegroundColor Cyan
    Write-Host "  1. 在開啟的瀏覽器登入這個帳號（有驗證器就照常確認）"
    Write-Host "  2. 登入後會出現無法連線的錯誤頁，這是正常的"
    Write-Host "  3. 複製那一頁網址列的完整網址，再回到這裡"
    Write-Host "  ⚠ 這個網址等同登入憑證，不要貼給任何人" -ForegroundColor Yellow
    Write-Host ""
    Open-LoginPage
    Write-Host ""
    Read-Host "複製網址後，按 Enter 繼續" | Out-Null

    $Token = Get-TokenFromText (Get-Clipboard -Raw)
    if ($Token) {
        Set-Clipboard -Value " "   # 清掉剪貼簿，避免之後不小心貼出去
    } else {
        Write-Host "剪貼簿裡沒有 Token 網址，請直接貼上（畫面不會顯示內容）" -ForegroundColor Yellow
        $Token = Get-TokenFromText (Read-HiddenText "貼上網址")
    }
    if (-not $Token) {
        Write-Host "[錯誤] 格式不正確，網址裡應該有 ?ST=。沒有儲存任何資料" -ForegroundColor Red
        Write-Log "更新 Token 失敗：格式不正確" "WARNING"
        return $false
    }
    if (-not (Save-Secret "token" $Account.Username $Token)) { return $false }

    Write-Host "✓ Token 已加密保存" -ForegroundColor Green
    Write-Log "已更新 Token - $($Account.DisplayName)" "SUCCESS"
    if ((Get-LoginMethod $Account) -ne "Token") {
        $Answer = Read-Host "要讓這個帳號以後都用 Token 登入嗎？(Y/N)"
        if ($Answer -match '^[Yy]' -and (Set-IniValue -Path $ConfigPath -Section $Account.Section -Key "LoginMethod" -Value "Token")) {
            $Account.LoginMethod = "Token"
            Write-Host "✓ 已改用 Token 登入" -ForegroundColor Green
        }
    }
    return $true
}
