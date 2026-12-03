# 随手译 1.1.0 for macOS

需要 macOS 14 或更新版本。提供 Apple Silicon 安装包。

1. 打开 `HandyTranslate-1.1.0.dmg`，将 `HandyTranslate.app` 拖入「应用程序」，然后启动。此版本使用临时签名。若 macOS 阻止首次打开，可在确认安装包来源后到「系统设置 → 隐私与安全性」选择「仍要打开」。
2. 需要划词时，到「隐私与安全性 → 辅助功能」加入并启用随手译，以便读取选区，并在需要时模拟复制。需要框选截图时，到「屏幕与系统音频录制」启用随手译，以便读取显示器画面。授予后按系统提示重启应用。
3. 关闭主窗口后，可从菜单栏再次打开随手译，也可在菜单栏选择退出。

| 操作 | 快捷键 |
| --- | --- |
| 划词翻译 | ⌃Q |
| 截图翻译 | ⌃W |
| 输入翻译 | ⌃E |
| 截图 OCR | ⌃R |
| 剪贴板翻译 | ⌃C |
| 翻译输入内容 | ⌘↩ |
| 取消当前任务或隐藏窗口 | Esc |

前五个是全局快捷键（⌃ 为 Control 键），可在「设置 → 常规 → 快捷键」修改：点击快捷键，按下新的组合键（需包含 ⌃、⌥ 或 ⌘）；按 Delete 关闭该快捷键，按 Esc 取消。随手译运行时，全局快捷键优先于其他应用，例如默认的 ⌃C 会取代终端里的中断键；如有冲突请换一个组合键。

设置和历史位于 `~/Library/Application Support/HandyTranslate/`，API Key 保存在登录钥匙串。默认文字翻译和在线图片识别使用哔哩哔哩 Index-Translate 免费接口，无需 API Key。可在「设置 → 图片识别」切换到离线 Apple Vision，或填写已安装的 Tesseract 程序路径。离线 OCR 会在本机识别图片，识别出的文字在翻译时会发送到启用的翻译服务。

## 从源码构建

在 Apple Silicon Mac 安装包含 Swift 6 的 Command Line Tools。进入仓库的 `mac` 目录并运行：

```sh
/bin/bash scripts/build.sh
```

安装包位于 `.dist/HandyTranslate-1.1.0.dmg`。如需指定输出目录和构建缓存路径，将它们依次作为脚本参数传入。

默认使用临时签名，每次更新后辅助功能和屏幕录制权限需要重新授权。设置环境变量 `SIGN_IDENTITY`（证书名称或 SHA-1）后改用该代码签名证书，权限在更新后保留；证书在单独的钥匙串文件中时，再用 `SIGN_KEYCHAIN` 指定该文件，脚本会尝试以空密码解锁它。

应用程序可在检查模式下运行：`--self-test`、`--interaction-test`、`--smoke`、`--invariant-test`、`--render-ui <目录>`，另有 `--bench-stream`，用于测量长译文流式显示时的 CPU 时间。会用到钥匙串的检查需要在已登录的图形会话中运行，例如 `open -W -n --stdout <文件> HandyTranslate.app --args --self-test`。
