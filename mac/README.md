# 随手译 1.3.0 for macOS

随手译的 macOS 版，功能与 Windows 版相同：划词、截图、剪贴板和输入翻译，多个模型对照，图片翻译与文字识别，Markdown 渲染，朗读，历史与收藏。功能介绍见[仓库首页](../README.md)。

![随手译 macOS 版主窗口](../docs/images/mac-main.png)

## 系统要求

macOS 14 或更新版本，Apple Silicon。

## 安装

1. 从 [Releases](https://github.com/Liu-Bot24/handy-translate/releases) 下载 `HandyTranslate-<版本>.dmg` 并打开，将 `HandyTranslate.app` 拖入「应用程序」，然后启动。安装包未经 Apple 公证，若 macOS 阻止首次打开，可在确认安装包来源后到「系统设置 → 隐私与安全性」选择「仍要打开」。
2. 需要划词时，到「系统设置 → 隐私与安全性 → 辅助功能」加入并启用随手译，以便读取选中的文字，并在需要时模拟复制。需要框选截图时，到「屏幕与系统音频录制」启用随手译，以便读取屏幕画面。授予后按系统提示重启应用。剪贴板翻译和输入翻译不需要这些权限。
3. 关闭主窗口后，随手译留在菜单栏里，可从菜单栏重新打开主窗口或退出。

## 更新

1.3.0 起，「设置 → 关于」可以检查并安装 GitHub 上的新版本；打开「自动更新」（默认打开）时，新版本下载并校验后，会在窗口都关闭、没有任务进行时自动替换应用并在菜单栏重新启动，旧版本移到废纸篓。只有与当前应用签名相同的新版本才会安装，且随手译所在的文件夹需要可以写入；否则请从 Releases 下载安装。

## 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 划词翻译 | ⌃⇧Q |
| 截图翻译 | ⌃⇧W |
| 输入翻译 | ⌃⇧E |
| 截图 OCR | ⌃⇧R |
| 剪贴板翻译 | ⌃⇧C |
| 翻译输入内容 | ⌘↩ |
| 取消当前任务或隐藏窗口 | Esc |

⌃ 是 Control 键，⌥ 是 Option 键，⌘ 是 Command 键，⇧ 是 Shift 键。

前五个是全局快捷键，可在「设置 → 常规 → 快捷键」修改：点击要改的快捷键，按下新的组合键（需包含 ⌃、⌥ 或 ⌘）；按 Delete 关闭该快捷键，按 Esc 取消。随手译运行时，全局快捷键优先于其他应用的同名按键；如有冲突请换一个组合键。默认组合没有使用单独的 ⌃ 加字母，以免挡住终端和输入框里的 ⌃C、⌃E 等按键。

![设置：修改快捷键](../docs/images/mac-shortcuts.png)

![Markdown 渲染与深色主题](../docs/images/mac-markdown-dark.png)

## 数据与隐私

设置和历史位于 `~/Library/Application Support/HandyTranslate/`，API Key 保存在登录钥匙串。没有填写 API Key 时，随手译不会访问钥匙串；填写后，每次更新应用后首次使用时 macOS 可能请求访问钥匙串，输入登录密码并选择「始终允许」即可。

默认文字翻译和在线图片识别使用哔哩哔哩 Index-Translate 免费接口，无需 API Key。可在「设置 → 图片识别」切换到离线 Apple Vision，或填写已安装的 Tesseract 程序路径。离线 OCR 会在本机识别图片，识别出的文字在翻译时会发送到启用的翻译服务。

## 从源码构建

在 Apple Silicon Mac 安装包含 Swift 6 的 Command Line Tools。进入仓库的 `mac` 目录并运行：

```sh
/bin/bash scripts/build.sh
```

安装包位于 `.dist/HandyTranslate-1.3.0.dmg`。如需指定输出目录和构建缓存路径，将它们依次作为脚本参数传入。

默认使用临时签名，每次更新后辅助功能和屏幕录制权限需要重新授权。设置环境变量 `SIGN_IDENTITY`（证书名称或 SHA-1）后改用该代码签名证书，权限在更新后保留，应用内更新也只接受同一证书签名的新版本；证书在单独的钥匙串文件中时，再用 `SIGN_KEYCHAIN` 指定该文件，脚本会尝试以空密码解锁它。

应用程序可在检查模式下运行：`--self-test`、`--interaction-test`、`--smoke`、`--invariant-test`、`--render-ui <目录>`，另有 `--bench-stream`，用于测量长译文流式显示时的 CPU 时间。会用到钥匙串的检查需要在已登录的图形会话中运行，例如 `open -W -n --stdout <文件> HandyTranslate.app --args --self-test`。
