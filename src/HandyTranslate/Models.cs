using System;
using System.Collections.Generic;
using System.Linq;

namespace HandyTranslate;

public sealed class TranslationService
{
    // Up to 1.2.0 each service also had its own SystemPrompt; settings files that still carry it load normally
    // and drop it on the next save. Every service now gets TranslationEngine.SystemPrompt.
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Name { get; set; } = "示例服务";
    /// <summary>Set in settings: the service is listed in the main window's model picker.</summary>
    public bool Enabled { get; set; } = true;
    /// <summary>Ticked in the model picker: an enabled service takes part in translations. Files from before 1.3.0 have none, so every enabled service stays in.</summary>
    public bool Selected { get; set; } = true;
    public string Endpoint { get; set; } = "https://api.example.com/v1/chat/completions";
    public string Model { get; set; } = "example-model";
    public string ProtectedApiKey { get; set; } = "";
}

/// <summary>The name users see. Program files and folders use the English name, Handy Translate (HandyTranslate).</summary>
public static class AppInfo
{
    public const string Name = "随手译"; // Named 译取 up to 1.0.3.
    /// <summary>Links on the About page.</summary>
    public static readonly (string Title, Uri Url)[] Links = {
        ("GitHub", new Uri("https://github.com/Liu-Bot24/handy-translate")),
        ("X", new Uri("https://x.com/liu_9982")),
        ("知乎", new Uri("https://www.zhihu.com/people/liuqi9982")),
        ("更多工具", new Uri("https://blog.liu-qi.cn/tools/"))
    };
}

/// <summary>
/// Bilibili's free public Index-Translate API (OpenAI-compatible, no key needed), used as the out-of-the-box service.
/// Only the 35B-A3B model handles images there; the 2B model is the fastest for text.
/// </summary>
public static class BuiltinService
{
    public const string Name = "哔哩哔哩翻译";
    public const string Endpoint = "https://index-translate.bilibili.com/v1/chat/completions";
    public const string TextModel = "Index-Translate-2B";
    public const string VisionModel = "Index-Translate-35B-A3B";
    public static TranslationService Create() => new() { Name = Name, Endpoint = Endpoint, Model = TextModel };
}

public sealed class OcrSettings
{
    public string Provider { get; set; } = "vision"; // vision, windows, rapidocr, tesseract
    public string Language { get; set; } = "zh-Hans";
    public string LocalPythonPath { get; set; } = ""; // Empty: the downloaded RapidOCR component. Otherwise a custom python.exe.
    public string TesseractPath { get; set; } = "tesseract.exe";
    public string TesseractLanguages { get; set; } = "chi_sim+eng";
    public string Endpoint { get; set; } = BuiltinService.Endpoint;
    public string Model { get; set; } = BuiltinService.VisionModel;
    public string ProtectedApiKey { get; set; } = "";
    /// <summary>With the vision model, screenshot and clipboard-image translation send the image itself to the model.</summary>
    public bool TranslateImage { get; set; } = true;
}

public sealed class AppSettings
{
    public List<TranslationService> Services { get; set; } = new() { BuiltinService.Create() };
    public OcrSettings Ocr { get; set; } = new();
    public string PrimaryLanguage { get; set; } = "简体中文";
    public string SecondaryLanguage { get; set; } = "English";
    public bool SaveHistory { get; set; } = true;
    /// <summary>Show answers while they are generated; services that cannot stream are asked normally.</summary>
    public bool StreamOutput { get; set; } = true;
    public bool MarkdownSource { get; set; }
    public bool MarkdownResults { get; set; } // Translation results and history.
    public string HistoryView { get; set; } = HistoryViews.Both;
    public ShortcutSettings Shortcuts { get; set; } = new();
    /// <summary>Check GitHub for new releases and install them while the window is hidden. Missing in older files, so on.</summary>
    public bool AutoUpdate { get; set; } = true;

    /// <summary>The services a translation asks: enabled in settings and ticked in the model picker.</summary>
    public List<TranslationService> TranslatingServices() => Services.Where(s => s.Enabled && s.Selected).ToList();
    /// <summary>Keeps at least one enabled service ticked, so turning off the ticked ones in settings never leaves the picker empty.</summary>
    public void EnsureSelection()
    {
        if (!Services.Any(s => s.Enabled && s.Selected) && Services.FirstOrDefault(s => s.Enabled) is { } first) first.Selected = true;
    }
}

/// <summary>The five global shortcuts, saved as text such as "Alt+Q"; an empty value turns one off.</summary>
public sealed class ShortcutSettings
{
    public string Selection { get; set; } = "Alt+Q";
    public string Capture { get; set; } = "Alt+W";
    public string Input { get; set; } = "Alt+E";
    public string CaptureOcr { get; set; } = "Alt+R";
    public string Clipboard { get; set; } = "Alt+C";

    public string Get(Hotkey key) => key switch {
        Hotkey.Selection => Selection, Hotkey.Capture => Capture, Hotkey.Input => Input, Hotkey.CaptureOcr => CaptureOcr, _ => Clipboard
    };
    public void Set(Hotkey key, string value)
    {
        switch (key) {
            case Hotkey.Selection: Selection = value; break;
            case Hotkey.Capture: Capture = value; break;
            case Hotkey.Input: Input = value; break;
            case Hotkey.CaptureOcr: CaptureOcr = value; break;
            default: Clipboard = value; break;
        }
    }
    public KeyChord? Chord(Hotkey key) => KeyChord.Parse(Get(key));
    /// <summary>"Alt+Q", or "" when the shortcut is off.</summary>
    public string Label(Hotkey key) => Chord(key)?.ToString() ?? "";
    /// <summary>Tooltip suffix such as " (Alt+C)".</summary>
    public string Hint(Hotkey key) => Chord(key) is { } chord ? $" ({chord})" : "";
    /// <summary>How to translate copied text, for messages when the selection cannot be read.</summary>
    public string CopyHint => Chord(Hotkey.Clipboard) is { } chord ? $"复制后按 {chord} 翻译" : "复制后点“剪贴板翻译”";

    public void Validate()
    {
        var seen = new Dictionary<KeyChord, Hotkey>();
        foreach (var key in HotkeyManager.All) {
            var text = Get(key) ?? throw new System.IO.InvalidDataException("配置文件无效");
            if (text.Length == 0) continue;
            var chord = KeyChord.Parse(text) ?? throw new System.IO.InvalidDataException(HotkeyManager.Title(key) + "的快捷键无效");
            if (!chord.HasCommandModifier) throw new System.IO.InvalidDataException(HotkeyManager.Title(key) + "的快捷键需要包含 Ctrl、Alt 或 Win");
            if (seen.TryGetValue(chord, out var other)) throw new System.IO.InvalidDataException(HotkeyManager.Title(other) + "和" + HotkeyManager.Title(key) + "的快捷键相同");
            seen[chord] = key;
        }
    }
}

/// <summary>What the history window shows for each entry.</summary>
public static class HistoryViews
{
    public const string Both = "both", Source = "source", Target = "target";
    public static readonly string[] All = { Both, Source, Target };
}

public static class Languages
{
    // Display names are inserted into the system prompt as {target}.
    public static readonly string[] Common = { "简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español", "Русский", "Português", "Italiano" };
}

public sealed record TranslationResult(string ServiceName, string Text, string? Error = null)
{
    /// <summary>How long the service took to answer; shown on the result card, not stored in history.</summary>
    [System.Text.Json.Serialization.JsonIgnore] public long? ElapsedMs { get; init; }
    /// <summary>For a streamed answer, how long the first text took to arrive; shown with the total, not stored.</summary>
    [System.Text.Json.Serialization.JsonIgnore] public long? FirstTextMs { get; init; }
    /// <summary>Shown under the text, such as an answer cut off because it kept repeating; not stored.</summary>
    [System.Text.Json.Serialization.JsonIgnore] public string? Warning { get; init; }
}
public sealed record OcrLine(string Text, double X, double Y, double Width, double Height);
public sealed record OcrResult(string Text, IReadOnlyList<OcrLine> Lines, string Provider);

public sealed class HistoryEntry
{
    public DateTimeOffset Time { get; set; } = DateTimeOffset.Now;
    public string Source { get; set; } = "";
    public string Target { get; set; } = "";
    public List<TranslationResult> Results { get; set; } = new();
    public bool Favorite { get; set; }
}
