# 随手译 · Handy Translate

随手译（原名“译取”）是一款桌面翻译工具，支持 Windows 和 macOS。选中文字、截一张图，或复制一段内容，按下快捷键就能看到译文，不用切换窗口，也不用来回粘贴。

装好即可使用：默认接入哔哩哔哩 [Index-Translate](https://github.com/bilibili/Index-Translate) 的免费公开接口，文字和图片都能翻译，无需 API Key。也可以接入任何兼容 OpenAI 接口的大模型，让几个模型同时翻译、对照着看。

![随手译主窗口：原文与两个翻译服务的译文](docs/images/windows-main.png)

## 怎么用

| 想翻译的内容 | 操作 | Windows 默认快捷键 |
| --- | --- | --- |
| 其他程序里选中的文字 | 选中后按快捷键 | Alt+Q |
| 屏幕上的一块区域（图片、视频字幕、不能复制的文字） | 按快捷键后框选 | Alt+W |
| 刚复制的文字或图片 | 复制后按快捷键 | Alt+C |
| 自己输入的内容 | 按快捷键打开一个空白窗口，输入后按 Ctrl+Enter 或点「翻译」 | Alt+E |
| 只想把截图里的文字识别出来 | 按快捷键后框选，得到可复制的文字 | Alt+R |

主窗口工具栏上也有「剪贴板翻译」「截图翻译」「截图 OCR」「图片 OCR」按钮；「图片 OCR」可以打开本机的图片文件识别文字。关闭窗口后随手译留在托盘（macOS 是菜单栏）里待命，按快捷键随时调出。

## 功能

- **多模型对照**：可以同时启用多个翻译服务，每个服务的译文单独一张卡片，标出首字用时和总用时。较长的译文可以折叠。
- **边生成边显示**：支持流式输出的服务边生成边显示译文，不支持的会自动改用普通请求。
- **图片翻译**：截图或剪贴板图片直接交给视觉模型翻译，同时给出识别出的原文；也可以先用本机 OCR 识别文字，再交给翻译服务。
- **自动目标语言**：设置主要语言和次要语言后，原文是主要语言时译为次要语言，否则译为主要语言。也可以手动指定目标语言。
- **Markdown 渲染**：原文和译文都可以一键切换渲染，粗体、列表、表格、代码块按格式显示，关闭后恢复原始文本。
- **朗读**：用系统语音朗读原文或译文，按文字的语言选择发音，再点一次停止。
- **历史与收藏**：自动保存翻译记录，可以只看原文、只看译文或对照查看，常用的可以收藏，也能一键重新使用原文。
- **跟随系统**：界面跟随系统的浅色或深色主题。

![Markdown 渲染与深色主题](docs/images/windows-markdown-dark.png)

![历史与收藏](docs/images/windows-history.png)

## 快捷键

| 操作 | Windows | macOS |
| --- | --- | --- |
| 划词翻译 | Alt+Q | ⌃⇧Q |
| 截图翻译 | Alt+W | ⌃⇧W |
| 输入翻译 | Alt+E | ⌃⇧E |
| 截图 OCR | Alt+R | ⌃⇧R |
| 剪贴板翻译 | Alt+C | ⌃⇧C |
| 翻译输入内容 | Ctrl+Enter | ⌘↩ |
| 取消 / 隐藏窗口 | Esc | Esc |

前五个是全局快捷键，在任何程序里都能用，可以在「设置 → 常规 → 快捷键」修改：点击要改的快捷键，按下新的组合键（Windows 需包含 Ctrl、Alt 或 Win，macOS 需包含 ⌃、⌥ 或 ⌘）；按 Delete 关闭该快捷键，按 Esc 取消。全局快捷键会优先于其他程序的同名按键，有冲突时换一个组合键即可。Windows 版中，已被其他程序占用的快捷键会在设置里标出“被占用”。

## 安装

### Windows

1. 从 [Releases](https://github.com/Liu-Bot24/handy-translate/releases) 下载 `HandyTranslate-Setup-<版本>.exe` 并运行。安装无需管理员权限，也不需要单独安装 .NET。
2. 安装后即可使用默认的免费接口。免费接口可能限流，繁忙时请稍后再试。

系统要求：Windows 10（1809 或更高版本）或 Windows 11，64 位。

### macOS

1. 从 [Releases](https://github.com/Liu-Bot24/handy-translate/releases) 下载 `HandyTranslate-<版本>.dmg`，打开后将 `HandyTranslate.app` 拖入「应用程序」。
2. 安装包未经 Apple 公证，首次打开被阻止时，在确认来源后到「系统设置 → 隐私与安全性」选择「仍要打开」。
3. 划词需要在「隐私与安全性 → 辅助功能」中启用随手译，框选截图需要启用「屏幕与系统音频录制」；剪贴板翻译和输入翻译不需要这些权限。

系统要求：macOS 14 或更新版本，Apple Silicon。详细说明见 [mac/README.md](mac/README.md)。

## 设置

### 翻译服务

![设置：翻译服务](docs/images/windows-settings.png)

在「设置 → 翻译服务」中填写接口地址、模型名称和 API Key，任何兼容 OpenAI Chat Completions 接口的服务都可以。点「读取模型」可以从接口返回的列表中选择模型。可以添加多个服务；同一接口要换模型对照时，用「复制服务」只改模型即可。

所有服务使用同一套翻译规则，不需要单独设置提示词：原文中不是目标语言的部分都会译成目标语言，已经是目标语言的部分保持不变（中英日混杂的文字译成中文时，只翻译英文和日文）；专有名词、产品名、代码、命令和没有通行译法的术语保留原文，例如 Python 不会被译成“蟒蛇”。

### 图片识别

图片默认由视觉模型处理，可在「设置 → 图片识别」中换成其他支持图片输入的模型，或改用本机识别：

| 方式 | 平台 | 说明 |
| --- | --- | --- |
| 视觉模型（默认） | Windows、macOS | 在线识别，截图翻译时可直接翻译图片 |
| Windows OCR | Windows | 系统自带，无需下载 |
| RapidOCR | Windows | 本地离线，识别效果更好，可一键下载（约 128 MB） |
| Apple Vision | macOS | 系统自带，本地离线 |
| Tesseract | Windows、macOS | 使用已安装的 Tesseract 程序 |

## 隐私

- API Key 只保存在本机：Windows 用当前账户加密保存，macOS 保存在登录钥匙串。
- Windows 版的设置、历史和 OCR 组件保存在 `%LOCALAPPDATA%\HandyTranslate`，升级或卸载时会保留，安装包中不含任何个人数据。从“译取”升级时，原来 `%LOCALAPPDATA%\YiQu` 中的数据会在首次启动时自动迁移。macOS 版保存在 `~/Library/Application Support/HandyTranslate/`。
- 待翻译的文本只发送到设置中启用的翻译服务，默认是哔哩哔哩 Index-Translate 公开接口（index-translate.bilibili.com）。图片选择视觉模型时发送到对应服务（默认同上）；改用本机 OCR 后图片在本机识别，不会上传，识别出的文字在翻译时发送到启用的翻译服务。

## 从源码构建

Windows 版参见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)，macOS 版参见 [mac/README.md](mac/README.md)。

## 许可证

[MIT](LICENSE)
