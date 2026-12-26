using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using HandyTranslate;

// Fast checks of pure logic: clipboard policies, configuration validation, target language,
// endpoint rules, DPAPI and one real HTTP round trip against a loopback server.
internal static class SelfChecks
{
    static void Check(bool value, string label) { if (!value) throw new Exception("TEST FAILED: " + label); Console.WriteLine("PASS " + label); }

    public static int Run() { Verify().GetAwaiter().GetResult(); return 0; }

    static async Task Verify()
    {
        StartupChecks();
        RegressionProperties.Run(Check);
        await UpdateChecks.Run(Check);
        Check(NativeDesktop.IsSelectionClipboardOwner(10, 10) && !NativeDesktop.IsSelectionClipboardOwner(10, 20) && !NativeDesktop.IsSelectionClipboardOwner(0, 0), "clipboard source owner checked");
        Check(NativeDesktop.CanRestoreClipboard(8, 8, 10, 10, true) && !NativeDesktop.CanRestoreClipboard(8, 9, 10, 10, true) && !NativeDesktop.CanRestoreClipboard(8, 8, 10, 20, true)
            && NativeDesktop.CanRestoreClipboard(8, 8, 10, 0, false) && !NativeDesktop.CanRestoreClipboard(8, 9, 10, 0, false), "clipboard restore preserves newer copies");

        Check(JsonSerializer.Deserialize<AppSettings>("{\"SaveHistory\":true}")!.HistoryView == HistoryViews.Both, "settings from 1.0.0 show history bilingual");
        foreach (var bad in new[] { "{\"Services\":null}", "{\"Ocr\":null}", "{\"Services\":[{\"Model\":null}]}", "{\"HistoryView\":\"all\"}" }) {
            bool rejected = false;
            try { SettingsStore.Validate(JsonSerializer.Deserialize<AppSettings>(bad)!); } catch (InvalidDataException) { rejected = true; }
            Check(rejected, "invalid configuration rejected without overwrite");
        }

        // Two layers: settings enable a service (it is listed in the picker), the picker ticks the ones that translate.
        var beforePicker = JsonSerializer.Deserialize<AppSettings>("{\"Services\":[{\"Name\":\"A\",\"Enabled\":true,\"Endpoint\":\"\",\"Model\":\"m\",\"ProtectedApiKey\":\"\"},{\"Name\":\"B\",\"Enabled\":false,\"Endpoint\":\"\",\"Model\":\"m\",\"ProtectedApiKey\":\"\"},{\"Name\":\"C\",\"Enabled\":true,\"Endpoint\":\"\",\"Model\":\"m\",\"ProtectedApiKey\":\"\"}]}", SettingsStore.Json)!;
        Check(beforePicker.Services.All(s => s.Selected) && beforePicker.TranslatingServices().Select(s => s.Name).SequenceEqual(new[] { "A", "C" }),
            "settings from before the model picker keep every enabled service translating");
        beforePicker.Services[0].Selected = false;
        Check(beforePicker.TranslatingServices().Select(s => s.Name).SequenceEqual(new[] { "C" }) && JsonSerializer.Deserialize<AppSettings>(JsonSerializer.Serialize(beforePicker))!.TranslatingServices().Single().Name == "C",
            "an unticked service stays enabled but out of translations, and that is saved");
        beforePicker.Services[2].Enabled = false; beforePicker.EnsureSelection();
        Check(beforePicker.TranslatingServices().Select(s => s.Name).SequenceEqual(new[] { "A" }), "turning off the only ticked service in settings ticks the first enabled one");
        var noneEnabled = new AppSettings(); noneEnabled.Services[0].Enabled = false; noneEnabled.EnsureSelection();
        Check(noneEnabled.TranslatingServices().Count == 0, "with nothing enabled nothing is ticked");

        // The loop guard only acts on a long run of identical copies the source does not contain.
        string Repeat(string s, int n) => string.Concat(Enumerable.Repeat(s, n));
        const string Lead = "以下是译文开头的一段正常内容。";
        const string Sentence = "系统会在每次启动时检查配置文件，并在发现问题时给出明确的提示信息。"; // 33 characters
        string paragraph = string.Concat(Enumerable.Range(1, 8).Select(i => $"第{i}条：这是一段较长的说明文字，用来模拟真实文档里的整段内容；")); // 240 characters, no shorter period
        Check(RepetitionGuard.Find(Lead + Repeat("并逐项核对，", 120), "x") == Lead.Length + 6, "a phrase repeated a hundred times is a loop, cut after its first copy");
        Check(RepetitionGuard.Find(Lead + Repeat(Sentence, 20), "x") == Lead.Length + Sentence.Length, "a sentence repeated twenty times is a loop");
        Check(RepetitionGuard.Find(Lead + Repeat(Sentence, 10), "x") == null, "a sentence repeated ten times is not yet (330 characters)");
        Check(RepetitionGuard.Find(Lead + Repeat(paragraph, 5), "x") == null && RepetitionGuard.Find(Lead + Repeat(Sentence, 5), "x") == null, "a paragraph or sentence repeated five times is not a loop");
        Check(RepetitionGuard.Find(Lead + Repeat(paragraph, 6), "x") == Lead.Length + paragraph.Length, "a long paragraph repeated six times is");
        Check(RepetitionGuard.Find(Lead + Repeat(Sentence, 20), Repeat(Sentence, 3)) == null && RepetitionGuard.Find(Repeat("| 列 | 值 |\n", 120), "表格：\n" + Repeat("| 列 | 值 |\n", 120)) == null
            && RepetitionGuard.Find(Repeat("=", 1000), Repeat("=", 1000)) == null, "repetition the source itself contains is never cut");
        string fiftyLines = Repeat("The sync job finished and the mailbox archive is up to date.\n", 50), fiftyCopies = Lead + Repeat(Sentence + "\n", 50);
        Check(RepetitionGuard.MostCopies(fiftyLines) == 50 && RepetitionGuard.MostCopies("No repeated block here.") == 1 && RepetitionGuard.MostCopies(Repeat("=", 80) + " title") == 1,
            "the source's own repetition is counted by its longest run of copies, ignoring dividers");
        Check(RepetitionGuard.Find(fiftyCopies, fiftyLines) == null && RepetitionGuard.Find(Lead + Repeat(Sentence + "\n", 80), fiftyLines) == fiftyCopies.Length,
            "a source with fifty identical lines may be translated as fifty copies, but eighty are cut back to fifty");
        Check(RepetitionGuard.Find(Repeat("一二三四五六七八九十", 59) + "一", "x") == null && RepetitionGuard.Find("短", "x") == null, "short text is left alone");
        Check(RepetitionGuard.Find(Lead + Repeat(Sentence, 20) + Sentence[..10], "x") == Lead.Length + Sentence.Length, "a loop cut off in the middle of a copy is still found");

        var keyDefaults = new ShortcutSettings();
        Check(HotkeyManager.All.Select(keyDefaults.Get).SequenceEqual(new[] { "Alt+Q", "Alt+W", "Alt+E", "Alt+R", "Alt+C" }), "default shortcuts are Alt plus a letter");
        Check(KeyChord.Parse("ctrl+shift+f2") is { Modifiers: KeyChord.Ctrl | KeyChord.Shift, Key: "F2" } parsedChord && parsedChord.ToString() == "Ctrl+Shift+F2" && parsedChord.VirtualKey == 0x71
            && KeyChord.Parse("Win+Alt+7")?.ToString() == "Alt+Win+7" && KeyChord.Parse("Alt+Q")!.VirtualKey == 'Q'
            && KeyChord.Parse("Alt+Alt+Q") is null && KeyChord.Parse("Alt+") is null && KeyChord.Parse("Alt+F13") is null && KeyChord.Parse("Hyper+Q") is null && KeyChord.Parse("") is null,
            "shortcut text is parsed and written back in a fixed order");
        Check(KeyChord.Parse("Shift+Q") is { HasCommandModifier: false } && KeyChord.Parse("Win+Q")!.HasCommandModifier, "Shift alone is not a shortcut modifier");
        var oldSettings = JsonSerializer.Deserialize<AppSettings>("{\"SaveHistory\":true}")!;
        SettingsStore.Validate(oldSettings);
        Check(oldSettings.Shortcuts.Selection == "Alt+Q" && oldSettings.Shortcuts.Clipboard == "Alt+C", "settings without shortcuts use the defaults");
        var customKeys = new AppSettings(); customKeys.Shortcuts.Set(Hotkey.Selection, "Ctrl+Shift+K"); customKeys.Shortcuts.Set(Hotkey.Input, "");
        var rereadKeys = JsonSerializer.Deserialize<AppSettings>(JsonSerializer.Serialize(customKeys))!;
        SettingsStore.Validate(rereadKeys);
        Check(rereadKeys.Shortcuts.Selection == "Ctrl+Shift+K" && rereadKeys.Shortcuts.Input == "" && rereadKeys.Shortcuts.Label(Hotkey.Input) == "" && rereadKeys.Shortcuts.Hint(Hotkey.Selection) == " (Ctrl+Shift+K)",
            "custom and turned-off shortcuts are saved and read back");
        Check(customKeys.Shortcuts.CopyHint == "复制后按 Alt+C 翻译" && new ShortcutSettings { Clipboard = "" }.CopyHint == "复制后点“剪贴板翻译”", "selection hints follow the clipboard shortcut");
        foreach (var bad in new[] { "{\"Shortcuts\":null}", "{\"Shortcuts\":{\"Selection\":null}}", "{\"Shortcuts\":{\"Selection\":\"Q\"}}", "{\"Shortcuts\":{\"Selection\":\"Shift+Q\"}}",
            "{\"Shortcuts\":{\"Selection\":\"Alt+Nope\"}}", "{\"Shortcuts\":{\"Selection\":\"Alt+W\"}}", "{\"Shortcuts\":{\"Input\":\"alt+q\"}}" }) {
            bool rejected = false;
            try { SettingsStore.Validate(JsonSerializer.Deserialize<AppSettings>(bad)!); } catch (InvalidDataException) { rejected = true; }
            Check(rejected, "invalid or duplicate shortcut rejected: " + bad);
        }

        Check(RapidOcrRuntime.IsBundledPath(Path.Combine(RapidOcrRuntime.Root, "rapidocr-x-1", "tools", "python.exe"))
            && !RapidOcrRuntime.IsBundledPath(@"D:\envs\ocr\Scripts\python.exe") && !RapidOcrRuntime.IsBundledPath(RapidOcrRuntime.Root + "-other\\python.exe") && !RapidOcrRuntime.IsBundledPath(""),
            "downloaded component path recognized, custom environments are not");

        var custom = new AppSettings { PrimaryLanguage = "English", SecondaryLanguage = "日本語" };
        Check(TranslationEngine.ResolveTarget("こんにちは", custom).Contains("如果原文"), "non-Chinese automatic target uses model language condition");
        var defaults = new AppSettings();
        Check(TranslationEngine.ResolveTarget("Hello world", defaults) == "简体中文", "English to Chinese");
        Check(TranslationEngine.ResolveTarget("你好世界", defaults) == "English", "Chinese to English");
        Check(TranslationEngine.ResolveTarget("这个 function 的 return value 是什么", defaults) == "English"
            && TranslationEngine.ResolveTarget("用 Python 写一个 web server", defaults) == "English", "Chinese with English terms to English");
        Check(TranslationEngine.ResolveTarget("Meeting with 张三 tomorrow at the office", defaults) == "简体中文"
            && TranslationEngine.ResolveTarget("東京都は日本の首都である", defaults) == "简体中文", "English with a Chinese name, and Japanese, to Chinese");
        Check(TranslationEngine.ResolveTarget("卡尔・马克思与弗里德里希・恩格斯", defaults) == "English"
            && TranslationEngine.ResolveTarget("カタカナ・テスト", defaults) == "简体中文"
            && Speech.VoiceLanguage("卡尔・马克思") == "zh" && Speech.VoiceLanguage("カタカナ・テスト") == "ja",
            "katakana middle dot in Chinese names is not kana, for target and voice");

        Check(OcrEngine.JoinCjk("译 取 是 一 款 ， 好\n用 的 工 具 。") == "译取是一款，好\n用的工具。"
            && OcrEngine.JoinCjk("これ は ペン") == "これはペン", "OCR spaces between CJK characters removed, line breaks kept");
        foreach (var gap in new[] { "　", " 　", "　\t", "\t　 " }) {
            Check(OcrEngine.JoinCjk("字" + gap) == "字" + gap && OcrEngine.JoinCjk(gap + "字") == gap + "字"
                && OcrEngine.JoinCjk("字" + gap + "字") == "字字", "OCR treats ideographic spaces as gaps, never anchors");
        }
        Check(OcrEngine.JoinCjk("Hello world 你好 API") == "Hello world 你好 API" && OcrEngine.JoinCjk("안녕 하세요") == "안녕 하세요", "OCR spaces next to Latin text and in Korean kept");

        Check(ChatApi.ValidateEndpoint("http://127.0.0.1:1234/v1/chat/completions").IsLoopback, "local model endpoint allowed");
        foreach (var url in new[] { "http://example.com/v1/chat/completions", "https://x:y@example.com/", "https://example.com/?key=foo" }) {
            bool rejected = false;
            try { ChatApi.ValidateEndpoint(url); } catch (ArgumentException) { rejected = true; }
            Check(rejected, "unsafe endpoint rejected");
        }

        const string markdown = "alpha **beta** gamma\n- item";
        Check(MarkdownView.SourceOffset(markdown, "alpha be") == markdown.IndexOf("ta"), "preview position maps inside bold text");
        Check(MarkdownView.SourceOffset(markdown, "alpha beta ") == markdown.IndexOf("gamma"), "preview position after a space skips closing markup");
        Check(MarkdownView.SourceOffset(markdown, "alpha beta gamma\r\n") == markdown.IndexOf("- item"), "preview position at a line start maps to that line");
        Check(MarkdownView.SourceOffset(markdown, "☐ alpha") == 0, "unrendered characters do not move the source position");
        string Plain(string md) => MarkdownView.PlainText(md).Trim();
        Check(Plain("**截图：**新增的27张") == "截图：新增的27张" && Plain("- **可能的广告请求：**每条") == "可能的广告请求：每条"
            && Plain("见**「设置」**页") == "见「设置」页" && Plain("*注：*以下") == "注：以下", "bold and italic next to Chinese punctuation rendered");
        Check(Plain("**A correction to last round:** I said") == "A correction to last round: I said" && Plain("2 * 3 * 4") == "2 * 3 * 4"
            && Plain("** 不加粗 **") == "** 不加粗 **" && Plain("等待 10~20 秒") == "等待 10~20 秒", "English emphasis and literal asterisks unchanged");

        string historyFile = Path.Combine(Path.GetTempPath(), "HandyTranslate-history-test-" + Guid.NewGuid().ToString("N") + ".json");
        HistoryStore.PathOverride = historyFile;
        try {
            HistoryStore.Add(new HistoryEntry { Source = "first" });
            var stale = HistoryStore.Load(); // A history window opened now...
            HistoryStore.Add(new HistoryEntry { Source = "second" }); // ...while a translation finishes.
            HistoryStore.Update(items => { foreach (var e in items.Where(e => HistoryStore.Same(e, stale[0]))) e.Favorite = true; });
            var saved = HistoryStore.Load();
            Check(saved.Count == 2 && saved.Single(e => e.Source == "first").Favorite && !saved.Single(e => e.Source == "second").Favorite,
                "changing an older copy of the history keeps entries added since");
        } finally { HistoryStore.PathOverride = null; File.Delete(historyFile); }

        var secret = "test-only-not-a-real-key";
        var encrypted = Secrets.Protect(secret);
        Check(encrypted != secret && Secrets.Unprotect(encrypted) == secret, "DPAPI roundtrip");
        Check(Secrets.Protect("") == "" && Secrets.Unprotect("") == "", "empty DPAPI values remain empty");
        try { Secrets.Unprotect("AAAA"); throw new Exception("invalid protected blob accepted"); }
        catch (System.Security.Cryptography.CryptographicException ex) { Check(ex.Message == "API Key 无法解密，请重新填写", "invalid DPAPI data keeps the user-facing error"); }
        try { Secrets.Unprotect("%%%"); throw new Exception("invalid base64 accepted"); }
        catch (FormatException) { Check(true, "invalid base64 retains its format error"); }

        var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        string endpoint = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/v1/chat/completions";
        async Task Serve(string content, Action<JsonElement> inspect) => inspect(await LoopbackChat.RespondAsync(listener, content));
        try {
            var server = Serve("\"你好\"", request => {
                var messages = request.GetProperty("messages");
                Check(messages[1].GetProperty("content").GetString() == "请将以下文本翻译为简体中文，直接输出翻译结果，不要进行任何解释。\n\nHello", "request preserves source text after the target instruction");
                Check(messages[0].GetProperty("content").GetString() == TranslationEngine.SystemPrompt && !TranslationEngine.SystemPrompt.Contains("{target}"),
                    "every service gets the fixed system prompt, without a target");
            });
            var result = await TranslationEngine.TranslateOneAsync("Hello", "简体中文", new TranslationService { Endpoint = endpoint, Model = "test" }, CancellationToken.None);
            Check(result == "你好", "real HTTP request and JSON response");
            await server;

            var streamed = LoopbackChat.RespondWithAsync(listener, 200, "text/event-stream",
                "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n: keep-alive\n\n" + LoopbackChat.Events("你", "好", "\n世界"));
            result = await TranslationEngine.TranslateOneAsync("Hello", "简体中文", new TranslationService { Endpoint = endpoint, Model = "test" }, CancellationToken.None);
            Check((await streamed).GetProperty("stream").GetBoolean() && result == "你好\n世界", "translation asks for a streamed answer and joins its pieces");
            Check(ChatApi.ParseEvents("data: {\"choices\":[{\"message\":{\"content\":\"整段\"}}]}\n\n") == "整段", "a stream that sends the whole message in one event is read");
            try { ChatApi.ParseEvents("data: {\"error\":{\"message\":\"quota exceeded\"}}\n\n"); throw new Exception("stream error accepted"); }
            catch (InvalidOperationException ex) { Check(ex.Message == "服务返回错误：quota exceeded", "an error event in the stream becomes the failure message"); }
            try { ChatApi.ParseEvents(": keep-alive\n\n"); throw new Exception("empty stream accepted"); }
            catch (InvalidOperationException ex) { Check(ex.Message == "响应格式无效", "a stream without any answer is reported"); }
            var idle = ChatApi.IdleTimeout;
            ChatApi.IdleTimeout = TimeSpan.FromSeconds(1);
            try {
                var stalled = LoopbackChat.RespondStalledAsync(listener, TimeSpan.FromSeconds(4));
                var outcomes = new List<TranslationResult>();
                await TranslationEngine.TranslateAsync("Hello", "简体中文", new[] { new TranslationService { Name = "停顿", Endpoint = endpoint, Model = "test" } }, r => outcomes.Add(r), CancellationToken.None);
                Check(outcomes.Single().Error == "请求超时", "a stream that stops sending data times out instead of waiting forever");
                await stalled;
            } finally { ChatApi.IdleTimeout = idle; }

            var pieces = new ChatApi.EventReader();
            var wire = Encoding.UTF8.GetBytes("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"世界\"}}]}\n\ndata: [DONE]\n\n");
            int cut = Array.IndexOf(wire, (byte)0xE4) + 1; // inside the first character
            var seen = new List<string>();
            foreach (var part in new[] { wire[..cut], wire[cut..60], wire[60..] }) if (pieces.Feed(part)) seen.Add(pieces.Text);
            Check(seen.SequenceEqual(new[] { "你好", "你好世界" }) && pieces.Finished && pieces.Result() == "你好世界", "streamed pieces are shown as they arrive, even with a character split between reads");

            var outcome = new List<TranslationResult>(); var partials = new List<string>();
            var live = LoopbackChat.RespondWithAsync(listener, 200, "text/event-stream", LoopbackChat.Events("流", "式"));
            await TranslationEngine.TranslateAsync("Hi", "简体中文", new[] { new TranslationService { Name = "流", Endpoint = endpoint, Model = "live" } }, (_, r) => outcome.Add(r), CancellationToken.None,
                true, (_, text) => partials.Add(text));
            await live;
            var streamedResult = outcome.Single();
            Check(partials.Count > 0 && partials[^1] == "流式" && streamedResult.Text == "流式" && streamedResult.FirstTextMs is long f && f <= streamedResult.ElapsedMs,
                "a streamed translation reports its text so far and when the first text arrived");
            Check(MainWindow.Timing(streamedResult) == $"首字 {streamedResult.FirstTextMs} ms · 完成 {streamedResult.ElapsedMs} ms" && MainWindow.Timing(new("x", "y") { ElapsedMs = 5 }) == "5 ms",
                "a streamed card shows first-text and finish times, others the total");

            // A model stuck in a loop: the stream stops and the card keeps the text before the repetition plus one copy.
            const string LoopStart = "找到了之前恢复的清单，正在逐项与当前状态核对。", LoopUnit = "并逐项核对，";
            var loopStream = LoopbackChat.RespondWithAsync(listener, 200, "text/event-stream", LoopbackChat.Events(new[] { LoopStart }.Concat(Enumerable.Repeat(LoopUnit, 400)).ToArray()));
            outcome.Clear(); partials.Clear();
            await TranslationEngine.TranslateAsync("Found the recovery inventory.", "简体中文", new[] { new TranslationService { Name = "循环", Endpoint = endpoint, Model = "loop" } }, (_, r) => outcome.Add(r), CancellationToken.None,
                true, (_, text) => partials.Add(text));
            await loopStream;
            Check(outcome.Single() is { Error: null, Warning: RepetitionGuard.Notice } looped && looped.Text == LoopStart + LoopUnit && partials[^1] == looped.Text,
                "an answer stuck repeating itself is stopped, keeping the text before the loop and one copy");
            var loopPlain = LoopbackChat.RespondWithAsync(listener, 200, "application/json", JsonSerializer.Serialize(new { choices = new[] { new { message = new { content = LoopStart + string.Concat(Enumerable.Repeat(LoopUnit, 400)) } } } }));
            outcome.Clear();
            await TranslationEngine.TranslateAsync("Found the recovery inventory.", "简体中文", new[] { new TranslationService { Name = "循环", Endpoint = endpoint, Model = "loop-plain" } }, (_, r) => outcome.Add(r), CancellationToken.None, false, null);
            await loopPlain;
            Check(outcome.Single() is { Warning: RepetitionGuard.Notice } plainLoop && plainLoop.Text == LoopStart + LoopUnit, "a loop in an answer that was not streamed is cut the same way");

            const string PlainAnswer = "{\"choices\":[{\"message\":{\"content\":\"普通\"}}]}";
            var refusing = Task.Run(async () => (await LoopbackChat.RespondWithAsync(listener, 400, "application/json", "{\"error\":{\"message\":\"stream not supported\"}}"),
                await LoopbackChat.RespondWithAsync(listener, 200, "application/json", PlainAnswer)));
            outcome.Clear();
            await TranslationEngine.TranslateAsync("Hi", "简体中文", new[] { new TranslationService { Name = "旧", Endpoint = endpoint, Model = "no-stream" } }, (_, r) => outcome.Add(r), CancellationToken.None, true, null);
            var (asked, again) = await refusing;
            Check(asked.GetProperty("stream").GetBoolean() && !again.GetProperty("stream").GetBoolean() && outcome.Single().Text == "普通" && outcome.Single().FirstTextMs == null
                && ChatApi.StreamRefused(endpoint, "no-stream"), "a service that refuses streaming is silently asked again without it");
            var remembered = LoopbackChat.RespondWithAsync(listener, 200, "application/json", PlainAnswer);
            result = (await TranslationEngine.TranslateOneAsync("Hi", "简体中文", new TranslationService { Endpoint = endpoint, Model = "no-stream" }, CancellationToken.None, true, null)).Text;
            Check(!(await remembered).GetProperty("stream").GetBoolean() && result == "普通", "that service is not asked to stream again");

            var bothFail = Task.Run(async () => { await LoopbackChat.RespondWithAsync(listener, 400, "application/json", "{}"); await LoopbackChat.RespondWithAsync(listener, 400, "application/json", "{}"); });
            outcome.Clear();
            await TranslationEngine.TranslateAsync("Hi", "简体中文", new[] { new TranslationService { Name = "坏", Endpoint = endpoint, Model = "bad" } }, (_, r) => outcome.Add(r), CancellationToken.None, true, null);
            await bothFail;
            Check(outcome.Single().Error!.Contains("HTTP 400") && !ChatApi.StreamRefused(endpoint, "bad"), "a request that fails either way is reported, and streaming is not turned off for it");

            var off = LoopbackChat.RespondWithAsync(listener, 200, "application/json", PlainAnswer);
            outcome.Clear();
            await TranslationEngine.TranslateAsync("Hi", "简体中文", new[] { new TranslationService { Name = "关", Endpoint = endpoint, Model = "off" } }, (_, r) => outcome.Add(r), CancellationToken.None, false, (_, _) => throw new Exception("streamed while off"));
            Check(!(await off).GetProperty("stream").GetBoolean() && outcome.Single().Text == "普通" && outcome.Single().FirstTextMs == null, "with streaming off, requests are not streamed");

            var visionStream = LoopbackChat.RespondWithAsync(listener, 200, "text/event-stream", LoopbackChat.Events("图", "译"));
            var visionPartials = new List<string>();
            var image = await OcrEngine.TranslateImageAsync(new byte[] { 1 }, "English", new OcrSettings { Endpoint = endpoint, Model = "vision-live" }, CancellationToken.None, true, visionPartials.Add);
            Check((await visionStream).GetProperty("stream").GetBoolean() && image == ("图译", true) && visionPartials[^1] == "图译", "image translation streams too");

            server = Serve("[{\"type\":\"text\",\"text\":\" Line 1\"},{\"type\":\"text\",\"text\":\"Line 2 \"}]", request =>
                Check(request.GetProperty("messages")[0].GetProperty("content")[1].GetProperty("image_url").GetProperty("url").GetString()!.StartsWith("data:image/png;base64,"), "vision request carries the image"));
            var ocr = await OcrEngine.RecognizeAsync(new byte[] { 1 }, new OcrSettings { Provider = "vision", Endpoint = endpoint, Model = "test" }, CancellationToken.None);
            Check(ocr.Text == "Line 1\nLine 2", "vision OCR joins content parts");
            await server;

            server = Serve("\" 图片译文 \"", request => {
                var content = request.GetProperty("messages")[0].GetProperty("content");
                Check(content[0].GetProperty("text").GetString()!.StartsWith("请将图片中的文本翻译为English，") && content[1].GetProperty("image_url").GetProperty("url").GetString()!.StartsWith("data:image/png;base64,")
                    && request.GetProperty("model").GetString() == "test", "image translation asks the vision model for the target language");
            });
            Check(await OcrEngine.TranslateImageAsync(new byte[] { 1 }, "English", new OcrSettings { Endpoint = endpoint, Model = "test" }, CancellationToken.None) == "图片译文", "image translation returns the model's text");
            await server;

            var timed = new List<TranslationResult>();
            server = Serve("\"好\"", _ => { });
            await TranslationEngine.TranslateAsync("Good", "简体中文", new[] { new TranslationService { Endpoint = endpoint, Model = "test" } }, timed.Add, CancellationToken.None);
            await server;
            Check(timed is [{ Error: null, ElapsedMs: >= 0 }] && !JsonSerializer.Serialize(timed[0]).Contains("ElapsedMs"), "each result carries its duration, which history does not store");

            var listing = LoopbackChat.RespondGetAsync(listener, "{\"object\":\"list\",\"data\":[{\"id\":\"zeta\"},{\"id\":\"Alpha\"},{\"id\":\"zeta\"},{\"name\":\"no-id\"}]}");
            var listed = await ChatApi.ListModelsAsync(endpoint, Secrets.Protect("test-only-key"), CancellationToken.None);
            string head = await listing;
            Check(listed.SequenceEqual(new[] { "Alpha", "zeta" }) && head.StartsWith("GET /v1/models HTTP/1.1") && head.Contains("Authorization: Bearer test-only-key"),
                "model list read from the endpoint's /models with the key, sorted and deduplicated");
            listing = LoopbackChat.RespondGetAsync(listener, "{\"data\":[]}");
            try { await ChatApi.ListModelsAsync(endpoint, "", CancellationToken.None); throw new Exception("empty model list accepted"); }
            catch (InvalidOperationException ex) { Check(ex.Message == "服务没有返回可用模型", "an empty model list is reported"); }
            await listing;
        } finally { listener.Stop(); }

        static byte[] Png(int width, int height)
        {
            var bitmap = System.Windows.Media.Imaging.BitmapSource.Create(width, height, 96, 96, System.Windows.Media.PixelFormats.Gray8, null, new byte[width * height], width);
            var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder(); encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bitmap));
            using var stream = new MemoryStream(); encoder.Save(stream); return stream.ToArray();
        }
        static int Edge(byte[] png) { var frame = System.Windows.Media.Imaging.BitmapFrame.Create(new MemoryStream(png)); return Math.Max(frame.PixelWidth, frame.PixelHeight); }
        var small = Png(1200, 40);
        Check(ReferenceEquals(OcrEngine.LimitSize(small), small) && Edge(OcrEngine.LimitSize(Png(40, 3200))) == OcrEngine.MaxVisionEdge
            && OcrEngine.LimitSize(new byte[] { 1 }) is [1], "images for the vision model are downscaled only when larger than the limit");

        Check(ChatApi.ModelsEndpoint("https://api.example.com/v1/chat/completions").ToString() == "https://api.example.com/v1/models"
            && ChatApi.ModelsEndpoint("https://x.example/api/paas/v4/chat/completions/").ToString() == "https://x.example/api/paas/v4/models", "model list address derived from the chat endpoint");
        bool unmapped = false;
        try { ChatApi.ModelsEndpoint("https://api.example.com/v1/responses"); } catch (ArgumentException) { unmapped = true; }
        Check(unmapped, "endpoints without /chat/completions are not guessed");

        using var canceled = new CancellationTokenSource(); canceled.Cancel();
        bool cancellation = false;
        try { await TranslationEngine.TranslateAsync("hello", "中文", new[] { new TranslationService() }, _ => { }, canceled.Token); }
        catch (OperationCanceledException) { cancellation = true; }
        Check(cancellation, "cancellation propagates");

        var failed = new List<TranslationResult>();
        await TranslationEngine.TranslateAsync("hello", "中文", new[] { new TranslationService { Endpoint = "http://example.com/v1/chat/completions" } }, failed.Add, CancellationToken.None);
        Check(failed.Count == 1 && failed[0].Error == "接口地址需使用 HTTPS（本机服务可用 HTTP）" && failed[0].ElapsedMs != null, "an invalid endpoint fails without network, with its duration");
        Check(ChatApi.Failure(System.Net.HttpStatusCode.Unauthorized).Contains("API Key") && ChatApi.Failure((System.Net.HttpStatusCode)429).Contains("过于频繁")
            && ChatApi.Failure(System.Net.HttpStatusCode.GatewayTimeout).Contains("暂时不可用"), "keyless services that need a key, rate limits and gateway timeouts are explained");

        var moveRoot = Directory.CreateTempSubdirectory("HandyTranslate-move-");
        try {
            string legacy = Path.Combine(moveRoot.FullName, "YiQu"), target = Path.Combine(moveRoot.FullName, "HandyTranslate");
            Directory.CreateDirectory(Path.Combine(legacy, "ocr")); File.WriteAllText(Path.Combine(legacy, "settings.json"), "{}");
            string locked;
            using (File.Open(Path.Combine(legacy, "ocr", "python.exe"), FileMode.Create, FileAccess.ReadWrite, FileShare.None))
                locked = SettingsStore.MoveLegacyData(legacy, target);
            Check(locked == legacy && Directory.Exists(legacy) && !Directory.Exists(target), "a legacy folder in use stays in use until a later start");
            Check(SettingsStore.MoveLegacyData(legacy, target) == target && File.Exists(Path.Combine(target, "settings.json")) && File.Exists(Path.Combine(target, "ocr", "python.exe"))
                && !Directory.Exists(legacy), "the legacy data folder moves to the new folder with its contents");
            Directory.CreateDirectory(legacy);
            Check(SettingsStore.MoveLegacyData(legacy, target) == target && Directory.Exists(legacy), "an existing new folder is never replaced by the legacy one");
        } finally { moveRoot.Delete(recursive: true); }

        var fresh = new AppSettings();
        Check(fresh.Services is [{ Name: BuiltinService.Name, Endpoint: BuiltinService.Endpoint, Model: BuiltinService.TextModel, ProtectedApiKey: "" }]
            && fresh.Ocr is { Provider: "vision", Endpoint: BuiltinService.Endpoint, Model: BuiltinService.VisionModel, TranslateImage: true }, "a new configuration uses the built-in Bilibili service for text and images");
        var old = JsonSerializer.Deserialize<AppSettings>(JsonSerializer.Serialize(new AppSettings()))!;
        old.Ocr = new OcrSettings { Provider = "rapidocr", Endpoint = "", Model = "" };
        string oldJson = JsonSerializer.Serialize(old).Replace(",\"TranslateImage\":true", "");
        if (SettingsStore.DataDirectory == SettingsStore.DirectoryPath) throw new Exception("self-test must run against a temporary data directory");
        Directory.CreateDirectory(SettingsStore.DataDirectory);
        File.WriteAllText(SettingsStore.FilePath, oldJson);
        var migrated = SettingsStore.Load();
        old.Ocr = new OcrSettings { Provider = "vision", Endpoint = "https://ocr.example/v1/chat/completions", Model = "custom" };
        File.WriteAllText(SettingsStore.FilePath, JsonSerializer.Serialize(old));
        var custom2 = SettingsStore.Load();
        File.Delete(SettingsStore.FilePath);
        Check(!oldJson.Contains("TranslateImage") && migrated.Ocr is { Provider: "rapidocr", Endpoint: BuiltinService.Endpoint, Model: BuiltinService.VisionModel, TranslateImage: true }
            && custom2.Ocr is { Endpoint: "https://ocr.example/v1/chat/completions", Model: "custom" }, "older settings keep their OCR choice and get the built-in vision model only where none was set");
    }

    static void StartupChecks()
    {
        // Use only the CLI's isolated fixture, not the real Windows profile.
        var directory = SettingsStore.DataDirectory;
        var path = Path.Combine(directory, StartupError.FileName);
        var settings = File.ReadAllBytes(SettingsStore.FilePath);
        Check(HandyTranslate.Program.Main(["--check-runtime"]) == 0 && !File.Exists(path)
            && settings.SequenceEqual(File.ReadAllBytes(SettingsStore.FilePath)),
            "the setup probe loads the Windows desktop runtime without starting the translator");
        var cause = new UnauthorizedAccessException(@"private-path\settings.json");
        var failure = new InvalidOperationException("private-input", cause);
        failure.Data["user"] = "private-data";
        Check(StartupError.Write("检查运行实例", failure, directory), "early startup failure writes a diagnostic");
        var report = File.ReadAllText(path);
        Check(report.Contains("检查运行实例") && report.Contains(nameof(InvalidOperationException))
            && report.Contains(nameof(UnauthorizedAccessException)) && report.Contains($"0x{cause.HResult:X8}")
            && !report.Contains("private-") && !report.Contains(directory),
            "startup diagnostics retain inner error codes without messages, paths or exception data");
        Check(StartupError.Write("初始化 WPF", cause, directory) && !File.ReadAllText(path).Contains("检查运行实例"),
            "only the latest startup failure is kept");
        Check(!StartupError.Write("读取设置", cause, SettingsStore.FilePath) && settings.SequenceEqual(File.ReadAllBytes(SettingsStore.FilePath)),
            "an unavailable log directory does not throw or change the settings file");
    }
}
