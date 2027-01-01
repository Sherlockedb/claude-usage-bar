# Claude Usage Bar

[English](README.md) | 简体中文

在 macOS 菜单栏查看 Claude 套餐用量：本周和 5 小时额度用了多少、什么时候重置、本周额度花在了哪里。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-zh-dark.png">
  <img src="docs/screenshot-zh-light.png" width="740" alt="菜单栏样式和面板样式，图中为示例数据">
</picture>

> [!IMPORTANT]
> **非官方项目**，与 Anthropic 没有关联，也未获其认可。“Claude”是 Anthropic 的商标。
>
> 本应用读取 Claude Code 存在你 Mac 上的登录信息，并请求非公开接口，这些接口随时可能变动或失效。Anthropic 的[文档](https://code.claude.com/docs/en/legal-and-compliance)说明，订阅账号的 OAuth 登录是供 Claude Code 和其他 Anthropic 原生应用使用的。请先阅读，再自行决定是否使用。

## 功能

- 菜单栏样式：圆环 + 数字、仅圆环、C 标记 + 数字
- 面板样式：横条卡片、双环仪表
- 平时橙色，接近上限变黄，到危险线变红
- 支持中文和英文，默认跟随系统
- 重启后或刷新失败时显示上次的数据（刷新失败会标 ⚠︎）

## 安装

需要 macOS 13 或更高版本（Apple 芯片或 Intel），以及已用 Claude 订阅账号登录的 [Claude Code](https://code.claude.com/docs)。

1. 从 [Releases](../../releases) 下载 zip，解压后把 `Claude Usage.app` 拖进“应用程序”。
2. 打开应用。它没有经过 Apple 公证，第一次可能会被系统拦住：到“系统设置 → 隐私与安全性”，点“仍要打开”。

也可以自己编译（需要 Xcode 命令行工具）：

```sh
./build.sh --install
```

开机自启：在“系统设置 → 通用 → 登录项”里添加。

## 隐私

- 访问 token 从钥匙串（`Claude Code-credentials`）读取，只放在内存里，只发给 `api.anthropic.com`，不写日志也不落盘。
- 应用不会刷新 token，所以不会把 Claude Code 挤下线。token 过期时，在终端运行一次 `claude` 即可。
- 每 5 分钟请求一次 `/api/oauth/usage`；打开面板时，如果数据超过 1 分钟也会请求。`/api/oauth/profile` 大约每天请求一次，只读取其中的席位类型。
- 上次的用量、套餐和席位缓存在 `~/Library/Application Support/ClaudeUsageBar/usage-cache.json`，只有你自己的账号能读。
- 没有统计，也不连接其他服务器。

## 开发

```sh
./build.sh             # 编译到 build.noindex/
./build.sh --install   # 编译、装到 /Applications 并重启
./build.sh --package   # 打包成 zip，用于其他 Mac
```

代码都在 `Sources/main.swift`，版本号在 `build.sh`。

开发时用示例数据，不读钥匙串也不发请求。再加上 `CLAUDE_USAGE_SNAPSHOT`，会渲染成 PNG 后退出：

```sh
CLAUDE_USAGE_MOCK=tools/mock/near-limit.json CLAUDE_USAGE_SNAPSHOT=/tmp/x \
  "build.noindex/Claude Usage.app/Contents/MacOS/ClaudeUsageBar" \
  -languagePreference zh -barDisplayMode coloredMarks -panelStyle gauges
```

- 示例：`normal`（正常）、`near-limit`（黄 / 红）、`stale-429`（有旧数据但刷新失败）、`empty-429`（没有数据且失败）。`resets_at` 写 `"+90m"` 表示 90 分钟后。
- `-languagePreference`：`system`、`zh`、`en`
- `-barDisplayMode`：`ringsAndNumbers`、`ringsOnly`、`coloredMarks`
- `-panelStyle`：`bars`、`gauges`

## 许可证

[MIT](LICENSE)。光芒标志和应用图标都是自绘的，不是 Anthropic 的 logo。
