# ==========================================
# Token 登入：支援有綁驗證器的帳號
# 做法參考 Diablo2RLoader (MIT License, Copyright (c) 2023 shupershuff)
# https://github.com/shupershuff/Diablo2RLoader
# ==========================================
$script:TokenRegistryPath = "HKCU:\SOFTWARE\Blizzard Entertainment\Battle.net\Launch Options\OSI"
$script:TokenLoginUrl = "https://us.battle.net/login/en/?externalChallenge=login&app=OSI"
$script:TokenWaitSeconds = 180   # 等待上一個遊戲登入的上限
$script:LoginPort = 1119         # 遊戲登入後，會一直保持和暴雪這個連接埠的連線
$script:LoginStableSeconds = 3   # 連線要維持這麼久才算登入；登入失敗時不到 1 秒就會斷線
$script:ManualWaitSeconds = 60   # 等這麼久還沒偵測到，才開放手動繼續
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

function Test-GameConnected {
    param([int]$ProcessID)
    return [bool](Get-NetTCPConnection -OwningProcess $ProcessID -RemotePort $script:LoginPort -State Established -ErrorAction SilentlyContinue)
}

function Set-PendingToken {
    param([int]$ProcessID, [string]$DisplayName)
    $script:PendingToken = @{ ProcessID = $ProcessID; DisplayName = $DisplayName }
}

# 是否按下 Enter；輸入被重新導向時無法偵測，視為沒有按
function Test-EnterPressed {
    try {
        while ([Console]::KeyAvailable) { if ([Console]::ReadKey($true).Key -eq "Enter") { return $true } }
    } catch { }
    return $false
}

# 同時只能放一個 Token，要等上一個遊戲登入後才能啟動下一個；回傳是否可以繼續
function Wait-PendingToken {
    if (-not $script:PendingToken) { return $true }
    $Pending = $script:PendingToken
    $Timer = [Diagnostics.Stopwatch]::StartNew()
    $ConnectedAt = $null
    $Shown = $false; $ManualShown = $false
    while ($true) {
        if (-not (Get-Process -Id $Pending.ProcessID -ErrorAction SilentlyContinue)) {
            Write-Log "上一個 Token 遊戲已關閉，不需要等待 - $($Pending.DisplayName)" "INFO"
            break
        }
        $Elapsed = $Timer.Elapsed.TotalSeconds
        if (-not (Test-GameConnected $Pending.ProcessID)) {
            $ConnectedAt = $null
        } elseif ($null -eq $ConnectedAt) {
            $ConnectedAt = $Elapsed
        } elseif ($Elapsed - $ConnectedAt -ge $script:LoginStableSeconds) {
            Write-Host "  [成功] $($Pending.DisplayName) 已登入" -ForegroundColor Green
            Write-Log "上一個 Token 遊戲已登入，等了 $([int]$Elapsed) 秒 - $($Pending.DisplayName)" "SUCCESS"
            break
        }
        if (-not $Shown -and $null -eq $ConnectedAt) {
            Write-Host "  [等待] 「$($Pending.DisplayName)」還沒登入，請到它的遊戲視窗按任意鍵，進到角色畫面" -ForegroundColor Yellow
            Write-Host "         登入後會自動繼續，不用回來按任何鍵（最多等 $script:TokenWaitSeconds 秒）" -ForegroundColor Yellow
            $Shown = $true
        }
        if ($Elapsed -ge $script:ManualWaitSeconds) {
            $Pressed = Test-EnterPressed
            if (-not $ManualShown) {
                Write-Host "  [提示] 如果「$($Pending.DisplayName)」已經看到角色畫面，請按 Enter 繼續；還沒看到就不要按" -ForegroundColor Yellow
                $ManualShown = $true
            } elseif ($Pressed) {
                Write-Log "使用者按 Enter 繼續，等了 $([int]$Elapsed) 秒 - $($Pending.DisplayName)" "INFO"
                break
            }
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

# ==========================================
# 選單: 取得並保存 Token
# ==========================================
function Update-AccountToken {
    param($Account)
    Write-Host ""
    Write-Host "===== 取得 Token：$($Account.DisplayName) =====" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  步驟 1  打開 Chrome 或 Edge，按 Ctrl+Shift+N 開啟無痕視窗"
    Write-Host "  步驟 2  複製下面的網址（用滑鼠選取後按 Enter），貼到無痕視窗開啟"
    Write-Host "          $script:TokenLoginUrl" -ForegroundColor Cyan
    Write-Host "  步驟 3  登入 $(Mask-Email $Account.Username)，有驗證器或 email 驗證就照常確認"
    Write-Host "  步驟 4  看到「無法連線」的錯誤頁，就是登入成功了"
    Write-Host "  步驟 5  複製網址列的整串網址（http://localhost 開頭，最後是 =）"
    Write-Host "  步驟 6  回到這裡，按 Ctrl+V 貼上，再按 Enter"
    Write-Host ""
    Write-Host "⚠ 請確認登入的是上面這個帳號，啟動器無法檢查有沒有登錯" -ForegroundColor Yellow
    Write-Host "⚠ 拿到這串網址的人可以登入你的帳號，不要傳給別人，也不要截圖" -ForegroundColor Yellow
    Write-Host ""

    $Text = Read-HiddenText "貼上網址（貼上後畫面不會顯示網址；直接按 Enter 取消）"
    if (-not $Text) {
        Write-Host "已取消，沒有變更任何資料" -ForegroundColor Gray
        return $false
    }
    # 隱藏輸入時，Ctrl+V 可能只送出控制字元 (0x16) 而沒有貼上，這時改讀剪貼簿
    if ($Text.Contains([string][char]0x16)) { $Text = Get-Clipboard -Raw }
    $Token = Get-TokenFromText $Text
    if ($Token -and (Get-TokenFromText (Get-Clipboard -Raw)) -ceq $Token) {
        Set-Clipboard -Value " "   # 清掉剪貼簿，避免之後不小心貼出去
    }
    if (-not $Token) {
        Write-Host "[錯誤] 這不是登入後的網址，裡面應該有 ?ST=。請重新操作一次，原本的資料沒有變更" -ForegroundColor Red
        Write-Log "更新 Token 失敗：格式不正確" "WARNING"
        return $false
    }
    if (-not (Save-Secret "token" $Account.Username $Token)) { return $false }

    Write-Host "✓ 「$($Account.DisplayName)」的 Token 已加密保存" -ForegroundColor Green
    Write-Log "已更新 Token - $($Account.DisplayName)" "SUCCESS"
    if ((Get-LoginMethod $Account) -ne "Token") {
        $Answer = Read-Host "以後都用 Token 登入這個帳號嗎？(Y/N)"
        if ($Answer -match '^[Yy]' -and (Set-IniValue -Path $ConfigPath -Section $Account.Section -Key "LoginMethod" -Value "Token")) {
            $Account.LoginMethod = "Token"
            Write-Host "✓ 以後會用 Token 登入" -ForegroundColor Green
        }
    }
    return $true
}
