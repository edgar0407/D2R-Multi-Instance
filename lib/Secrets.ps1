# ==========================================
# 密碼與 Token 的保存
# 使用 PowerShell 內建的 Windows 加密 (DPAPI)，存在 secrets.json
# 只有同一台電腦、同一個 Windows 帳號才能解密
# ==========================================
$script:SecretFile = Join-Path $ScriptDir "secrets.json"
$script:TokenWarnDays = 25   # Token 超過這個天數就提醒更新
$script:SecretKinds = @{ password = "遊戲密碼"; token = "登入 Token"; windows = "Windows 密碼" }

# 名稱由程式指定: <類型>/<帳號 email 或 Windows 用戶名>
function Get-SecretName {
    param([string]$Kind, [string]$Id)
    return "$Kind/$($Id.Trim().ToLowerInvariant())"
}

# 回傳所有資料；檔案損壞時擲出例外，避免把舊資料蓋掉
function Read-SecretFile {
    $Items = @{}
    if (Test-Path -LiteralPath $script:SecretFile) {
        $Data = [IO.File]::ReadAllText($script:SecretFile) | ConvertFrom-Json -ErrorAction Stop
        foreach ($Property in $Data.PSObject.Properties) { $Items[$Property.Name] = $Property.Value }
    }
    return $Items
}

function Write-SecretFile {
    param([hashtable]$Items)
    $Ordered = [ordered]@{}
    foreach ($Name in $Items.Keys | Sort-Object) { $Ordered[$Name] = $Items[$Name] }
    return (Write-ConfigText -Path $script:SecretFile -Text ($Ordered | ConvertTo-Json) -Encoding (New-Object Text.UTF8Encoding $false))
}

function Get-Secret {
    param([string]$Kind, [string]$Id)
    try {
        $Item = (Read-SecretFile)[(Get-SecretName $Kind $Id)]
        if (-not $Item) { return $null }
        $Secure = ConvertTo-SecureString $Item.Data -ErrorAction Stop
        return (New-Object Management.Automation.PSCredential("x", $Secure)).GetNetworkCredential().Password
    } catch {
        Write-Host "  [錯誤] 無法解密$($script:SecretKinds[$Kind])。如果換過電腦、Windows 帳號或重灌，請重新輸入" -ForegroundColor Red
        return $null
    }
}

# 儲存後立即讀回比對，回傳是否成功
function Save-Secret {
    param([string]$Kind, [string]$Id, [string]$Value)
    try {
        $Items = Read-SecretFile
        $Data = ConvertTo-SecureString $Value -AsPlainText -Force | ConvertFrom-SecureString -ErrorAction Stop
        $Items[(Get-SecretName $Kind $Id)] = [pscustomobject]@{ Saved = (Get-Date).ToString("yyyy-MM-dd"); Data = $Data }
        if ((Write-SecretFile $Items) -and (Get-Secret $Kind $Id) -ceq $Value) { return $true }
    } catch {
        Write-Host "  [錯誤] $($_.Exception.Message)" -ForegroundColor Red
    }
    Write-Host "  [錯誤] 無法保存$($script:SecretKinds[$Kind])，請檢查 secrets.json 是否損壞或無法寫入" -ForegroundColor Red
    return $false
}

# 回傳儲存至今的天數；沒有這筆資料時回傳 $null
function Get-SecretAge {
    param([string]$Kind, [string]$Id)
    try {
        $Item = (Read-SecretFile)[(Get-SecretName $Kind $Id)]
        if ($Item) { return [int]((Get-Date).Date - [datetime]::ParseExact($Item.Saved, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)).TotalDays }
    } catch { }
    return $null
}

# ==========================================
# 將 config.ini 的明文密碼加密保存
# 確認存得進去、讀得回來，才清掉設定檔裡的明文
# ==========================================
function Protect-ConfigSecrets {
    param([hashtable]$Config, [string]$Path)

    $Pending = @()
    foreach ($Section in @($Config.Keys | Where-Object { $_ -match '^Account\d+$' } | Sort-Object)) {
        $Username = $Config[$Section]["Username"]
        if ([string]::IsNullOrWhiteSpace($Username) -or $Username -match '@example\.com$') { continue }
        foreach ($Item in @(@("Password", "password", $Username), @("WindowsPassword", "windows", $Config[$Section]["WindowsUser"]))) {
            $Value = $Config[$Section][$Item[0]]
            # 「空白 + #」可能是誤寫的註解，先保留，由設定檢查提醒使用者
            if ([string]::IsNullOrWhiteSpace($Value) -or [string]::IsNullOrWhiteSpace($Item[2]) -or $Value -match '\s#') { continue }
            $Pending += @{ Section = $Section; Key = $Item[0]; Kind = $Item[1]; Id = $Item[2]; Value = $Value }
        }
    }
    if ($Pending.Count -eq 0) { return }
    if (-not (Read-ConfigText $Path)) {
        Write-Host "⚠ config.ini 不是 UTF-8 編碼，無法自動加密密碼，請用記事本另存為 UTF-8" -ForegroundColor Yellow
        return
    }

    $Moved = 0
    foreach ($Item in $Pending) {
        if (-not (Save-Secret $Item.Kind $Item.Id $Item.Value)) { break }
        if (-not (Set-IniValue -Path $Path -Section $Item.Section -Key $Item.Key -Value "")) { break }
        $Config[$Item.Section][$Item.Key] = ""
        $Moved++
    }
    if ($Moved -lt $Pending.Count) {
        $Message = "還有 $($Pending.Count - $Moved) 筆密碼沒有加密，仍以明文留在 config.ini"
        Write-Host "⚠ $Message。不影響登入，下次啟動會再試" -ForegroundColor Yellow
        $script:StartupErrors += $Message
    } else {
        Write-Host "✓ 已將 $Moved 筆密碼加密保存到 secrets.json，config.ini 不再保留明文" -ForegroundColor Green
        Write-Host "  （要改密碼時，直接在 config.ini 填新密碼，下次啟動會自動加密）" -ForegroundColor Gray
    }
}

# ==========================================
# 選單: 查看與刪除已保存的密碼、Token
# ==========================================
function Show-SecretMenu {
    try { $All = Read-SecretFile } catch {
        Write-Host "[錯誤] secrets.json 已損壞。刪除這個檔案後，重新輸入密碼即可" -ForegroundColor Red
        return
    }
    $Names = @($All.Keys | Sort-Object)
    Write-Host ""
    Write-Host "已加密保存的資料:" -ForegroundColor Cyan
    if ($Names.Count -eq 0) {
        Write-Host "  沒有任何資料" -ForegroundColor Gray
        return
    }
    for ($i = 0; $i -lt $Names.Count; $i++) {
        $Kind, $Id = $Names[$i] -split '/', 2
        Write-Host "  [$($i + 1)] $($script:SecretKinds[$Kind]) - $Id（$($All[$Names[$i]].Saved) 儲存）"
    }
    Write-Host ""
    Write-Host "要刪除嗎？" -ForegroundColor Cyan
    Write-Host "  輸入編號（例如 1）  只刪除那一筆"
    Write-Host "  輸入大寫 ALL        刪除上面全部"
    Write-Host "  直接按 Enter        不刪除，返回選單"
    Write-Host ""
    Write-Host "只會刪除這台電腦保存的資料，不影響你的遊戲帳號。" -ForegroundColor Gray
    Write-Host "刪除後，要重新輸入密碼（選單 [N]）或取得 Token（選單 [T]），才能再用啟動器登入。" -ForegroundColor Yellow
    Write-Host ""
    $Choice = (Read-Host "請輸入").Trim()

    $Targets = @()
    if ($Choice -ceq "ALL") {
        $Targets = $Names
    } elseif ($Choice -match '^\d{1,4}$' -and [int]$Choice -ge 1 -and [int]$Choice -le $Names.Count) {
        $Targets = @($Names[[int]$Choice - 1])
    }
    if ($Targets.Count -eq 0) {
        Write-Host "沒有刪除任何資料" -ForegroundColor Gray
        return
    }
    foreach ($Name in $Targets) {
        $All.Remove($Name)
        foreach ($Account in $Accounts) {
            if ($Name -eq (Get-SecretName "password" $Account.Username)) { $Account.Password = "" }
            if ($Account.WindowsUser -and $Name -eq (Get-SecretName "windows" $Account.WindowsUser)) { $Account.WindowsPassword = "" }
        }
    }
    if (Write-SecretFile $All) {
        Write-Host "✓ 已刪除 $($Targets.Count) 筆" -ForegroundColor Green
        Write-Log "已刪除 $($Targets.Count) 筆保存的密碼或 Token" "INFO"
    }
}
