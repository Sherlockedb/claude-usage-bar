# claude-usage-bar

在 macOS 菜单栏显示 Claude 套餐用量：橙色光芒标志 + 两列“百分比 / 标签”（5 HR、WEEK）。点开是 SwiftUI 弹出面板：各额度卡片（进度条、倒计时、重置时间）、本周额度去向（Claude Code / Chats 等）、超额用量开关。

- 数据：读取 Claude Code 存在钥匙串里的登录信息（`Claude Code-credentials`），请求 `https://api.anthropic.com/api/oauth/usage`。这是非公开接口，字段可能随时变动。
- 每 5 分钟刷新一次，菜单里可以“立即刷新”（⌘R）。
- 超过接口给的 warning / critical 阈值时，百分比显示为橙色 / 红色。
- 界面语言：默认跟随系统（系统首选语言是中文就用中文，否则英文）；面板底部 🌐 菜单可切换“跟随系统 / 中文 / English”，即时生效并记住选择。
- token 只在内存里用，不打印、不落盘；过期时不会自己刷新（避免把 Claude Code 登录挤掉），在终端跑一次 `claude` 就行。

## 构建与运行

```sh
./build.sh             # 只打包到 build.noindex/Claude Usage.app
./build.sh --install   # 打包并装到 /Applications，重启运行中的实例
```

App 图标由 `tools/make_icon.swift` 在构建时生成。光芒标志是自绘的，不是官方 logo。

开机自启：系统设置 → 通用 → 登录项，把 `/Applications/Claude Usage.app` 加进去。

调试：`CLAUDE_USAGE_SNAPSHOT=/tmp/x "build.noindex/Claude Usage.app/Contents/MacOS/ClaudeUsageBar"` 会把面板渲染成 `/tmp/x-light.png`、`/tmp/x-dark.png` 后退出；加 `-languagePreference en`（或 `zh` / `system`）可临时指定语言渲染，不会写入设置。
