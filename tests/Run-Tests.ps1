# ==========================================
# 回歸測試：不需要遊戲、管理員權限或真實帳號
# 執行: powershell -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
# 全部通過時退出代碼為 0，否則為 1
# 每個測試對應的 bug 請看 tests\BUGS.md
# ==========================================
param([switch]$KeepFiles)   # 保留暫存檔，方便查問題

# 啟動器使用 Windows 內建的 PowerShell 5.1，因此必須用同一版本測試
if ($PSVersionTable.PSVersion.Major -ne 5) {
    & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath $(if ($KeepFiles) { "-KeepFiles" })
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
$CodeOnly = ""
$AllAst = @()
foreach ($File in @(Get-Item $Launcher) + @(Get-ChildItem (Join-Path $Root "lib") -Filter *.ps1)) {
    $Tokens = $null; $ParseErrors = $null
    $AllAst += [Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$Tokens, [ref]$ParseErrors)
    Assert "B01 $($File.Name) 在 PowerShell 5.1 沒有語法錯誤" ($ParseErrors.Count -eq 0) "$ParseErrors"
    $Bytes = [IO.File]::ReadAllBytes($File.FullName)
    Assert "B02 $($File.Name) 是 UTF-8 with BOM" ($Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)
    $CodeOnly += ($Tokens | Where-Object { $_.Kind -ne 'Comment' } | ForEach-Object { $_.Text }) -join ' '
}

$Version = [regex]::Match($Code, '\$script:Version = "(.+?)"').Groups[1].Value
Assert "B04 主程式開頭的版本號一致" ($Code.Contains("# 版本: $Version"))
foreach ($Bat in "D2R_Launcher.bat", "D2R_Launcher_Debug.bat") {
    $BatBytes = [IO.File]::ReadAllBytes((Join-Path $Root $Bat))
    Assert "B03 $Bat 只有 ASCII 字元" (@($BatBytes | Where-Object { $_ -gt 127 }).Count -eq 0)
    $BatVersions = @([regex]::Matches([Text.Encoding]::ASCII.GetString($BatBytes), '[vb]\d+\.\d+\.\d+') | ForEach-Object { $_.Value } | Select-Object -Unique)
    Assert "B04 $Bat 的版本號與主程式相同" ($BatVersions.Count -eq 1 -and $BatVersions[0] -eq $Version) "$BatVersions / $Version"
}

foreach ($Doc in @(@("README.md", '^# .+\(([vb][\d.]+)\)'), @("CHANGELOG.md", '(?m)^## \[([vb][\d.]+)\]'), @("CLAUDE.md", '當前版本\*\*: ([vb][\d.]+)'))) {
    $DocVersion = [regex]::Match([IO.File]::ReadAllText((Join-Path $Root $Doc[0])), $Doc[1]).Groups[1].Value
    Assert "B04 $($Doc[0]) 的版本號與主程式相同" ($DocVersion -eq $Version) "$DocVersion / $Version"
}

# 主程式改了卻沿用已發布的版本號，使用者會分不出新舊版
if ((Test-Path (Join-Path $Root ".git")) -and (Get-Command git -ErrorAction SilentlyContinue)) {
    $Released = [bool](git -C $Root tag --list $Version)
    if ($Released) { git -C $Root diff --quiet $Version -- D2R_Launcher.ps1 lib }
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
$Hit = [regex]::Match($CodeOnly, $Forbidden)
Assert "C01 沒有使用部分 Windows 版本缺少的功能" (-not $Hit.Success) $Hit.Value
$ScriptReplace = $AllAst.FindAll({ param($Node) $Node -is [Management.Automation.Language.BinaryExpressionAst] -and "$($Node.Operator)" -match 'replace' -and $Node.Right.Extent.Text -match '\{\s*param' }, $true)
Assert "B14 沒有使用讀取 Windows 憑證的 API（防毒軟體會刪除檔案）" ($CodeOnly -notmatch 'CredRead|CredEnumerate|advapi32')
Assert "C02 沒有使用 -replace 搭配 script block（5.1 不支援）" ($ScriptReplace.Count -eq 0)

# ==========================================
Write-Host "`n二、函數檢查"
# ==========================================
$ScriptDir = Join-Path $Work "unit"
New-Item -ItemType Directory -Force $ScriptDir | Out-Null
foreach ($Name in "Setup", "Secrets", "Token", "Settings", "Report") { . (Join-Path $Root "lib\$Name.ps1") }
foreach ($Name in "Mask-Email", "Remove-InlineComment", "ConvertTo-QuotedArgument") {
    $Function = $AllAst[0].Find({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $Name }, $true)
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

# Token 網址格式
$SampleToken = "KR-0123456789abcdef0123456789abcdef-123456789"
Assert-Equal "F10 從網址取出 Token" (Get-TokenFromText " http://localhost:0/?ST=$SampleToken&accountId=1 ") $SampleToken
Assert-Equal "F10 直接貼上 Token" (Get-TokenFromText $SampleToken) $SampleToken
foreach ($Text in "", "https://us.battle.net/login/en/", "http://localhost:0/?ST=", "hello world") { Assert "F10 拒絕錯誤內容「$Text」" ($null -eq (Get-TokenFromText $Text)) }

# 設定檔編輯：只改指定的值，其他內容與編碼不變
$IniPath = Join-Path $ScriptDir "t.ini"
foreach ($Bom in $false, $true) {
    [IO.File]::WriteAllText($IniPath, "# 說明`r`n[Account1]`r`nUsername=a`r`nPassword=old`r`n# Password=x`r`n`r`n[Account2]`r`nUsername=b`r`n", (New-Object Text.UTF8Encoding $Bom))
    $null = Set-IniValue $IniPath "Account1" "Password" ""
    $null = Set-IniValue $IniPath "Account2" "LoginMethod" "Token"
    $null = Set-IniValue $IniPath "Group1" "Accounts" "1,2"
    Assert-Equal "F11 修改設定檔 (BOM=$Bom)" ([IO.File]::ReadAllText($IniPath)) "# 說明`r`n[Account1]`r`nUsername=a`r`nPassword=`r`n# Password=x`r`n`r`n[Account2]`r`nUsername=b`r`nLoginMethod=Token`r`n`r`n[Group1]`r`nAccounts=1,2`r`n"
    Assert "F11 保留原本的 BOM (BOM=$Bom)" (([IO.File]::ReadAllBytes($IniPath)[0] -eq 0xEF) -eq $Bom)
}
[IO.File]::WriteAllBytes($IniPath, [byte[]](0x5B, 0x41, 0x5D, 0x0D, 0x0A, 0x4E, 0x3D, 0xA4, 0xA4))   # Big5
$Before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($IniPath))
$BigResult = Set-IniValue $IniPath "A" "N" "x" 6>$null
Assert "F11 非 UTF-8 的設定檔不改寫，避免中文損壞" (-not $BigResult -and [Convert]::ToBase64String([IO.File]::ReadAllBytes($IniPath)) -eq $Before)

# 加密保存
$Tricky = 'p w"#1\中文'
Assert "F12 特殊字元加密後能完整讀回" ((Save-Secret "password" "A@b.co" $Tricky) -and (Get-Secret "password" " a@B.CO") -ceq $Tricky)
Assert "F12 檔案沒有明文" (-not [IO.File]::ReadAllText($script:SecretFile).Contains("p w"))
[IO.File]::WriteAllText($script:SecretFile, "{ broken")
$BrokenResult = Save-Secret "password" "c@d.co" "x" 6>$null
Assert "F12 檔案損壞時不覆蓋" (-not $BrokenResult -and [IO.File]::ReadAllText($script:SecretFile) -eq "{ broken")

# 檔案被其他程式鎖住
$Locker = {
    param($Path, $Seconds, $Ready)
    $Stream = [IO.File]::Open($Path, "Open", "Read", "Read"); [void]$Ready.Set()
    Start-Sleep -Seconds $Seconds; $Stream.Dispose()
}
foreach ($Case in @(@(1, $true), @(8, $false))) {
    $LockDir = Join-Path $ScriptDir "lock$($Case[0])"; New-Item -ItemType Directory $LockDir | Out-Null
    $LockIni = "$LockDir\config.ini"; $script:SecretFile = "$LockDir\secrets.json"; $script:StartupErrors = @()
    [IO.File]::WriteAllText($LockIni, "[Account1]`r`nUsername=a@test.invalid`r`nPassword=pw1`r`n")
    $Ready = New-Object Threading.ManualResetEvent $false
    $Shell = [PowerShell]::Create().AddScript($Locker).AddArgument($LockIni).AddArgument($Case[0]).AddArgument($Ready)
    $Async = $Shell.BeginInvoke(); [void]$Ready.WaitOne(10000)
    Protect-ConfigSecrets -Config @{ Account1 = @{ Username = "a@test.invalid"; Password = "pw1" } } -Path $LockIni 6>$null
    $Text = [IO.File]::ReadAllText($LockIni)
    if ($Case[1]) {
        Assert "B16 設定檔短暫被鎖住時，會重試到加密完成" ($Text -notmatch 'pw1' -and $script:StartupErrors.Count -eq 0) "$($script:StartupErrors)"
    } else {
        Assert "B16 設定檔一直被鎖住時，密碼不遺失並留下紀錄" ($Text -match 'Password=pw1' -and $script:StartupErrors.Count -eq 2 -and -not (Test-Path "$LockIni.new")) "$($script:StartupErrors)"
    }
    [void]$Shell.EndInvoke($Async); $Shell.Dispose()
}
Assert "B16 啟動時的錯誤會寫進日誌" ($CodeOnly -match '\$script:StartupErrors \) \{ Write-Log')
if (Test-Path (Join-Path $Root ".git")) {
    foreach ($Name in "config.ini.bak", "config.ini.new", "secrets.json") { git -C $Root check-ignore -q $Name; Assert "B17 Git 會忽略 $Name" ($LASTEXITCODE -eq 0) }
    git -C $Root check-ignore -q --no-index config.ini.sample; Assert "B17 設定檔範本沒有被忽略" ($LASTEXITCODE -ne 0)
}
foreach ($Case in @(@("1,3", "1 3"), @("2", "2"), @("1-3", "1 2 3"), @("2 - 3,1", "2 3 1"), @("2-4", ""), @("0-2", ""), @("1-", ""), @("2,2-3", "2 3"), @("1、2", "1 2"), @("0", ""), @("4", ""), @("a", ""), @("", ""))) { Assert-Equal "F13 帳號編號「$($Case[0])」" "$(ConvertTo-AccountNumbers $Case[0] 3)" $Case[1] }
$Groups = @(@{ AccountIndices = @(1, 3) }, @{ AccountIndices = @(2) })
foreach ($Case in @(@("G1", "1 3"), @("g1,2", "1 3 2"), @("G1,G2", "1 3 2"), @("G1,1", "1 3"), @("G3", ""), @("1,3", "1 3"))) { Assert-Equal "F13 帳號或群組「$($Case[0])」" "$(ConvertTo-AccountNumbers (Expand-GroupNumbers $Case[0]) 3)" $Case[1] }
$Groups = @()
foreach ($Case in @(@("1280x720", $true), @("1280*720", $false), @("", $false))) { Assert "F13 視窗大小「$($Case[0])」" ((Test-WindowSize $Case[0]) -eq $Case[1]) }

# 等待登入：取代連線與按鍵的偵測
& {
    function Write-Log { }
    function Test-EnterPressed { $script:EnterCalls++; return $true }
    function Test-GameConnected { $script:Polls++; return (& $script:Connected $script:Polls) }
    $script:TokenWaitSeconds = 4; $script:LoginStableSeconds = 1.5
    foreach ($Case in @(
        , @("登入後保持連線才繼續", { $true }, 60, $true, 0)
        , @("連線一下就斷，不算登入", { param($n) $n % 2 -eq 0 }, 60, $false, 0)
        , @("還沒開放手動繼續時，按 Enter 沒有作用", { $false }, 60, $false, 0)
        , @("一直偵測不到時，可以按 Enter 繼續", { $false }, 1, $true, 2)
    )) {
        $script:EnterCalls = 0; $script:Polls = 0; $script:Connected = $Case[1]; $script:ManualWaitSeconds = $Case[2]
        $script:PendingToken = @{ ProcessID = $PID; DisplayName = "x" }
        Assert "B21 $($Case[0])" ((Wait-PendingToken 6>$null) -eq $Case[3] -and $script:EnterCalls -eq $Case[4]) "Enter 檢查 $script:EnterCalls 次"
    }
}

# ==========================================
Write-Host "`n三、執行主程式（假遊戲、假 handle64）"
# ==========================================
New-Item -ItemType Directory -Force $Work | Out-Null
$FakeGame = Join-Path $Work "FakeGame.exe"

# 假遊戲：顯示視窗、記錄啟動參數，並建立真正的 Windows event handle
# game.txt: handle 延遲秒數（-1 = 不建立）,存活秒數,登入秒數（-1 = 連線後立刻斷線）
Add-Type -OutputAssembly $FakeGame -OutputType WindowsApplication -ReferencedAssemblies System.Windows.Forms, System.Drawing, System.Security -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;
class FakeGame {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateEvent(IntPtr sa, bool manual, bool state, string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr OpenEvent(uint access, bool inherit, string name);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    static System.Net.Sockets.TcpClient server;
    [STAThread] static void Main(string[] args) {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string[] cfg = File.ReadAllText(dir + "game.txt").Split(',');
        double delay = double.Parse(cfg[0]), life = double.Parse(cfg[1]);
        int pid = System.Diagnostics.Process.GetCurrentProcess().Id;
        File.WriteAllLines(dir + "args_" + pid + ".txt", args);
        double login = cfg.Length > 2 ? double.Parse(cfg[2]) : 4; bool logged = false;
        string settings = dir + "saved\\Diablo II Resurrected\\Settings.json";
        if (File.Exists(settings)) File.Copy(settings, dir + "settings_" + pid);
        bool token = Array.IndexOf(args, "-uid") >= 0; string reg = "HKEY_CURRENT_USER\\" + File.ReadAllText(dir + "reg.txt").Trim();
        if (token) {
            byte[] entropy = { 0xc8, 0x76, 0xf4, 0xae, 0x4c, 0x95, 0x2e, 0xfe, 0xf2, 0xfa, 0x0f, 0x54, 0x19, 0xc0, 0x9c, 0x43 };
            byte[] data = (byte[])Microsoft.Win32.Registry.GetValue(reg, "WEB_TOKEN", null);
            File.WriteAllText(dir + "token_" + pid, System.Text.Encoding.UTF8.GetString(System.Security.Cryptography.ProtectedData.Unprotect(data, entropy, System.Security.Cryptography.DataProtectionScope.CurrentUser)) + "," + Microsoft.Win32.Registry.GetValue(reg, "REGION", ""));
        }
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
            if (token && login < 0 && age >= 1) { new System.Net.Sockets.TcpClient("127.0.0.1", int.Parse(File.ReadAllText(dir + "port.txt"))).Close(); }
            if (token && !logged && login >= 0 && age >= login) { logged = true; server = new System.Net.Sockets.TcpClient("127.0.0.1", int.Parse(File.ReadAllText(dir + "port.txt"))); Microsoft.Win32.Registry.SetValue(reg, "WEB_TOKEN", Guid.NewGuid().ToByteArray(), Microsoft.Win32.RegistryValueKind.Binary); }
            if (age >= life) Application.Exit();
        };
        timer.Start(); Application.Run(form);
    }
}
'@

# 假 handle64：close.txt 決定關閉時的行為
#   ok = 真的關掉 / fail = 回報失敗 / lie = 回報成功但沒有關
# early.txt 記錄啟動遊戲後，掃描時 handle 真的還沒出現的次數
# system.txt 存在時，第二次掃描起回報一個無法存取的系統進程（PID 4）
$FakeHandle = @'
@echo off
setlocal enabledelayedexpansion
set /p MODE=<"%~dp0close.txt"
echo %* | findstr /C:" -c " >nul && goto close
echo %* | findstr /C:" -a " >nul || exit /b 0
if %MODE%==odd (echo Unexpected output& exit /b 1)
set F=0
for %%f in ("%~dp0ready_*") do if "%%~xf"=="" (
  set N=%%~nf
  set H=
  set /p H=<"%%f"
  if defined H (set F=1& echo D2R.exe            pid: !N:ready_=!   type: Event          !H!: \Sessions\1\BaseNamedObjects\DiabloII Check For Other Instances)
)
if exist "%~dp0system.txt" if exist "%~dp0scanned" (set F=1& echo D2R.exe            pid: 4      type: Event          7EC: \Sessions\1\BaseNamedObjects\DiabloII Check For Other Instances)
if %F%==0 if exist "%~dp0scanned" echo x>>"%~dp0early.txt"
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
    @{ Name = "oddtool";   Keys = "C";  Close = "odd" }
    @{ Name = "badconfig"; Keys = "G1"; Bad = $true }
    @{ Name = "mods";      Keys = "";   Mods = $true }
    @{ Name = "wrongname"; Keys = "" }
    @{ Name = "token";     Keys = "G1"; Extra = "LoginMethod=Token"; Secrets = "token" }
    @{ Name = "tokenwait"; Keys = "G1"; Extra = "LoginMethod=Token"; Secrets = "token"; Game = "0,60,-1" }
    @{ Name = "notoken";   Keys = "1";  Extra = "LoginMethod=Token" }
    @{ Name = "switch";    Keys = "L`r`n1"; Secrets = "token" }
    @{ Name = "saved";     Keys = "G1"; Secrets = "password"; Blank = $true }
    @{ Name = "foreign";   Keys = "1";  Secrets = "foreign"; Blank = $true }
    @{ Name = "delete";    Keys = "K`r`nALL"; Secrets = "token" }
    @{ Name = "gettoken";  Keys = "T`r`n1`r`nhttp://localhost:0/?ST={TOKEN}&x=`r`nY" }
    @{ Name = "ctrlv";     Keys = "T`r`n1`r`n$([char]0x16)`r`nY" }
    @{ Name = "canceltoken"; Keys = "T`r`n1`r`n" }
    @{ Name = "newpass";   Keys = "N`r`nF2@test.invalid`r`nnew pass 2" }
    @{ Name = "wizard";    Raw = "{DIR}\g\D2R.exe`r`nw1@test.invalid`r`nwiz pw`r`nWizName`r`nus`r`n`r`nQ`r`n" }
    @{ Name = "profile";   Keys = "G1"; Profile = $true }
    @{ Name = "winset";    Keys = "S`r`n1`r`n`r`n`r`n`r`nG1" }
    @{ Name = "wingroup";  Keys = "S`r`nG1`r`n4`r`n2" }
    @{ Name = "multi";     Keys = "1-2" }
    @{ Name = "winoff";    Keys = "S`r`n0"; Profile = $true }
    @{ Name = "report";    Keys = "1`r`n`r`nD" }
)
# 模組中需要替換的部分：避免碰到真的登錄檔、剪貼簿、瀏覽器與存檔
$ModuleSwaps = @(
    , @("Token", '"HKCU:\SOFTWARE\Blizzard Entertainment\Battle.net\Launch Options\OSI"', '"HKCU:\{REG}"')
    , @("Token", '$script:TokenWaitSeconds = 180', '$script:TokenWaitSeconds = 20')
    , @("Token", '$script:LoginPort = 1119', '$script:LoginPort = {PORT}')
    , @("Token", 'Get-Clipboard -Raw', '"http://localhost:0/?ST={TOKEN}&x=1"')
    , @("Token", 'Set-Clipboard -Value " "', '$null = 0')
    , @("Setup", 'Read-Host $Prompt -AsSecureString', '$($Typed = Read-Host $Prompt; if ($Typed) { ConvertTo-SecureString $Typed -AsPlainText -Force } else { New-Object Security.SecureString })')
    , @("Setup", '$Game = Find-D2RGame', '$Game = ""')
    , @("Settings", 'if (-not $script:SavedGamesDir)', '$script:SavedGamesDir = "{DIR}\saved"; if ($false)')
)
if ($ModuleSwaps.Count -ne 8 -or @($ModuleSwaps | Where-Object { $_.Count -ne 3 }).Count -gt 0) { throw "測試的替換清單格式錯誤，已停止" }
$GameSettings = "{`r`n    `"Gamma`": 155,`r`n    `"Screen Resolution (Windowed)`": `"3000x1400`",`r`n    `"Master Volume`": 30`r`n}"
$SmallSettings = $GameSettings.Replace("3000x1400", "1280x720")
# 代替暴雪伺服器：只接受連線
$Listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
$Listener.Start(200); $LoginPort = $Listener.LocalEndpoint.Port
$RegBase = "Software\D2R-Tests-$PID"
function New-SecretJson {
    param([hashtable]$Items)
    $Data = [ordered]@{}
    foreach ($Name in $Items.Keys) { $Data[$Name] = @{ Saved = (Get-Date).ToString("yyyy-MM-dd"); Data = $(if ($Items[$Name]) { ConvertTo-SecureString $Items[$Name] -AsPlainText -Force | ConvertFrom-SecureString } else { "0100abcd" }) } }
    return ($Data | ConvertTo-Json)
}
$Token1 = "KR-11111111111111111111111111111111-1"; $Token2 = "KR-22222222222222222222222222222222-2"
$SavedPassword = 'x y"z\' 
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
    [IO.File]::WriteAllText("$Dir\L.ps1", $Replaced.Replace('& (Get-Process -Id $PID).Path $ReloadArgs', '$null = 0'), $Utf8Bom)
    New-Item -ItemType Directory "$Dir\lib", "$Dir\saved\Diablo II Resurrected", "$Dir\Handle", "$Dir\g" | Out-Null
    foreach ($Module in Get-ChildItem (Join-Path $Root "lib") -Filter *.ps1) {
        $Text = [IO.File]::ReadAllText($Module.FullName).Replace('-Name "D2R"', "-Name `"$($Case.Process)`"")
        foreach ($Swap in $ModuleSwaps | Where-Object { $_[0] -eq $Module.BaseName }) {
            if (-not $Text.Contains($Swap[1])) { throw "lib\$($Module.Name) 中找不到要替換的內容，請更新測試: $($Swap[1])" }
            $Text = $Text.Replace($Swap[1], $Swap[2].Replace('{DIR}', $Dir).Replace('{REG}', "$RegBase\$($Case.Name)").Replace('{TOKEN}', $Token1).Replace('{PORT}', "$LoginPort"))
        }
        # 沒有完全隔離就停止，絕對不能碰到使用者真的資料
        $Danger = [regex]::Match($Text, 'Blizzard Entertainment\\Battle\.net|Start-Process "msedge|= [^\r\n]*Get-Clipboard|Set-Clipboard|\$Game = Find-D2RGame|-AsSecureString')
        if ($Danger.Success) { throw "測試沒有隔離 $($Module.Name)，已停止: $($Danger.Value)" }
        if ($Module.BaseName -eq "Settings" -and -not $Text.Contains("`"$Dir\saved`"")) { throw "測試沒有隔離遊戲存檔位置，已停止" }
        [IO.File]::WriteAllText("$Dir\lib\$($Module.Name)", $Text, $Utf8Bom)
    }
    [IO.File]::WriteAllText("$Dir\port.txt", "$LoginPort")
    [IO.File]::WriteAllText("$Dir\reg.txt", "$RegBase\$($Case.Name)")
    [IO.File]::WriteAllText("$Dir\saved\Diablo II Resurrected\Settings.json", $GameSettings)
    $Secrets = switch ($Case.Secrets) {
        "token"    { @{ "token/f1@test.invalid" = $Token1; "token/f2@test.invalid" = $Token2 } }
        "password" { @{ "password/f1@test.invalid" = $SavedPassword; "password/f2@test.invalid" = "second" } }
        "foreign"  { @{ "password/f1@test.invalid" = ""; "password/f2@test.invalid" = "" } }
    }
    if ($Secrets) { [IO.File]::WriteAllText("$Dir\secrets.json", (New-SecretJson $Secrets), $Utf8) }
    Copy-Item $FakeGame "$Dir\$($Case.Process).exe"
    [IO.File]::WriteAllText("$Dir\game.txt", $(if ($Case.Game) { $Case.Game } else { "0,60" }))
    [IO.File]::WriteAllText("$Dir\close.txt", $(if ($Case.Close) { $Case.Close } else { "ok" }) + "`r`n")
    [IO.File]::WriteAllText("$Dir\h.cmd", ($FakeHandle -replace "`r?`n", "`r`n"), [Text.Encoding]::ASCII)
    if ($Case.System) { [IO.File]::WriteAllText("$Dir\system.txt", "x") }

    $Game = "$Dir\$($Case.Process).exe"
    $Config = "[Paths]`r`nHandleExePath=h.cmd`r`n[General]`r`nDefaultD2RGamePath=$Game`r`nDefaultServer=kr  # 說明`r`nDefaultLaunchArgs=-w`r`nWindowInitDelay=0`r`nMenuReturnDelay=0`r`n$($Case.General)`r`n$(if ($Case.Profile) { "MainAccounts=1`r`nMainWindowSize=3000x1400`r`nOtherWindowSize=1280x720`r`n" })"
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
        $P1, $P2 = if ($Case.Blank) { "", "" } else { $Password1, $Password2 }
        $Config += "[Account1]`r`nUsername=f1@test.invalid`r`nPassword=$P1`r`nDisplayName=甲號`r`n$($Case.Extra)`r`n[Account2]`r`nUsername=f2@test.invalid`r`n# 保留的註解`r`nPassword=$P2`r`n$($Case.Extra)`r`n[Group1]`r`nDisplayName=G`r`nAccounts=1,2`r`n"
    }
    if ($Case.Name -eq "wrongname") { $ConfigName = "config.ini.txt" }
    if ($Case.Raw) {
        [IO.File]::WriteAllText("$Dir\g\D2R.exe", "x"); Copy-Item "$env:WINDIR\System32\whoami.exe" "$Dir\Handle\handle64.exe"
    } else {
        [IO.File]::WriteAllText("$Dir\$ConfigName", $Config, $Utf8)
    }
    # 開頭的 Enter 用來通過設定警告（假遊戲不叫 D2R.exe，一定會有警告）
    $Keys = $Pause + $(if ($Case.Keys) { $Case.Keys + $Pause + $Pause }) + "Q" + $Pause + $Pause
    if ($Case.Raw) { $Keys = $Case.Raw.Replace('{DIR}', $Dir) + $Pause + "Q" + $Pause }
    [IO.File]::WriteAllText("$Dir\in.txt", $Keys.Replace("{TOKEN}", $Token1), $Utf8)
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
    $Queue = [Collections.Queue]::new(@(@($Cases | Where-Object { $_.Name -in "never", "slow", "tokenwait", "token" }) + @($Cases | Where-Object { $_.Name -notin "never", "slow", "tokenwait", "token", "old" }) + @($Cases | Where-Object { $_.Name -eq "old" })))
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
    Remove-Item "HKCU:\$RegBase" -Recurse -Force -ErrorAction SilentlyContinue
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
$Early = @(Get-Content "$Work\group\early.txt" -ErrorAction SilentlyContinue).Count   # 慢的電腦上，handle 可能真的晚出現
Assert "F01 handle 已出現時不等待" ($R.group.Waits -eq $Early) "等待 $($R.group.Waits) 次，實際未出現 $Early 次"
Assert "F16 可用範圍一次啟動多個帳號" ($R.multi.Started -eq 2 -and $R.multi.Screen.Contains("帳號 1,2 已啟動完畢"))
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
Assert "B06 日誌沒有出現完整 email 或密碼" (-not $R.group.Log.Contains("f2@test") -and $R.group.Log.Contains("f***@test.invalid") -and -not $R.group.Log.Contains($Password2))

function Get-Launched { param([string]$Name, [string]$Pattern) , @(Get-ChildItem "$Work\$Name\$Pattern" -ErrorAction SilentlyContinue | Sort-Object CreationTimeUtc, Name | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) }
function Read-Case { param([string]$Path) if (Test-Path "$Work\$Path") { [IO.File]::ReadAllText("$Work\$Path") } else { "" } }

$Tokens = Get-Launched "token" "token_*"
Assert "F10 兩個 Token 依序交給正確的遊戲" (($Tokens -join "|") -ceq "$Token1,KR|$Token2,KR") "$($Tokens -join '|')"
Assert "F10 等第一個遊戲登入後才開第二個" ($R.token.Started -eq 2 -and $R.token.Screen.Contains("已登入"))
$TokenArgs = (Get-Launched "token" "args_*") -join "`n"
Assert "F10 Token 登入時，啟動參數沒有帳號密碼" ($TokenArgs.Contains("-uid") -and $TokenArgs -notmatch '-username|-password|@test')
Assert "F10 第一個遊戲沒登入時，不啟動第二個" ($R.tokenwait.Started -eq 1 -and $R.tokenwait.Screen.Contains("為避免登入錯帳號"))
Assert "F10 沒有 Token 時提示怎麼取得" ($R.notoken.Started -eq 0 -and $R.notoken.Screen.Contains("請在選單按 [T] 取得"))
Assert "F14 一鍵切換後改用 Token 登入" (((Get-Launched "switch" "token_*") -join "") -ceq "$Token1,KR")
Assert "F10 取得 Token 後加密保存，並改設定檔" ((Read-Case "gettoken\secrets.json").Contains("token/f1@test.invalid") -and (Read-Case "gettoken\config.ini") -match '(?s)\[Account1\][^\[]*LoginMethod=Token.*\[Account2\]' -and (Read-Case "gettoken\config.ini") -notmatch '(?s)\[Account2\].*LoginMethod=Token')
Assert "F10 畫面指出要登入哪個帳號，但不顯示完整 email" ($R.gettoken.Screen.Contains("登入 f***@test.invalid") -and $R.gettoken.Screen -notmatch '登入 f1@')
Assert "B19 隱藏輸入時 Ctrl+V 只送出控制字元，也能讀到網址" ((Read-Case "ctrlv\secrets.json").Contains("token/f1@test.invalid"))
Assert "F10 直接按 Enter 可以取消，不變更資料" ($R.canceltoken.Screen.Contains("已取消，沒有變更任何資料") -and (Read-Case "canceltoken\secrets.json") -notmatch 'token/' -and (Read-Case "canceltoken\config.ini") -notmatch 'LoginMethod=Token')
# 測試的替代輸入會顯示輸入內容（真正的隱藏輸入不會），所以只扣掉輸入的那一次
$Typed = "http://localhost:0/?ST=$Token1&x="; $At = $R.gettoken.Screen.IndexOf($Typed)
if ($At -ge 0) { $R.gettoken.Screen = $R.gettoken.Screen.Remove($At, $Typed.Length) }
$Leaks = @($Cases | Where-Object { $R[$_.Name].Log -match '1{32}|2{32}' -or $R[$_.Name].Screen -match '1{32}|2{32}' })
Assert "F10 Token 不會出現在畫面或日誌" ($Leaks.Count -eq 0) "$($Leaks.Name)"

$Migrated = Read-Case "group\config.ini"
Assert "F12 明文密碼加密後從設定檔移除，註解保留" (-not $Migrated.Contains($Password2) -and $Migrated.Contains("# 保留的註解") -and (Read-Case "group\secrets.json").Contains("password/f2@test.invalid") -and -not (Read-Case "group\secrets.json").Contains($Password2))
Assert "F12 可能含有註解的密碼不自動移走" ($Migrated.Contains("Password=$Password1"))
$SavedArgs = Get-Launched "saved" "args_*"
Assert "F12 使用加密保存的密碼登入" ($SavedArgs.Count -eq 2 -and $SavedArgs[0].Contains($SavedPassword) -and $SavedArgs[1].Contains("second"))
Assert "F12 換電腦後無法解密時，仍可進選單並提示重新輸入" ($R.foreign.Started -eq 0 -and $R.foreign.Screen.Contains("無法解密") -and $R.foreign.Screen.Contains("請在選單按 [N] 輸入"))
Assert "F12 可刪除全部保存的資料" ($R.delete.Screen.Contains("✓ 已刪除 3 筆") -and (Read-Case "delete\secrets.json") -notmatch 'token/|password/')
$SecretFileBackup = $script:SecretFile; $script:SecretFile = "$Work\newpass\secrets.json"
Assert "F11 在選單修改既有帳號的密碼" ((Get-Secret "password" "f2@test.invalid") -ceq "new pass 2" -and [regex]::Matches((Read-Case "newpass\config.ini"), '\[Account\d+\]').Count -eq 2)
$script:SecretFile = "$Work\wizard\secrets.json"
$Wizard = Read-Case "wizard\config.ini"
Assert "F11 設定精靈建立設定檔，密碼不以明文寫入" ($Wizard -match '(?s)\[Account1\]\s+Username=w1@test\.invalid\s+Password=\s+DisplayName=WizName\s+Server=us\s+LoginMethod=Password' -and -not $Wizard.Contains("wiz pw") -and (Get-Secret "password" "w1@test.invalid") -ceq "wiz pw")
Assert "F11 精靈完成後直接進入選單" ($R.wizard.Screen.Contains("[1] US - WizName"))
$script:SecretFile = $SecretFileBackup

$Seen = Get-Launched "profile" "settings_*"
Assert "F13 主帳號用大視窗，其他用小視窗，其餘選項不變" ($Seen.Count -eq 2 -and $Seen[0] -ceq $GameSettings -and $Seen[1] -ceq $SmallSettings) "$($Seen -join '|')"
Assert "F13 啟動完成後還原大視窗，並保留備份" ((Read-Case "profile\saved\Diablo II Resurrected\Settings.json") -ceq $GameSettings -and (Read-Case "profile\profiles\Settings_backup.json") -ceq $GameSettings)
Assert "F13 沒有設定時不碰遊戲設定" (-not (Test-Path "$Work\group\profiles"))
$Seen = Get-Launched "winset" "settings_*"
Assert "F13 在選單設定後立即套用" ($Seen.Count -eq 2 -and $Seen[0] -ceq $GameSettings -and $Seen[1] -ceq $SmallSettings)
Assert "F13 視窗設定寫入設定檔" ((Read-Case "winset\config.ini") -match '(?s)\[General\][^\[]*MainWindowSize=3000x1400\s+OtherWindowSize=1280x720\s+MainAccounts=1\s')
Assert "F13 用群組指定會玩的帳號，並選擇其他大小" ((Read-Case "wingroup\config.ini") -match 'MainWindowSize=1920x1080\s+OtherWindowSize=1366x768\s+MainAccounts=1,2\s')
Assert "F13 可停用視窗設定" ($R.winoff.Screen.Contains("✓ 已停用") -and (Read-Case "winoff\config.ini") -match 'MainAccounts=\r?\n')

$Report = @(Get-ChildItem "$Work\report\logs\D2R_Report_*.txt" -ErrorAction SilentlyContinue | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join ""
$Personal = @("f1@", "f2@", "test.invalid", "甲號", $Password2, $env:COMPUTERNAME) + @($env:USERNAME | Where-Object { $_.Length -gt 3 })
$Found = @($Personal | Where-Object { $Report.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
Assert "F15 診斷報告包含版本、設定檢查與日誌" ($Report.Contains($Version) -and $Report.Contains("設定檢查") -and $Report.Contains("D2R 進程已啟動"))
Assert "F15 診斷報告沒有個人資料" ($Report -and $Found.Count -eq 0) "出現: $($Found -join ', ')"

Assert "B20 沒有 handle 是正常情況，不顯示警告" ($R.group.Screen.Contains("沒有需要關閉的 handles（正常）") -and $R.group.Screen -notmatch '\[診斷\]|沒有正常執行')
Assert "B20 handle64 沒有正常執行時才警告" ($R.oddtool.Screen.Contains("handle64.exe 沒有正常執行") -and -not $R.oddtool.Screen.Contains("沒有需要關閉的 handles"))
Assert "F10 等待登入的結果會寫進日誌" ($R.token.Log.Contains("上一個 Token 遊戲已登入"))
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
