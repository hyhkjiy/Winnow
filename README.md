# Winnow

Winnow helps you find what needs your attention across projects and get back
to the right place on macOS. Its goal is to cut unnecessary checks and repeat
switches by 90% without missing more important requests.

Press **Ctrl+Space** to find a window, browser tab, bookmark, website, session,
or task. Open **工作中心** from the launcher or the **工作动态** menu to review
requests in a separate, resizable window. The menu bar shows how many requests
need your intervention. Window and browser search work with all work sources
disabled.

See [work sources and shortcuts](#work-inbox-preview) and the
[product and interaction design](docs/product.md).

## Window search

Winnow is built with Swift and AppKit. Its window search uses the following
components.

- an `LSUIElement` menu-bar application shell;
- a native Carbon global hot key;
- Accessibility and Screen Recording permission checking and prompting;
- one synchronized `NSPanel` per screen with a single input owner;
- privacy-safe logging and in-memory-only window models;
- Accessibility window discovery with Core Graphics metadata and an isolated,
  optional private bridge for real WindowServer identity;
- an in-memory window index refreshed by Accessibility, application lifecycle,
  and active Space events.

The global search overlay now performs asynchronous window discovery, mirrors
loading and error state across every display, and renders an adaptive result
list: applications with one switchable window appear as direct rows, while
multi-window applications remain grouped. The shared search session keeps the
query, filtered results, and keyboard selection synchronized across panels.
Arrow keys move the selection, and Enter or a mouse click activates the target
window. Application names, window titles, and Chinese pinyin initials are
searchable.

Use ↑/↓, Tab, or Shift+Tab to select results and ←/→ to collapse or expand
application groups, including while a search query is present. Tab expands a
selected collapsed group and moves to its first child before continuing through
the results; Shift+Tab moves backward through the results. Pressing ← on a
child collapses its group and keeps the selection on that group. Modified arrow
keys remain available for editing the search text; input-method composition
keeps its normal key handling.

Press ↑/↓ or Tab from the search field to focus the result list. **Ctrl+Q**
works in both the search field and the list: it closes the selected window or
asks the selected application group to quit. Ordinary typing, including Q,
always goes to the search field.
Moving the pointer over a result selects that window or application group
without activating it or interrupting search input. Keyboard commands act on
the hovered selection; a stationary pointer does not override keyboard navigation.
Closing asks for confirmation by default. Toggle **Confirm Before Closing with Ctrl+Q**
in the menu-bar dropdown or the Settings window to change this preference.
The confirmation dialog also offers **Don't ask again**, saved only when you
confirm the action. The list stays open with its query intact and refreshes after
the request. When the selected item disappears, selection moves to a neighboring
result. The panel uses normal window level after a close request so the target
app can bring its own save prompts in front. Winnow sends normal close/quit
requests and does not force applications to terminate.

The menu-bar `Debug Windows` submenu remains available as a secondary validation
path. Plain rows have a confirmed WindowServer identity; `≈` rows have an AX
reference without a confirmed WindowServer ID. A timed-out application's cached
windows are explicitly labeled `Last known` in search. Full MRU ordering remains
a later implementation slice.

## Work inbox preview

The launcher opens on recent resources. Switch between **全部**, **窗口**,
**标签页**, **网站**, **会话** and **任务** without retyping the query.
**⌘1**, **⌘2** and **⌘3** select all, windows and sites respectively.
Use `s project`, `t task-id` or `p project` to search local session, task or
project metadata beyond the recent list. Each source returns up to 200 matches.
Use a native ID to narrow the search. These prefixes keep queries local.

Use `@` for indexed work, `@next` for attention items including unread results,
`@wait` for reply candidates, `@review` for reviews, `@error` for intervention
and `@run` for recent running signals. The menu bar counts explicit requests
and interventions. A warning symbol indicates incomplete coverage or a source
warning. Select a category in **工作动态** to open its list in **工作中心**.

Filter by project, source and time. Select a row to inspect its evidence, then
use the detail action to open the source. A narrow window shows the detail in
place of the list. On a second display, leave the Work Center open while using
the launcher independently.

Winnow reads local snapshots on launch, on opening search and about every
30 seconds. It indexes up to 30 recent top-level sessions each from Codex
Desktop, OpenCode Desktop and Antigravity Desktop. Antigravity reads local
session metadata, run status and view timestamps, and copies the session title
when activating the app because Antigravity Desktop does not expose a
conversation deep link. Explicit permission and input requests come from installed
hooks, while `@wait` also includes predictions from the optional on-device reply
classifier. An empty queue does not establish that nobody needs a reply.

Winnow reads your reviews and blocked tasks from the local Bosun ledger.
An explicit assignee takes precedence. For older records without an assignee,
Winnow checks the last actor and labels this fallback. It reports local conflict
markers and unsupported records. Winnow only reads the ledger. In task details,
Winnow checks explicit session references against the provider, native ID and
workspace. A last-actor reference is labeled as a clue. Matching titles alone
do not establish a link.

When a stable request identity is available, use **已查看** to record a personal check or **稍后处理** to defer a request
on this Mac. The Work Center lets you restore it early. A new request in the
same conversation can appear while an earlier request is deferred.

Enable **Ctrl+Shift+Space** in **工作动态** to step through actionable requests.
If only the application can be opened, use the target details to locate the
item. Sending a link leaves the actual destination unconfirmed. Use **返回原窗口**
midway or advance past the last item to attempt to return to your starting
window. Answer and approve requests in the source application.

Optional reply classification is off by default and can be toggled in
**Settings → 工作动态** or the **工作动态** menu. When enabled, Winnow passes
up to the last 1,500 characters of the latest eligible Codex or OpenCode
assistant reply from the past day to the configured backend: Apple
`FoundationModels` (macOS 26+ on eligible devices), a user-configured
OpenAI-compatible `/chat/completions` endpoint (with optional API key stored in
the macOS Keychain), or the built-in `llama.cpp` GGUF runner (downloading
`Qwen2.5-0.5B-Instruct` via ModelScope, HF-Mirror, or HuggingFace, or loading a
local `.gguf` file, with automatic idle unload). The overlay labels predictions
as possible replies. Classifier unavailability leaves the original status intact
and does not raise a menu bar warning badge. Winnow does not save reply text.

Run `.build/app/Winnow.app/Contents/MacOS/Winnow --diagnose-work` to check
all four sources independently of menu settings. This prints counts and diagnostic categories,
without requesting reply text, running reply classification or launching another application.

## Browser tabs

Chrome, ego lite, and Safari tabs are discovered asynchronously when the search overlay is
visible. Browse application → window → tab, or search a tab's title or URL to
jump directly to a result with its browser/window context. Enter or a click
switches to the existing tab; **Ctrl+Q** requests closing only that tab using the
same confirmation preference as window closing. Closing the last tab may also
close its browser window, according to the browser's normal behavior.

On first use, macOS asks whether Winnow may control each running browser. Allow
this to enable tabs; if denied, window search remains available. Access can be
changed in System Settings → Privacy & Security → Automation → Winnow. Background
window refresh does not request browser automation, and browsers are not
launched merely to enumerate tabs. A browser failure is shown separately from
window discovery. Titles and URLs stay in memory and are not logged.

Chrome and ego lite operations resolve the native tab ID again. Safari does not expose an
equivalent stable tab ID, so operations validate the ordered title/URL snapshot
before acting; changed or ambiguous targets require refreshing the list. Only
tabs exposed in current browser windows are in scope: inactive Safari tab groups,
iCloud tabs, and other browsers are not promised. Browser window script IDs are
not assumed to equal WindowServer IDs; unmatched browser windows retain their
own tab groups rather than binding actions to a guessed AX window.

Read-only verification under the signed app's Automation identity:

```sh
open -n -W .build/app/Winnow.app --args --diagnose-browser-tabs /tmp/winnow-tabs.json
```

The report contains counts and availability, never titles or URLs. A successful
empty report does not prove access to a browser that is not running. For manual
validation, open disposable tabs in each browser, search by both title and URL,
switch across windows, and close only a disposable tab. Also verify permission
denial, tab reordering while search is open, duplicate titles/URLs, and closing
the last tab. Never use an unsaved working tab for a close test.

## Websites

The same search field also matches websites and pasted URLs. Empty queries show
recent websites and windows together. Enter opens a website, switches to a
window or tab, or opens a detected URL; when nothing matches, Enter searches the
web with the query. **⌘1** shows all results, **⌘2** limits the list to windows
and tabs, and **⌘3** limits it to websites. A removable chip shows the active
scope. **Ctrl+Q** remains limited to windows, tabs, and application groups.

Each result starts with a colored type label. Type `w Bosun` to find matching
windows, or `bm Superset` to find matching Chrome bookmarks, including imported
backup bookmarks. The space after the prefix is required. Remove the prefix
to return to your previous search scope.

The website catalog lives at
`~/Library/Application Support/Winnow/sites.json`, or at a path selected in
Settings. It is versioned, pretty-printed with sorted keys, and written through
a temporary file plus rename while preserving a `.bak` copy. A corrupt primary
file falls back to the backup; if both fail, Winnow reports the error and does
not overwrite either file. Usage is stored separately in `site-usage.json`, so
opening websites does not dirty a catalog kept in git.

**Grant Chrome Access…** opens a folder picker at Chrome's data directory.
Select the `Google Chrome` folder itself. macOS records this as access to
Chrome's app data under Privacy & Security → Files & Folders; Winnow does not
need Full Disk Access or access to other apps' data. The selected path is stored
for later launches and is used for all Chrome bookmark scans. If access is
revoked or the folder moves, Winnow reports the failure and keeps the persisted
catalog instead of silently treating it as current.

**Import Chrome Bookmarks…** uses the granted Chrome directory to read
`Local State`, then each profile's `Bookmarks` and `AccountBookmarks` files. If
the primary bookmark files are empty, Winnow can use `Bookmarks.bak` after
asking. Chrome files are opened read-only: Winnow never writes, locks, renames,
or otherwise modifies Chrome data. Only `http` and `https` URLs are imported,
duplicates are normalized and merged, and existing catalog fields are filled
only when empty. Importing is a one-way snapshot; changes are never written back
to Chrome.

After Chrome access is granted, loading the site catalog also re-scans each
profile's primary `Bookmarks` and `AccountBookmarks` files in memory. Bookmarks
added or renamed in Chrome since the last explicit import become searchable
without rewriting `sites.json`; the automatic scan never falls back to
`Bookmarks.bak`. Deletions are not propagated to entries already persisted in
the catalog.

## Window service boundaries

Search reads AX windows and an immediate Core Graphics snapshot. It does not
wait for ScreenCaptureKit or request Screen Recording permission. The optional
ScreenCaptureKit inventory is retained for broader discovery/recovery calls,
but capture eligibility is not treated as proof that a window can be controlled.
Windows without an AX reference are not presented as switchable search results.

`WindowIdentityBridge` dynamically resolves `_AXUIElementGetWindow`. If it is
unavailable, identity falls back to AX element equality; title and geometry
matches never establish an exact WindowServer identity. Set
`WINNOW_DISABLE_PRIVATE_WINDOW_ID=1` in the app process environment to exercise
the fallback. This bridge does not enumerate or control macOS Spaces.

AX discovery runs on a bounded worker pool with per-process and batch deadlines.
A slow process cannot indefinitely delay publishing healthy results; timed-out
calls remain single-flight because a synchronous AX call cannot be forcibly
cancelled. Short-lived stale snapshots preserve continuity without claiming a
fresh successful scan. The UI caches snapshots, merges refresh requests, and
uses both events and periodic reconciliation because AX events can be missed.
Activation uses a separate queue from discovery.

These boundaries follow Apple's [AX timeout semantics](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout)
and [capture inventory definition](https://developer.apple.com/documentation/screencapturekit/scshareablecontent).
The isolated ID bridge has precedent in [AeroSpace](https://github.com/nikitabobko/AeroSpace).
No guarantee is made that every application exposes every native Space or tab
through AX; supported combinations still require the manual matrix below.

## Requirements

- macOS 14 or later
- Xcode 16 or later
- Swift 6 toolchain (the package currently compiles in Swift 5 language mode)

## Develop

```sh
make build
make test
make run
```

Run `make help` to list all development commands. The Makefile is a thin,
discoverable entry point; SwiftPM still owns compilation and dependency
management, while shell scripts own multi-step packaging operations.

`make run` builds the app bundle and asks LaunchServices to open it, so macOS
attributes Accessibility requests to Winnow instead of the terminal that
started the command. Use the Winnow menu's Quit command to stop it; `make run`
returns after the app exits.

Use **Launch at Login** in the menu-bar dropdown to start Winnow automatically
when you sign in to macOS. A checkmark means it is enabled; a mixed mark means
macOS approval is still required. The app offers to open Login Items in System
Settings when approval is needed. Click the item again to disable it, including
while approval is pending. The menu reads the system status each time it opens.
Use a signed app bundle at a stable location for this feature, rather than
running the SwiftPM executable directly.

## Build an app bundle

```sh
make app
open .build/app/Winnow.app
```

Use `make verify` to build the bundle and validate its Info.plist and signature.
The underlying script creates `.build/app/Winnow.app` with `LSUIElement=true`.
The bundle includes `Resources/Winnow.icns`. To regenerate its multi-resolution
window-search icon, run `swift Scripts/generate-app-icon.swift`, then rebuild.
The default build requires a valid `Winnow Local Development` code-signing
identity so the app keeps the same designated requirement across rebuilds. Set
`WINNOW_CODE_SIGN_IDENTITY` to select another valid identity. The build fails
before compilation when that identity is unavailable; it never silently falls
back to ad hoc signing.

The bundle is assembled and signed in a temporary directory. Its identifier,
signature, and designated requirement are verified before it replaces the
existing app. When an existing `.build/app/Winnow.app` is present, the new
designated requirement must match it exactly. A signing or verification failure
therefore leaves the previous bundle in place. Run `make verify-signing` to print
the current identifier and designated requirement without rebuilding.

`make app-adhoc` remains available for packaging tests and writes to the separate
`.build/app-adhoc/Winnow.app` path. `make run` always rebuilds the stable-signed
`.build/app/Winnow.app` and never launches the ad hoc package. Developer ID
signing and notarization still belong to the release version.

After switching from an ad-hoc signature to a stable development identity,
remove the stale Winnow entries from System Settings once, rebuild the app, and
grant Accessibility and Screen Recording to the newly signed app. Subsequent
rebuilds with the same identity should retain those grants.

## Validate window discovery and switching

1. Build and open `.build/app/Winnow.app`.
2. Grant Winnow access in System Settings → Privacy & Security → Accessibility.
3. Screen Recording is optional for the search path. If validating the broader
   inventory, grant it from Winnow's menu or Settings window.
4. Put windows from the same application on multiple Spaces, including a
   full-screen Space, then expand `Debug Windows`.
5. Select each row and verify that hidden applications are revealed, minimized
   windows are restored, and the selected window receives keyboard focus.

To capture a repeatable discovery report using the signed app's real TCC
identity, run:

```sh
open -n -W .build/app/Winnow.app --args --diagnose-windows /tmp/report.json
```

The diagnostic performs three read-only window scans, writes the report, and
exits without initializing `AppDelegate` or registering the global hot key.
Check the report's `status`, not merely whether `open` exited successfully.
Each scan has a three-second diagnostic deadline. Reports contain counts,
identity continuity, freshness, and timing, without window titles.

The minimum manual matrix is Finder, Safari, Xcode, Chrome, ego lite, and one Electron
application in normal, hidden, and minimized states. Also verify startup without
either permission, permission revocation while Winnow is running, duplicate
window titles, Space changes, full-screen transitions, Stage Manager, and rapid
repeated switching while the main thread remains responsive.


## 任务看板

- 项目：`github.com/hyhkjiy/Winnow`（`workspace_key`）；调用需要 `project` 参数的 Bosun MCP 工具时使用该值。不要把本机绝对路径写入项目文件、任务契约或提交；工具返回的执行路径仅用于本机操作。
- 查询和写入任务优先使用 Bosun MCP。每次会话首次读取某个项目的任务前，先拉取该项目的任务台账，成功后再查询。
- 每次成功创建或修改任务后，立即推送该项目的任务台账，并确认推送成功。修改包括更新契约、评论、状态流转、验收和交付登记。
- 如果工具没有提供单独的拉取或推送操作，在对应时点调用 `task_sync`，传入同一 `project`，以返回的 `status` 为 `synced` 确认同步完成。若工具报错或返回其他状态，说明原因及尚未完成的拉取或推送。
- 创建任务时带 `idempotency_key`；修改已有任务前先用 `task_get` 获取 `version`，写入带 `expected_version` 和 `idempotency_key`。
- 使用 `task_packet` 读取完整任务契约（`description`，`goal` 为兼容别名）、验收标准、目标分支、代码基线和执行目录；进入 `in_progress` 后重新读取，在 `execution_root` 执行；默认隔离时确认 `worktree_ready=true`，关闭 Worktree 时该字段为 null。
- 任务契约统一写入 `description`，使用 Markdown 组织，建议包含 `## 现状`、`## 目标`、`## 范围`、`## 非目标`；按任务复杂度取舍，不强制空章节。验收标准独立写入 `acceptance`，不要仅写在正文里。
- 更新完整契约前先读取当前全文并保留仍有效的边界；提交 `description` 时同时传 `non_goals: []` 清理旧独立字段。新建时非目标直接写入正文，不再传独立列表。
- 评论正文支持 Markdown Lite（标题、列表、引用、强调、行内代码、代码块、链接），限 1–4000 字符。
- 仅在 `in_review` 逐项验收。普通项目 Agent 用 `task_check_done` 传本项 AC-ID（`acceptance_id`）、`checked: true`、`idempotency_key` 和结构化 `evidence`，一次写入勾选、依据和评审轮次。撤销传 `checked: false`。契约要求独立评审时，先取得实际结论，可由另一 Agent 提供。
- 需证据项必须提交 JSON：`acceptance_id`、`summary`、命令与结果或 artifact/manifest、真实 commit、RFC 3339 `observed_at`。评审授权独立于仓库 push/merge；进度评论不会成为证据。专用执行会话至多提交待验收；headless 评审可用 reviewer token 与 `bosun task_review` / `task_complete`。
- 状态流为 `todo → in_progress → in_review → done`；进入 `in_progress` 会认领任务并清空全部验收勾选（包括返工）。共享领取项目可在回执及 Packet 中查看 `ordinary_claim`，Harness 的实际执行绑定见 `managed_execution`。Agent 结项须核实非空验收清单。新建调研、评审等只按验收交付的任务可指定 `requires_git_delivery=false`；默认要求 Git 交付。
- 任务级自动执行开关 `auto_run` 默认为 `false`；新建或拆解任务时保持默认关闭，仅在用户明确要求后台自动执行或 DAG 编排发车且契约与验收标准完整时才设为 `true`。开启 `auto_run=true` 且处于 `todo`、前置依赖（`depends_on`）满足的任务会被已开启自动拉取的设备自动认领执行；DAG 上游进入 `done`，或进入 `in_review` 且无硬性阻断（需 Git 交付时代码已合入目标分支）即自动解锁下游，最后集中验收。当前会话中由人直接让 Agent 动手执行的任务走普通领取，不开启 `auto_run`。
- 执行记录用 `task_comment` 写入；需要 Git 交付时，自行 merge/push 后用 `task_deliver` 登记提交；MCP 结项时核实远端，和 Worktree 策略无关。不要直接修改 `.taskboard/` YAML 或绕过 MCP 改状态。
- 人可能同时在看板拖动或编辑；不要覆盖未确认的本地改动。
