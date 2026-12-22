<div align="center">

# coralline

**給 Claude Code 用、向 [Powerlevel10k](https://github.com/romkatv/powerlevel10k) 致敬的狀態列。**

十種主題、三種風格、套用主題的 subagent 面板，以及額度消耗預估。<br>
macOS、Linux 與 Git Bash 上是純 Bash，Windows 另有原生 PowerShell renderer。

[![Latest release](https://img.shields.io/github/v/release/Nanako0129/coralline?style=flat-square&label=release&color=d7875f)](https://github.com/Nanako0129/coralline/releases/latest)
[![MIT License](https://img.shields.io/github/license/Nanako0129/coralline?style=flat-square&color=51a6c7)](./LICENSE)
[![Platforms](https://img.shields.io/badge/macOS%20%C2%B7%20Linux%20%C2%B7%20Windows-46506e?style=flat-square)](#平台與效能)

[English](./README.md) · **繁體中文**

[快速開始](#快速開始) · [主題](#主題) · [風格](#風格與版面) · [區段](#區段) · [Subagent 面板](#subagent-面板) · [額度工具](#額度工具) · [設定檔](#設定檔) · [安裝選項](#安裝選項) · [更新](#更新重新設定與移除)

</div>

![Claude Code 輸入框下方的 coralline：三列 powerline 膠囊，顯示目錄、git、model、effort、context、prompt cache、額度、費用與時鐘](./assets/hero.png)

<p align="center"><sub>圖中是預設區段，另外加上選用的 <code>effort</code> 與 <code>cache</code>。</sub></p>

<table>
<tr>
<td width="50%" valign="top"><b>十種主題、三種風格。</b><br>從預設的 <code>claude-coral</code> 到 <code>nord</code>、<code>dracula</code>、<code>tokyo-night</code>，可以畫成 powerline 膠囊、扁平的 lean 文字，或 p10k 風格的 classic 整條底色。</td>
<td width="50%" valign="top"><b>額度一眼看清。</b><br>5 小時與 7 天額度量表附重置倒數，另有選用的消耗率預估，也能在 session 之間同步開啟中的額度視窗。</td>
</tr>
<tr>
<td valign="top"><b>套用主題的 subagent 面板。</b><br>每個 subagent task 各佔一列、依狀態上色，顯示它的 model、context 量表、經過時間，也可以加上 reasoning effort。</td>
<td valign="top"><b>跟著視窗寬度走。</b><br><code>VL_LAYOUT="auto"</code> 會在終端機變窄時，把狀態列折成最多 <code>VL_MAX_LINES</code> 行。</td>
</tr>
<tr>
<td valign="top"><b>執行零成本。</b><br>全程在本機：不連網、不呼叫 API、不用 token。Bash 主列每個 payload 只用一次 <code>jq</code> 解析，預設主列每次 render 只呼叫一次 <code>git</code>（選用的 <code>project</code> 與 <code>stash</code> 會另外呼叫）。</td>
<td valign="top"><b>Claude Code 能跑的地方都能跑。</b><br>macOS 內建的 Bash 3.2、Linux Bash 4+、Git Bash，以及原生 Windows PowerShell 5.1 renderer。</td>
</tr>
</table>

## 快速開始

> **需求：** Bash renderer 需要 `jq` 與 [Nerd Font](https://www.nerdfonts.com/)（設定 `VL_ASCII=1` 可改用不含圖示字元的版本）。Git 為選用，只用於 git 相關區段。Windows 沒有 Git Bash 時，請改用[原生 PowerShell installer](#windows-無-git-bash)。

**請 Claude 安裝。** 把這段貼進 Claude Code：

```text
Please install coralline for me:
fetch https://raw.githubusercontent.com/Nanako0129/coralline/main/INSTALL.md
and follow the playbook in it.
```

Claude 會依環境選擇路徑、在更改偏好前詢問，並使用對應 installer。這會抓取可變的 `main/INSTALL.md`；請先檢閱，或依[信任與安全](#信任與安全)把 playbook、installer 與 payload 釘到同一個已稽核 commit。

**或自己執行 installer**（macOS、Linux 或 Git Bash）：

```bash
curl -fsSL https://raw.githubusercontent.com/Nanako0129/coralline/main/install.sh | bash
```

它會建議最新 release tag，也能選擇可變的 `main`。使用 `--ref v0.23.0` 或其他 ref 可略過詢問。若一行安裝無法執行，使用 [`INSTALL.md` 的 manual fallback](./INSTALL.md#manual-fallback)。

安裝完成後會出現設定選單：直接套用預設值、從 `~/.p10k.zsh` 匯入，或開啟視覺化 wizard，先預覽主題、風格與區段再寫入設定。之後隨時可以重新開啟 wizard：

```bash
bash ~/.claude/coralline/configure.sh
```

## 主題

![十種內建 coralline 主題，各自顯示相同的目錄、git、model、時鐘、額度與費用區段](./assets/themes.png)

內建主題：`claude-coral`、`catppuccin-mocha`、`nord`、`gruvbox-dark`、`tokyo-night`、`mono`、`dracula`、`lunar-pink`、`reverie` 與 `morning-haze`。主題就是指定 `VL_BG_*` 與 `VL_FG_*` 的 `.conf` 檔；wizard 會遞迴掃描 [`themes/`](./themes/) 下的 `.conf`。

你的 `~/.claude/coralline.conf` 通常會先 source 其中一個：

```bash
. "$HOME/.claude/coralline/themes/claude-coral.conf"
```

想自訂主題，複製任一主題檔、改掉顏色，再改成 source 你自己的檔案即可。

<details>
<summary><b>完整主題卡</b>：每個主題在低用量與高用量下的樣子，以及其他區段</summary>
<br>

<table>
<tr>
<td><img src="./assets/theme-claude-coral.png" alt="claude-coral 主題卡"></td>
<td><img src="./assets/theme-catppuccin-mocha.png" alt="catppuccin-mocha 主題卡"></td>
</tr>
<tr>
<td><img src="./assets/theme-nord.png" alt="nord 主題卡"></td>
<td><img src="./assets/theme-gruvbox-dark.png" alt="gruvbox-dark 主題卡"></td>
</tr>
<tr>
<td><img src="./assets/theme-tokyo-night.png" alt="tokyo-night 主題卡"></td>
<td><img src="./assets/theme-mono.png" alt="mono 主題卡"></td>
</tr>
<tr>
<td><img src="./assets/theme-dracula.png" alt="dracula 主題卡"></td>
<td><img src="./assets/theme-lunar-pink.png" alt="lunar-pink 主題卡"></td>
</tr>
<tr>
<td><img src="./assets/theme-reverie.png" alt="reverie 主題卡"></td>
<td><img src="./assets/theme-morning-haze.png" alt="morning-haze 主題卡"></td>
</tr>
</table>

</details>

## 風格與版面

![同樣兩列狀態列，分別以 pill、lean、classic 風格繪製](./assets/styles.png)

`VL_STYLE` 只改變狀態列的形狀、不動主題配色，所以任何主題都能搭配任何風格。

| 風格 | 結果 |
|---|---|
| `pill` | 每個區段有獨立背景的 powerline 膠囊 |
| `lean` | 純色文字，可選分隔、統一背景與端點 |
| `classic` | p10k 統一深色橫條與尾端截角的一字 preset（[PR #40](https://github.com/Nanako0129/coralline/pull/40)） |

Installer 可以從 `~/.p10k.zsh` 匯入選定的風格、色彩與時鐘設定；詳見 [`INSTALL.md` mapping](./INSTALL.md#ai-interview)。

`VL_LAYOUT="auto"` 會量測顯示欄寬並折成最多 `VL_MAX_LINES` 行；Claude Code v2.1.153+ 會提供 `$COLUMNS`，Claude Code 外則退回終端寬度。顯示寬度的實作與可攜性理由見 [PR #10](https://github.com/Nanako0129/coralline/pull/10)。

<details>
<summary><b>自動折行</b>：同一份區段清單在三種行數上限下的樣子</summary>
<br>

![同一份區段清單在窄視窗中，以 VL_MAX_LINES 為 1、2、5 render 的結果](./assets/wrap-demo.png)

</details>

## 區段

預設狀態列是 `dir git model ctx limit5h limit7d cost clock`，其他區段都是選用。把區段列進 `VL_SEGMENTS`，或在 wizard 裡挑選與排序。

| 區段 | 預設啟用 | 顯示內容 |
|---|---|---|
| `dir` | 是 | 目前目錄，過長路徑會摺疊 |
| `project` | 否 | repo 名稱，在所有 worktree 都相同；非 git repo 時隱藏 |
| `git` | 是 | 分支、已暫存 `+`、已修改 `!`、未追蹤 `?`、領先 `⇡`、落後 `⇣` |
| `node` | 否 | pin 檔指定的 Node 版本，或以 `VL_RUNTIME_PROBE=1` 偵測 `PATH`；偵測不到時隱藏 |
| `python` | 否 | 目前 virtualenv、conda 或 pin 檔指定的 Python 版本，或以 `VL_RUNTIME_PROBE=1` 偵測 `PATH`；偵測不到時隱藏 |
| `model` | 是 | 目前使用的 Claude model |
| `relay` | 否 | 這個 session 經由 [model-relay](https://github.com/cablate/model-relay) 實際使用的模型：`↪ claude`、`/provider` 固定或 failover 選中的模型（`↪ glm-5.3`、`· failover`）、Claude 額度用完又沒有備援時的 `↪ claude · limit`、`↪ offline`，或轉發站停止時的 `↪ claude · direct`。讀取 model-relay 為每個 session 寫的狀態檔（`model-relay-status/<session_id>`，需要會寫狀態檔的 model-relay 版本）；沒有時隱藏。僅 Bash renderer；不增加 fork |
| `effort` | 否 | 推理強度：`low`、`med`、`high`、`xhigh` 或 `max` |
| `vim` | 否 | 由 `.vim.mode` 讀取目前 Vim 編輯模式（`N` / `I` / `V`，設 `VL_VIM_STYLE=full` 顯示 `NORMAL` / `INSERT` / `VISUAL`），未啟用 Vim 模式時隱藏。底色預設沿用 `VL_BG_DIR` / `VL_BG_GIT_OK` / `VL_BG_COST`（部分主題另有設定；可用 `VL_BG_VIM_NORMAL` / `VL_BG_VIM_INSERT` / `VL_BG_VIM_VISUAL` 自訂） |
| `subagents` | 否 | 目前正在執行的 subagent 數量（`⇉ 2`），沒有時隱藏。資料來自 agy 的 payload，在 pi 則來自 [pi-subagents](#picoding-agent)；Claude Code 不提供這份清單，所以在 Claude Code 裡不會顯示（請用 [Subagent 面板](#subagent-面板)） |
| `ctx` | 是 | context 用量條與輸入、輸出、快取 token 數 |
| `cache` | 否 | prompt cache 命中率，以及快取失效的倒數；失效後顯示 `cold` |
| `toks` | 否 | 最後一則回應的生成速度（每秒輸出 token 數，不含 prefill）；`≥` 表示改用含 prefill 的替代值 |
| `ttft` | 否 | 最後一則回應的第一個 token 等待時間；推算不出來時隱藏 |
| `limit5h` | 是 | 五小時額度量表與重置倒數 |
| `limit7d` | 是 | 七天額度量表與重置倒數 |
| `fable` | 否 | 有自己每週上限的模型（`/usage` 裡 Fable 那一項）的量表與重置倒數，Claude Code 不會把它傳給 statusline。讀取 [model-relay](https://github.com/cablate/model-relay) 依每次回應的 rate-limit 標頭為每個 session 寫的用量檔（`model-relay-status/<session_id>.limits`；需要會寫這個檔的 model-relay，cablate/model-relay#9，尚未發版）；沒有檔案時隱藏，這個 session 第一次收到該模型的回應前也隱藏。檔案是 session 自己的，不會顯示其他帳號的視窗。設定 `VL_RELAY_LIMITS=1` 後，`limit5h` 與 `limit7d` 在 payload 還沒有任何視窗時也會用同一個檔案裡自己的視窗。僅 Bash renderer；不增加 fork |
| `burn` | 否 | 綁定中的 5h 或 7d 額度到達 100% 的預估時間 |
| `lines` | 否 | 本次 session 新增與刪除的行數 |
| `cost` | 是 | 本次 session 花費（USD） |
| `style` | 否 | 目前 output style |
| `duration` | 否 | session 經過時間 |
| `stash` | 否 | git stash 數量 |
| `clock` | 是 | 12 或 24 小時制時鐘 |

量表會從綠色變成 50% 的黃色與 75% 的紅色；兩個門檻都能自訂。`cache` 使用同樣的門檻但方向相反，因為命中率高才是好結果：低於 50% 轉黃、低於 25% 轉紅。

<details>
<summary><b><code>cache</code>、<code>toks</code> 與 <code>ttft</code> 怎麼量測</b></summary>
<br>

`cache` 需要 Claude Code v2.1.263 以上，`prompt_cache` 是從該版本開始出現在 statusline payload 裡。session 送出第一個 request 之前這一段會自我隱藏。倒數在一小時以內會顯示秒數（`10m12s`、`42s`），超過一小時則不顯示（`1h06m`）；快取失效之後，或從來沒熱過的情況，倒數會換成 `cold`。百分比是這個 session 的累計命中率，兩種情況下都仍然是真實數字，不會被歸零：`cold` 告訴你的是後面還有沒有一份活著的快取。倒數顯示的是「上次 render 當下」的值，不是即時時鐘：Claude Code 只在 payload 事件（以及快取到期的那一刻）重繪 statusline，不會每秒重繪，除非你在 settings 裡設定 `statusLine.refreshInterval`。

`toks` 是最後一則回應的生成速度：這則回應的 output token 數（含 thinking token），除以從第一個 token 到最後一個 token 的時間。`ttft` 是第一個 token 出來之前的等待時間。statusline payload 沒有這兩個值，所以每則回應結束時，coralline 會讀一次 session transcript 的尾端來推算：每個串流的 block 結束時都會記下時間戳，thinking block 另外記錄它串流了多久，由此可以定位第一個 token。回應如果是以文字或 tool call 開頭，就沒有這個記號，這時 `ttft` 會隱藏，`toks` 改顯示含 prefill 的速度，並加上 `≥`，因為這個數字只可能低估生成速度。這個替代值是這則回應的 output token 數除以上次 render 之後新增的 API 時間（payload 的 `total_output_tokens` 是最後一則回應的數字，`total_api_duration_ms` 是整個 session 所有 request 的總和）；同一段時間裡有 subagent 或其他 request 完成，數字會偏低；沒有設定 `statusLine.refreshInterval` 時，在兩則回應之間執行的 subagent 會整筆算到下一則回應頭上。tool call 永遠不會算進去，因為那個總和只包含 API 時間。只要任一個 segment 在清單裡，coralline 就會在 `~/.claude/coralline/toks-*` 為每個 session 留一個小檔案（只保留最近 32 個 session），量到第一則回應之前顯示 `… tok/s`，在結束一則回應的那次 render 多花一次 `tail` 和一次 `jq`（transcript 還沒寫完的話最多再重試兩次），中間的 render 不會。session 送出第一個 request 之前兩者都會自我隱藏。wizard 預覽沒有 transcript，所以預覽裡只會看到 `… tok/s`，不會出現 `ttft`。

</details>

## Subagent 面板

![coralline 主狀態列下方的五列 subagent 面板，包含執行中、已完成與失敗三種狀態](./assets/subagent-panel.png)

Claude Code 執行 subagent 時，會在輸入框下方顯示一個面板。coralline 可以替這些列套用主題，並加上每個 task 的 model、context 量表與經過時間。明確啟用或停用：

```bash
bash ~/.claude/coralline/configure.sh --subagent-rows=on
bash ~/.claude/coralline/configure.sh --subagent-rows=off
```

Claude Code 已將這些列所依賴的 `subagentStatusLine` 設定標為棄用，並表示未來的版本會停止支援。目前仍可使用：以 macOS 版本實測，2.1.326 到 2.1.354 之間測過的每一版都會畫出這些列，同時在畫面上顯示棄用警告；2.1.323 到 2.1.325 則會忽略這個設定，顯示預設樣式。不想看到警告的話，用 `--subagent-rows=off` 停用（原生 installer 用 `-SubagentRows off`）。

Bash install-only 與一般更新不會自行新增或刪除 `subagentStatusLine`；只有 wizard 選擇或上方明確指令才會改動，而且不會動到其他工具的設定。Bash 的更新也會原樣保留已經指向這份安裝的 `statusLine`（`refreshInterval`、`padding`、包過的指令）；`install.ps1` 仍然每次都重寫它。wizard 覆寫 `coralline.conf` 時，原本的檔案會留在旁邊，檔名是 `coralline.conf.bak.<timestamp>`。原生 installer 預設使用 `-SubagentRows preserve`，只有明確指定 `on` 或 `off` 才改設定。

| `VL_SUB_SEGMENTS` 值 | 顯示內容 |
|---|---|
| `name` | task identity 與 label，依狀態上色 |
| `model` | per-task model |
| `effort` | per-task 實際使用的推理強度（選用；`VL_BG_SUB_EFFORT`，未設時沿用 `VL_BG_EFFORT`） |
| `ctx` | context 用量條與 token 數 |
| `elapsed` | 經過的 wall-clock 時間 |

預設順序是 `name model ctx elapsed`。要加上 effort，設定 `VL_SUB_SEGMENTS="name model effort ctx elapsed"`。

<details>
<summary><b>版本需求與缺欄位時的行為</b></summary>
<br>

每個 task 的 model 與 context 欄位需要 Claude Code v2.1.205+。在 v2.1.211，coralline 會從 task sidecar 恢復 payload 缺少的本機 `agentType` role；沒有 sidecar 時仍會使用 payload 的 name 與 label。缺少 model 或 start time 時只隱藏對應區段。只有 token count 缺失或無效時才會隱藏 `ctx`；沒有有效 context size 時仍顯示 glyph 與 bare token count，只省略量表與百分比。列由 panel event 觸發重繪，不是固定每秒輪詢；原生 main-session 列會保留。選用的 `effort` 區段顯示 Claude Code 對每個本機 agent 實際送出的 effort，讀自該 agent transcript 裡記錄的第一筆回應，所以定義檔沒寫 `effort:` 的 agent 也會顯示它實際跑的模型預設值。agent 寫出第一筆回應後才會出現；Haiku 4.5 則維持隱藏，因為 Claude Code 不會對它送 effort。每次 panel 重繪時，每個 transcript 最多讀 64 行，在 macOS 上量到每個 task 6–12ms。設計與現行 fallback 行為可追溯到 [issue #45](https://github.com/Nanako0129/coralline/issues/45) 與 [PR #44](https://github.com/Nanako0129/coralline/pull/44)。

</details>

## 額度工具

### 消耗率區段

![burn 區段在狀態列中的樣子，以及它的各種狀態：重置前耗盡、勢均力敵、餘裕充足、永遠用不完、閒置、暖機中](./assets/burn-segment.png)

把 `burn` 加入 `VL_SEGMENTS`，即可顯示綁定中的 5h 或 7d 額度到達 100% 的預估時間。它預設關閉；列在清單中時會把樣本寫入 `~/.claude/coralline/burn-5h.tsv`，移除後停止寫入。`CORALLINE_BURN_WINDOW` 預設為 600 秒。payload 有 7d 視窗卻沒有 5h 視窗時（方案沒有 5h 限制，或 session 閒置超過自己的 5h reset），不論有沒有開 `VL_LIMIT_SYNC` 都不做 5h 預估：burn 改綁 7d，或顯示 idle。動機與 estimator 契約見 [issue #17](https://github.com/Nanako0129/coralline/issues/17)。

### 跨 session 額度同步（選用）

設定 `VL_LIMIT_SYNC=1`，讓會重繪的 session 透過 `limit-5h.d` 與 `limit-7d.d` 共用帳號仍開放的 5h 與 7d 視窗。session 自己的有效讀數永遠優先；只有 session 完全沒有讀數時，才使用仍開放的 stored window。即使 stored window 比較新也不會蓋過有效讀數，因為 store 不帶帳號身分：同一個設定目錄裡，較新的視窗通常屬於另一個帳號（`/login` 切換，或 relay 的 fallback 帳號）。payload 有 7d 視窗卻沒有 5h 視窗時，永遠不借用 stored 5h window，也不做 5h burn 預估：這代表帳號沒有 5h 限制，或 session 閒置超過自己的 5h reset（Claude Code 會丟掉已過期的視窗），而 store 無法分辨它的視窗屬於哪個帳號。它預設關閉、沒有 API 存取，也無法刷新完全閒置的 session。store 位於 `~/.claude/coralline`；若有設定 `CLAUDE_CONFIG_DIR`，則改為 `$CLAUDE_CONFIG_DIR/coralline`，burn 樣本與 float 檔案同理，因此兩個 Claude 設定目錄各自保有獨立狀態，不會互相覆蓋視窗。原始 redraw-only 契約見 [PR #24](https://github.com/Nanako0129/coralline/pull/24)，無讀數 fallback 見 [PR #64](https://github.com/Nanako0129/coralline/pull/64)。

### Float readout（選用）

設定 `VL_FLOAT=1`，每次 render 都會把純文字一行寫入 `~/.claude/coralline/float.txt`。`VL_FLOAT_SEGMENTS` 預設為 `model ctx cost`。coralline 不提供 display carrier；這個檔案就是 integration seam，repo 另附一個不受支援的 [iTerm2 範例](./example/float-display-iterm2/)。設計邊界記錄在 [issue #15](https://github.com/Nanako0129/coralline/issues/15)。

## 設定檔

Bash 讀取 `~/.claude/coralline.conf`，原生 renderer 也能讀同一個檔案。它是會被 source 的 shell 語法，通常從一個內建主題開始：

```bash
. "$HOME/.claude/coralline/themes/claude-coral.conf"
```

| 變數 | Runtime 預設值 | 說明 |
|---|---|---|
| `VL_STYLE` | `pill` | `pill`、`lean` 或 `classic` |
| `VL_LEAN_SEP` | 空 | 僅 `lean`/`classic`：segment 之間的文字，例如 `"·"` |
| `VL_LEAN_BG` | 空（`classic`：`VL_BG_BAR`，否則 `238`） | 僅 `lean`/`classic`：整列共用的一個背景色 |
| `VL_LEAN_CAP_L` / `VL_LEAN_CAP_R` | 空（`classic`：右端 cap 為 `VL_SEP`，`VL_ASCII=1` 時無） | 僅 `lean`/`classic`：以 `VL_LEAN_BG` 顏色繪製的開頭與結尾 cap 字符；需搭配 `VL_LEAN_BG` |
| `VL_LEAN_FG` | 空 | 僅 `lean`/`classic`：取代一般文字顏色（`VL_FG_TEXT`）；量表與狀態顏色（`ctx`、`cache`、額度、`burn`、`lines`、`toks`、`ttft`）維持原色；空 = 各 segment 自己的強調色 |
| `VL_LAYOUT` | `fixed` | 每個 `VL_SEGMENTS*` 固定一列；`auto` 會響應式折行單一清單 |
| `VL_MAX_LINES` / `VL_WRAP_MARGIN` | `3` / `4` | `auto` 的行數上限與右側留白 |
| `VL_SEGMENTS` | `dir git model ctx limit5h limit7d cost clock` | 第一列，亦是 `auto` 模式的完整清單 |
| `VL_SEGMENTS2` / `VL_SEGMENTS3` | 空 | 選用的固定第二、三列 |
| `VL_HEAD_SEGMENTS` | 空 | 在其他 segment 上方獨立成一行顯示的 segment，兩種 layout 都適用（例如 `"relay"`）；不計入 `VL_MAX_LINES`，全部隱藏時整行不印。僅 Bash renderer；請直接寫在 `coralline.conf`（wizard 不會保留） |
| `VL_RELAY_LIMITS` | `0` | 設成 `1` 時，在 payload 還沒有任何視窗（session 剛啟動或剛 resume）的期間，`limit5h` 與 `limit7d` 會顯示 model-relay 用量檔（見 `fable`）裡這個 session 自己的 5h 與 7d 視窗。順序在 `VL_LIMIT_SYNC` 的共用 store 之前，因為 store 分不出帳號；同一個視窗在 store 裡有較高的百分比時保留 store 的。payload 有讀數後，或沒有那個檔案時，沒有作用。僅 Bash renderer |
| `VL_RELAY_MODEL` | `0` | 設成 `1` 時，非 Claude 路由下 `model` 會顯示 model-relay 目前啟用的模型（同時在有顯示 `model` 的版面隱藏 `relay` 裡重複的 `pinned` 項目，仍保留 `failover`、`limit`、`offline`、`direct` 與第二帳號標記），`effort` 也會改顯示 `model-relay-status/<session_id>` 的選用第三個 TAB 欄位（需要會寫入第三欄位的 model-relay，cablate/model-relay#13，尚未釋出）。僅 Bash renderer |
| `VL_RELAY_ISOLATE` | `0` | 設成 `1` 時，在 model-relay 將 Claude Code session 路由至非 Claude 模型（`pinned` 或 `failover`，排除 `claude`/`claude/*`）期間隔離 Claude 專用欄位：隱藏 Claude Code 本地估算的 `cost` 與 `fable`、清除 payload 內的 Claude `rate_limits`，並不讓 `limit5h`/`limit7d`/`burn` 借用 Claude 共用 store。若路由模型為 `acp-gemini*` 或 `agy-gemini*`（`agy/gemini*`）且啟用 `VL_LIMIT_SYNC=1`，`limit5h`/`limit7d`/`burn` 會改讀既有的 `*-agy-gemini` 同步 store（無資料或過期自動隱藏）；其餘非 Claude 路由則直接隱藏。僅 Bash renderer |
| `VL_CLOCK` / `VL_CLOCK_SECONDS` | `12h` / `1` | `12h`、`24h` 或 `off`；秒數開關 |
| `VL_BAR_WIDTH` | `5` | 量表寬度 |
| `VL_BAR_FILL` / `VL_BAR_EMPTY` | `▰` / `▱` | 量表字符 |
| `VL_CTX_GLYPH` / `VL_PROJECT_GLYPH` / `VL_CACHE_GLYPH` | `⬡` / `⬢` / `⛁` | context、project 與 cache 字符 |
| `VL_PATH_DEPTH` / `VL_NAME_MAX` | `4` / `0` | 路徑摺疊與選用的名稱截斷 |
| `VL_DISPLAY_HOME` | `""` | 在 `dir` 區段將此目錄前綴縮寫為 `~` 而非 `$HOME`（適用於隔離的 profile 目錄） |
| `VL_COST_DECIMALS` | `2` | 費用顯示精度 |
| `VL_CTX_ALWAYS_SHOW` / `VL_COST_ALWAYS_SHOW` | `0` / `0` | 把有效但缺失／空白的 context 或 cost 顯示為零 |
| `VL_CTX_CACHE_TOKENS` | `1` | 設為 `0` 可隱藏 `ctx` 區段裡的 `cr:`／`cw:` 快取 token 數 |
| `VL_WARN_PCT` / `VL_HOT_PCT` | `50` / `75` | 量表變色門檻 |
| `VL_ASCII` | `0` | 設為 `1` 停用 Nerd Font 字符 |
| `VL_RUNTIME_PROBE` | `0` | 無 pin 時讓 `node` 與 `python` 偵測 `PATH`；每次 render 會增加 fork |
| `VL_GIT_CACHE_TTL` | `0` | 每個目錄重用 `git status` 結果的秒數（僅 Bash renderer；`0` = 關閉）；git 標記最多可能落後工作樹這麼久。`stash` 與 `project` 每次 render 都會重新讀取 |
| `VL_BG_*` / `VL_FG_*` | 依主題 | 256 色編號或 `"R,G,B"` |

## 安裝選項

[快速開始](#快速開始)涵蓋 Bash 安裝。這一節說明 PowerShell-only 的 Windows，以及如何把每一次下載都釘選到同一個已稽核的 commit。

### Windows 無 Git Bash

`statusline.ps1` 是原生 Windows PowerShell 5.1 renderer。它不需要 Bash、`jq`、WSL、archive 解壓工具或 Git；`git.exe` 是選用項目，只用來啟用 `git`、`stash` 與 `project`。它支援和 Bash 相同的風格、版面、state-backed 功能、float 輸出與套用主題的 subagent 列；主列區段除了 `relay` 與 `fable` 以外也都相同。`VL_HEAD_SEGMENTS`、`VL_GIT_CACHE_TTL`、`VL_RELAY_LIMITS`、`VL_RELAY_MODEL` 與 `VL_RELAY_ISOLATE` 同樣只有 Bash 支援，原生 renderer 會略過它們。

以下 bootstrap 會跟隨可變的 `main`，在下載可執行 installer 前先解析成 commit，再把同一個 commit 傳給 `install.ps1`：

```powershell
& { $ErrorActionPreference='Stop';$repo='Nanako0129/coralline';$ref='main';$subagentRows="preserve";if($subagentRows -cnotin @("preserve","on","off")){throw "invalid SubagentRows"};$runtime="auto";if($runtime -cnotin @("auto","native","bash")){throw "invalid Runtime"};if($repo -notmatch '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/[A-Za-z0-9._-]{1,100}$' -or $ref -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]*$' -or $ref.Length -gt 200 -or $ref.Contains('..') -or $ref.Contains('//') -or $ref.Contains('@{') -or $ref.EndsWith('/') -or $ref.EndsWith('.') -or $ref -match '(?i)(^|/)[^/]*\.lock($|/)'){throw 'invalid Repo or Ref'};$safe={param([string]$p,[string]$label,[bool]$cmd=$false);if([string]::IsNullOrWhiteSpace($p) -or $p -match '[\x00-\x1f\x7f-\x9f]' -or $p.StartsWith('\\') -or $p.StartsWith('//') -or $p.IndexOf(':',2) -ge 0){throw "$label is not a safe local path"};$full=[IO.Path]::GetFullPath($p).Replace('/','\');$root=[IO.Path]::GetPathRoot($full);if($root -notmatch '^[A-Za-z]:\\$'){throw "$label is not on a local drive"};$drive=New-Object IO.DriveInfo($root);if($drive.DriveType -eq [IO.DriveType]::Network){throw "$label is on a network drive"};if($cmd -and ($full.Contains('"') -or $full.Contains('%') -or $full.Contains('!'))){throw "$label is not cmd-safe"};$current=$root;foreach($part in $full.Substring($root.Length).Split(@([char]'\'),[StringSplitOptions]::RemoveEmptyEntries)){$current=[IO.Path]::Combine($current,$part);$item=Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue;if($null -eq $item){break};if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw "$label contains a reparse point"}};if($full.Length -gt $root.Length){$full=$full.TrimEnd('\')};return $full};$fetch={param([uri]$uri,[long]$cap,[string]$label);if($uri.Scheme -cne 'https' -or ($uri.Host -cne 'api.github.com' -and $uri.Host -cne 'raw.githubusercontent.com') -or $uri.UserInfo -or $uri.Query -or $uri.Fragment){throw "unexpected $label URI"};$request=[Net.HttpWebRequest]::Create($uri);$request.Method='GET';$request.AllowAutoRedirect=$false;$request.Timeout=15000;$request.ReadWriteTimeout=15000;$request.UserAgent='coralline-bootstrap';$response=$null;try{$response=[Net.HttpWebResponse]$request.GetResponse();if($response.StatusCode -ne [Net.HttpStatusCode]::OK -or $response.ResponseUri.AbsoluteUri -cne $uri.AbsoluteUri){throw "$label request failed or redirected"};if($response.ContentLength -gt $cap){throw "$label Content-Length exceeds limit"};$input=$response.GetResponseStream();$memory=New-Object IO.MemoryStream;try{$buffer=New-Object byte[] 8192;$total=0L;while(($read=$input.Read($buffer,0,$buffer.Length)) -gt 0){$total+=$read;if($total -gt $cap){throw "$label stream exceeds limit"};$memory.Write($buffer,0,$read)};if($response.ContentLength -ge 0 -and $total -ne $response.ContentLength){throw "$label download was truncated"};return ,$memory.ToArray()}finally{if($null -ne $input){$input.Dispose()};$memory.Dispose()}}finally{if($null -ne $response){$response.Dispose()}}};$old=[Net.ServicePointManager]::SecurityProtocol;$tmp=$null;$made=$false;$code=0;try{[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12;$parts=$repo.Split('/');$commit=$ref;if($commit -cnotmatch '^[0-9a-f]{40}$'){$api=[uri]('https://api.github.com/repos/'+[uri]::EscapeDataString($parts[0])+'/'+[uri]::EscapeDataString($parts[1])+'/commits/'+[uri]::EscapeDataString($ref));$strict=New-Object Text.UTF8Encoding($false,$true);try{$payload=$strict.GetString((& $fetch $api 1MB 'commit resolution'))|ConvertFrom-Json}catch{throw ('commit resolution response is invalid: '+$_.Exception.Message)};if($null -eq $payload -or $payload.PSObject.Properties.Name -notcontains 'sha'){throw 'commit resolution response has no sha'};$commit=[string]$payload.sha;if($commit -cnotmatch '^[0-9a-f]{40}$'){throw 'commit resolution returned an invalid sha'}};$uri=[uri]('https://raw.githubusercontent.com/'+[uri]::EscapeDataString($parts[0])+'/'+[uri]::EscapeDataString($parts[1])+'/'+$commit+'/install.ps1');$bytes=& $fetch $uri 1MB 'installer';$tempRoot=& $safe ([IO.Path]::GetTempPath()) 'TEMP';$tmp=& $safe ([IO.Path]::Combine($tempRoot,('coralline-install-'+[guid]::NewGuid().ToString('N')+'.ps1'))) 'installer temp';$output=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None);$made=$true;try{$output.Write($bytes,0,$bytes.Length);$output.Flush($true)}finally{$output.Dispose()};$checked=& $safe $tmp 'downloaded installer';if($checked -cne $tmp){throw 'installer temp identity changed'};$tokens=$null;$errors=$null;[void][Management.Automation.Language.Parser]::ParseFile($tmp,[ref]$tokens,[ref]$errors);if($errors.Count -ne 0){throw ('downloaded installer parse failed: '+$errors[0].Message)};$exe=& $safe ([IO.Path]::Combine($PSHOME,'powershell.exe')) 'PowerShell executable' $true;if(-not [IO.File]::Exists($exe)){throw 'trusted powershell.exe is missing'};$psi=New-Object Diagnostics.ProcessStartInfo;$psi.FileName=$exe;$psi.UseShellExecute=$false;$psi.Arguments='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "'+$tmp+'" -Repo "'+$repo+'" -Ref "'+$commit+'"';$psi.Arguments+=" -SubagentRows "+[char]34+$subagentRows+[char]34;if($runtime -cne "auto"){$psi.Arguments+=" -Runtime "+[char]34+$runtime+[char]34};$process=New-Object Diagnostics.Process;$process.StartInfo=$psi;try{if(-not $process.Start()){throw 'installer child did not start'};$process.WaitForExit();$code=$process.ExitCode}finally{$process.Dispose()}}finally{[Net.ServicePointManager]::SecurityProtocol=$old;if($made -and $null -ne $tmp -and [IO.File]::Exists($tmp)){$checked=& $safe $tmp 'installer cleanup';if($checked -cne $tmp){throw 'refusing unexpected cleanup path'};$item=Get-Item -LiteralPath $tmp -Force;if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'refusing reparse-point cleanup'};[IO.File]::Delete($tmp)}};if($code -ne 0){exit $code} }
```

要安裝已稽核的 release 或 commit，請複製同一行，只把 `$ref='main'` 換成選定的 tag 或 40 字元 SHA。branch 或 tag 都可能移動；bootstrap 會先解析再下載。原生 installer 管理 `statusline.ps1` 與十個 shipped themes（選到 Bash runtime 時再加上 `statusline.sh`）、精確合併最上層 `statusLine`、除非明確指定 `on` 或 `off` 否則保留 `subagentStatusLine`、永不建立或修改 `coralline.conf`，且不會把 custom themes、state 與 float 輸出納入替換。現行契約見 [`INSTALL.md`](./INSTALL.md)，歷史設計見[原生 installer PR #55](https://github.com/Nanako0129/coralline/pull/55)。

<details>
<summary><b>Refresh interval、runtime 選擇，以及兩種 renderer 如何讀取 <code>coralline.conf</code></b></summary>
<br>

原生 renderer 下，`install.ps1` 寫入的是 `statusLine.refreshInterval: 2`，不是 `1`：只要下一個 refresh tick 觸發，Claude Code 就會 `abort()` 正在進行中的 statusline render，而原生 PowerShell renderer 一次 render 接近一秒，所以 1 秒的 tick 幾乎每次都會在 render 完成前把它中斷。重新執行 `install.ps1` 時，installer 每次都會整個替換 `statusLine` 值，所以既有的 `refreshInterval`（不論是 `1`、`5` 或其他任何值）在選用原生 renderer 時會變成 `2`，選用 Bash renderer 時會變成 `1`。

`install.ps1` 也會透過 `-Runtime auto|native|bash`（bootstrap 裡的 `$runtime`）決定 Claude Code 要執行哪個 renderer。預設的 `auto` 在 Git for Windows 以全機安裝裝在標準位置（`HKLM\SOFTWARE\GitForWindows` 的 `InstallPath`，否則為 `%ProgramFiles%\Git`），且該 `bash.exe` 找得到 `jq` 時，選用 Bash renderer，也就是經由 Git Bash 執行 `statusline.sh`，搭配 `refreshInterval: 1`；否則退回原生 renderer。它會印出選用的 runtime，退回時也會印出原因。`-Runtime native` 維持原生 renderer，完全不偵測 Git Bash；`-Runtime bash` 要求 Git Bash 與 `jq` 都在，缺任何一個就會在改動任何東西之前停下。使用者層級（per-user）安裝的 Git 以及 Scoop 這類以 junction 安裝的 Git 都不會被偵測到，所以 `auto` 在這些環境會退回原生，`-Runtime bash` 則會拒絕。installer 是在自己的環境裡檢查 `jq`；Claude Code 執行 statusline 時用的是它自己的環境，所以那邊也必須找得到 `jq`。

兩個 renderer 對待 `coralline.conf` 的方式不同。Bash renderer 把它當成 shell 程式碼 source，所以裡面的內容每次 render 都會被執行；原生 renderer 只解析、不執行任何東西。在預設的 `auto` 下，原生安裝在裝有 Git Bash 與 `jq` 的機器上重新執行 `install.ps1` 時會切換成 Bash renderer；只要 installer 選用 Bash renderer，不論是 `auto` 或 `-Runtime bash`，都會印出一行說明，指出這個 renderer 會執行 `coralline.conf`。要維持原生 renderer，請在 bootstrap 設定 `$runtime="native"`，或傳入 `-Runtime native`。兩個 renderer 會並存安裝，切回原生時絕不刪除 `statusline.sh`，而且即使在 `-SubagentRows preserve` 下，內容是另一個 runtime 針對這個安裝位置的 coralline 指令，或是針對這個安裝位置但指向不同 `bash.exe`（例如舊的 Git 位置）的 Bash 指令，這樣的 `subagentStatusLine` 也會移到選定的 runtime。

</details>

### agy（Antigravity CLI）

coralline 也能在 [agy](https://antigravity.google/) 裡渲染：agy 的自訂 status line 傳入的 JSON payload 與 Claude Code 的格式相近。把 agy 的 `statusLine` 指向 Claude Code 執行的同一個指令即可，寫在 agy 的 `settings.json`（macOS 上是 `~/.gemini/antigravity-cli/settings.json`），或用 agy 自己的 `/statusline` 指令設定：

```json
{
  "statusLine": { "type": "command", "command": "bash ~/.claude/coralline/statusline.sh", "enabled": true }
}
```

Windows 上請複製 installer 寫進 Claude Code `settings.json` 的 `statusLine.command`。兩種 renderer 都會辨識 agy（`"product": "antigravity"`）並自動調整：

- `limit5h`、`limit7d` 與 `burn` 讀的是 agy 自己的額度：Gemini 與 Orchestrator 模型使用 Gemini 的 5h 與每週 window（若有模型專屬 bucket，例如 `gemini-argon-*`，會優先只讀那一組），其他第三方模型則使用 `3p` 那一組。agy 還沒開啟的 window 不會顯示；但開了 `VL_LIMIT_SYNC=1` 時，會借用其他 agy session 記下的 window，就像 Claude Code 的 session 自己沒有讀數時一樣。
- agy 的額度與 burn store 和 Claude Code 的分開，每組額度各一套（`limit-5h-agy-gemini.d`、`burn-5h-agy-gemini.tsv`、對應的 `-agy-3p` 版本，以及模型專屬命名空間如 `-agy-gemini-argon`）。所以開了 `VL_LIMIT_SYNC=1` 時，agy 的 session 之間會互相同步，但 Claude Code 的 window 不會出現在 agy 裡，agy 的也不會出現在 Claude Code 裡。
- `effort` 讀的是模型的 effort（若想在 `model` 區段去掉尾端的 ` (High)` 但保留像 `Orchestrator (Neon)` 這類模型名稱，可設 `VL_MODEL_STRIP_EFFORT=1`）；`cost` 讀 agy 估算的 `cost.total_usd`，agy 要等到有費用可報時才會送出（在那之前不顯示，開了 `VL_COST_ALWAYS_SHOW=1` 也一樣）。`cache`、`toks` 與 `ttft` 不會顯示：agy 不提供 prompt cache 資料，它的 transcript 也不是 Claude Code 的格式。
- `subagents` 顯示 agy 正在執行的 subagent 數量，並標出正在等待核准的數量（`⇉ 2 (1!)` 或 `⇉ 1!`；subagent 列由 agy 自己畫，所以 Claude Code 的 subagent 面板在 agy 沒有對應功能）。
- 沒設 `COLUMNS` 時，`VL_LAYOUT=auto` 會優先使用 agy payload 裡的 `terminal_width`，無效時才回退到 TTY 寬度偵測。
- agy 只在狀態改變時重繪 status line，不會定時重繪，所以 session 閒置時 `clock` 與倒數都會停住。

### pi（coding agent）

coralline 也能用原生 TypeScript extension（`pi/`）取代 [pi coding agent](https://pi.dev/) 的 footer，以 pi package 安裝：

```bash
pi install git:github.com/Nanako0129/coralline
```

只想試用一個 session、不安裝的話，執行 `pi -e /path/to/coralline/pi/index.ts`。這個 extension 讀的是同一份 `~/.claude/coralline.conf`（或 `CORALLINE_CONFIG`）與主題，畫出同一條 bar：每次 session 啟動時由 bash 評估一次設定檔，評估時會 export `CORALLINE_HOST=pi`，設定檔可以據此分支；footer 本身不會 fork。有一個測試會把每個主題與風格分別交給兩種 renderer 渲染，並要求輸出完全相同。

- 區段：`dir`、`project`、`git`、`model`、`effort`（pi 的 thinking level，只在推理模型顯示）、`ctx`、`cache`、`toks`、`ttft`、`cost`、`duration`、`clock`、`node`、`python`、`limit5h`、`limit7d`、`subagents`。`cache` 是整個 session 的 prompt cache 命中率（cache 讀取量占全部輸入的比例，定義與 Claude Code 相同），對有宣告 cache 壽命的模型（Claude 系列）再加上到期倒數；`PI_CACHE_RETENTION=long` 會改用長的那一層，pi 閒置時暖 cache 也會讓倒數重新開始；其他模型只顯示命中率。`toks` 是最近一次量得到的回應的 decode 速率，從第一個串流 token 量到結束，不需要讀 transcript。推理模型的 thinking 沒有串流出來時，會扣掉 provider 回報的推理 token 數。量不到的回應會保留上一個實測值（換模型、開新 session，或某則回應還沒產生輸出就失敗，都會清掉）：沒有回報推理 token 數的、一開頭就是 tool call 的（有些 gateway 會把 tool call 參數整包一次送出），以及整則一次送達的（第一個 token 等待的時間超過串流本身的四倍），這些情況任何 client 都量不到生成速度。手上沒有實測值的時候，這類回應改顯示整個請求的速度並加上 `≥`；一旦量到，這個下限就不會再蓋掉實測值，因為它量到的大多是第一個 token 之前的等待，長 tool 之後的短回覆會顯示得遠低於實際速度。`ttft` 是從送出請求到第一個 token 的時間，每次回應都量得到（Bash renderer 只能還原開頭是 thinking 的回應）。`balance`（只有 pi 有，要自己加進 `VL_SEGMENTS`）顯示有回報餘額的 provider 還剩多少預付 API 額度，目前是 BazaarLink（`bazaarlink`，讀它有官方文件的 `/v1/credits`），樣子是 `$87.66 left`，顏色沿用 cost（可用 `VL_BG_BALANCE` 另設），透支時顯示負號；Claude Code 會略過這個名稱。額度或餘額沒有出現時，設 `VL_PI_DEBUG=1` 會在 bar 下方顯示額度查詢的固定錯誤碼（`gate`、`http_4xx` 等）。其他區段在 pi 沒有資料，不會顯示。其他 extension 用 `ctx.ui.setStatus()` 設定的文字，會像 pi 內建 footer 一樣在 bar 下方獨立一行。
- 裝了 [pi-subagents](https://www.npmjs.com/package/pi-subagents) 套件時，每個正在執行的 subagent（前景或背景，包含 workflow 的子 agent）都會在 bar 下方各占一列，畫法與 [Subagent 面板](#subagent-面板) 的列相同：`VL_SUB_SEGMENTS` 選擇 `name`、`model`、`effort`、`ctx`、`elapsed`，顏色也一樣；`ctx` 以子 agent 目前的 context 對照 pi registry 裡該模型的視窗大小。這些列來自 pi-subagents 的 in-process RPC（`status`），只在它回報有變動時讀取，不用計時器輪詢；設 `VL_PI_SUB_ROWS=0` 可以隱藏。`subagents` 計算同一批執行中的 subagent（`⇉ 2`）。`cost` 會加上子 agent 的花費，來自同一個 RPC 的 `cost`（也就是 `/subagent-cost` 顯示的數字），在一個回合、一次 subagent 呼叫或一個背景執行結束時讀取；背景子 agent 要等它的執行完成才會算進去。
- `limit5h` 與 `limit7d` 顯示目前模型所屬 provider 的方案額度：`openai-codex`（ChatGPT 方案）、`kimi-coding`、`zai` / `zai-coding-cn`（GLM Coding Plan）、`opencode-go`，以及 `google-ai-ultra`（Google AI Ultra 方案）；後者是所有 Gemini 模型共用的單一月額度，顯示在 `limit7d` 的位置、標籤為 `mo`。extension 用 pi 已經為該模型解析好的憑證查詢 provider 的 usage endpoint，最多每分鐘一次，而且只在回應結束、切換模型或 session 啟動之後才查。除了 OpenCode，這些 endpoint 都沒有官方文件，隨時可能改變；查詢失敗或回應無法辨識時，額度區段就不顯示。設 `VL_PI_QUOTA=0` 可關閉所有額度查詢。其他 provider（包括 GitHub Copilot）不顯示額度。
- 憑證只會送往該 provider 的官方 origin，而且只在模型本身的 base URL 就是那個 origin 時才送，所以自訂 base URL 或 proxy 永遠收不到。不會寫入任何檔案，token、account ID 與 provider 的訊息都不會出現在 footer。

### 信任與安全

預設的 `main/INSTALL.md`、`main/UPGRADE.md` 與 `main/install.sh` URL 都是可變的遠端輸入。執行前請讀取選定的 [`INSTALL.md`](./INSTALL.md)、[`install.sh`](./install.sh) 與 [`install.ps1`](./install.ps1)。

把 `--ref <SHA>` 傳給已經從 `main` 下載並開始執行的 installer，只會釘選它接著下載的檔案。要把最初的 Bash installer 與 payload 都釘到同一個已稽核 commit，請以一個已檢閱的 40 字元 SHA 取代下方 placeholder：

```bash
SHA=YOUR_AUDITED_40_CHARACTER_COMMIT_SHA
audit_dir=$(mktemp -d "${TMPDIR:-/tmp}/coralline-audit.XXXXXX") || exit 1
(
  set -o pipefail
  trap 'cd / && rm -rf "$audit_dir"' EXIT
  cd "$audit_dir" || exit 1
  curl -fsSL "https://raw.githubusercontent.com/Nanako0129/coralline/$SHA/install.sh" | bash -s -- --ref "$SHA"
)
```

使用唯一暫存目錄，可避免從 stdin 執行的 Bash 把外層 coralline checkout 當成本機來源。Bash `--install-only` 與更新不會修改 `coralline.conf`；wizard 或 AI 只會在顯示變更並取得同意後修改。Bash 會先備份 `settings.json`，再以 `jq` 做語意合併，因此會保留無關設定，但不承諾原始格式不變。原生 installer 則遵守上方更窄的 managed／unmanaged 邊界。兩種 renderer 在安裝後都不會發出網路請求。

## 更新、重新設定與移除

### 更新

請 Claude 依照 upgrade playbook 更新：

```text
Please update coralline for me:
fetch https://raw.githubusercontent.com/Nanako0129/coralline/main/UPGRADE.md
and follow the playbook in it.
```

或在任何 coralline checkout 以外的目錄直接更新 Bash 安裝：

```bash
curl -fsSL https://raw.githubusercontent.com/Nanako0129/coralline/main/install.sh | bash -s -- --install-only
```

<details>
<summary><b>更新會安裝哪個 ref，以及如何從已稽核的 commit 更新</b></summary>
<br>

上方 URL 會抓取可變的 `main` playbook 或 bootstrap code。一般 updater 必須從 coralline checkout 外執行；在 checkout 內執行時，installer 會刻意使用該 checkout 的檔案，而不下載遠端 payload。在 checkout 外，Bash installer 會在非互動執行時維持 `main`。互動式 `--install-only` 會在成功解析 latest release tag 時詢問要安裝哪個 payload ref，按 Enter 預設該 release；若 release 查詢失敗，則不提示並維持 `main`。只有明確要開發版 payload 時才傳入 `--ref main`。先前釘選的安裝，不會讓之後未釘選的更新自動變成 immutable。要做 audited update，請從同一個已檢閱的 40 字元 SHA 抓取 `UPGRADE.md`，再依上方做法從中立暫存目錄執行同一 SHA 的 `install.sh`，並把相同 SHA 傳給 `--ref`。僅有 PowerShell 的 Windows 則以同一個選定 ref 重跑原生 bootstrap。Installer 會報告新的 opt-in，但除非取得同意，否則保留既有選擇；見 [issue #31](https://github.com/Nanako0129/coralline/issues/31) 與現行 [`UPGRADE.md`](./UPGRADE.md)。

</details>

### 重新設定

有 Bash 的安裝包含視覺化 wizard：

```bash
bash ~/.claude/coralline/configure.sh
```

PowerShell-only 安裝沒有原生 wizard；請先備份再手動編輯 `coralline.conf`，或沿用有 Bash 的主機所建立的設定。

### 移除

Runtime 目錄可能包含 custom themes、burn／limit history、`float.txt` 與其他非受管理檔案。刪除前請先備份要保留的內容。也請先備份目前的 `~/.claude/settings.json`，並且只有在 command 仍指向 coralline 時才移除 `statusLine` 或 `subagentStatusLine`；未比較建立後的其他變更前，不要直接還原整份舊 backup。

<details>
<summary><b>移除指令</b></summary>
<br>

有 Bash 的系統先檢查並編輯目前 settings，再移除 runtime：

```bash
settings="$HOME/.claude/settings.json"
cp "$settings" "$settings.bak.$(date +%Y%m%d%H%M%S)"
"${EDITOR:-vi}" "$settings"
rm -rf "$HOME/.claude/coralline"
# Optional: remove your saved preferences too.
rm -f "$HOME/.claude/coralline.conf"
```

PowerShell-only 系統：

```powershell
$settings = Join-Path $HOME '.claude\settings.json'
Copy-Item -LiteralPath $settings -Destination "$settings.bak.$(Get-Date -Format yyyyMMddHHmmss)"
notepad.exe $settings
Remove-Item -LiteralPath (Join-Path $HOME '.claude\coralline') -Recurse -Force
# Optional: remove your saved preferences too.
Remove-Item -LiteralPath (Join-Path $HOME '.claude\coralline.conf') -Force -ErrorAction SilentlyContinue
```

</details>

## 平台與效能

| 平台 | 支援方式 |
|---|---|
| macOS | 內建 Bash 3.2 |
| Linux | Bash 4+ / 5 |
| Windows with Git Bash | Bash renderer |
| Windows without Git Bash | 原生 Windows PowerShell 5.1 renderer |

Renderer 全程在本機執行：不呼叫網路或 API，也不使用 token。Bash 主列只用一次 `jq` 解析 payload；兩種 renderer 每次 render 最多呼叫一次 `git status --porcelain=v2 --branch`，預設區段不會啟動其他 process，只有 4.2 以前的 Bash（例如 macOS 內建的版本）會多一次 `date`；選用的 `project` 與 `stash` 在 Bash 主列直接讀取 git 自己的檔案，只有這些檔案無法判定的情況（submodule、經過符號連結的路徑、reftable repository）才會另外呼叫 git；原生 renderer 則仍會為它們各自呼叫 git。可重現的量測方法見 [BENCHMARK.zh-TW.md](./BENCHMARK.zh-TW.md)，來源是 [PR #65](https://github.com/Nanako0129/coralline/pull/65)。

## 支持、致謝與授權

如果 coralline 讓你的日常 session 更清楚，歡迎在 Patreon 支持後續維護。

[![在 Patreon 支持 coralline](https://img.shields.io/badge/Support_on_Patreon-FF424D?style=for-the-badge&logo=patreon&logoColor=white)](https://www.patreon.com/cw/Nanako0129/membership)

coralline 的視覺語言致敬 [Powerlevel10k](https://github.com/romkatv/powerlevel10k)、[powerline](https://github.com/powerline/powerline) 系譜與 [Nerd Fonts](https://www.nerdfonts.com/)。

[MIT License](./LICENSE)
