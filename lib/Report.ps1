# ==========================================
# 診斷報告：回報問題用，不包含帳號、密碼、Token、顯示名稱與 Windows 用戶名
# ==========================================
function Hide-PersonalText {
    param([string]$Text)
    $Text = $Text -replace '[a-zA-Z0-9._%+*-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}', '<email>'
    $Names = @()
    for ($i = 0; $i -lt $Accounts.Count; $i++) {
        $Names += @{ Text = $Accounts[$i].Username; New = "<帳號$($i + 1)>" }
        $Names += @{ Text = $Accounts[$i].DisplayName; New = "<帳號$($i + 1)>" }
        $Names += @{ Text = $Accounts[$i].WindowsUser; New = "<Windows用戶>" }
    }
    foreach ($Group in $Groups) { $Names += @{ Text = $Group.DisplayName; New = "<群組>" } }
    $Names += @{ Text = $env:USERNAME; New = "<Windows用戶>" }
    $Names += @{ Text = (Split-Path -Leaf $env:USERPROFILE); New = "<Windows用戶>" }
    $Names += @{ Text = $env:COMPUTERNAME; New = "<電腦>" }
    # 先換長的，避免短名稱破壞長名稱
    foreach ($Name in $Names | Where-Object { $_.Text } | Sort-Object { $_.Text.Length } -Descending) {
        $Text = [regex]::Replace($Text, [regex]::Escape($Name.Text), $Name.New.Replace('$', '$$'), "IgnoreCase")
    }
    return $Text
}

function New-DiagnosticReport {
    $OS = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $Handle = Get-Item -LiteralPath $HandleExePath -ErrorAction SilentlyContinue
    $Lines = @(
        "D2R 多開啟動器 診斷報告"
        "版本: $($script:Version)"
        "時間: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        "Windows: $($OS.Caption) $($OS.Version) $($OS.OSArchitecture)"
        "PowerShell: $($PSVersionTable.PSVersion)，語言模式: $($ExecutionContext.SessionState.LanguageMode)，語系: $((Get-Culture).Name)"
        "handle64: $(if ($Handle) { "$($Handle.VersionInfo.FileVersion)，簽章: $((Get-AuthenticodeSignature $Handle.FullName).Status)" } else { '找不到' })"
        "執行中的 D2R: $(@(Get-Process -Name "D2R" -ErrorAction SilentlyContinue).Count) 個"
        ""
        "--- 帳號（共 $($Accounts.Count) 個，無效 $($script:InvalidAccounts.Count) 個）---"
    )
    for ($i = 0; $i -lt $Accounts.Count; $i++) {
        $A = $Accounts[$i]
        $GameState = if (Test-Path -LiteralPath $A.D2RGamePath -PathType Leaf) { "存在，$((Get-Item -LiteralPath $A.D2RGamePath).VersionInfo.FileVersion)" } else { "找不到" }
        $TokenAge = Get-SecretAge "token" $A.Username
        $Lines += "帳號$($i + 1): 伺服器=$($A.Server) 登入=$(Get-LoginMethod $A) 有密碼=$([bool]$A.Password) Token=$(if ($null -ne $TokenAge) { "$TokenAge 天前" } else { '無' }) 其他Windows用戶=$([bool]$A.WindowsUser) 遊戲=$GameState"
        $Lines += "       參數: $($A.LaunchArgs)"
    }
    $Lines += "視窗大小: $(if ($script:WindowRule) { "會玩的帳號 $($script:WindowRule.Main -join ',') = $($script:WindowRule.MainSize)，其他 = $($script:WindowRule.OtherSize)" } else { '沒有設定' })"
    $Lines += "", "--- 設定檢查 ---"
    $Problems = @(Get-ConfigProblems)
    $Lines += $(if ($Problems) { $Problems } else { "沒有問題" })
    $Lines += "", "--- 今天的日誌（最後 200 行）---"
    $LogFile = Join-Path $LogDir "D2R_Launch_$(Get-Date -Format 'yyyyMMdd').log"
    if (Test-Path -LiteralPath $LogFile) { $Lines += Get-Content -LiteralPath $LogFile -Encoding UTF8 -Tail 200 }

    $ReportPath = Join-Path $LogDir "D2R_Report_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
    [IO.File]::WriteAllText($ReportPath, (Hide-PersonalText ($Lines -join "`r`n")), (New-Object Text.UTF8Encoding $true))
    Write-Host ""
    Write-Host "✓ 已產生診斷報告: $ReportPath" -ForegroundColor Green
    Write-Host "  帳號、名稱與 Windows 用戶名已遮蔽；貼出前仍請自己看過一遍" -ForegroundColor Yellow
    Write-Log "已產生診斷報告" "INFO"
}
