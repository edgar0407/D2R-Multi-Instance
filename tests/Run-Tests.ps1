# ==========================================
# 回歸測試：不需要遊戲、管理員權限或真實帳號
# 執行: powershell -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
# 全部通過時退出代碼為 0，否則為 1
# 每個測試對應的 bug 請看 tests\BUGS.md
# ==========================================
param([switch]$KeepFiles)   # 保留暫存檔，方便查問題

# 啟動器使用 Windows 內建的 PowerShell 5.1，因此必須用同一版本測試
if ($PSVersionTable.PSVersion.Major -ne 5) {
    & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -KeepFiles:$KeepFiles
    exit $LASTEXITCODE
}

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Root = Split-Path -Parent $PSScriptRoot
$Launcher = Join-Path $Root "D2R_Launcher.ps1"
$Work = Join-Path ([IO.Path]::GetTempPath()) "D2R-Tests-$PID"
$Utf8 = New-Object Text.UTF8Encoding $false
$Utf8Bom = New-Object Text.UTF8Encoding $true
$script:Failed = 0
$script:Passed = 0

function Assert {
    param([string]$Name, [bool]$Ok, [string]$Detail = "")
    if ($Ok) {
        $script:Passed++
        Write-Host "  [通過] $Name" -ForegroundColor Green
    } else {
        $script:Failed++
        Write-Host "  [失敗] $Name  $Detail" -ForegroundColor Red
    }
}

$OS = Get-CimInstance Win32_OperatingSystem
Write-Host "$($OS.Caption) $($OS.Version) $($OS.OSArchitecture)、PowerShell $($PSVersionTable.PSVersion)、語系 $((Get-Culture).Name)"

# ==========================================
Write-Host "`n一、檔案檢查"
# ==========================================
$Code = [IO.File]::ReadAllText($Launcher)
$Tokens = $null; $ParseErrors = $null
$Ast = [Management.Automation.Language.Parser]::ParseFile($Launcher, [ref]$Tokens, [ref]$ParseErrors)
Assert "B01 主程式在 PowerShell 5.1 沒有語法錯誤" ($ParseErrors.Count -eq 0) "$ParseErrors"

$Bytes = [IO.File]::ReadAllBytes($Launcher)
Assert "B02 主程式是 UTF-8 with BOM" ($Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)

$Version = [regex]::Match($Code, '\$script:Version = "(.+?)"').Groups[1].Value
Assert "B04 主程式開頭的版本號一致" ($Code.Contains("# 版本: $Version"))
foreach ($Bat in "D2R_Launcher.bat", "D2R_Launcher_Debug.bat") {
    $BatBytes = [IO.File]::ReadAllBytes((Join-Path $Root $Bat))
    Assert "B03 $Bat 只有 ASCII 字元" (@($BatBytes | Where-Object { $_ -gt 127 }).Count -eq 0)
    $BatVersions = @([regex]::Matches([Text.Encoding]::ASCII.GetString($BatBytes), 'v\d+\.\d+\.\d+') | ForEach-Object { $_.Value } | Select-Object -Unique)
    Assert "B04 $Bat 的版本號與主程式相同" ($BatVersions.Count -eq 1 -and $BatVersions[0] -eq $Version) "$BatVersions / $Version"
}

foreach ($Doc in @(@("README.md", '^# .+\((v[\d.]+)\)'), @("CHANGELOG.md", '(?m)^## \[(v[\d.]+)\]'), @("CLAUDE.md", '當前版本\*\*: (v[\d.]+)'))) {
    $DocVersion = [regex]::Match([IO.File]::ReadAllText((Join-Path $Root $Doc[0])), $Doc[1]).Groups[1].Value
    Assert "B04 $($Doc[0]) 的版本號與主程式相同" ($DocVersion -eq $Version) "$DocVersion / $Version"
}

# 主程式改了卻沿用已發布的版本號，使用者會分不出新舊版
if ((Test-Path (Join-Path $Root ".git")) -and (Get-Command git -ErrorAction SilentlyContinue)) {
    $Released = [bool](git -C $Root tag --list $Version)
    if ($Released) { git -C $Root diff --quiet $Version -- D2R_Launcher.ps1 }
    Assert "B13 主程式修改後有更新版本號" (-not $Released -or $LASTEXITCODE -eq 0) "$Version 已經發布，但主程式內容不同，請更新版本號"
} else {
    Write-Host "  [略過] B13 需要 git 才能比對已發布的版本" -ForegroundColor Yellow
}

# 範例裡的行尾註解會誤導使用者照抄
$Sample = [IO.File]::ReadAllText((Join-Path $Root "config.ini.sample"))
$ReadmeIni = @([regex]::Matches([IO.File]::ReadAllText((Join-Path $Root "README.md")), '(?s)```ini\r?\n(.*?)```') | ForEach-Object { $_.Groups[1].Value }) -join "`n"
foreach ($Doc in @(@("config.ini.sample", $Sample), @("README.md", $ReadmeIni))) {
    $Bad = @($Doc[1] -split "`r?`n" | Where-Object { $_ -match '^\s*[^#;\s][^=]*=.*\s#' })
    Assert "B05 $($Doc[0]) 的範例沒有行尾註解" ($Doc[1].Length -gt 0 -and $Bad.Count -eq 0) "$Bad"
}

# Windows 11 已移除 wmic；家用版沒有 lusrmgr、gpedit；其餘是 PowerShell 6 以上才有的功能
$Forbidden = 'wmic|lusrmgr|gpedit|secpol|Get-LocalUser|Get-WmiObject|pwsh|ForEach-Object\s+-Parallel|-AsHashtable|Test-Json|-SkipCertificateCheck'
$CodeOnly = ($Tokens | Where-Object { $_.Kind -ne 'Comment' } | ForEach-Object { $_.Text }) -join ' '
$Hit = [regex]::Match($CodeOnly, $Forbidden)
Assert "C01 沒有使用部分 Windows 版本缺少的功能" (-not $Hit.Success) $Hit.Value
$ScriptReplace = $Ast.FindAll({ param($Node) $Node -is [Management.Automation.Language.BinaryExpressionAst] -and "$($Node.Operator)" -match 'replace' -and $Node.Right.Extent.Text -match '\{\s*param' }, $true)
Assert "C02 沒有使用 -replace 搭配 script block（5.1 不支援）" ($ScriptReplace.Count -eq 0)

# ==========================================
Write-Host "`n二、函數檢查"
# ==========================================
foreach ($Name in "Mask-Email", "Remove-InlineComment", "ConvertTo-QuotedArgument") {
    $Function = $Ast.Find({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $Name }, $true)
    . ([scriptblock]::Create($Function.Extent.Text))
}
function Assert-Equal {
    param([string]$Name, $Actual, $Expected)
    Assert $Name ($Actual -ceq $Expected) "得到「$Actual」，應為「$Expected」"
}
Assert-Equal "B06 遮罩 email" (Mask-Email "a test@example.com, x@b.co.kr z") "a t***@example.com, x***@b.co.kr z"
Assert-Equal "B07 去除伺服器後的註解" (Remove-InlineComment "Server" "kr  # 說明") "kr"
Assert-Equal "B07 值只有註解時視為空白" (Remove-InlineComment "Server" "# 說明") ""
Assert-Equal "B07 密碼保留 #" (Remove-InlineComment "Password" "ab #1") "ab #1"
Assert-Equal "B07 顯示名稱保留 #1" (Remove-InlineComment "DisplayName" "大號 #1") "大號 #1"
Assert-Equal "B07 顯示名稱去除註解" (Remove-InlineComment "DisplayName" "大號 # 說明") "大號"

# ==========================================
Write-Host "`n三、執行主程式（假遊戲、假 handle64）"
# ==========================================
New-Item -ItemType Directory -Force $Work | Out-Null
$FakeGame = Join-Path $Work "FakeGame.exe"

# 假遊戲：顯示視窗、記錄啟動參數，並建立真正的 Windows event handle
# game.txt: handle 延遲秒數（-1 = 不建立）,存活秒數
Add-Type -OutputAssembly $FakeGame -OutputType WindowsApplication -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;
class FakeGame {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateEvent(IntPtr sa, bool manual, bool state, string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr OpenEvent(uint access, bool inherit, string name);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [STAThread] static void Main(string[] args) {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string[] cfg = File.ReadAllText(dir + "game.txt").Split(',');
        double delay = double.Parse(cfg[0]), life = double.Parse(cfg[1]);
        int pid = System.Diagnostics.Process.GetCurrentProcess().Id;
        File.WriteAllLines(dir + "args_" + pid + ".txt", args);
        string name = "DiabloII Check For Other Instances " + pid, ready = dir + "ready_" + pid;
        IntPtr handle = IntPtr.Zero; bool made = false, gone = false; DateTime start = DateTime.Now;
        Form form = new Form { Text = "Diablo II: Resurrected", Width = 200, Height = 80, ShowInTaskbar = false, StartPosition = FormStartPosition.Manual, Left = 0, Top = 0 };
        Timer timer = new Timer { Interval = 50 };
        timer.Tick += delegate {
            double age = (DateTime.Now - start).TotalSeconds;
            if (!made && delay >= 0 && age >= delay) {
                handle = CreateEvent(IntPtr.Zero, true, false, name); made = true;
                File.WriteAllText(ready + ".tmp", handle.ToInt64().ToString("X") + "\r\n"); File.Move(ready + ".tmp", ready);
            } else if (made && !gone) {
                if (File.Exists(dir + "close_" + pid)) CloseHandle(handle);
                IntPtr probe = OpenEvent(0x100000, false, name);
                if (probe != IntPtr.Zero) CloseHandle(probe);
                else { gone = true; File.Delete(ready); File.WriteAllText(dir + "closed_" + pid, "x"); }
            }
            if (age >= life) Application.Exit();
        };
        timer.Start(); Application.Run(form);
    }
}
'@

# 假 handle64：close.txt 決定關閉時的行為
#   ok = 真的關掉 / fail = 回報失敗 / lie = 回報成功但沒有關
# system.txt 存在時，第二次掃描起回報一個無法存取的系統進程（PID 4）
$FakeHandle = @'
@echo off
setlocal enabledelayedexpansion
set /p MODE=<"%~dp0close.txt"
echo %* | findstr /C:" -c " >nul && goto close
echo %* | findstr /C:" -a " >nul || exit /b 0
set F=0
for %%f in ("%~dp0ready_*") do if "%%~xf"=="" (
  set N=%%~nf
  set H=
  set /p H=<"%%f"
  if defined H (set F=1& echo D2R.exe            pid: !N:ready_=!   type: Event          !H!: \Sessions\1\BaseNamedObjects\DiabloII Check For Other Instances)
)
if exist "%~dp0system.txt" if exist "%~dp0scanned" (set F=1& echo D2R.exe            pid: 4      type: Event          7EC: \Sessions\1\BaseNamedObjects\DiabloII Check For Other Instances)
echo x>"%~dp0scanned"
if %F%==0 echo No matching handles found.
exit /b 0
:close
if %MODE%==fail (echo Error closing handle: SIMULATED& exit /b 1)
if %MODE%==lie exit /b 0
echo x>"%~dp0close_%3"
for /l %%i in (1,1,5) do if exist "%~dp0ready_%3" ping -n 2 127.0.0.1 >nul
exit /b 0
'@

$Pause = "`r`n"
# Keys: 選單輸入；每次操作後都要一個 Enter 返回選單
$Cases = @(
    @{ Name = "group";     Keys = "G1" }
    @{ Name = "disabled";  Keys = "G1"; General = "CloseHandleAfterLaunch=False  # 說明" }
    @{ Name = "slow";      Keys = "G1"; Game = "5,60" }
    @{ Name = "never";     Keys = "1";  Game = "-1,60" }
    @{ Name = "exits";     Keys = "1";  Game = "-1,3" }
    @{ Name = "fallback";  Keys = "G1"; Close = "fail" }
    @{ Name = "lie";       Keys = "G1"; Close = "lie" }
    @{ Name = "midfail";   Keys = "G1"; Close = "fail"; System = $true; Game = "-1,2" }
    @{ Name = "lastfail";  Keys = "1";  Close = "fail"; System = $true; Game = "-1,2" }
    @{ Name = "old";       Keys = "C";  Game = "-1,60"; OldGame = $true }
    @{ Name = "badconfig"; Keys = "G1"; Bad = $true }
    @{ Name = "mods";      Keys = "";   Mods = $true }
    @{ Name = "wrongname"; Keys = "" }
)
$ModArgs = @('-mod Good -txt', '-mod "My Cool Mod"', '-w -mod FileMod', '-modx Foo', '-mod My Cool Mod -txt', '-mod Typo', '-mod -txt', '-w -mod', '-mod D:\x\mods\Good', '-mod Nested', '-mod Renamed')
# 測試引號處理：空格、引號、結尾反斜線、#
$Password1 = 'a b"c #1\'
$Password2 = 'plain#2'

foreach ($Case in $Cases) {
    $Dir = Join-Path $Work $Case.Name
    New-Item -ItemType Directory $Dir | Out-Null
    $Case.Dir = $Dir
    $Case.Process = "D2RT${PID}_$($Case.Name)"   # 各測試用不同名稱，避免互相干擾或影響真的遊戲
    $Replaced = $Code.Replace('-Name "D2R"', "-Name `"$($Case.Process)`"")
    if ($Replaced -eq $Code) { throw "主程式中找不到 -Name `"D2R`"，請更新測試" }
    if ($Case.OldGame) {
        $Shortened = $Replaced.Replace('$script:NewGameSeconds = 60', '$script:NewGameSeconds = 2')
        if ($Shortened -eq $Replaced) { throw "主程式中找不到 NewGameSeconds 設定，請更新測試" }
        $Replaced = $Shortened
    }
    [IO.File]::WriteAllText("$Dir\L.ps1", $Replaced, $Utf8Bom)
    Copy-Item $FakeGame "$Dir\$($Case.Process).exe"
    [IO.File]::WriteAllText("$Dir\game.txt", $(if ($Case.Game) { $Case.Game } else { "0,60" }))
    [IO.File]::WriteAllText("$Dir\close.txt", $(if ($Case.Close) { $Case.Close } else { "ok" }) + "`r`n")
    [IO.File]::WriteAllText("$Dir\h.cmd", ($FakeHandle -replace "`r?`n", "`r`n"), [Text.Encoding]::ASCII)
    if ($Case.System) { [IO.File]::WriteAllText("$Dir\system.txt", "x") }

    $Game = "$Dir\$($Case.Process).exe"
    $Config = "[Paths]`r`nHandleExePath=h.cmd`r`n[General]`r`nDefaultD2RGamePath=$Game`r`nDefaultServer=kr  # 說明`r`nDefaultLaunchArgs=-w`r`nWindowInitDelay=0`r`nMenuReturnDelay=0`r`n$($Case.General)`r`n"
    $ConfigName = "config.ini"
    if ($Case.Bad) {
        $Config = $Config.Replace($Game, "$Dir\missing\D2R.exe")
        $Config += "[Account1]`r`nUsername=your_email@example.com`r`nPassword=x`r`n[Account2]`r`nUsername=f2@test.invalid`r`nPassword=x # y`r`nServer=jp`r`n[Group1]`r`nDisplayName=G`r`nAccounts=1,2`r`n"
    } elseif ($Case.Mods) {
        foreach ($Path in "Good\Good.mpq", "My Cool Mod\My Cool Mod.mpq", "Nested\Nested\Nested.mpq", "Renamed\Orig.mpq", "FileMod") { New-Item -ItemType Directory -Force "$Dir\g\mods\$Path" | Out-Null }
        [IO.File]::WriteAllText("$Dir\g\mods\FileMod\FileMod.mpq", "x"); [IO.File]::WriteAllText("$Dir\g\D2R.exe", "x")
        $Config = $Config.Replace($Game, "$Dir\g\D2R.exe")
        for ($i = 0; $i -lt $ModArgs.Count; $i++) { $Config += "[Account$($i + 1)]`r`nUsername=f$i@test.invalid`r`nPassword=x`r`nLaunchArgs=$($ModArgs[$i])`r`n" }
    } else {
        $Config += "[Account1]`r`nUsername=f1@test.invalid`r`nPassword=$Password1`r`n[Account2]`r`nUsername=f2@test.invalid`r`nPassword=$Password2`r`n[Group1]`r`nDisplayName=G`r`nAccounts=1,2`r`n"
    }
    if ($Case.Name -eq "wrongname") { $ConfigName = "config.ini.txt" }
    [IO.File]::WriteAllText("$Dir\$ConfigName", $Config, $Utf8)
    # 開頭的 Enter 用來通過設定警告（假遊戲不叫 D2R.exe，一定會有警告）
    $Keys = $Pause + $(if ($Case.Keys) { $Case.Keys + $Pause + $Pause }) + "Q" + $Pause + $Pause
    [IO.File]::WriteAllText("$Dir\in.txt", $Keys, $Utf8)
}

function Start-Case {
    param($Case)
    $Dir = $Case.Dir
    $Case.Run = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$Dir\L.ps1`" -AlreadyElevated" -RedirectStandardInput "$Dir\in.txt" -RedirectStandardOutput "$Dir\out.txt" -RedirectStandardError "$Dir\err.txt" -WindowStyle Hidden -PassThru
    $null = $Case.Run.Handle   # 先取得 handle，否則之後讀不到退出代碼
    $Case.Started = Get-Date
}

try {
    foreach ($Case in $Cases | Where-Object { $_.OldGame }) { Start-Process "$($Case.Dir)\$($Case.Process).exe" }

    # 分批同時執行，避免電腦過載；需要最久的先開始
    $Limit = [Math]::Max(2, [Math]::Min(6, [Environment]::ProcessorCount))
    $Queue = [Collections.Queue]::new(@(@($Cases | Where-Object { $_.Name -in "never", "slow" }) + @($Cases | Where-Object { $_.Name -notin "never", "slow", "old" }) + @($Cases | Where-Object { $_.Name -eq "old" })))
    $Running = @()
    while ($Queue.Count -gt 0 -or $Running.Count -gt 0) {
        $Running = @($Running | Where-Object {
            if (-not $_.Run.HasExited -and ((Get-Date) - $_.Started).TotalSeconds -gt 90) { $_.TimedOut = $true; $_.Run.Kill() }
            -not $_.Run.HasExited
        })
        while ($Queue.Count -gt 0 -and $Running.Count -lt $Limit) { $Next = $Queue.Dequeue(); Start-Case $Next; $Running += $Next }
        Start-Sleep -Milliseconds 200
    }
} finally {
    Get-Process -Name "D2RT${PID}_*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

$R = @{}
foreach ($Case in $Cases) {
    $Dir = $Case.Dir
    $Log = (Get-ChildItem "$Dir\logs\*.log" -ErrorAction SilentlyContinue | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join ""
    $Item = @{
        Log = $Log
        Screen = [IO.File]::ReadAllText("$Dir\out.txt", [Text.Encoding]::UTF8)
        Started = [regex]::Matches($Log, 'D2R 進程已啟動').Count
        ClosedLog = [regex]::Matches($Log, '總共關閉了 1 個 handles').Count
        Closed = @(Get-ChildItem "$Dir\closed_*").Count      # 假遊戲親自確認 handle 已消失
        Waits = 0
    }
    $Item.Waits = [regex]::Matches($Item.Screen, 'handle 尚未出現').Count
    $R[$Case.Name] = $Item
    $Err = [IO.File]::ReadAllText("$Dir\err.txt").Trim()
    Assert "執行 $($Case.Name)：正常結束且沒有錯誤輸出" (-not $Case.TimedOut -and $Err -eq "") "逾時=$($Case.TimedOut) $Err"
}
$None = "沒有需要關閉的 handles"

Assert "F01 群組依序啟動，最後的 handle 也關閉 (#7)" ($R.group.Started -eq 2 -and $R.group.Closed -eq 2 -and $R.group.Screen.Contains("已啟動完畢"))
Assert "F01 handle 立即出現時不等待" ($R.group.Waits -eq 0)
Assert "F02 可停用最後一次關閉 (#7)" ($R.disabled.Started -eq 2 -and $R.disabled.Closed -eq 1)
Assert "F03 handle 較晚出現時會等到 (#5)" ($R.slow.Started -eq 2 -and $R.slow.Closed -eq 2 -and $R.slow.Waits -gt 0)
Assert "F04 handle 一直沒出現時，約 20 秒後繼續 (#5)" ($R.never.Log -match '等待 handle 逾時 \(2\d 秒\)' -and $R.never.Screen.Contains("[提示] 遊戲已啟動"))
Assert "F05 遊戲中途結束就停止等待 (#5)" ($R.exits.Started -eq 1 -and -not $R.exits.Log.Contains("逾時"))
Assert "F06 遊戲已開很久時不等待 (#5)" ($R.old.Waits -eq 0 -and $R.old.Log.Contains("沒有發現"))
Assert "F07 handle64 關閉失敗，改用 Windows API 關掉 (#3)" ($R.fallback.Started -eq 2 -and $R.fallback.Closed -eq 2 -and $R.fallback.Log.Contains("成功用 Windows API"))
Assert "F08 handle64 回報成功卻沒關掉，也會改用 API (#3)" ($R.lie.Started -eq 2 -and $R.lie.Closed -eq 2 -and $R.lie.Log.Contains("成功用 Windows API"))
Assert "B08 都關不掉時停止啟動，不試其他帳號 (#4)" ($R.midfail.Started -eq 1 -and $R.midfail.Screen.Contains("其餘帳號不再嘗試") -and $R.midfail.Screen.Contains("只啟動了 1 / 2"))
Assert "B08 最後一次關不掉時顯示錯誤與提示 (#4)" ($R.lastfail.Log.Contains("有 1 個 handle 無法關閉") -and $R.lastfail.Screen.Contains("[提示] 遊戲已啟動"))
$AfterFail = $R.lastfail.Screen.Substring([Math]::Max(0, $R.lastfail.Screen.IndexOf("關閉最後一個遊戲")))
Assert "B08 關閉失敗後不誤報「$None」 (#4)" (-not $AfterFail.Contains($None))

$Args1 = @(Get-ChildItem "$Work\group\args_*.txt" | ForEach-Object { , [IO.File]::ReadAllLines($_.FullName) })
$Passwords = @($Args1 | ForEach-Object { $_[[Array]::IndexOf($_, "-password") + 1] })
Assert "B09 密碼含空格、引號、反斜線時完整傳給遊戲 (#6)" ($Passwords -ccontains $Password1 -and $Passwords -ccontains $Password2) "$($Passwords -join ' | ')"
Assert "B07 行尾註解不影響伺服器設定 (#6)" (@($Args1 | Where-Object { $_ -ccontains "kr.actual.battle.net" }).Count -eq 2)
Assert "B10 視窗標題設定成功" ($R.group.Log.Contains("D2R: 1 - ") -and $R.group.Log.Contains("D2R: 2 - "))
Assert "B06 日誌沒有出現完整 email 或密碼" (-not $R.group.Log.Contains("f1@test") -and $R.group.Log.Contains("f***@test.invalid") -and -not $R.group.Log.Contains($Password2))

$Bad = $R.badconfig.Log
Assert "B11 指出範例帳號、無效伺服器與密碼註解 (#6)" ($Bad.Contains("仍是範例帳號") -and $Bad.Contains("「jp」無效") -and $Bad.Contains("空白 + #"))
Assert "B11 共用的錯誤路徑只提示一次，並附行號 (#6)" ([regex]::Matches($Bad, '設定檢查: 第 4 行 \[General\] DefaultD2RGamePath: 找不到檔案').Count -eq 1)
Assert "B11 設定錯誤時不啟動遊戲 (#6)" ($R.badconfig.Started -eq 0 -and $R.badconfig.Screen.Contains("只啟動了 0 / 2"))
Assert "B12 config.ini.txt 會提示改名 (#6)" ($R.wrongname.Screen.Contains("找到 config.ini.txt"))

$ModExpected = @("", "", "", "", '-mod "My Cool Mod"', "可用的 MOD: FileMod、Good、My Cool Mod", "沒有填 MOD 名稱", "沒有填 MOD 名稱", "不能填路徑", "多包了一層", "找不到 Renamed.mpq")
for ($i = 0; $i -lt $ModArgs.Count; $i++) {
    $Line = @($R.mods.Log -split "`r?`n" | Where-Object { $_.Contains("[Account$($i + 1)] LaunchArgs") }) -join ""
    $Ok = if ($ModExpected[$i]) { $Line.Contains($ModExpected[$i]) } else { $Line -eq "" }
    Assert "F09 MOD 檢查：$($ModArgs[$i]) (#8)" $Ok $Line
}

# ==========================================
Write-Host "`n結果: 通過 $script:Passed 項，失敗 $script:Failed 項"
if ($KeepFiles -or $script:Failed -gt 0) {
    Write-Host "暫存檔保留在 $Work"
} else {
    Start-Sleep -Milliseconds 500
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}
exit [int]($script:Failed -gt 0)
