# ClipboardHistory

一个 macOS 菜单栏小工具，记录剪贴板历史（文本 + 图片），通过快捷键弹出选择，秒切上次复制的内容。

- 纯 Swift / AppKit，单文件源码（约 700 行），无第三方依赖
- 不需要任何系统权限（不用辅助功能、不用输入监控）
- 后台常驻菜单栏，不占 Dock

## 功能

- ⌘⇧V（可改）弹出剪贴板历史浮层，紧贴菜单栏图标下方
- ↑↓ 选择，↩ / 单击 确认，esc / 点击外部 关闭
- 选中后自动写回剪贴板并把焦点切回原 App，按 ⌘V 粘贴
- 支持文本和图片（PNG / TIFF），图片按 SHA-256 去重，列表显示缩略图 + 尺寸
- 历史最多 100 条，按最近使用排序，落盘持久化
- 偏好设置里录任意 ⌘/⌃/⌥/⇧ + 键组合，热重注册，注册失败自动回滚

## 环境要求

- macOS 11 (Big Sur) 及以上
- Xcode Command Line Tools（自带 `swiftc`）

```bash
xcode-select --install   # 若未装
```

## 安装

```bash
git clone https://github.com/samuel798145/clipboard-history-mac.git
cd clipboard-history-mac
./build.sh                # 编译并产出 build/ClipboardHistory.app
open build/ClipboardHistory.app
```

或者一步到位的开发循环：

```bash
./run.sh   # 杀掉旧进程 → 重新编译 → 启动
```

启动后菜单栏右上角会出现一个剪贴板图标 📋。

### 开机自启

系统设置 → 通用 → 登录项 → 「+」选 `build/ClipboardHistory.app`。

建议把 `build/ClipboardHistory.app` 拖到 `/Applications` 后再加，免得移动源码目录会失效。

## 使用

| 操作 | 效果 |
|---|---|
| `⌘⇧V`（默认） | 唤起剪贴板历史浮层 |
| ↑ / ↓ | 上下选择 |
| ↩ / 单击 | 确认当前项（写回剪贴板 + 焦点切回原 App） |
| esc / 点击窗口外 | 关闭浮层 |
| `⌘V` | 粘贴刚才选中的内容（系统原生行为） |
| 左键菜单栏图标 | 等同于 `⌘⇧V` |
| 右键菜单栏图标 | 偏好设置 / 清空历史 / 退出 |

### 自定义快捷键

右键菜单栏图标 → **偏好设置...**（或按 `⌘,`）

点击录制框，按下你想要的组合键（必须含 ⌘/⌃/⌥/⇧ 至少一个），立即生效。  
注册失败会红字提示，并回滚到上一个能用的组合。  
点「恢复默认」回到 `⌘⇧V`。

### 图片支持

- 自动捕获截图（`⌘⇧4`、`⌘⇧3`）、Finder 复制图片、网页"复制图像"等
- 列表里显示 28×22 缩略图 + 像素尺寸（`1920×1080`）
- 选中后会同时写入 PNG 和 TIFF 表示，Figma / 微信 / iMessage / Markdown 编辑器都能正常粘贴

## 数据存储

| 内容 | 路径 |
|---|---|
| 历史索引 | `~/Library/Application Support/ClipboardHistory/history.json` |
| 图片文件 | `~/Library/Application Support/ClipboardHistory/images/<sha256>.png` |
| 快捷键设置 | `~/Library/Preferences/com.local.clipboardhistory.plist` |

历史满 100 条后，最旧的一条会被淘汰；如果是图片且没有其它历史项引用它，对应的 PNG 文件会一并删掉。启动时还会扫一遍 `images/` 清理掉孤儿文件。

## 卸载

```bash
pkill -x ClipboardHistory
rm -rf "$HOME/Library/Application Support/ClipboardHistory"
defaults delete com.local.clipboardhistory 2>/dev/null
# 然后删掉 .app
```

## 项目结构

```
.
├── main.swift          # 全部代码（History / Monitor / HotKey / UI / AppDelegate）
├── build.sh            # swiftc 编译 + 打包成 .app
├── run.sh              # 重编 + 重启
└── README.md
```

## 设计取舍

- **轮询而非订阅**：`NSPasteboard` 没有变更通知 API，0.5s 轮询 `changeCount` 是业界惯例（Maccy、Flycut 都这么做），CPU 占用可忽略。
- **Carbon 注册热键**：`RegisterEventHotKey` 是非授权的系统级 API，不需要"辅助功能"权限；代价是要 import Carbon。
- **不模拟粘贴**：选中后只写剪贴板 + 切回原 App，由你自己按 ⌘V。这样不用申请输入监控权限，多数场景体验也差不多。如果想要"自动粘贴"，需要加 `CGEvent` 模拟 ⌘V 并请求 Accessibility 权限。
- **图片只存 PNG**：内部统一转 PNG 落盘，写回时同时提供 PNG + TIFF。够覆盖 99% 的目标 App。
- **未代码签名**：本地构建，首次双击若被 Gatekeeper 拦，右键 → 打开。`build.sh` 里已经 `xattr -dr` 去掉了 quarantine。

## 已知限制

- 仅记录文本 / 图片，不记录文件路径、富文本 RTF、自定义类型
- `⌘⇧V` 在 Slack / VSCode 等 App 内本是"无格式粘贴"，会被本程序全局抢占；改用其它组合（如 `⌃⇧V`、`⌥V`）即可
- 没有搜索框（条目数 ≤100 通常够用）；要的话改 `HistoryWindowController` 加个 `NSSearchField`
- 没有云同步、没有 fuzzy 搜索、没有 pin 置顶——刻意保持简单

## CI / 发布

- 每次 push 到 `main` 或开 PR，GitHub Actions 会在 `macos-latest` 上跑 [.github/workflows/ci.yml](.github/workflows/ci.yml)，编译并上传 `ClipboardHistory.app.zip` 到 workflow artifacts（保留 30 天）
- 打 tag 自动发 Release：

  ```bash
  git tag v1.0.0 && git push origin v1.0.0
  ```

  Release 页会自动带上 `ClipboardHistory.app.zip` 和 `.sha256`，并用 commit 历史生成 release notes。

### Secrets

| 用途 | 需要什么 | 怎么配 |
|---|---|---|
| **本仓库构建/发 Release** | 无需任何配置，`GITHUB_TOKEN` 自动注入且权限足够 | — |
| **跨仓库操作**（如发布到自己的 Homebrew tap、触发别的 repo 的 workflow） | Fine-grained PAT，存到本仓库 secret `CI_PAT` | 见下 |

#### 何时需要 PAT

- 要把构建结果同步推到自己的 `homebrew-tap` 仓库
- CI 里要用机器人账号发 PR / 评论 / 跨仓库触发 dispatch
- 私有仓库依赖另一私有仓库的 actions
- 简单说：**workflow 要操作"本仓库以外"的东西**，就得 PAT

#### 创建 PAT（推荐 fine-grained，可细粒度限定）

1. 打开 https://github.com/settings/personal-access-tokens/new
2. **Token name**：`clipboard-history-mac CI`
3. **Expiration**：90 天（到期续就行；别选 No expiration）
4. **Repository access** → `Only select repositories` → 勾要操作的仓库（如未来的 tap）
5. **Repository permissions** 按需勾，最小够用即可：
   - `Contents: Read and Write` — 提交/打 tag
   - `Pull requests: Read and Write` — 发 PR
   - `Actions: Read and Write` — 触发 workflow_dispatch
6. **Generate token** → 复制以 `github_pat_` 开头那串（只显示这一次）

#### 把 PAT 存到本仓库的 secret

```bash
gh secret set CI_PAT -R samuel798145/clipboard-history-mac
# 粘贴刚才的 token，回车
```

之后 workflow 里就能用 `${{ secrets.CI_PAT }}` 取到。`ci.yml` 末尾已经留了一段 Homebrew tap bump 的示例注释，需要时去掉注释改两行即可。

## License

MIT
