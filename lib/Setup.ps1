# ==========================================
# 設定檔編輯與設定精靈
# ==========================================
# 讀取設定檔並保留編碼；不是 UTF-8 時回傳 $null，避免改寫後中文損壞
function Read-ConfigText {
    param([string]$Path)
    $Bytes = [IO.File]::ReadAllBytes($Path)
    $HasBom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    try {
        $Text = (New-Object Text.UTF8Encoding($false, $true)).GetString($Bytes, $(if ($HasBom) { 3 } else { 0 }), $Bytes.Length - $(if ($HasBom) { 3 } else { 0 }))
        return @{ Text = $Text; Encoding = New-Object Text.UTF8Encoding($HasBom) }
    } catch {
        return $null
    }
}

$script:StartupErrors = @()   # 日誌功能載入前發生的錯誤，稍後補寫進日誌

# 先寫到暫存檔再替換，中途失敗也不會弄壞原本的檔案
# 防毒軟體或編輯器可能短暫鎖住檔案，所以最多重試約 5 秒
function Write-ConfigText {
    param([string]$Path, [string]$Text, [Text.Encoding]$Encoding)
    $Temp = "$Path.new"
    $Timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            [IO.File]::WriteAllText($Temp, $Text, $Encoding)
            if (Test-Path -LiteralPath $Path) {
                [IO.File]::Replace($Temp, $Path, [NullString]::Value)
            } else {
                [IO.File]::Move($Temp, $Path)
            }
            return $true
        } catch {
            $Reason = $_.Exception.GetBaseException().Message
            if ($Timer.Elapsed.TotalSeconds -lt 5) { Start-Sleep -Milliseconds 200; continue }
        }
        $Message = "無法寫入 $(Split-Path -Leaf $Path): $Reason"
        Write-Host "  [錯誤] $Message" -ForegroundColor Red
        $script:StartupErrors += $Message
        # 原本的檔案還在時才刪暫存檔，避免兩份都沒有
        if ((Test-Path -LiteralPath $Path) -and (Test-Path -LiteralPath $Temp)) { Remove-Item -LiteralPath $Temp -Force -ErrorAction SilentlyContinue }
        return $false
    }
}

# 修改單一設定值，其他內容與註解保持不變；區段不存在時加在檔案最後
function Set-IniValue {
    param([string]$Path, [string]$Section, [string]$Key, [string]$Value)
    $File = Read-ConfigText $Path
    if (-not $File) {
        Write-Host "  [錯誤] config.ini 不是 UTF-8 編碼，無法自動修改，請用記事本另存為 UTF-8" -ForegroundColor Red
        return $false
    }
    $NewLine = if ($File.Text.Contains("`r`n") -or -not $File.Text.Contains("`n")) { "`r`n" } else { "`n" }
    $Lines = New-Object Collections.Generic.List[string]
    $Lines.AddRange([string[]]($File.Text -split "`r?`n"))

    $Current = ""; $InsertAt = -1; $Found = $false
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $Line = $Lines[$i].Trim()
        if ($Line -match '^\[([^\]]+)\]\s*(#.*)?$') {
            $Current = $Matches[1]
            if ($Current -eq $Section) { $InsertAt = $i + 1 }
        } elseif ($Current -eq $Section -and $Line -and $Line -notmatch '^[#;]' -and $Line -match '^(.+?)\s*=') {
            $InsertAt = $i + 1
            if ($Matches[1].Trim() -eq $Key) { $Lines[$i] = "$Key=$Value"; $Found = $true }
        }
    }
    if (-not $Found) {
        if ($InsertAt -ge 0) {
            $Lines.Insert($InsertAt, "$Key=$Value")
        } else {
            while ($Lines.Count -gt 0 -and -not $Lines[$Lines.Count - 1].Trim()) { $Lines.RemoveAt($Lines.Count - 1) }
            if ($Lines.Count -gt 0) { $Lines.Add("") }
            $Lines.Add("[$Section]"); $Lines.Add("$Key=$Value"); $Lines.Add("")
        }
    }
    return (Write-ConfigText -Path $Path -Text ($Lines -join $NewLine) -Encoding $File.Encoding)
}

function Read-HiddenText {
    param([string]$Prompt)
    $Secure = Read-Host $Prompt -AsSecureString
    return (New-Object Management.Automation.PSCredential("x", $Secure)).GetNetworkCredential().Password
}

function Find-D2RGame {
    $Folders = @()
    foreach ($Key in "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*", "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*") {
        $Folders += Get-ItemProperty $Key -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like "Diablo II*Resurrected*" -and $_.InstallLocation } | ForEach-Object { $_.InstallLocation }
    }
    foreach ($Drive in [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq "Fixed" -and $_.IsReady }) {
        foreach ($Sub in "", "Program Files (x86)\", "Program Files\", "Games\", "Program Files (x86)\Battle.net\Games\", "Program Files (x86)\Steam\steamapps\common\", "SteamLibrary\steamapps\common\") {
            $Folders += "$($Drive.Name)$($Sub)Diablo II Resurrected"
        }
    }
    foreach ($Folder in $Folders) {
        $Path = Join-Path $Folder "D2R.exe"
        if (Test-Path -LiteralPath $Path -PathType Leaf) { return $Path }
    }
}

# 從微軟下載 handle64.exe，確認是微軟簽署才安裝
function Install-HandleTool {
    param([string]$Destination)
    $Work = Join-Path ([IO.Path]::GetTempPath()) "D2R-Handle-$PID"
    try {
        Write-Host "  正在從微軟網站下載 handle64.exe..." -ForegroundColor White
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = "SilentlyContinue"
        New-Item -ItemType Directory -Path $Work -Force -ErrorAction Stop | Out-Null
        Invoke-WebRequest "https://download.sysinternals.com/files/Handle.zip" -OutFile "$Work\Handle.zip" -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        Expand-Archive "$Work\Handle.zip" "$Work\files" -Force -ErrorAction Stop
        $Signature = Get-AuthenticodeSignature "$Work\files\handle64.exe"
        if ($Signature.Status -ne "Valid" -or $Signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            throw "簽章檢查沒有通過 ($($Signature.Status))"
        }
        New-Item -ItemType Directory -Path (Split-Path -Parent $Destination) -Force -ErrorAction Stop | Out-Null
        Copy-Item "$Work\files\handle64.exe" $Destination -Force -ErrorAction Stop
        Write-Host "✓ 已安裝 handle64.exe（微軟簽章有效）" -ForegroundColor Green
        return $true
    } catch {
        Write-Host "  [錯誤] 無法安裝 handle64.exe: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "  請自行下載: https://learn.microsoft.com/sysinternals/downloads/handle" -ForegroundColor Yellow
        return $false
    } finally {
        Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 新增帳號，或更新既有帳號的密碼；回傳是否有變更
function Add-AccountInteractive {
    param([string]$Path)
    $Config = Read-IniFile -FilePath $Path
    $Username = (Read-Host "帳號 email（直接按 Enter 結束）").Trim()
    if (-not $Username) { return $false }
    if ($Username -notmatch '^\S+@\S+\.\S+$') { Write-Host "[錯誤] 這不是 email，沒有儲存" -ForegroundColor Red; return $false }

    $Password = Read-HiddenText "密碼（不會顯示；只用 Token 登入可直接按 Enter）"
    if ($Password -and -not (Save-Secret "password" $Username $Password)) { return $false }

    $Section = $Config.Keys | Where-Object { $_ -match '^Account\d+$' -and "$($Config[$_]['Username'])".Trim() -eq $Username } | Select-Object -First 1
    if ($Section) {
        # 清掉設定檔裡的舊明文，否則下次啟動會蓋掉新密碼
        if ($Password -and -not (Set-IniValue $Path $Section "Password" "")) { return $false }
        Write-Host "✓ 已更新 [$Section]" -ForegroundColor Green
        return $true
    }

    $DisplayName = (Read-Host "顯示名稱（直接按 Enter 使用 email）").Trim()
    $Server = ""
    while ($Server -notmatch '^(us|eu|kr)$') { $Server = (Read-Host "伺服器 us / eu / kr（直接按 Enter 使用 kr）").Trim().ToLower(); if (-not $Server) { $Server = "kr" } }
    $Numbers = @($Config.Keys | Where-Object { $_ -match '^Account(\d+)$' } | ForEach-Object { [int]($_ -replace 'Account', '') })
    $Section = "Account$(1 + ($Numbers + 0 | Measure-Object -Maximum).Maximum)"
    foreach ($Item in @(@("Username", $Username), @("Password", ""), @("DisplayName", $DisplayName), @("Server", $Server), @("LoginMethod", $(if ($Password) { "Password" } else { "Token" })))) {
        if (-not (Set-IniValue $Path $Section $Item[0] $Item[1])) { return $false }
    }
    Write-Host "✓ 已新增 [$Section]" -ForegroundColor Green
    if (-not $Password) { Write-Host "  還要在選單按 [T] 取得 Token 才能登入" -ForegroundColor Yellow }
    return $true
}

# 第一次使用：建立 config.ini，回傳是否完成
function Start-SetupWizard {
    param([string]$Path)
    Write-Host ""
    Write-Host "========== 第一次設定 ==========" -ForegroundColor Cyan
    Write-Host "會建立 config.ini。密碼會加密保存，不會以明文寫進檔案。"
    Write-Host ""

    $Game = Find-D2RGame
    if ($Game) { Write-Host "✓ 找到遊戲: $Game" -ForegroundColor Green }
    while (-not $Game) {
        $Answer = (Read-Host "找不到遊戲，請輸入 D2R.exe 的完整路徑（直接按 Enter 取消）").Trim().Trim('"')
        if (-not $Answer) { return $false }
        if ((Split-Path -Leaf $Answer) -eq "D2R.exe" -and (Test-Path -LiteralPath $Answer -PathType Leaf)) { $Game = $Answer } else { Write-Host "找不到這個檔案" -ForegroundColor Red }
    }

    $Text = @"
# D2R 多開啟動器設定檔（由設定精靈建立）
# 註解請寫在獨立一行；完整說明請看 config.ini.sample

[Paths]
HandleExePath=Handle\handle64.exe
TempFilePath=Handle\handles_temp.txt

[General]
DefaultD2RGamePath=$Game
DefaultServer=kr
DefaultLaunchArgs=-w
"@
    if (-not (Write-ConfigText $Path (($Text -replace "`r?`n", "`r`n") + "`r`n") (New-Object Text.UTF8Encoding $false))) { return $false }

    $Count = 0
    Write-Host ""
    Write-Host "接著輸入帳號，可以一次輸入多個" -ForegroundColor Cyan
    while (Add-AccountInteractive $Path) { $Count++; Write-Host "" }
    if ($Count -eq 0) {
        Remove-Item -LiteralPath $Path -Force
        Write-Host "沒有輸入帳號，已取消設定" -ForegroundColor Yellow
        return $false
    }
    if ($Count -gt 1) {
        Set-IniValue $Path "Group1" "DisplayName" "全部帳號" | Out-Null
        Set-IniValue $Path "Group1" "Accounts" ((1..$Count) -join ",") | Out-Null
    }
    Write-Host "✓ 設定完成" -ForegroundColor Green
    return $true
}
