# AGENTS.md

給所有在這個 repo 工作的 coding agent（Codex、Claude Code……）的唯一守則。產品介紹與使用者面向說明在 [README.md](./README.md)；`CLAUDE.md` 只是指向本檔。**不要再新增其他說明／規劃 md**，需要記錄的東西寫進本檔對應章節。

Pelu：PeluMac 讀取 Mac 上 Claude Code / Codex 的用量配額 → 寫進使用者自己的 iCloud Private Database → iPhone App / Widget / Live Activity 顯示。沒有後端。

---

## 1. 多 agent 協作規則

這個 repo 會同時有 Codex 與 Claude Code 在改，且放在 iCloud Drive。

1. **開工前**跑 `git status`，並看下面「§8 進行中」。別人列為進行中的檔案不要動。
2. **不屬於你這次任務的未提交修改**：不 revert、不 reformat、不 stash、不順手「修」。
3. **提交只 stage 自己改的檔案**（`git add <path>`），禁止 `git add -A` / `git add .` / `git commit -a`。
4. 開始一件跨多檔或跨多次 session 的工作時，在 §8 加一行（agent、範圍、日期）；完成或放棄時刪掉那一行。**未提交就離開時一定要留這一行**，否則下一個 agent 會當成孤兒程式碼。
5. 架構、契約、發版流程有變，直接更新本檔對應章節，不另開文件。

## 2. 專案地圖

```
Apps/Pelu/          iOS app（Dashboard / History / Settings / 通知 / Live Activity 管理）
Apps/PeluMac/       macOS menu bar app（UsageMonitor、Claude hook 安裝、Sparkle、登入啟動）
Apps/PeluWidget/    Widget + Live Activity UI
Apps/Shared/        共用 Assets.xcassets（App icon、logo、provider icon）
Sources/PeluCore/   模型、parser、CloudKit、Codex app-server client（無 UI，可 swift test）
Sources/PeluUI/     共用 SwiftUI 元件與 PeluTheme 色票
Sources/PeluMacPrototype/  SwiftPM 可執行 prototype（非出貨）
Tests/PeluCoreTests/
scripts/            release.sh、generate-sparkle-keys.sh、appcast.xml、DMG 背景
assets/             原始 logo / icon 素材（app 實際用的是 xcassets 內的副本）
```

App target 定義在 `Pelu.xcodeproj`（主要 scheme：`Pelu`、`PeluMac`、`PeluWidget`；Widget 嵌入 iOS app），共用程式碼走 `Package.swift`。

## 3. Build & Test

需要完整 Xcode：

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test --scratch-path "${TMPDIR:-/tmp}/pelu-swiftpm"
xcodebuild -project Pelu.xcodeproj -scheme PeluMac -destination 'generic/platform=macOS' build
xcodebuild -project Pelu.xcodeproj -scheme Pelu    -destination 'generic/platform=iOS'   build
```

Codex JSONL 記憶體回歸用 `python3 scripts/test-memory-regression.py`；加 `--baseline-ref d31f831` 可跑原版（原版超過預設 256 MiB 上限、預期 exit 1），加 `--megabytes 128 --iterations 60` 可跑較大壓力測試。只產生暫存合成資料，不讀使用者對話；macOS `/usr/bin/time -l` 的峰值是 reader probe，不是整個 App。

repo 在 iCloud Drive，build 產物會被加上 `com.apple.FinderInfo`，codesign 會拒簽測試 bundle，所以 SwiftPM 的 build 目錄要放在 iCloud 外（`--scratch-path`；xcodebuild 用 `-derivedDataPath` 同理）。改了 `PeluCore` / `PeluUI` 至少跑 `swift test` + 受影響 app 的 xcodebuild。Sandbox 內 `codesign --verify` 可能誤報失敗，簽章驗證要在完整系統環境跑。

## 4. 資料流與關鍵規則

- **Claude Code**：主來源 `GET https://api.anthropic.com/api/oauth/usage`（`ClaudeUsageAPIClient` / `ClaudeUsageAPIParser`，Claude Code `/usage` 用的非公開端點），token 讀 Keychain `Claude Code-credentials`，涵蓋終端機、IDE、桌面版、claude.ai 的用量。讀取一律透過 `/usr/bin/security find-generic-password -w`，**不要改回 `SecItemCopyMatching`**：Claude Code（含 Claude app 內嵌的那份）每開一個 session 就用 `security` 重寫這個項目好幾次，每次都讓 Pelu 自己的授權失效、要求重新輸入登入密碼，`security` 則一直留在項目的 ACL 裡。只查屬性（`mdat`）不會跳提示，所以先比對修改時間，有變才重新讀 token；使用者拒絕 `security` 的提示時隔 1 小時再試。**不要自己 refresh token**（refresh token 會輪替，可能把 Claude Code 登出）；過期就等 Claude Code 下次執行。端點限流很兇（30–60 秒輪詢會卡 429 數小時，連 Claude Code 的 `/usage` 一起壞），所以 `~/.claude/projects/*/*.jsonl` 有新活動才 5 分鐘一次、沒有則 15 分鐘一次（本地 2–8 點兩者 ×2），失敗退避 5→15→30→60 分鐘；不要調快，也不要偽裝成 claude-code 的 User-Agent。此做法在 Anthropic 條款上屬灰色地帶（文件禁止第三方蒐集／中介 Claude.ai token），改動前先問使用者。資料過期門檻統一用 `UsageMetric.staleAfter`。請求帶 `?cedar_ember=1`：回應的 `cedar_ember` 區塊是 Claude 的免費額度重置卷（`grants[].resets_left`／`ends_at`／`paused`），`ClaudeUsageAPIParser.resetCredits` 只取張數與最近到期時間進 `UsageMetric.resetCredits`；但伺服器依呼叫端判斷資格，Pelu 目前拿到 `eligible: false, ineligible_reason: "surface"`（只對 Claude Code 本身開放），所以實際上讀不到。**不要為了讀重置卷偽裝成 Claude Code**，也絕不呼叫 `/api/organizations/{org}/reset_rate_limits`（那是兌換）。備援是 statusLine hook（`~/.claude/usag-statusline.py`，寫入 `~/.claude/settings.json`），輸出 `~/.claude/usag-status.json`（檔名就是 `usag`，不是錯字）→ `ClaudeCodeParser`；hook 只在終端機 session 執行，IDE 擴充套件不會觸發。兩者取 `measuredAt` 較新者，context / cost 只有 hook 有。這個 token 只有 Claude Code 會 refresh（約 8 小時過期），只用 Claude app 時會過期；`ClaudeUsageAPIClient.credentialState == .expired` 且資料過期時，metric 帶 note 提示到終端機執行一次 `claude`（Mac 面板在資料過期時也會顯示 note）。第三個來源是 Claude app 自己寫的 `~/Library/Application Support/Claude/plan-usage-history.json`（`ClaudeDesktopUsageParser`，`fh` / `sd` = 5 小時 / 7 天 %），只在比 API / hook 新時採用；它幾乎只在 Claude app 啟動時寫入、沒有重置時間，所以超過視窗長度的取樣直接丟掉，不歸零。Claude app 的登入（`config.json` 的 `oauth:tokenCache*`，用 Keychain `Claude Safe Storage` 加密）不要去解。
- **Claude 自動恢復**：Mac 設定「服務帳號」的 `pelu.mac.claudeAutoRecovery` 開關（預設關閉）。只有 `credentialState == .expired` 且合併後的資料超過 `UsageMetric.staleAfter`／沒有量測時才啟動本機已安裝的 `claude`；網路錯誤／429／缺憑證／拒絕 Keychain 不觸發。`ClaudeCodeRecovery` 預設**背景執行、不開視窗**：在 `~/Library/Application Support/Pelu/ClaudeRecovery/Workspace`（權限 0700、空白、非 symlink）用 `/usr/bin/script -q /dev/null` 給 `claude` 一個隱藏 pty（kqueue 對 `/dev/null`、`/dev/tty` 回 EINVAL，Claude Code（Bun）沒有 pty 會崩潰），參數 `--safe-mode --tools "" --strict-mcp-config --mcp-config '{"mcpServers":{}}' --setting-sources ""`，環境去掉 `CLAUDE*`／`ANTHROPIC_*`，stdin 永遠不寫入：不送出模型訊息、不直接 refresh token。啟動前讀 `~/.claude.json` 的 `projects[workspace].hasTrustDialogAccepted`，沒信任就不啟動、直接回 `needsTrust`；**絕不自己寫 `~/.claude.json` 代為信任**。執行中只在記憶體保留最後 16 KB 畫面（不寫 log），去掉 ANSI 後看到信任／`/login` 提示持續 2 秒就停止並回 `needsTrust`／`needsLogin`。成功與否只看 Keychain／`~/.claude/.credentials.json` 的 token `expiresAt`（Claude Code 每次啟動都會重寫 Keychain，修改時間只是觸發檢查）；成功後 `ClaudeUsageAPIClient.credentialsDidChange()` 清掉退避立刻重讀。背景逾時 30 秒，結束時 TERM 再 KILL `script` 與其子程序。每小時最多一次，冷卻時間存 UserDefaults。面板在 `claudeNeedsLogin` 時顯示「立即恢復」：開啟 `ClaudeRecoveryWindow` 引導視窗並 `recoverNow()`（不看開關與冷卻、只擋執行中的重複按下）；成功打勾 1.8 秒後自動關窗，需要信任／登入時列出步驟與「在終端機完成」→ `recoverInTerminal()` 透過 `open -a Terminal` 開 `Recover.command`（`exec 3<&0` 接 Terminal 的 pty，watchdog 300 秒），Pelu 輪詢 token 到期時間最多 300 秒，變新即成功。開關關閉時只回報按鈕那次的結果；舊 CLI 不支援參數或登入失敗時保留手動執行 `claude` 的提示，不跳過 API 輪詢／退避。
- **ChatGPT.app**（原 Codex.app，bundle id 仍是 `com.openai.codex`）的 codex 在 `Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`。
- **Codex**：主來源 `codex app-server` JSON-RPC `account/rateLimits/read`（`CodexAppServerClient` / `CodexQuotaProvider`，`dataSource = officialQuota`）；備援掃 `~/.codex/sessions/**/*.jsonl` 與 `*.jsonl.zst`（`localEstimate`）。目前的 Codex / ChatGPT.app 把結束的 thread 壓成 `.jsonl.zst`（內容一樣是 `token_count` 事件，`state_5.sqlite` 的 `threads.rollout_path` 仍寫 `.jsonl`）；`state_5.sqlite` 的 `tokens_used` 只有累計、沒有 input/cached/output，`thread_history_1.sqlite` 沒有 token 資料，都不讀。macOS 沒有 zstd 函式庫、不加第三方依賴，所以 `PeluCore/ZstdDecoder` 自己解（RFC 8878，串流、記憶體 = 一個 window + 兩個 block，window 上限 16 MiB、不支援 dictionary、不驗 checksum），已對這台 Mac 全部 rollout 與 `zstd` CLI 逐位元組比對過。帳號層級每日 Token 用 app-server `account/usage/read`（不帶 threadId；`CodexAccountTokenUsage`，只有每日總量、包含雲端／其他電腦／ChatGPT，當天的 bucket 結束後才出現），`CodexQuotaProvider` 在 rateLimits 讀成功後最多 30 分鐘讀一次，失敗不影響 quota 退避。同一個 rateLimits 回應的 `rateLimitResetCredits`（免費「Full reset (Weekly + 5 hr)」重置卷）只取張數與最近到期時間存進 `UsageMetric.resetCredits`（選填欄位，舊版 reader 會忽略），面板 Codex 卡片顯示「N 張重置卷可用」；**絕不呼叫 `account/rateLimitResetCredit/consume`**，兌換留給使用者在 Codex 裡做。binary 依序找 ChatGPT.app / Codex.app 內附、NSWorkspace、常見 CLI 路徑。
- **Codex JSONL 資源上限**：`PeluCore/CodexJSONLReader` 一次掃描產生 quota / token / watcher snapshot。64 KiB 分塊、單行最多 1 MiB，跳過超長或無效紀錄；只有 `token_count` 才解 JSON，每次 JSON 解碼有 autorelease pool。快取最多 1,024 份檔案的最新數值、讀取位置、檔案身分與邊界 checksum，不保留對話內容；未變檔案不重讀，append 只解析尾端（額外最多 4 KiB 檢查舊檔案邊界），截短／同大小覆寫／inode 替換會重掃。缺 timestamp 的檔案修改後重掃以維持 mtime 備援語意；未完成末行只保留 offset，完成後重讀。每分鐘依修改時間重新搜尋 sessions 內的舊日期目錄，納入續用對話，當天目錄與已知檔案每次刷新都檢查。只監看最近修改的 128 份檔案，其餘仍由 60 秒輪詢計入，**不可因 watcher 或 cache 上限截斷 token 加總**。`CoalescingRefreshScheduler` 保持一個執行中／一個待處理刷新，開始間隔至少 1 秒；provider 的既有 API 輪詢與認證契約照舊。`.jsonl.zst` 由 `CodexRollout.forEachLine` 串流解壓後走同樣的單行上限；壓縮檔是 Codex 寫完才產生的，不做 append 續讀，檔案身分或 mtime 變了就整份重掃。
- **Cursor**：`GET https://cursor.com/api/usage-summary`（cursor.com/dashboard 前端用的非公開端點，`CursorUsageClient` / `CursorUsageParser`），用 Cursor app 存在 `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`（SQLite `ItemTable`，key `cursorAuth/accessToken`）的 session JWT，組成 cookie `WorkosCursorSessionToken=<sub 去掉 "provider|" 前綴>::<jwt>`（URL-encode）。Bearer header 會 401。**Cursor 3.x 把這個 token 存成 `cursor-safe-storage:v1:…`（用它自己的 Keychain 金鑰加密），不要去解**；改由 PeluMac 設定「服務帳號」的登入視窗（`Apps/PeluMac/CursorSignIn.swift`，非持久 WKWebView 開 cursor.com/dashboard，抓到 `WorkosCursorSessionToken` cookie 就關窗）把 cookie 原值存進 Pelu 自己的 Keychain 項目（`CursorWebSession`，service `org.tobywu.pelu.cursor-session`），`CursorUsageClient.lookupToken()` 優先用它，沒有才讀 Cursor app 的明文 JWT。**不要 refresh / 寫回 token**；過期就請使用者在 Pelu 重新登入。Cursor 正在寫 state 時 5 分鐘、否則 15 分鐘（同樣有凌晨 ×2），失敗退避 5→15→30→60 分鐘。用量是一個帳單週期內的兩個額度：primary = `apiPercentUsed`（指定模型 / API），secondary = `autoPercentUsed`（Auto + Composer），兩者 reset 都是 `billingCycleEnd`，status 取兩者較高。UI 文字用 `UsageMetric.windowTitle(secondary:)`（Cursor 顯示 API / Auto，其他顯示視窗長度）。沒裝 Cursor 就不產生 metric；尚未量到的 placeholder 不上傳 CloudKit。灰色地帶程度同 Claude，改動前先問使用者。
- **Grok Bot**（xAI 與 Cursor 合作的 Electron app，bundle id `com.anysphere.sand`，用 Cursor 帳號登入）：`POST https://api2.cursor.sh/aiserver.v1.DashboardService/GetSandUsageStatus`（Connect JSON，body `{}`，`GrokBotUsageClient` / `GrokBotUsageParser`），用上面同一個 Cursor token（Pelu 自己的登入或 Cursor IDE 明文 token，取 cookie 裡的 JWT）帶 `Authorization: Bearer`。Grok Bot 自己的 token 在 `~/Library/Application Support/Grok Bot/sand-secrets.json`，用 Electron safeStorage（Keychain）加密，**不要去解**，所以這台 Mac 沒有 Cursor token（Pelu 登入或舊版 Cursor IDE）就讀不到。單一每週額度：`usagePercent` → primary，視窗 = `nextResetTimestampUtc − currentPeriodStart`，沒有 secondary（`ProviderKind.hasSecondaryWindow == false`）。`usesPooledEnterpriseAllowance` 沒有個人百分比，不顯示數字。只有 `usagePercent > 0`，或裝了 Grok Bot 且 `hasNonZeroIncludedLimit` 時才產生 metric（`GrokBotUsageStatus.isWorthShowing`）。輪詢：Grok Bot 正在寫 support 資料夾時 5 分鐘、否則 15 分鐘，沒裝 app 時 60 分鐘（同樣有凌晨 ×2），失敗退避 5→15→30→60 分鐘。走 `extraMetrics`，不需要改 CloudKit schema。灰色地帶程度同 Cursor。
- **Antigravity**：`agy usage --json`（官方 CLI，v1.5.22+；`AntigravityUsageClient` / `AntigravityUsageParser`）。Pelu 只執行官方 CLI，agy 自己讀自己的登入，**不讀 `~/.gemini` 憑證、不打 Google 內部配額端點**；CLI 沒登入時不代為登入（子程序 stdin 關閉、PATH 前置假 `open` / `xdg-open`、`BROWSER` 指到假程式，避免開瀏覽器），`AGY_CLI_DISABLE_AUTO_UPDATE=true`，stdout/stderr 不寫 log。binary 依序找 `~/.local/bin/agy`、`/opt/homebrew/bin/agy`、`/usr/local/bin/agy`、`/usr/bin/agy`、`Gemini.app/Contents/Helpers/agy`，也可用 `ANTIGRAVITY_CLI_PATH` 指定；先跑 `agy --version`，低於 1.5.22 顯示更新提示，不 fallback 到 `-p /usage`。`command.data.groups` 每個模型群組（Gemini、Claude/GPT）有 5h / weekly bucket，`remaining_fraction` 轉成已用 %；Pelu 每個週期取各群組中最吃緊的一組，primary = 5h、secondary = weekly，reset 用各 bucket 的 `reset_time`（1970 視為未排定），缺 `remaining_fraction` 是未知不是 0。輪詢：Antigravity app/CLI 有活動 5 分鐘、否則 15 分鐘，失敗退避 5→15→30→60 分鐘。走 `extraMetrics`，不改 CloudKit schema。面板清單舊值會一次性補上 `antigravity`（`pelu.mac.panelProviders.antigravityAdded`）；選單列開關 `pelu.mac.showAntigravity` 預設關閉。
- **配額視窗長度由 provider 決定**，不要寫死 5h / 7d。`UsageMetric.usedPercent` / `weeklyPercent` 是歷史命名，語意是 primary / secondary window。
- **CloudKit**：record type `MacSnapshot`，record name `mac-{macId}`，container 一律用 `MacSnapshotRecord.containerIdentifier`（**不要用 `CKContainer.default()`**）。上傳要序列化／合併，避免 `Server Record Changed` 衝突。以最近成功上傳的內容去重，只有刷新時間改變時每 3 分鐘送一次心跳，跨日、裝置名稱或讀數改變立即送。PeluMac 固定走 Production 環境；iOS Debug 走 Development。
- **`payload` 只放 Claude / Codex**（`ProviderKind.fitsLegacyPayload`）：iOS ≤ 1.1 把 `payload` 當嚴格的 `[UsageMetric]` 解碼，多一個未知 provider 就整台 Mac 消失。其他 provider（Cursor、Grok Bot、Antigravity）放 `extraMetrics`（Bytes，同格式 JSON）。新版 reader 對兩個欄位都逐筆容錯（`LossyMetrics`）。Production schema 沒有 `extraMetrics` 時存檔會被拒，`CloudKitSyncer` 會改成不帶 extras 重送並暫停一小時。**新增欄位要先在 CloudKit Console 的 Development 加好並 Deploy Schema Changes 到 Production**，再發 PeluMac。
- **多 Mac 聚合**（`AggregateSnapshot.displaySnapshot`）：Claude 取最高用量；Codex / Cursor / Grok Bot / Antigravity quota 是帳號層級，取**最新**一筆量測而不是最高值；沒有數字的 placeholder（例如「今日無 Codex 使用紀錄」，沒有 `measuredAt`）只在所有 Mac 都沒有數字時才顯示，否則它會靠較新的 `generatedAt` 蓋掉別台 Mac 的真實讀數。PeluMac 也不上傳沒有 `measuredAt` 的 Codex / Cursor / Antigravity metric（iOS 1.1 沒有這層過濾）。
- **Mac 面板**：顯示多個服務時，上方一排 tile（各自 primary % + secondary 小字），點選的服務在下方顯示完整雙環／橫條卡片（`pelu.mac.selectedProvider`）；`pelu.mac.panelProviders` 是逗號分隔的 provider rawValue，仍相容舊值 `all` / `claude` / `codex`；Grok Bot 出現前存下的清單會在啟動時一次性補上 `grok_bot`（`pelu.mac.panelProviders.grokBotAdded`）。選單列 `pelu.menubar.style` 為 `text`（預設，`C 37%`）或 `rings`（`MenuBarRings` 畫成單張非 template NSImage：外圈 primary 用量、內圈 primary 視窗已過時間、中間 `ProviderKind.menuBarLetter`，Claude C / Codex X / Cursor U / Grok Bot G / Antigravity A）。兩種模式都不放 logo，沒有任何內容可顯示時才退回 logo（否則選單列項目會消失點不到）。PeluMac 是 `LSUIElement`（不出現在 Dock / ⌘Tab），開視窗後要 `NSApp.activate()` 才拿得到鍵盤焦點。用量分析是設定視窗側欄第一頁（`SettingsPane.analysis`，`PeluMacAnalysisView`），面板底部「用量分析」把 `pelu.mac.settingsPane` 設成 `analysis` 再開設定視窗；歷史線段的重置時間容許 10 分鐘誤差（`MacUsageHistory.resetTolerance`，Claude API 的重置時間每次差零點幾秒）。Claude 的「費用估算」由 `ClaudeCostReader` 讀 `~/.claude/projects/**/*.jsonl`（31 天內修改的檔案，只解 `message.usage`／`model`／id／時間，不保留對話內容；同一回覆依 `message.id`+`requestId` 去重，含 resumed session 複製的舊回覆），用 `ClaudeModelPrice` 的 API 公開價換算（快取寫入 5 分鐘 1.25×、1 小時 2× 輸入價，fast mode ×2），每 10 分鐘在背景掃一次、未變的檔案不重讀。省下金額 = API 計價 − 方案月費 × 天數 / 30；方案從 Claude Code 登入的 `subscriptionType`／`rateLimitTier` 偵測（`ClaudeUsageAPIClient.detectedPlan`），可在分析頁手動改（`pelu.mac.claudePlan`）。新模型上市時要更新 `ClaudeModelPrice`。Codex 的「費用估算」由 `CodexCostReader` 讀 `~/.codex/sessions/**` 與 `archived_sessions` 31 天內修改的 rollout（含 `.zst`），只解 `turn_context.model` 與 `token_count` 的 `last_token_usage`（每個 request 一筆；`total_token_usage` 沒變的重複事件跳過，fork 複製的事件以 timestamp + 累計總量去重），用 `CodexModelPrice` 換算：價格抄自 developers.openai.com/api/docs/pricing 的 Standard 表（2026-12-05），單次輸入超過 272K 用 long-context 價，`cache_write_input_tokens` 用 30 分鐘寫入價；表上沒有的模型（例如 `codex-auto-review`）不估價、另列 Token 數，**不要猜價格**，新模型上市先查官方價目再加。只涵蓋在這台 Mac 跑的 thread，雲端與其他電腦的用量只出現在「Token 用在哪裡」的帳號每日 Token。方案從 rateLimits 的 `planType` 偵測（`CodexPlan`：Plus $20、Pro $200、Team/Business 以 Business Standard 月繳 $25），可手動改（`pelu.mac.codexPlan`）；不讀 `~/.codex/auth.json`。iOS 歷史頁優先取每台 Mac 的 `UsageMetric.dailyCostUSD`（既有 payload JSON 內的選填欄位，不加 CloudKit 欄位），由 Mac 每 10 分鐘的本機費用掃描按當天加總，只同步金額。舊資料用 Claude session 費用與 Codex `CodexPricing` 累計差額，當天沒有新增用量時維持 0。iOS Dashboard 卡片有 `bars`（預設，主數字 + 進度條刻度）/ `rings`（主次兩個雙環）兩種，設定頁「顯示」切換，key `pelu.ios.cardStyle`（`UsageCardStyle`）。iOS 中型 widget 只放前兩個 provider，Live Activity 只有 Claude / Codex。
- **Mac 引導視窗**（`MacOnboardingView`）：`pelu.onboardingCompleted` 為 false 是新安裝，走完整設定（歡迎 → 連接工具（可選裝 statusLine 備援）→ iCloud → 選單列樣式 → 完成）；已完成過的人在 `WhatsNew.release`（目前 200 = 2.0）大於 `pelu.whatsNewSeen` 時只看一次「新功能」頁，卡片用真實讀數、沒有資料不放假數字。發有新功能的中／大版時更新 `WhatsNew.release` 與頁面內容，修正版不要動。視窗由選單列面板第一次出現時開啟。
- iPhone 端：`CKQuerySubscription` + silent push 觸發更新；App Group `group.org.tobywu.pelu` 給 Widget 讀。首頁、歷史頁與推播共用進行中的讀取，首頁每分鐘檢查，連續 5 次無變動後最長 5 分鐘，接近離線門檻會提早檢查。重置提醒 ID 為 `reset-<provider>-<slot>` 或 `weeklyreset-<provider>-<slot>`，啟動時只清舊版每台 Mac 的提醒。

## 5. 不可破壞的契約

```
SUFeedURL         https://pelu.wutoby.com/appcast.xml
SUPublicEDKey     pBmFC7cROkIY05Xzcu6tAQipN2iUzz2HUdlhN3rf5qg=   （1.0.11 起；≤1.0.10 是 3BXIeW0MQHP3rPFeLEEO5kL4R6z0JGUau2975UX8GoE=，私鑰已遺失）
DMG asset name    PeluMac.dmg
CloudKit          iCloud.org.tobywu.pelu（record type MacSnapshot，schema v1；欄位 macId / label / schemaVersion / bundleVersion / generatedAt / payload / extraMetrics）
App Group         group.org.tobywu.pelu
Bundle IDs        org.tobywu.pelu / org.tobywu.pelu.widget / org.tobywu.pelu.mac
```

- 改 feed URL → 既有安裝者收不到更新。Sparkle 公鑰只能靠 key rotation 更換：新版必須用同一張 Developer ID 簽、`SUVerifyUpdateBeforeExtraction` 保持關閉，而且 EdDSA 金鑰和 Developer ID 憑證不能在同一版一起換。1.0.11 就是這樣換的。
- `CFBundleVersion` 每次發版必須遞增（Sparkle 以它判斷新版）。`pbxproj` 裡的 `MARKETING_VERSION = 1.0.0` 是佔位，實際版號由 `release.sh` 帶入。
- CloudKit record 欄位只能**新增**、舊欄位要保持可讀，因為新舊版 Mac / iPhone 會同時存在。
- Sparkle `SU*` key 只能放在 `Apps/PeluMac/Info.plist`（Mac target 保持 `GENERATE_INFOPLIST_FILE = NO`），放 `INFOPLIST_KEY_SU*` 會在開設定時 crash。
- 根目錄 `LICENSE` 只放標準 MIT 本文（含 copyright 行）。附加字型署名會讓 GitHub licensee 判成 NOASSERTION；Source Han Serif TC 的 OFL 署名放 `NOTICE`，條文在 `Apps/Pelu/Resources/Fonts/LICENSE.txt`。

## 6. 發版

**目前線上**：PeluMac `2.0.1`（build 18，2026-12-12，修正 Codex 舊對話續用統計、減少重複同步、同步每日費用估算），下一版 build ≥ 19；iOS `1.2`（build 4，READY_FOR_SALE），下一版 build ≥ 5。iOS 走 Xcode Archive → App Store Connect。

iOS 版號用命令列帶入（`MARKETING_VERSION=… CURRENT_PROJECT_VERSION=…`），pbxproj 不動。`xcodebuild archive` / `-exportArchive`（ExportOptions `method=app-store-connect`、`destination=upload`）都加 `-allowProvisioningUpdates`，但**不要帶 `-authenticationKey*`**：那把 API key 沒有 cloud-managed distribution certificate 權限，會匯出失敗；不帶就改用 Xcode 裡登入的帳號雲端簽章，可以直接上傳。build、archive 路徑放在 iCloud 外。

App Store Connect 狀態（唯讀：app、版本、最近 build）與送審：

```sh
python3 scripts/appstore-status.py   # 需要 python3 -m pip install cryptography
python3 scripts/appstore-submit.py <version> <build> --notes-file <whats-new.txt>            # 建立版本（核准後自動發布）、寫入各語系「此版本新功能」、選 build
python3 scripts/appstore-submit.py <version> <build> --notes-file <whats-new.txt> --submit   # 同上並送審
```

build 上傳且處理成 `VALID` 後再跑 submit。共用的 JWT / API client 在 `scripts/appstoreconnect.py`。

- 設定在 repo 根目錄 `.appstoreconnect.local.json`（`key_id`、`issuer_id`、`bundle_id`、`private_key_path`），私鑰在 `.secrets/AuthKey_*.p8`。兩者已被 gitignore，靠 iCloud Drive 在各台 Mac 間同步；新 Mac 要等 iCloud 下載完檔案。
- `private_key_path` 相對於設定檔所在目錄，不依賴特定使用者帳號路徑。
- agent 可以直接執行腳本，但**絕對不要印出、複製或提交私鑰與設定檔內容**。`appstore-status.py` 只讀；`appstore-submit.py` 會寫入，帶 `--submit` 送審前要先得到使用者同意。要再加其他寫入 API（截圖、描述、價格等）前先問使用者。

PeluMac：

```sh
./scripts/release.sh <version> <build>      # build、重簽、notarize、staple、DMG、Sparkle 簽章，印出 appcast <item>
gh release create v<version> dist/PeluMac.dmg --repo TobyWu666/pelu-releases --title "Pelu <version>" --notes "..."
# 把 <item> 貼到 scripts/appcast.xml 最上方並 commit，再複製到 TobyWu666/pelu-web 的 appcast.xml 並 push
# （不必 clone：兩邊內容相同時可用 gh api -X PUT repos/TobyWu666/pelu-web/contents/appcast.xml 帶 sha 直接覆蓋）
```

前置：Keychain 有 Developer ID Application 憑證與 Sparkle 私鑰（首次用 `scripts/generate-sparkle-keys.sh` 產生，Keychain service `https://sparkle-project.org`；備份在 `.secrets/sparkle-ed25519-private-key.txt`，新 Mac 用 `generate_keys -f` 匯入，另有離線備份）、已安裝 Developer ID provisioning profile（`Pelu Mac Developer ID`，必須包含這台 Mac Keychain 裡那張 Developer ID 憑證，換 Mac 時在 developer.apple.com 編輯 profile 勾選憑證並重新下載）、`xcrun notarytool store-credentials pelu-notary`、`brew install create-dmg`。

易踩雷（`release.sh` 已處理，改腳本時別弄壞）：

- Sparkle nested binaries（Updater.app、Autoupdate、XPC）要 inside-out 重簽，否則 notarization 拒收。
- 重簽主 app 要 `--preserve-metadata=identifier,entitlements,flags`，不能拿 source entitlements 覆寫，否則 CloudKit / App Group 失效。
- DMG 背景用 multi-rep `scripts/dmg-background.tiff`，對應 750×500 視窗。
- macOS 會清掉 `$TMPDIR` 裡放久的檔案：build 報 `Sparkle.xcframework` 找不到時，刪掉 `$TMPDIR/pelu-build-release/SourcePackages` 重跑。notarytool `connectTimeout` 多半是網路暫時不穩，重跑即可。

發布後驗證：

```sh
curl -fsSL https://pelu.wutoby.com/appcast.xml | head -40
curl -ILs https://github.com/TobyWu666/pelu-releases/releases/latest/download/PeluMac.dmg | head
spctl --assess --type install --verbose=4 dist/PeluMac.dmg
codesign -d --entitlements - "${TMPDIR:-/tmp}/pelu-build-release/Build/Products/Release/PeluMac.app"   # 要看到 application-identifier 與 team-identifier
```

手動 QA：從 DMG 開啟應提示移到 `/Applications`；登入時啟動實測；重置 onboarding 走完會自動關窗；裝上一版用「立即檢查更新」走完整 Sparkle 升級；開自動下載時背景下載完成要跳出「立即重新啟動」提示（`PeluUpdater` 接 `willInstallUpdateOnQuit`，選單列 app 幾乎不結束，不提示的話更新會一直等著），按「稍後」後設定「一般」要出現重新啟動按鈕；Codex 有活動時 menu bar 顯示 official quota 且 log 無連續 CloudKit conflict。

## 7. 設計原則

色票與字體 token 以 `Sources/PeluUI/PeluTheme.swift` 為準（主色 Pelu Teal `#12B8A6`；狀態色 Lime / Amber / Coral；iOS Dashboard 問候語標題用內嵌的 Source Han Serif TC Bold，其餘用系統字體）。語氣是「桌邊的小儀表」：安靜、清楚、Apple 原生工具感；數字是主角，一張卡片一個主要數字；顏色只在進度與狀態出現；避免童趣、紫藍漸層、厚陰影、霓虹深色。Widget / Live Activity 比主 App 更克制。

## 8. 進行中

格式：`- [agent] 範圍 — 涉及檔案 — 開始日期`

（目前無）
