# 语音 Agent 升级方案（草案）

日期：2026-10-06
状态：调研完成，待确认关键决策后进入第一阶段实现。

## 目标

按下一个全局快捷键，屏幕中央浮出一个语音输入框。说出一句指令，例如“把 Finder 里下载文件夹按日期排序”，
SiriRemote 把识别出的文字交给 pi 智能体，pi 再通过 cua-driver 操作 macOS 完成任务，输入框里实时显示进度。
现阶段先用键盘快捷键代替遥控器的 Siri 键；遥控器接入后，Siri 键走同一套流程。

## 调研结论

### cua（trycua/cua）

- 定位：给 AI 智能体提供“能用的电脑”。仓库包含 Cua Driver（本机桌面自动化）、Cua Spaces（本地 / 云端虚拟桌面）、
  Lume（Apple Silicon 虚拟机）、CUA-S1（小型计算机操作模型）和 Cua Bench（评测）。约 2.8 万星，主语言 Rust，活跃更新。
- 本项目只需要 **Cua Driver**。它通过辅助功能树、元素令牌、原生菜单路径和像素坐标操作原生 App 与浏览器，
  支持后台投递（不抢焦点、不移动用户鼠标），并提供 `verify_state` 做操作后校验。
- 接入方式有三种：CLI（`cua-driver call <tool>`）、MCP 服务器（`cua-driver mcp`）、类型化 SDK。
- 本机现状：`cua-driver 0.33.1` 已安装，守护进程在运行，辅助功能和屏幕录制权限均已授予；`cua 0.3.0` CLI 也已安装。

### pi（pi.dev，earendil-works/pi，原 badlogic/pi-mono）

- 定位：极简的智能体框架（MIT），自带智能体循环、15+ 模型提供方、扩展、技能和会话管理。
- 四种运行方式：交互 TUI、print/JSON、**RPC**（长驻子进程，stdin/stdout 收发 JSONL）、进程内 SDK（Node/Bun）。
- **原生支持 MCP**：在 `mcp.json` 里配置 stdio 服务器即可，工具名形如 `mcp__cua__click`。
- **扩展可拦截工具调用**：`tool_call` 事件可以修改参数或阻止执行；`ctx.ui.confirm()` 在 RPC 模式下会变成
  `extension_ui_request` 发给调用方，由调用方弹窗并回传结果。这正好用来做“危险操作先确认”。
- `PI_CODING_AGENT_DIR` 可以指定独立配置目录，避免和你日常用的 pi 配置互相影响。
- 本机现状：`pi 0.85.1` 已安装，默认模型 `deepseek/deepseek-flash`，凭据可用。

### 已验证的连通性

在临时目录用项目级 `.pi/mcp.json` 配置 cua-driver，让 pi 只读地列出运行中的 App，成功返回
“Bambu Studio, ChatGPT, Claude, Finder, Ghostty”。

发现两个注意点：

1. pi 自动加载了 `~/.agents/skills/cua-driver` 技能，并改用 bash 调用 `cua-driver` CLI，而不是 MCP 工具。
   正式集成要用独立配置目录，关闭 bash 等内置工具，只放行 cua 的 MCP 工具。
2. 非终端环境下 `pi -p` 会先读 stdin，必须关闭 stdin，否则会一直挂起。RPC 模式没有这个问题。

### 本机硬件限制

这台 Mac mini **没有真实麦克风**。唯一的输入设备是 SiriRemote 安装的虚拟麦克风 `Siri Remote Mic`，
它只有遥控器连接并说话时才有声音，其余时间输出静音。它目前还是系统默认输入设备。
因此“键盘模拟”只能模拟触发键；要说话，需要接 USB 麦克风或 AirPods，或者连接遥控器。
输入框同时支持直接打字，没有麦克风时也能完整测试智能体链路。

## 架构

```text
全局快捷键 / Siri 键
        │
        ▼
SiriRemote.app（Swift，菜单栏常驻）
 ├─ VoicePanel：无边框浮动面板（NSPanel），显示实时转写、进度和确认按钮
 ├─ Transcriber：语音转文字（方案见下文决策 2）
 └─ AgentBridge：管理 pi 子进程，收发 RPC JSONL
        │  stdin/stdout JSONL
        ▼
pi --mode rpc（长驻子进程，PI_CODING_AGENT_DIR=~/Library/Application Support/SiriRemote/pi）
 ├─ 系统提示词：桌面操作专用，要求先观察、再操作、操作后用 verify_state 校验
 ├─ 扩展 siriremote-guard.ts：拦截有破坏性的工具调用，发 confirm 请求给 SiriRemote
 └─ MCP：cua → cua-driver mcp
        │
        ▼
cua-driver 守护进程 → 辅助功能 / 屏幕录制 → macOS App
```

一次指令的流程：

1. 按下快捷键，面板出现并开始收音。
2. 松开快捷键，转写结束，文字显示在面板里，可以修改；按回车提交，按 Esc 取消。
3. AgentBridge 发送 `prompt` 命令；面板根据 `tool_execution_start/end` 事件显示“正在查看 Finder 窗口”这类进度。
4. 遇到需要确认的操作，pi 扩展发出 `confirm` 请求，面板显示“允许 / 拒绝”。
5. 收到 `agent_settled` 后显示最终回复，几秒后面板自动收起。按 Esc 随时发送 `abort` 中止。

## 需要你确认的决策

1. **触发快捷键。** 推荐“按住说话 + 单击切换”两用：按住 `⌥ Space` 说话、松开结束；单击 `⌥ Space` 打开面板打字。
   右 Option 已被微信输入法的按住说话占用，Fn 会触发系统听写或表情面板，都不建议用。
2. **语音转文字方案。**
   - 推荐：Apple 系统自带的 SpeechAnalyzer（macOS 26 起提供，本地识别，可流式显示中间结果，不花钱）。中文识别质量需要实测确认。
   - 备选 A：复用现有微信输入法链路，让面板里的文本框获得焦点，再按住右 Option，由微信输入法把文字打进面板。中文质量最好，但依赖微信输入法和它的麦克风设置。
   - 备选 B：云端语音识别 API（如 OpenAI 或火山引擎），需要额外的密钥和费用。
3. **模型。** 默认沿用你 pi 里的 `deepseek-flash`。cua-driver 主要返回辅助功能树文本，非视觉模型也能用；
   遇到辅助功能树不完整的 App 需要截图时，要换成支持图像输入的模型。
4. **确认策略。** 推荐：只读工具（读取窗口、截图、列出 App）直接放行；点击、输入、快捷键、启动 / 结束 App 等写操作在第一阶段全部要求确认，
   稳定后再改成按 App 白名单放行。`kill_app`、`clipboard_read` 始终要求确认。

## 分阶段计划

| 阶段 | 内容 | 验收标准 |
| --- | --- | --- |
| 1. 键盘触发 + 面板 + 打字 | 全局快捷键、浮动面板、AgentBridge、独立 pi 配置与 guard 扩展 | 不用麦克风，在面板里打“打开计算器算 6 × 7”，pi 通过 cua 完成并校验结果是 42；写操作前弹出确认 |
| 2. 语音输入 | 按决策 2 接入转写；没有麦克风时提示接入设备 | 接上 USB 麦克风或 AirPods，按住快捷键说出同一句指令能完成任务 |
| 3. 遥控器接入 | Siri 键长按改为调起面板；遥控器麦克风经现有 PacketLogger 链路输入 | 连接遥控器后，按住 Siri 键说话，效果与键盘一致 |
| 4. 打磨 | 会话记忆、常用指令、按 App 放行、失败重试和超时 | 连续 10 条日常指令成功率可接受 |

第一阶段不依赖麦克风和遥控器，可以立刻开始。现有的“按住 Siri 键用微信输入法打字”功能保留不变，智能体作为新增模式并存。

## 风险

- **安全。** pi 没有内置沙箱，智能体以你的用户权限操作电脑，提示注入（例如网页上的恶意文字）可能诱导它执行操作。
  缓解办法：关闭 bash 和文件写入等内置工具，只开放 cua 工具，写操作需要确认，pi 使用独立配置目录。
- **权限归属。** cua-driver 的权限授予在它自己的守护进程（`com.trycua.driver`）上，SiriRemote 不需要额外的屏幕录制权限。
- **依赖版本。** pi 和 cua-driver 都更新很快，协议细节可能变化。AgentBridge 只依赖 RPC 文档里稳定的
  `prompt`、`abort`、`extension_ui_response` 和几类事件，并在启动时检查两者的版本。
- **延迟。** 每一步都要经过一次模型调用。简单任务预计需要几秒到几十秒，面板必须实时显示进度，并且随时可以中止。
