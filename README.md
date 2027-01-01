# claude-usage-bar

在 macOS 菜单栏显示 Claude 套餐用量：用量环（外环本周、中心实心饼图 5 小时）+ 两行小字“本周 / 5时 百分比”（英文界面为 7d / 5h），也可以切换成只显示圆环；悬停提示会说明外环和中心的含义。点开是 SwiftUI 弹出面板：各额度卡片（进度条、倒计时、重置时间）、本周额度去向（Claude Code / Chats 等）、超额用量开关。

- 数据：读取 Claude Code 存在钥匙串里的登录信息（`Claude Code-credentials`），请求 `https://api.anthropic.com/api/oauth/usage`。这是非公开接口，字段可能随时变动。席位类型（Standard / Premium）另从 `https://api.anthropic.com/api/oauth/profile` 读取 `seat_tier`（同样非公开），只解析这一个字段，每天最多请求一次；取不到时只显示套餐名。
- 每 5 分钟刷新一次，菜单里可以“立即刷新”（⌘R）。
- 超过接口给的 warning / critical 阈值时，百分比显示为橙色 / 红色。
- 设置（面板底部齿轮菜单，即时生效并记住选择）：
  - 语言：默认跟随系统（系统首选语言是中文就用中文，否则英文），可切换“跟随系统 / 中文 / English”。
  - 菜单栏：“圆环 + 数字”（默认，两行小字 本周 / 5时）、“仅圆环”或“C 标记 + 数字”（两行 本周 / 5时，行首的 C 按用量显示橙 / 黄 / 红）。最近一次刷新失败时，图标旁会显示 ⚠︎。
  - 面板：“横条卡片”（默认）或“双环仪表”（顶部为 本周 / 5 小时两个大圆环），其余布局相同。可以和菜单栏样式任意搭配。
- 上次成功的用量缓存在 `~/Library/Application Support/ClaudeUsageBar/usage-cache.json`（只含用量、套餐和席位，不含 token，权限 600）。重启后先显示缓存，5 分钟内的缓存不再重复请求。
- token 只在内存里用，不打印、不落盘；过期时不会自己刷新（避免把 Claude Code 登录挤掉），在终端跑一次 `claude` 就行。

## 构建与运行

```sh
./build.sh             # 只打包到 build.noindex/Claude Usage.app
./build.sh --install   # 打包并装到 /Applications，重启运行中的实例
```

App 图标由 `tools/make_icon.swift` 在构建时生成。光芒标志是自绘的，不是官方 logo。

开机自启：系统设置 → 通用 → 登录项，把 `/Applications/Claude Usage.app` 加进去。

开发时用模拟数据，不读钥匙串、不发请求：`CLAUDE_USAGE_MOCK=tools/mock/near-limit.json`。现有 `normal`（正常）、`near-limit`（黄 / 红）、`stale-429`（有旧数据但刷新失败）、`empty-429`（没有数据且失败）；`resets_at` 可以写成 `"+90m"` 表示 90 分钟后。

调试：`CLAUDE_USAGE_SNAPSHOT=/tmp/x "build.noindex/Claude Usage.app/Contents/MacOS/ClaudeUsageBar"` 会把面板渲染成 `/tmp/x-light.png`、`/tmp/x-dark.png`，并把菜单栏图标放大 4 倍渲染成 `/tmp/x-bar-light.png`、`/tmp/x-bar-dark.png` 后退出；加 `-languagePreference en`（或 `zh` / `system`）、`-barDisplayMode ringsOnly`（或 `ringsAndNumbers` / `coloredMarks`）、`-panelStyle gauges`（或 `bars`）可临时指定，不会写入设置。
