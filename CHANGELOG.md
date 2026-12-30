# 更新日誌 (Changelog)

> **版本歷程記錄**：供開發者與使用者快速了解各版本的更新內容
> 使用說明請參閱 [README.md](./README.md) | 技術細節請參閱 [CLAUDE.md](./CLAUDE.md)

---

## [b2.0.0] - 開發中

支援 Token 登入與密碼加密。現有的 `config.ini` 可以直接使用。

> ⚠️ 第一次啟動會把 `config.ini` 的密碼加密移到 `secrets.json`，之後改用舊版要重新填入密碼。

### 新增
- Add - Token 登入，支援有綁驗證器的帳號，多開時自動排隊
- Add - 密碼、Windows 密碼與 Token 加密保存，可在選單查看與刪除
- Add - 視窗大小：會玩的帳號用大視窗，其他帳號自動用小視窗
- Add - 設定精靈：自動找遊戲、從微軟下載 handle64 並檢查簽章、逐步輸入帳號
- Add - 一鍵切換全部帳號的登入方式
- Add - 一次啟動多個帳號，例如輸入 `2,3` 或 `2-5`
- Add - 診斷報告，自動遮蔽個人資料
- Add - 正式下載包，附 SHA-256 與安全說明

---

## [v1.2.0] - 2026-12-29

改善多開穩定度與設定檔檢查。現有的 `config.ini` 不用修改。

### 修復問題
- Fix - `handle64.exe` 關不掉 handle 時，改用 Windows API 關閉，並確認真的關掉 (#3)
- Fix - 日誌的 email 遮罩在 PowerShell 5.1 沒作用，寫入一大段程式碼
- Fix - handle 關閉失敗時誤顯示「沒有需要關閉的 handles」，現在會停止啟動並提示處理方式 (#4)
- Fix - 設定值後面的行尾註解被當成設定內容 (#6)
- Fix - 帳號、密碼含空格或引號時，啟動參數被切開 (#6)
- Fix - handle.exe 初始化可能卡住，加入 5 秒逾時

### 改善
- Add - 遊戲剛啟動、還找不到 handle 時，每秒重試，最多 20 秒 (#5)
- Add - 全部開完後自動關閉最後一個 handle，不用再按 `[C]`；可用 `CloseHandleAfterLaunch=false` 停用 (#7)
- Add - 啟動前檢查 MOD 是否存在，找不到時列出可用的 MOD (#8)
- Add - 啟動前檢查遊戲路徑、伺服器與範例帳號，並指出 config.ini 的行號 (#6)
- Add - 找不到 config.ini 時，偵測未改名或多了 .txt 的檔案 (#6)
- Add - 自動回歸測試 `tests\Run-Tests.ps1`，每次推送時由 GitHub 執行
- Change - 有帳號啟動失敗時停在結果畫面，並顯示成功啟動的數量

---

## [v1.1.0] - 2025-12-27

新增 Windows 用戶切換功能，讓每個帳號可以使用獨立的遊戲設置檔。

### 新增功能
- Add - 支援以不同 Windows 本機用戶啟動遊戲（WindowsUser 參數）
- Add - 每個帳號可使用獨立的遊戲設置（Settings.json）
- Add - 選單顯示 Windows 用戶名稱供識別（紫色 @用戶名）
- Add - 啟動時顯示使用的 Windows 用戶

### 使用場景
- 主帳號使用全螢幕高畫質設置
- 副帳號使用視窗模式低畫質設置
- 不同帳號使用不同的按鍵配置

### 設定方式
```ini
[Account1]
Username=your_email@example.com
Password=your_password
DisplayName=帳號名稱
# Windows 本機用戶名與密碼
WindowsUser=D2User
WindowsPassword=user_pwd
```

---

## [v1.0.1] - 2025-12-21

修復多開時視窗標題設定失敗的問題。

### 修復問題
- Fix - 視窗檢測無法找到已設定自訂標題的 D2R 視窗（導致第二個以後的帳號無法設定視窗標題）

### 技術細節
- 視窗檢測現在也會搜索 `"D2R:"` 開頭的標題（已被重命名的視窗）

---

## [v1.0.0] - 2025-12-21 🎉 正式版

正式版發布！強化日誌系統，提升問題診斷能力，優化使用者體驗。

### 新增功能
- Add - 程式啟動時記錄完整環境資訊（版本、權限、路徑、設定）
- Add - 程式結束時記錄結束狀態
- Add - 日誌記錄 PowerShell 版本與作業系統資訊
- Add - 操作完成後自動倒數返回選單（MenuReturnDelay 參數，預設 5 秒）
- Add - 倒數期間可按任意鍵立即返回
- Add - 自動清理過期日誌檔案（LogRetentionDays 參數，預設 30 天）

### 修復問題
- Fix - 日誌檔案編碼問題（中文顯示亂碼）
- Fix - D2R_Launcher.bat 中文編碼問題
- Fix - D2R_Launcher.bat 版本號與主程式不同步

### 改進
- Improve - 日誌系統使用 UTF-8 編碼確保中文正確顯示
- Improve - BAT 檔案改用純英文避免編碼問題
- Improve - 不再需要手動按鍵返回選單，提升操作流暢度

---

## [b0.9.4] - 2025-10-29

新增每個帳號可指定獨立遊戲路徑的功能，支援不同遊戲版本多開。

Add - 每個帳號可設定獨立的 D2RGamePath（選填，留空使用預設路徑）

---

## [b0.9.3] - 2025-10-25

修正 Windows 10 環境下權限不足導致無法關閉 handle 的問題。

Fix - UAC 提權機制缺陷（即使「以管理員身分執行」也可能只有 Filtered Admin Token，權限不足）
Fix - 強制使用 Start-Process -Verb RunAs 重新啟動，確保獲得 Full Admin Token
Add - AlreadyElevated 內部參數，避免無限循環提權

---

## [b0.9.2] - 2025-10-24

修正 handle 解析錯誤，解決部分使用者環境下無法正確關閉 handle 的問題。

Fix - Handle ID 解析錯誤（正則表達式誤匹配路徑中的字符，導致解析出錯誤的 Handle ID）
Fix - Tokens 解析邏輯不夠嚴格，未驗證關鍵欄位結構
Add - 詳細的解析診斷日誌功能（記錄每一行的解析過程）
Add - Handle.exe 原始輸出記錄到日誌檔案（方便使用者回報問題）

---

## [b0.9.1] - 2025-10-22

新增群組功能，優化啟動流程效率提升 50%。

Add - 群組功能（自訂帳號組合，一鍵啟動特定群組）
Add - DefaultServer 與 DefaultLaunchArgs 功能（選填欄位，支援預設值）
Add - WindowInitDelay 參數化設定（可自訂視窗初始化等待時間）
Add - 選單顯示版本號、伺服器、權限狀態
Add - D2R_Launcher.bat 自動解除檔案封鎖功能
Fix - PS1 右鍵執行時閃退問題
Fix - param() 必須在腳本最前面的語法錯誤
Fix - 提權過程的錯誤處理

---

## [b0.9.0] - 2025-10-18

實作外部設定檔系統與自動提權功能。

Add - 自動提權功能（腳本自動檢測並請求管理員權限）
Add - 外部設定檔系統（config.ini）
Add - 除錯模式（-Debug 參數）
Add - 動態帳號載入（支援任意數量帳號）

---

## [Initial Release] - 2025-10-17

初始版本，實現 D2R 多開與自動登入功能。

Add - 多開功能與自動登入
Add - Handle 關閉機制（繞過遊戲多開限制）
Add - 視窗標題自訂功能（D2R: 編號 - 顯示名稱）
Add - Mutex 避免日誌衝突
