using System.IO;
using System.Text.Json;
using System.Windows.Documents;
using HandyTranslate;

// Each generator describes the expected result from its inputs, independently of the product algorithm.
internal static class RegressionProperties
{
    public static void Run(Action<bool, string> check)
    {
        Targets();
        check(true, "automatic targets at every Han/word boundary, including kana and Hangul");
        OcrGaps();
        check(true, "OCR preserves each script boundary and line break, and a second pass changes nothing");
        Emphasis();
        check(true, "CJK punctuation produces actual bold/italic spans and code keeps literal markers");
        SourcePositions();
        check(true, "every caret in a literal after a link maps past the hidden destination");
        Clipboard();
        check(true, "only the observed clipboard generation and authorized owner allow restoration");
        Settings();
        check(true, "settings migrate only shipped defaults and rejected saves preserve the last file");
        var client = (System.Net.Http.HttpClient)typeof(RapidOcrRuntime)
            .GetField("Client", System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic)!.GetValue(null)!;
        check(client.DefaultRequestHeaders.UserAgent.Any(agent => agent.Product?.Name == "HandyTranslate" &&
            !string.IsNullOrEmpty(agent.Product.Version)), "component downloads identify HandyTranslate to the model CDN");
        InstalledComponent();
        check(true, "the selected OCR component needs the matching pointer, executable and ready marker");
    }

    static void Expect(bool result, string example)
    {
        if (!result) throw new InvalidOperationException("Property failed: " + example);
    }

    static void Targets()
    {
        foreach (var primary in new[] { "简体中文", "繁體中文", "zh-Hant" }) {
            var settings = new AppSettings { PrimaryLanguage = primary };
            for (int han = 0; han <= 5; han++)
            for (int words = 0; words <= 5; words++)
            foreach (var word in new[] { "A", "extraordinary", "Русский" })
            foreach (var suffix in new[] { "", "カ", "한" }) {
                var text = new string('字', han) + string.Join(" 123, ", Enumerable.Repeat(word, words)) + suffix;
                var expected = suffix.Length == 0 && han != 0 && han >= words ? settings.SecondaryLanguage : primary;
                Expect(TranslationEngine.ResolveTarget(text, settings) == expected, text + " / " + primary);
            }
        }
        var defaults = new AppSettings();
        foreach (string ideograph in new[] { "㐀", "𠀀", "豈" }) {
            Expect(TranslationEngine.ResolveTarget(ideograph, defaults) == "English", ideograph);
            Expect(TranslationEngine.ResolveTarget(ideograph + "𐐀𐐁", defaults) == "English", "one supplementary word");
            Expect(TranslationEngine.ResolveTarget(ideograph + "𐐀 𐐁", defaults) == "简体中文", "two supplementary words");
            Expect(TranslationEngine.ResolveTarget(ideograph + "カ", defaults) == "简体中文", "kana overrides Han");
        }
        var other = new AppSettings { PrimaryLanguage = "Italiano", SecondaryLanguage = "English" };
        foreach (var text in new[] { "", "Roma", "汉字", "かな", "Roma 汉字" })
            Expect(TranslationEngine.ResolveTarget(text, other) == "Italiano（如果原文已是 Italiano，则翻译为 English）", text);
    }

    static void OcrGaps()
    {
        var joined = new[] { "字", "㐀", "カ", "な", "。", "：" };
        var boundaries = joined.Concat(new[] { "", "A", "1", "한", "🙂", "Ａ", "ｚ", "ﾡ", "ￜ" }).ToArray();
        foreach (var left in boundaries)
        foreach (var right in boundaries)
        foreach (var gap in new[] { " ", "\t", " \t　", "\n", "\r\n", " \n ", "\u00A0" }) {
            var input = left + gap + right;
            bool remove = joined.Contains(left) && joined.Contains(right) && gap is " " or "\t" or " \t　";
            var output = OcrEngine.JoinCjk(input);
            Expect(output == (remove ? left + right : input) && OcrEngine.JoinCjk(output) == output,
                JsonSerializer.Serialize(input));
        }
    }

    static void Emphasis()
    {
        foreach (var mark in new[] { "*", "**" })
        foreach (var punctuation in new[] { "：", "。", "！", "？", "」", "，" })
        foreach (var next in new[] { "新", "次" }) {
            string content = "说明" + punctuation, source = mark + content + mark + next;
            var paragraph = (Paragraph)MarkdownView.Render(source, 14).Blocks.Single();
            var span = paragraph.Inlines.FirstInline as Span;
            Expect((mark == "**" ? span is Bold : span is Italic) &&
                new TextRange(span!.ContentStart, span.ContentEnd).Text == content &&
                MarkdownView.PlainText(source).TrimEnd() == content + next, source);
            Expect(MarkdownView.PlainText("\x60" + source + "\x60").TrimEnd() == source, source + " in code");
        }
    }

    static void SourcePositions()
    {
        foreach (var word in new[] { "abc", "label", "译取" })
        foreach (var prefix in new[] { "", "first line\n\n", "前言\r\n\r\n" }) {
            string source = prefix + $"[label](https://example.invalid/{word}) {word}  end";
            var document = MarkdownView.Render(source, 14);
            var tail = (Run)((Paragraph)document.Blocks.LastBlock!).Inlines.LastInline!;
            for (int i = 1; i <= tail.Text.Length; i++) {
                var caret = tail.ContentStart.GetPositionAtOffset(i)!;
                int offset = MarkdownView.SourceOffset(source, document.ContentStart, caret);
                Expect(offset == source.Length - tail.Text.Length + i, $"caret {i} of {source} mapped to {offset}");
            }
            var visible = new TextRange(document.ContentStart, document.ContentEnd).Text;
            for (int i = 0; i <= visible.Length; i++)
                Expect((uint)MarkdownView.SourceOffset(source, visible[..i]) <= source.Length, $"offset out of bounds at {i}");
        }
    }

    static void Clipboard()
    {
        uint[] values = { 0, 1, 2, uint.MaxValue };
        foreach (uint before in values)
        foreach (uint after in values)
        foreach (uint foreground in values)
        foreach (uint owner in values)
        foreach (bool copied in new[] { false, true }) {
            bool owned = foreground != 0 && foreground == owner;
            Expect(NativeDesktop.IsSelectionClipboardOwner(foreground, owner) == owned &&
                NativeDesktop.CanRestoreClipboard(before, after, foreground, owner, copied) ==
                    (before == after && (!copied || owned)), $"{before}/{after}/{foreground}/{owner}/{copied}");
        }
    }

    static void Settings()
    {
        string root = RapidOcrRuntime.Root;
        foreach (var (path, migrated) in new[] {
            (Path.Combine(root, "v1", "tools", "python.exe"), true),
            (Path.Combine(root.ToUpperInvariant(), "old", "tools", "python.exe"), true),
            (Path.Combine(root, "..", "custom", "python.exe"), false),
            (Path.Combine(root + "-other", "python.exe"), false), ("", false) })
        foreach (var prompt in new[] { null, "", "自定义提示 {target}" }) {
            var settings = new AppSettings { Ocr = new() { LocalPythonPath = path } };
            // Settings saved by 1.2.0 and earlier carry a SystemPrompt per service; it is ignored and dropped on save.
            var node = System.Text.Json.Nodes.JsonNode.Parse(JsonSerializer.Serialize(settings, SettingsStore.Json))!;
            if (prompt != null) node["Services"]![0]!["SystemPrompt"] = prompt;
            File.WriteAllText(SettingsStore.FilePath, node.ToJsonString());
            var loaded = SettingsStore.Load();
            Expect(loaded.Ocr.LocalPythonPath == (migrated ? "" : path) && loaded.Services[0].Name == settings.Services[0].Name,
                $"settings migration {path}");
            SettingsStore.Save(loaded);
            Expect(!File.ReadAllText(SettingsStore.FilePath).Contains("SystemPrompt"), "the old per-service prompt is dropped on save");
            var previous = File.ReadAllBytes(SettingsStore.FilePath);
            loaded.HistoryView = "unsupported";
            try { SettingsStore.Save(loaded); throw new Exception("invalid setting accepted"); }
            catch (InvalidDataException) { }
            Expect(previous.SequenceEqual(File.ReadAllBytes(SettingsStore.FilePath)), "rejected save changed bytes");
        }
    }

    static void InstalledComponent()
    {
        using var stream = typeof(RapidOcrRuntime).Assembly.GetManifestResourceStream("HandyTranslate.rapidocr-runtime.json")!;
        using var manifest = JsonDocument.Parse(stream);
        string id = manifest.RootElement.GetProperty("id").GetString()!, root = RapidOcrRuntime.Root;
        foreach (var version in new[] { "first", "replacement" }) {
            string folder = id + "-" + version;
            string python = Path.Combine(root, folder, "tools", "python.exe");
            string marker = Path.Combine(root, folder, "ready.json");
            Directory.CreateDirectory(Path.GetDirectoryName(python)!);
            for (int mask = 0; mask < 8; mask++) {
                if ((mask & 1) != 0) File.WriteAllBytes(python, Array.Empty<byte>()); else File.Delete(python);
                if ((mask & 2) != 0) File.WriteAllText(marker, "{}"); else File.Delete(marker);
                var pointer = new { Id = (mask & 4) != 0 ? id : "prior-id", Directory = folder };
                File.WriteAllText(Path.Combine(root, "current.json"), JsonSerializer.Serialize(pointer));
                Expect(RapidOcrRuntime.InstalledPython(root) == (mask == 7 ? python : null), $"{folder}/{mask}");
            }
        }
    }
}
