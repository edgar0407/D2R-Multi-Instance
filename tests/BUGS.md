# Bug 紀錄與自動測試

> 每次修改後都要執行，全部通過才能合併。GitHub 也會在每次推送和開 PR 時自動執行。
>
> ```
> powershell -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
> ```
>
> 不需要遊戲、管理員權限或真實帳號，約 30 秒。

**發現新 bug 時**：先在這裡加一列，再把檢查寫進 `Run-Tests.ps1`，確認修正前會失敗、修正後會通過。無法自動檢查的，寫到「需要人工實測」。

## Bug（B）

| 編號 | 問題 | 發現於 |
|---|---|---|
| B01 | 主程式有語法錯誤，右鍵執行就閃退 | b0.9.1 |
| B02 | 主程式沒有 BOM，中文變亂碼 | v1.0.0 |
| B03 | BAT 含中文，開頭變亂碼 | #2 |
| B04 | BAT 與主程式的版本號不同步 | v1.0.0 |
| B05 | 說明文件的範例有行尾註解，照抄就出錯 | #6 |
| B06 | 日誌的 email 遮罩在 PowerShell 5.1 沒作用，寫入一大段程式碼 | 2026-12-29 |
| B07 | 行尾註解被當成設定值 | #6 |
| B08 | 關閉 handle 失敗，卻顯示「沒有需要關閉的 handles」並繼續啟動 | #4 |
| B09 | 帳號、密碼含空格或引號時被切開 | #6 |
| B10 | 找不到新開的遊戲視窗，標題沒設定 | v1.0.1 |
| B11 | 設定填錯時看不出原因 | #6 |
| B12 | 設定檔名稱多了 `.txt`，只說找不到檔案 | #6 |

## 功能（F）

| 編號 | 功能 | Issue |
|---|---|---|
| F01、F02 | 全部開完後關閉最後一個 handle，且可停用 | #7 |
| F03～F06 | handle 晚出現時重試，不需要時不等待 | #5 |
| F07、F08 | `handle64.exe` 關不掉時改用 Windows API | #3 |
| F09 | 檢查 MOD 名稱 | #8 |

## 相容性（C）

目標：Windows 10、Windows 11 的家用版、專業版與 OEM 版本。

| 編號 | 檢查 |
|---|---|
| C01 | 不使用新版 Windows 已移除、家用版沒有，或 PowerShell 6 以上才有的功能 |
| C02 | 不使用 `-replace` 搭配 script block |

自動測試環境是 Windows Server 2022、Server 2025 和 Windows 11（ARM）。GitHub 沒有 Windows 10、家用版或 OEM 版本可用，這些仍要靠使用者回報。

## 需要人工實測

| 項目 | 原因 |
|---|---|
| 真實遊戲多開、登入 | 需要遊戲、帳號與管理員權限 |
| 以 `WindowsUser` 啟動，並用 Windows API 關閉它的 handle | 需要另一個 Windows 用戶與管理員權限 |
| `handle64.exe` 出現 `Error closing handle` 的電腦（#3） | 原因未明，只有部分電腦會發生 |
| 用 `WindowsUser` 開小號後，Battle.net 顯示「正在進行遊戲」（#7） | Battle.net 自己的偵測，本工具無法解決 |
