# Claude Usage Bar

English | [简体中文](README.zh-CN.md)

See your Claude plan usage in the macOS menu bar: the 7-day and 5-hour limits, when they reset, and where this week's usage went.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-en-dark.png">
  <img src="docs/screenshot-en-light.png" width="740" alt="Menu bar icon styles and panel styles, with sample data">
</picture>

> [!IMPORTANT]
> **Unofficial.** This project is not affiliated with or endorsed by Anthropic. "Claude" is a trademark of Anthropic.
>
> It reads the login that Claude Code stores on your Mac and calls non-public endpoints, which can change or stop working at any time. Anthropic's [documentation](https://code.claude.com/docs/en/legal-and-compliance) says subscription OAuth is intended for Claude Code and other native Anthropic apps. Read it and decide for yourself before using this app.

## Features

- Menu bar styles: rings + numbers, rings only, or colored C marks + numbers
- Panel styles: bar cards or dual gauges
- Orange normally, yellow near the limit, red when critical
- English and Chinese, following the system language by default
- Shows the last known data after a restart or when a refresh fails (marked with ⚠︎)

## Install

Requires macOS 13 or later (Apple silicon or Intel), and [Claude Code](https://code.claude.com/docs) signed in with a Claude subscription.

1. Download the zip from [Releases](../../releases), unzip it, and move `Claude Usage.app` to Applications.
2. Open it. The app is not notarized by Apple, so macOS may block it the first time. Go to System Settings → Privacy & Security and click **Open Anyway**.

Or build it yourself (needs the Xcode command line tools):

```sh
./build.sh --install
```

To start it at login, add it in System Settings → General → Login Items.

## Privacy

- The access token is read from the Keychain (`Claude Code-credentials`), kept in memory, and sent only to `api.anthropic.com`. It is never logged or written to disk.
- The app never refreshes the token, so it can't sign Claude Code out. If the token expires, run `claude` in a terminal.
- It requests `/api/oauth/usage` every 5 minutes, and when you open the panel if the data is over a minute old. It requests `/api/oauth/profile` about once a day, and reads only the seat type from it.
- The last usage result, plan and seat type are cached in `~/Library/Application Support/ClaudeUsageBar/usage-cache.json`, readable only by you.
- No analytics, and no other servers.

## Development

```sh
./build.sh             # build to build.noindex/
./build.sh --install   # build, install to /Applications, restart
./build.sh --package   # build a zip for other Macs
```

Everything is in `Sources/main.swift`. The version number is in `build.sh`.

Use sample data to avoid the Keychain and the network. Add `CLAUDE_USAGE_SNAPSHOT` to render PNGs and quit:

```sh
CLAUDE_USAGE_MOCK=tools/mock/near-limit.json CLAUDE_USAGE_SNAPSHOT=/tmp/x \
  "build.noindex/Claude Usage.app/Contents/MacOS/ClaudeUsageBar" \
  -languagePreference en -barDisplayMode coloredMarks -panelStyle gauges
```

- Samples: `normal`, `near-limit`, `stale-429` (old data, refresh failed), `empty-429` (no data, refresh failed). `"+90m"` in `resets_at` means 90 minutes from now.
- `-languagePreference`: `system`, `zh`, `en`
- `-barDisplayMode`: `ringsAndNumbers`, `ringsOnly`, `coloredMarks`
- `-panelStyle`: `bars`, `gauges`

## License

[MIT](LICENSE). The burst mark and app icon are original drawings, not Anthropic's logo.
