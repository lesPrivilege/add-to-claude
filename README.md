<p align="center"><img src="artifacts/app-icon.png" width="128" alt=""></p>

<h1 align="center">Add to Claude</h1>

<p align="center"><b>Talk it through in chat. Finish it in your agent.</b><br>
Add to Claude Code, Codex and other agent harnesses, from your chat.</p>

<p align="center"><a href="#english">English</a> · <a href="#中文">中文</a></p>

---

## English

Add to Claude is a macOS menu-bar panel for ChatGPT with one extra button. **Add** puts the conversation you have open into the message box of an agent window that is already open, such as Claude, Claude Code or Codex. It never sends anything: the text lands in that app's draft, and you decide what happens next.

### Background

Early versions of Codex had a small ChatGPT window with an **Add to Codex** button. One click took the conversation you were having straight into Codex's composer. A later update removed it, but the need stayed.

A lot of work starts in a chat: exploring a problem, getting an independent review, weighing options. It then finishes in an agent harness. Carrying the conversation across still meant copying it turn by turn, joining the pieces, downloading the files and pasting.

Add to Claude brings the button back and widens it. The chat lives in a menu-bar panel. Add hands the whole conversation to whichever agent window you choose: every turn in order, in its original Markdown, with its references and files. The name says where most people send it; the button names where this one is going.

Today the source is ChatGPT. The destination can be any app with a text box, or a terminal.

### Features

- **The panel.** Click the menu-bar icon and ChatGPT opens under it, with its own login that survives restarts. Hiding the panel keeps active replies streaming and downloads finishing; after the configured idle interval (5 minutes by default), the panel can unload its WebKit page and release its capture state. Reopening returns to your last conversation. **Sleep Chat Page** checks the same conditions on demand. An unsent draft keeps the page loaded. Unless you pin it, the panel hides when you click into another app; a file dragged from Finder onto the chat keeps it open.
- **The bar.** Under the chat, a thin bar shows the open conversation (turns, files and verification), Preview, Copy and Save, the files list, a picker of open windows, and **Add to {app}**.
- **Capture.** While a reply runs, the bar keeps the previous capture for that conversation. When ChatGPT's reply control disappears and the page settles, the visible reply can appear as Unverified while the app waits for the final network response. An already rendered page can also supply a capture without reloading. If a connection fails, a valid network prefix can appear as Partial. Known smart UI source is kept as fenced text, with source links under References.
- **Capture Visible.** Use rendered text while a reply is running, including in a new chat before ChatGPT assigns an address. The bar marks it **Unverified**. A new-chat snapshot belongs to the current first prompt, and a later network capture can replace it. **Retry Capture** rechecks the settled page after **Conversation unavailable**.
- **Copy Latest.** Copy the most recent prompt and its assistant turns directly from the bar before granting Accessibility. With Accessibility enabled, Option-click the Copy icon or choose **Copy Latest Exchange** from its context menu.
- **Export Visible Chat.** The camera button saves Markdown and the visible portions of images, canvas content and supported visuals that map to a captured turn. A reply can still be running. The Markdown links to the PNGs by turn.
- **Downloaded files.** Use ChatGPT or Space's Download or Export, then open **Downloaded files…** in the panel header. In a chat, choose **Include in hand-off** next to the exact file. Use **Choose Local File…** for a file saved in another browser. Files up to 25 MiB can be selected for the current session.
- **Add.**
  - Files first: the conversation's files are downloaded into a folder for that conversation.
  - By default, Add writes the selected turns, original Markdown, references, file paths and hashes to a local Markdown file and appends an `@"…"` mention to the draft. Use **Paste full text** in the scope menu to append the Markdown itself.
  - A chat app's message box cannot open those paths. Drag a saved file from the files list into it, as from Finder; Add never attaches files itself.
  - The target app is not brought forward, and nothing is sent. An app that ignores Accessibility writes (Claude for Mac, for one) gets a paste: ⌘V sent to that app alone, and the clipboard is restored once the paste reaches the draft. Terminals work differently; see [Terminals](#terminals).
- **Turn scope.** The menu left of Add shows the next hand-off's scope. Auto chooses All or New. Choose **Latest exchange** to include the most recent prompt and the assistant turns that follow it, or **Choose turns…** to pick manually. **Use Existing Files for This Add** skips new downloads. If Add is already waiting, **Add with Existing Files** continues with the copies saved so far and keeps the rest as references. Requested downloads can finish separately.
- **Settings** (⌘,) opens in the panel's place; closing it brings the panel back. It includes open at login, show at launch, keep the panel open, a shortcut to show the panel, start with the last window, download files on Add, the files folder, the apps Add pastes into, what Add remembers and for how long, reloading ChatGPT, clearing the web cache (the sign-in is kept), a diagnostics export without message text, Accessibility status, the version and signature, and sign out.

### Adding again and choosing turns

- **A new target.** The first Add into a conversation puts in every turn ("All · 42").
- **Continuing a target.**
  - When the target window says which conversation it shows (Claude's page address, for one), the next Add into that same conversation offers only the turns after the furthest one added: "New · 6", with the range under it, e.g. "Turns 37–42 of 42 · new since last add".
  - If you skipped turns by hand, it says how many were never added. If an earlier turn changed since you added it (an edit, a new version), it says so and does not resend it; choose **New and changed** or **Choose turns…** to include it.
- **Windows that don't identify a conversation.**
  - Add always offers every turn. After one Add, **Continue in this conversation** appears: click it if the window still shows the conversation you added to, and Add offers what's new.
  - **Stop continuing** undoes it. It also ends by itself when the window closes or its title changes.
- **Switching back.** Each target conversation keeps its own progress, so going back to an earlier one picks up where that one left off.
- **Adding again.**
  - If nothing is new, or you click Add on exactly what you just added, the bar asks "Add again?" first. A new capture or a change to the target or scope clears that confirmation.
  - If the app took the text but it could not be read back exactly, the bar says **Could not confirm** and asks whether it is in the draft. Only a confirmed Add counts as added.
- **Choosing turns.**
  - **Choose turns…** lists every turn with its role, number, a short preview and its files; turns already added are marked "added".
  - Shift-click covers a run; All and None select everything or nothing. Click anywhere on a row to check or clear it, or drag across rows to give them all the same state. The choice applies to the next Add only.
- **What a selection carries.** A chosen turn brings its own files and references, and only the checks that concern it. The text says which turns it carries, e.g. "Selected turns: 3, 5–9 of 42".

### Terminals

A terminal may be showing a shell rather than an agent, so it never receives the conversation itself, and Add never types or pastes into it.

- **Picker.** It lists the windows of any terminal app (Terminal, iTerm2, Ghostty, WezTerm, Warp, Kitty…) under **Terminals**.
- **Add.** It saves the text as a hand-off file in the conversation's files folder, named `handoff-<conversation>-<window>.add-to-claude.md` after the ChatGPT conversation and the terminal window. It puts one line on the clipboard, `@"/path/to/handoff-….add-to-claude.md"`, and brings that terminal window forward. Click into the tab you want and press ⌘V. In an agent the line is a file mention; at a shell prompt it is an unexecuted line, and the path holds nothing a shell would act on (`$`, backticks, `\`, `!`, `"`).
- **Confirmation.** Say whether the line is there: **It's There** counts it as added; **Copy Again** puts the line back on the clipboard and keeps the question open. A copied line is not a pasted one, so Add does not assume it.
- **Hand-off files.** There is one per conversation and terminal window, replaced by each Add there, so adding the same conversation to another window never changes what the first one points at. Clear History removes them, and each is removed once a day old, when the app starts or the panel opens. A file of that name that Add did not write, or that you edited, is left alone.
- **Conversation identity.** A terminal never says which conversation an agent in it holds, so Add treats each terminal window like the windows that don't identify a conversation (above).

### Privacy

- It reads only the conversation the page has loaded.
- The prepared conversation is held in memory. **Save** and file-path delivery write a local Markdown file. When Add pastes into an app and cannot confirm it, the text stays on the clipboard so you can paste it yourself.
- To get a file, it asks the page for the file's download link through the page's own session. The session token never leaves the page.
- What stays on disk is the panel's ChatGPT login (WebKit's own data), your settings, the files you download to the folder you choose, and local hand-off files. Add removes a hand-off file once it is a day old when the app starts or the panel opens. Your edits to a file are preserved.
- **What Add remembers** is the one other thing it writes, to `~/Library/Application Support/add-to-claude/`.
  - `delivery-log.json` holds which turns went into which identified conversation: the source and target conversation ids, message ids, positions, content hashes, file keys, states and times. It never holds message text.
  - `saved-files.json` holds where Add saved each file and its SHA-256, so a later Add reuses the copy while its bytes are unchanged.
  - Both are kept for 30 days by default. Settings → History turns them off, changes how long they are kept, or clears them.
- **Updates.** Once a day it asks GitHub for this project's update feed, `appcast.xml`. GitHub sees your IP address, the app's and Sparkle's versions and your preferred languages; nothing else is sent. An update is installed only if it is signed with the project's EdDSA update key. Settings → About turns the daily check or the automatic install off.
- No telemetry, no history archive, no server of its own.

### Installing the beta

> Add to Claude is an independent tool, not affiliated with or approved by OpenAI or Anthropic. It reads the ChatGPT page you have open through your own session; check that this fits the terms that apply to your account.

0.9.1 is a technical beta, published as a pre-release, for Apple silicon Macs on macOS 14 or later. It uses the author's local signing certificate. macOS asks for approval on first launch.

1. Download `add-to-claude-0.9.1.zip` from [Releases](https://github.com/lesPrivilege/add-to-claude/releases), check its SHA-256 against the release notes, unzip it and move **Add to Claude** to Applications.
2. Open it. macOS refuses the first time; go to System Settings → Privacy & Security, choose **Open Anyway** for Add to Claude, and confirm.
3. Sign in to ChatGPT in the panel, then choose **Allow…** in the bar for Accessibility (step 2 of [Building and setting up](#building-and-setting-up)). Later releases signed with the same certificate keep that permission.

Existing installations can get 0.9.1 through Sparkle. The panel header shows download progress and offers **Relaunch to Update** when ready. **Check for Updates…** is available in the menu-bar icon's context menu.

### Building and setting up

You need macOS 14 or later, the Xcode command-line tools, and Node.js 24 or later. The build fetches [Sparkle](https://sparkle-project.org) 2.10.0, the update framework, into `vendor/` and checks its SHA-256 (`scripts/fetch-sparkle.sh`).

```bash
npm ci
```

```bash
bash scripts/build-macos.sh
```

```bash
open "dist/Add to Claude.app"
```

1. Sign in to ChatGPT in the panel.
2. Choose **Allow…** in the bar, then turn on Add to Claude in System Settings → Privacy & Security → Accessibility. An ad-hoc build needs this again after every rebuild; to keep it across updates, run `bash scripts/make-signing-identity.sh` once (it creates a local signing identity in your login keychain), then rebuild.
3. Choose the target app's window in the bar and click **Add**. Add finds the window's message box when it runs. If the window has more than one, click once into the one you mean; the bar says so when that is needed.

### Tests

```bash
npm test
```

```bash
npm run test:native
```

```bash
CHROMIUM_PATH='<Chrome for Testing binary>' npm run test:browser
```

- `npm test` covers the model, the adapters, the compiler, the page observer, and the bundled bridge.
- `test:native` checks the delivery log and the scope rule, runs the real chat controller in a real `WKWebView`, checks the bar's window-free logic (the terminal's one-line mention, hand-off files, turn-list drags), then the Accessibility checks against a synthetic app. No real terminal is touched. The Accessibility checks report NOT RUN unless the terminal has Accessibility access.
- `test:browser` runs the page observer in a real browser.

[docs/support-matrix.md](docs/support-matrix.md) records what has been verified and what has not. [docs/roadmap.md](docs/roadmap.md) has what comes next, and [docs/README.md](docs/README.md) lists the rest of the documentation.

### Contributing and licence

See [CONTRIBUTING.md](CONTRIBUTING.md) for the rules a change must keep and the checks to run, and [SECURITY.md](SECURITY.md) for reporting a vulnerability. Add to Claude is under the [MIT License](LICENSE).

---

## 中文

Add to Claude 是一个 macOS 菜单栏里的 ChatGPT 面板，只多了一个按钮。**Add** 会把你正在看的对话放进一个已打开的 agent 窗口的输入框，比如 Claude、Claude Code 或 Codex。它从不替你发送：文字只进入对方的草稿，接下来怎么做由你决定。

### 缘起

早期 Codex 的 ChatGPT 窗口里有一个 **Add to Codex** 按钮，一点就能把正在进行的对话送进 Codex 的输入框。后来的更新拿掉了它，需求却一直都在。

很多工作在聊天里开始：探索问题、获得独立审阅、比较几种方案。然后到 agent harness（运行 agent 的客户端，如 Claude Code、Codex）里完成。要把对话带过去，仍然只能逐轮复制、拼接、下载附件，再粘贴。

Add to Claude 把这个按钮找了回来，并让它能去更多地方。聊天留在菜单栏面板里。点一下 Add，整段对话会交到你选定的 agent 窗口：每一轮按原有顺序，保留原始 Markdown，连同引用和文件。名字写的是最常去的目的地，按钮上写的是这一次真正要去的地方。

目前的来源是 ChatGPT，目的地可以是任何带输入框的应用，也可以是终端。

### 功能

- **面板。** 点击菜单栏图标，ChatGPT 在图标下方展开；登录状态独立于浏览器，重启后仍在。收起面板时，正在生成的回复与下载会继续完成；面板隐藏并达到设定的空闲时长后（默认 5 分钟），可卸载 WebKit 页面并释放临时捕获数据。再次打开会返回上次对话。菜单栏右键 **Sleep Chat Page** 可立即检查是否满足休眠条件。未发送的草稿会让页面保持加载。除非固定，点进其他应用时面板会自动收起；从访达把文件拖到聊天里时面板保持打开。
- **底栏。** 聊天下方的细栏显示当前对话（轮数、文件和验证状态），提供 Preview、Copy、Save、文件列表、已打开窗口的选择器，以及 **Add to {应用}**。
- **捕获。** 回复生成期间，底栏保留同一会话的上次捕获。ChatGPT 的停止按钮消失且页面稳定后，即使最终网络回复还没到，底栏也可先提供标为 Unverified 的可见内容。重新打开已经渲染的页面时也可以直接捕获。连接中断后，有效的网络前缀可标为 Partial。已识别的智能 UI 源码保留在代码块里，来源链接列在 References。
- **捕获可见文字。** 回复仍在生成时，可以点 **Capture Visible**。首轮对话还没有地址时也可用，快照绑定当前第一条提问并标为 **Unverified**。后续的网络捕获可以更新它。底栏显示 **Conversation unavailable** 时，可用 **Retry Capture** 重新读取稳定后的页面。
- **复制最近一轮。** 未授予辅助功能权限时，可直接点 **Copy Latest** 复制最近一次提问及其后的助手回复。启用辅助功能后，可以按住 Option 点击复制图标，或从它的右键菜单选择 **Copy Latest Exchange**。
- **导出可见对话。** 相机按钮保存 Markdown，以及能映射到轮次的可见图片、画布和受支持的图形裁片。生成途中也可以导出。Markdown 按轮次链接到对应的 PNG。
- **已下载文件。** 在 ChatGPT 或 Space 点击下载或导出，再打开顶栏的 **Downloaded files…**。回到对话后，勾选确切文件的 **Include in hand-off**。若文件已由其他浏览器保存，点击 **Choose Local File…**。单个不超过 25 MiB 的文件可在当前会话期间选入交接。
- **Add。**
  - 先处理文件：对话中的文件下载到这段对话专属的文件夹。
  - Add 默认把所选轮次、原始 Markdown、引用、文件路径和 SHA-256 写入本地 Markdown 文件，再把一行 `@"…"` 引用追加到草稿。要直接追加 Markdown，可在轮次范围菜单里选 **Paste full text**。
  - 聊天应用的输入框读不了这些路径。可从文件列表把已保存的文件拖进去，就像从访达拖一样；Add 本身从不附加文件。
  - 目标应用不会被切到前台，也不会发送任何内容。不接受辅助功能写入的应用（例如 Claude for Mac）改用粘贴：只向该应用发送 ⌘V，粘贴进入草稿后恢复剪贴板。终端的做法不同，见[终端](#终端)。
- **轮次范围。** Add 左边的小菜单显示本次交接范围。Auto 会选全部或新增轮次。**Latest exchange** 只带上最近一次提问及其后的助手轮次，**Choose turns…** 可手动挑选。用 **Use Existing Files for This Add** 可以跳过新下载。若已在等待，点 **Add with Existing Files** 即可用已保存的副本继续，其余附件保留为引用。已请求的下载可以随后完成。
- **设置**（⌘,）在面板的位置打开，关闭后回到面板。其中有：登录时打开、启动时显示面板、保持面板常开、显示面板的快捷键、默认使用上次的窗口、Add 时下载文件、文件夹位置、Add 改用粘贴的应用、记住添加过什么以及保留多久、重新载入 ChatGPT、清除网页缓存（保留登录）、导出不含消息正文的诊断信息、辅助功能权限状态、版本与签名，以及退出登录。

### 再次添加与选择轮次

- **新目标。** 第一次 Add 到某个对话时，放入全部轮次（「All · 42」）。
- **继续同一个目标。**
  - 如果目标窗口能说明自己显示的是哪个对话（例如 Claude 的页面地址），下次 Add 到同一个对话时，只提供已添加到的最后一轮之后的内容：「New · 6」，下方显示范围，例如「Turns 37–42 of 42 · new since last add」。
  - 如果你曾手动跳过某些轮次，底栏会提示有几轮从未添加。如果之前添加过的某一轮后来变了（编辑或重新生成），底栏会提示，但不会重发；要包含它，选 **New and changed** 或 **Choose turns…**。
- **无法识别对话的窗口。**
  - Add 总是提供全部轮次。添加一次之后会出现 **Continue in this conversation**：如果这个窗口仍是你刚才添加到的对话，点它，Add 就只提供新增内容。
  - **Stop continuing** 可以撤销。窗口关闭或标题改变时，它也会自动结束。
- **切回之前的目标。** 每个目标对话各自记录进度，回到之前的对话，会从上次停下的地方继续。
- **再次添加。**
  - 如果没有新内容，或者你对刚添加过的同一范围再点 Add，底栏会先问「Add again?」。捕获更新、目标切换或轮次范围改变时，旧的确认会清除。
  - 如果目标应用收下了文字但无法逐字读回，底栏会显示 **Could not confirm**，并问你草稿里是否已有。只有确认过的才算已添加。
- **选择轮次。**
  - **Choose turns…** 列出每一轮的角色、序号、简短预览和文件；已添加的标为「added」。
  - 按住 Shift 点击可选中一段，All / None 全选或全不选。点击一行的任意位置即可勾选或取消，拖过多行可一次设为同一状态。这个选择只用于下一次 Add。
- **所选轮次带上的内容。** 选中的轮次会带上它自己的文件和引用，以及只与它相关的检查项。文字里会写明包含哪些轮次，例如「Selected turns: 3, 5–9 of 42」。

### 终端

终端里显示的可能是 shell 而不是 agent，所以终端从不直接接收对话正文，Add 也从不往终端里输入或粘贴。

- **选择器。** 在 **Terminals** 下列出任意终端应用的窗口（Terminal、iTerm2、Ghostty、WezTerm、Warp、Kitty…）。
- **Add。** 把文字存为这段对话文件夹里的交接文件，按 ChatGPT 对话和终端窗口命名为 `handoff-<对话>-<窗口>.add-to-claude.md`；再把一行 `@"/path/to/handoff-….add-to-claude.md"` 放到剪贴板，并把那个终端窗口带到前台。点进你要的标签页，按 ⌘V。在 agent 里它是一个文件引用；在 shell 提示符下它只是一行未执行的文字，路径里也不含 shell 会处理的字符（`$`、反引号、`\`、`!`、`"`）。
- **确认。** 告诉 Add 是否已经粘贴：**It's There** 记为已添加；**Copy Again** 会把这一行再放回剪贴板，询问仍留在底栏。复制不等于已粘贴，Add 不据此记为已添加。
- **交接文件。** 每段对话、每个终端窗口一个文件，在该窗口每次 Add 时覆盖，所以把同一段对话加到另一个窗口，不会改变第一个窗口引用的内容。清除历史（Clear History）会删除它们；满一天的文件会在应用启动或面板打开时删除。同名但不是 Add 写的、或你改过的文件，Add 不会改动或删除。
- **对话识别。** 终端无法说明其中的 agent 是哪个对话，所以 Add 把每个终端窗口当作「无法识别对话的窗口」（见上文）。

### 隐私

- 只读取页面已经加载的对话。
- 整理好的对话保存在内存里。使用 **Save** 或以文件路径交接时，才会写入本地 Markdown。Add 改用粘贴而无法确认时，文字会留在剪贴板上，方便你手动粘贴。
- 下载文件时，通过页面自己的会话向页面请求下载链接，会话令牌不会离开页面。
- 磁盘上保留面板的 ChatGPT 登录数据（由 WebKit 保存）、设置、下载到所选文件夹里的文件和本地交接文件。交接文件满一天后，Add 会在启动或打开面板时清理。你编辑过的文件会保留。
- **Add 记住的内容**是它唯一另外写入的东西，位于 `~/Library/Application Support/add-to-claude/`。
  - `delivery-log.json` 记录哪些轮次进入了哪个已识别的对话：来源和目标对话的 ID、消息 ID、位置、内容哈希、文件键、状态和时间，从不保存消息正文。
  - `saved-files.json` 记录 Add 把每个文件存在哪里及其 SHA-256，之后再 Add 时只要文件内容未变就直接复用。
  - 两者默认保留 30 天。在设置 → History 中可以关闭、改变保留时长或清除。
- **更新。** 每天向 GitHub 请求一次本项目的更新源 `appcast.xml`。GitHub 能看到你的 IP 地址、应用与 Sparkle 的版本号和你的首选语言，此外不发送任何内容。只有用本项目 EdDSA 更新密钥签名的更新才会安装。可在设置 → About 关闭每日检查或自动安装。
- 没有遥测，没有历史存档，也没有自己的服务器。

### 安装测试版

> Add to Claude 是独立工具，与 OpenAI 或 Anthropic 无关联，也未获其认可。它通过你自己的会话读取你打开的 ChatGPT 页面；请自行确认这符合你账号适用的条款。

0.9.1 是面向 Apple 芯片 Mac（macOS 14 或更高版本）的技术测试版，以 pre-release 形式发布。它用作者的本地证书签名，首次打开时 macOS 会要求确认。

1. 从 [Releases](https://github.com/lesPrivilege/add-to-claude/releases) 下载 `add-to-claude-0.9.1.zip`，与发布说明核对 SHA-256，解压后把 **Add to Claude** 移到“应用程序”。
2. 打开它。第一次会被拒绝；到系统设置 → 隐私与安全性，为 Add to Claude 选择 **仍要打开**，再确认。
3. 在面板里登录 ChatGPT，然后点击底栏的 **Allow…** 开启辅助功能（见「构建与设置」第 2 步）。之后用同一证书签名的版本会保留这项授权。

已安装的版本可通过 Sparkle 更新到 0.9.1。顶栏会显示下载进度，下载后可点 **Relaunch to Update**。菜单栏图标的右键菜单里有 **Check for Updates…**。

### 构建与设置

需要 macOS 14 或更高版本、Xcode 命令行工具，以及 Node.js 24 或更高版本。构建时会把更新框架 [Sparkle](https://sparkle-project.org) 2.10.0 取到 `vendor/` 并核对 SHA-256（`scripts/fetch-sparkle.sh`）。构建命令见上文英文部分。

1. 在面板里登录 ChatGPT。
2. 点击底栏的 **Allow…**，然后在系统设置 → 隐私与安全性 → 辅助功能中打开 Add to Claude。临时签名（ad-hoc）的构建每次重建后都要重新授权；运行一次 `bash scripts/make-signing-identity.sh`（在登录钥匙串中创建本机签名身份）再重建，之后的更新会保留授权。
3. 在底栏选中目标应用的窗口，点击 **Add**。Add 运行时才去找这个窗口的输入框；窗口里不止一个输入框时，在你要的那个里点一下，需要时底栏会提示。

### 测试

测试命令同上。

- `npm test` 覆盖模型、各个 adapter、编译器、页面观察器和打包后的 bridge。
- `test:native` 检查投递记录和范围规则，在真实的 `WKWebView` 里运行聊天控制器，检查底栏不依赖窗口的逻辑（给终端的那一行、交接文件、轮次拖选），最后用一个合成应用跑辅助功能检查。不会碰真实的终端。终端没有辅助功能权限时，辅助功能检查报告 NOT RUN。
- `test:browser` 在真实浏览器里运行页面观察器。

[docs/support-matrix.md](docs/support-matrix.md) 记录了哪些已经验证、哪些尚未验证；后续计划见 [docs/roadmap.md](docs/roadmap.md)；其余文档见 [docs/README.md](docs/README.md)。

### 贡献与许可

修改须遵守的规则与要运行的检查见 [CONTRIBUTING.md](CONTRIBUTING.md)，报告安全漏洞见 [SECURITY.md](SECURITY.md)。Add to Claude 采用 [MIT 许可证](LICENSE)。
