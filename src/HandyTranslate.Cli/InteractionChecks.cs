using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using HandyTranslate;

// Exercises actual WPF click handlers with in-memory clipboard data, a loopback service,
// and real speech synthesis played silently. Never reads clipboard contents, saves history or settings.
internal static class InteractionChecks
{
    const BindingFlags Private = BindingFlags.Instance | BindingFlags.NonPublic;
    static T Field<T>(object obj, string name) => (T)obj.GetType().GetField(name, Private)!.GetValue(obj)!;
    static void Call(object obj, string name, params object[] args) => obj.GetType().GetMethod(name, Private)!.Invoke(obj, args);
    static void Check(bool condition, string label) { if (!condition) throw new Exception(label); Console.WriteLine("PASS " + label); }
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr hWnd);
    static void Click(Button button) => button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    /// <summary>The source text of a translation request: the user turn after its target instruction.</summary>
    static string Source(JsonElement request)
    {
        string content = request.GetProperty("messages")[1].GetProperty("content").GetString()!;
        int split = content.IndexOf("\n\n", StringComparison.Ordinal);
        return content.StartsWith("请将以下文本翻译为", StringComparison.Ordinal) && split >= 0 ? content[(split + 2)..] : "(no target instruction) " + content;
    }
    static IEnumerable<T> Find<T>(DependencyObject root) where T : DependencyObject
    {
        if (root is T match) yield return match;
        foreach (var child in LogicalTreeHelper.GetChildren(root).OfType<DependencyObject>())
            foreach (var item in Find<T>(child)) yield return item;
    }
    static async Task Until(Func<bool> predicate)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        while (!predicate()) await Task.Delay(30, timeout.Token);
    }
    static Dictionary<string,string> UserDataHashes() => new[] { "settings.json", "history.json" }
        .ToDictionary(n => n, n => { var p = Path.Combine(SettingsStore.DataDirectory, n); return File.Exists(p) ? Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(p))) : "absent"; });

    public static int Run()
    {
        int exit = 1;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        Theme.Initialize(false); Theme.Attach(app.Resources);
        app.Dispatcher.BeginInvoke(async () => {
            try { await Verify(); exit = 0; }
            catch (Exception ex) { Console.Error.WriteLine(ex); }
            finally { Speech.Stop(); app.Shutdown(); }
        });
        app.Run(); return exit;
    }
    // Layout needs a real window, so this one is shown off-screen.
    static async Task CheckResultFolding()
    {
        var window = new MainWindow(new AppSettings { SaveHistory = false }, desktopIntegration: false) { Left = -4000, Top = 0, Width = 900, Height = 700 };
        window.SaveSettings = _ => { };
        try {
            window.Show();
            string longText = string.Join("\n", Enumerable.Range(1, 30).Select(i => $"第 {i} 行译文"));
            window.SetVerificationContent("source", new List<TranslationResult> { new("长结果", longText) { ElapsedMs = 1200 }, new("短结果", "一行") { ElapsedMs = 300 } }, "");
            window.UpdateLayout();
            var cards = Field<StackPanel>(window, "cards");
            var folds = Find<Collapsible>(cards).ToArray();
            var headers = folds.Select(f => (DockPanel)((DockPanel)f.Parent).Children[0]).ToArray();
            void Press(UIElement target) => target.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, 0, MouseButton.Left) { RoutedEvent = UIElement.MouseDownEvent });
            double full = folds[0].ActualHeight;
            Check(folds.Length == 2 && folds.All(f => !f.Collapsed) && full > 300, "results start unfolded and show all their text");
            Check(headers.All(h => h.Cursor == Cursors.Hand), "the pointer turns into a hand over a result's header row");
            Press(headers[0]); window.UpdateLayout();
            Check(folds[0].Collapsed && folds[0].Clipped && Math.Abs(folds[0].ActualHeight - MainWindow.CollapsedResultHeight) < 0.5 && folds[0].OpacityMask != null,
                "clicking the header folds a long result to a few fading lines");
            Press(headers[1]); window.UpdateLayout();
            Check(folds[1].Collapsed && !folds[1].Clipped && folds[1].OpacityMask == null && folds[1].ActualHeight < MainWindow.CollapsedResultHeight, "a short result folds without being cut or faded");
            var copy = Find<Button>(headers[0]).Single(b => Equals(b.ToolTip, "复制"));
            Press(copy); copy.ReleaseMouseCapture(); window.UpdateLayout();
            Check(folds[0].Collapsed, "pressing a header button does not unfold the result");
            Press(Find<TextBlock>(headers[0]).First(t => t.Text == "长结果")); window.UpdateLayout();
            Check(!folds[0].Collapsed && !folds[0].Clipped && folds[0].OpacityMask == null && Math.Abs(folds[0].ActualHeight - full) < 0.5, "clicking the title again shows the whole result");
            var toggle = Find<ToggleButton>(headers[0]).Single();
            Press(headers[0]); toggle.IsChecked = true; toggle.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent)); window.UpdateLayout();
            Check(folds[0].Collapsed && folds[0].Clipped && Math.Abs(folds[0].ActualHeight - MainWindow.CollapsedResultHeight) < 0.5, "a folded result stays folded when Markdown rendering is switched");
        } finally { window.Close(); }
        await Task.CompletedTask;
    }
    static async Task CheckFailedRetry()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        string endpoint = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/v1/chat/completions";
        string historyFile = Path.Combine(Path.GetTempPath(), "HandyTranslate-retry-" + Guid.NewGuid().ToString("N") + ".json");
        var previousPath = HistoryStore.PathOverride; HistoryStore.PathOverride = historyFile;
        var settings = new AppSettings { SaveHistory = true, Services = new() {
            new() { Name = "甲", Endpoint = endpoint, Model = "ok" }, new() { Name = "乙", Endpoint = endpoint, Model = "fail" }
        } };
        var window = new MainWindow(settings, desktopIntegration: false);
        window.SaveSettings = _ => { };
        try {
            var input = Field<TextBox>(window, "input");
            var cards = Field<StackPanel>(window, "cards");
            var status = Field<TextBlock>(window, "status");
            var translate = Field<Button>(window, "translate");
            (int, string, string) Answer(JsonElement request, bool secondFails) =>
                request.GetProperty("model").GetString() == "ok" ? (200, "text/event-stream", LoopbackChat.Events("甲译文"))
                : secondFails ? (504, "application/json", "{}") : (200, "text/event-stream", LoopbackChat.Events("乙译文"));
            Border? FailedCard() => cards.Children.OfType<Border>().FirstOrDefault(b => Equals(b.ToolTip, "点击重试"));
            void Press(UIElement target) => target.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, 0, MouseButton.Left) { RoutedEvent = UIElement.MouseDownEvent });

            input.Text = "Retry me";
            var first = new[] { LoopbackChat.RespondWithAsync(listener, r => Answer(r, true)), LoopbackChat.RespondWithAsync(listener, r => Answer(r, true)) };
            Click(translate);
            await Task.WhenAll(first); await Until(() => !Field<bool>(window, "busy"));
            var failed = FailedCard();
            int position = failed == null ? -1 : cards.Children.IndexOf(failed);
            Check(failed != null && failed.Cursor == Cursors.Hand && status.Text == "1 个服务失败", "a failed translation offers a click to retry");
            Check(HistoryStore.Load().Single().Results.Count(r => r.Error != null) == 1, "the run is saved with the failure");

            var retry = LoopbackChat.RespondWithAsync(listener, r => Answer(r, false));
            Press(Find<TextBlock>(failed!).First(t => t.Text.Contains("504")));
            var request = await retry; await Until(() => !Field<bool>(window, "busy"));
            Check(request.GetProperty("model").GetString() == "fail" && Source(request) == "Retry me",
                "clicking the failed card asks only that service again, with the same text");
            Check(FailedCard() == null && cards.Children.Count == 2 && Find<TextBox>(cards.Children[position]).Any(t => t.Text == "乙译文") && status.Text == "",
                "the answer replaces the failure in the same place");
            var saved = HistoryStore.Load().Single();
            Check(saved.Results.All(r => r.Error == null) && saved.Results.Select(r => r.Text).OrderBy(t => t).SequenceEqual(new[] { "乙译文", "甲译文" }.OrderBy(t => t)),
                "the saved history entry gets the retried answer");

            settings.Services[0].Model = "fail";
            var second = new[] { LoopbackChat.RespondWithAsync(listener, r => Answer(r, true)), LoopbackChat.RespondWithAsync(listener, r => Answer(r, true)) };
            Click(translate);
            await Task.WhenAll(second); await Until(() => !Field<bool>(window, "busy"));
            Check(status.Text == "2 个服务失败" && HistoryStore.Load().Count == 1, "a run where every service failed is not saved");
            var stillFailing = LoopbackChat.RespondWithAsync(listener, r => (504, "application/json", "{}"));
            Press(FailedCard()!);
            await stillFailing; await Until(() => !Field<bool>(window, "busy"));
            Check(cards.Children.OfType<Border>().Count(b => Equals(b.ToolTip, "点击重试")) == 2 && status.Text == "2 个服务失败", "a retry that fails again stays a failed card that can be retried");
            Click(Find<Button>(FailedCard()!).Single(b => Equals(b.ToolTip, "关闭")));
            Check(cards.Children.Count == 1 && status.Text == "1 个服务失败", "the close button removes a failed card");
            Click(Find<Button>(FailedCard()!).Single(b => Equals(b.ToolTip, "关闭")));
            Check(cards.Children.Count == 0 && status.Text == "" && Field<FrameworkElement>(window, "emptyState").Visibility == Visibility.Visible, "closing the last card returns to the empty view");
        } finally { window.Close(); HistoryStore.PathOverride = previousPath; File.Delete(historyFile); }
    }
    static async Task CheckLiveStreaming()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        string endpoint = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/v1/chat/completions";
        var window = new MainWindow(new AppSettings { SaveHistory = false, Services = new() { new() { Name = "流式", Endpoint = endpoint, Model = "live" } } }, desktopIntegration: false);
        window.SaveSettings = _ => { };
        try {
            var input = Field<TextBox>(window, "input");
            var cards = Field<StackPanel>(window, "cards");
            var status = Field<TextBlock>(window, "status");
            input.Text = "Stream me";
            bool Shows(string text) => cards.Children.Count == 1 && Find<TextBlock>(cards.Children[0]).Any(t => t.Text == text);

            var stalled = LoopbackChat.RespondStalledAsync(listener, TimeSpan.FromSeconds(1.5));
            Click(Field<Button>(window, "translate"));
            await Until(() => Shows("半"));
            Check(Field<bool>(window, "busy") && Shows("正在生成…"), "the answer shows in its card while it is still arriving");
            await stalled; await Until(() => !Field<bool>(window, "busy"));
            Check(cards.Children.Count == 1 && Find<TextBox>(cards.Children[0]).Any(t => t.Text == "半")
                && Find<TextBlock>(cards.Children[0]).Any(t => t.Text.StartsWith("首字 ") && t.Text.Contains(" ms · 完成 ")), "the finished card replaces it and shows first-text and finish times");

            stalled = LoopbackChat.RespondStalledAsync(listener, TimeSpan.FromSeconds(3));
            Click(Field<Button>(window, "translate"));
            await Until(() => Shows("半") && Shows("正在生成…"));
            Click(Field<Button>(window, "cancel"));
            await Until(() => !Field<bool>(window, "busy"));
            Check(status.Text == "已取消" && Shows("半") && Shows("已取消"), "a cancelled answer keeps the text that had arrived");
            await stalled;
        } finally { window.Close(); }
    }
    // The popup menus need a real window, so this one is shown off-screen.
    /// <summary>
    /// A downloaded update installs by itself only while the window is hidden and idle; the About page shows the
    /// version and links, checks on request and hands a ready installer to the main window.
    /// </summary>
    static async Task CheckUpdates()
    {
        var installer = System.Text.Encoding.UTF8.GetBytes(string.Concat(Enumerable.Repeat("pretend installer ", 5000)));
        using var feed = new UpdateChecks.Feed();
        feed.Routes["/latest"] = (200, System.Text.Encoding.UTF8.GetBytes(UpdateChecks.Release("v9.0.0", feed.Url("/setup.exe"), installer)));
        feed.Routes["/setup.exe"] = (200, installer);
        var folder = Directory.CreateTempSubdirectory("HandyTranslate-update-ui-").FullName;
        var settings = new AppSettings { SaveHistory = false };
        var window = new MainWindow(settings, desktopIntegration: false) { Left = -4000, Top = 0, Width = 900, Height = 700 };
        window.SaveSettings = _ => { };
        var launched = new List<(string Path, bool Background)>();
        window.LaunchInstaller = (path, background) => launched.Add((path, background));
        try {
            var updates = new UpdateController(new Updater(feed.Url("/latest"), folder), Updater.CurrentVersion);
            window.EnableUpdates(updates, updated: false);
            window.Show();
            window.UpdateTick();
            await Until(() => !updates.Busy && updates.State != UpdateController.Phase.Idle);
            Check(updates.State == UpdateController.Phase.Ready && feed.Requests == 2, "the first tick checks GitHub and downloads a newer release");
            window.UpdateTick();
            Check(launched.Count == 0, "a downloaded update waits while the window is open");
            window.Hide();
            settings.AutoUpdate = false; window.UpdateTick();
            Check(launched.Count == 0, "with automatic updates off nothing is installed");
            settings.AutoUpdate = true; window.UpdateTick();
            Check(launched.Count == 1 && launched[0].Background && File.ReadAllBytes(launched[0].Path).SequenceEqual(installer),
                "once hidden and idle, the verified installer runs and the app comes back in the tray");

            // The About page: version, links and the update controls.
            var about = new SettingsWindow(settings, updates: updates);
            about.SelectVerificationTab(3);
            var texts = Find<TextBlock>(about).Select(t => t.Text).ToList();
            var buttons = Find<Button>(about).ToList();
            string Label(Button b) => b.Content is StackPanel p ? Find<TextBlock>(p).Last().Text : b.Content as string ?? "";
            Check(texts.Contains("版本 " + Updater.CurrentVersion.ToString(3)) && AppInfo.Links.All(link => buttons.Any(b => Label(b) == link.Title && Equals(b.ToolTip, link.Url.AbsoluteUri))),
                "the About page shows the version and the GitHub, X, Zhihu and tools links");
            var installNow = buttons.Single(b => Label(b) == "立即更新");
            var checkNow = buttons.Single(b => Label(b) == "检查更新");
            Check(installNow.Visibility == Visibility.Visible && !checkNow.IsEnabled && texts.Contains("新版本 9.0.0 已下载"), "a ready update shows its version and an install button");
            var autoBox = Find<CheckBox>(about).Single(c => Equals(c.Content, "自动更新"));
            Check(autoBox.IsChecked == true, "automatic updates are on by default");
            about.Show();
            Click(installNow);
            Check(about.InstallRequested == updates.Installer && !about.IsVisible, "install from the About page closes settings and hands over the installer");

            feed.Routes["/latest"] = (500, Array.Empty<byte>());
            var failing = new UpdateController(new Updater(feed.Url("/latest"), folder), Updater.CurrentVersion);
            var page = new SettingsWindow(settings, updates: failing);
            var check = Find<Button>(page).Single(b => Label(b) == "检查更新");
            Click(check);
            await Until(() => failing.State == UpdateController.Phase.Failed);
            await Until(() => Find<TextBlock>(page).Any(t => t.Text == "检查更新失败：GitHub 返回 HTTP 500"));
            Check(check.IsEnabled && Find<Button>(page).Single(b => Label(b) == "立即更新").Visibility == Visibility.Collapsed, "a failed check says why and can be tried again");
            page.Close();
        } finally {
            window.Close();
            Directory.Delete(folder, recursive: true);
        }
    }
    static async Task CheckModelPicker()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        string endpoint = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/v1/chat/completions";
        string historyFile = Path.Combine(Path.GetTempPath(), "HandyTranslate-picker-" + Guid.NewGuid().ToString("N") + ".json");
        var previousPath = HistoryStore.PathOverride; HistoryStore.PathOverride = historyFile;
        var settings = new AppSettings { SaveHistory = true, Services = new() {
            new() { Name = "甲", Endpoint = endpoint, Model = "a" }, new() { Name = "乙", Endpoint = endpoint, Model = "b", Selected = false },
            new() { Name = "丙", Endpoint = endpoint, Model = "c" }, new() { Name = "丁", Endpoint = endpoint, Model = "d", Enabled = false }
        } };
        var window = new MainWindow(settings, desktopIntegration: false) { Left = -4000, Top = 0, Width = 900, Height = 700 };
        int saves = 0; window.SaveSettings = _ => saves++;
        try {
            window.Show();
            var picker = Field<Button>(window, "modelPicker");
            var label = Field<TextBlock>(window, "modelPickerLabel");
            var menu = Field<Popup>(window, "menu");
            var cards = Field<StackPanel>(window, "cards");
            var status = Field<TextBlock>(window, "status");
            Button Row(string name) => Find<Button>(menu.Child).Single(b => (string)b.GetValue(System.Windows.Automation.AutomationProperties.NameProperty) == name);
            IEnumerable<string> Rows() => Find<Button>(menu.Child).Select(b => (string)b.GetValue(System.Windows.Automation.AutomationProperties.NameProperty)).Where(n => n.Length > 0);
            string? CardText() => cards.Children.Count == 1 ? Find<TextBox>(cards.Children[0]).Select(t => t.Text).FirstOrDefault() : null;
            Check(label.Text == "2 个模型" && Equals(picker.ToolTip, "参与翻译：甲、丙"), "the title bar shows how many services translate and names them");

            Click(picker);
            Check(menu.IsOpen && Rows().SequenceEqual(new[] { "甲", "乙", "丙" }), "the model list shows every enabled service and none that is turned off in settings");
            Click(Row("乙"));
            Check(menu.IsOpen && settings.Services[1].Selected && label.Text == "3 个模型" && saves == 1, "ticking a service keeps the list open and saves the choice");
            Click(Row("甲")); Click(Row("丙"));
            Check(label.Text == "乙" && settings.TranslatingServices().Single().Name == "乙", "with one service ticked the title bar shows its name");
            Click(Row("乙"));
            Check(settings.Services[1].Selected && Find<TextBlock>(menu.Child).Any(t => t.Text == "至少保留一个参与翻译的模型" && t.Visibility == Visibility.Visible),
                "the last ticked service cannot be unticked");
            menu.IsOpen = false;

            Field<TextBox>(window, "input").Text = "Switch me";
            (int, string, string) Answer(JsonElement r) => r.GetProperty("model").GetString() switch {
                "a" => (504, "application/json", "{}"),
                "b" => (200, "text/event-stream", LoopbackChat.Events("乙译文")),
                _ => (200, "text/event-stream", LoopbackChat.Events("丙译文")) };
            var asked = LoopbackChat.RespondWithAsync(listener, Answer);
            Click(Field<Button>(window, "translate"));
            Check((await asked).GetProperty("model").GetString() == "b", "a translation asks only the ticked service");
            await Until(() => !Field<bool>(window, "busy"));
            await Task.Delay(200);
            Check(!listener.Pending() && CardText() == "乙译文", "and shows its one result");

            var switcher = Find<Button>(cards.Children[0]).Single(b => Equals(b.ToolTip, "换个模型重译"));
            Click(switcher);
            Check(menu.IsOpen && Rows().SequenceEqual(new[] { "甲", "丙" }), "a result's other-model list offers the other enabled services");
            asked = LoopbackChat.RespondWithAsync(listener, Answer);
            Click(Find<Button>(menu.Child).Single(b => Equals(b.ToolTip, "c")));
            var request = await asked; await Until(() => !Field<bool>(window, "busy"));
            Check(!menu.IsOpen && request.GetProperty("model").GetString() == "c" && Source(request) == "Switch me" && CardText() == "丙译文"
                && Find<TextBlock>(cards.Children[0]).Any(t => t.Text == "丙") && settings.TranslatingServices().Single().Name == "乙",
                "choosing one translates the same text with it in the card's place, without changing the ticked services");
            Check(HistoryStore.Load().Single().Results.Single() is { ServiceName: "丙", Text: "丙译文" }, "the history entry gets the new answer instead of a second entry");

            Click(Find<Button>(cards.Children[0]).Single(b => Equals(b.ToolTip, "换个模型重译")));
            asked = LoopbackChat.RespondWithAsync(listener, Answer);
            Click(Find<Button>(menu.Child).Single(b => Equals(b.ToolTip, "a")));
            await asked; await Until(() => !Field<bool>(window, "busy"));
            Check(CardText() == "丙译文" && status.Text.StartsWith("甲 重译失败：") && HistoryStore.Load().Single().Results.Single().Text == "丙译文",
                "another service that fails leaves the translation the card had");

            const string Unit = "并逐项核对，";
            asked = LoopbackChat.RespondWithAsync(listener, 200, "text/event-stream", LoopbackChat.Events(new[] { "开头。" }.Concat(Enumerable.Repeat(Unit, 300)).ToArray()));
            Click(Field<Button>(window, "translate"));
            await asked; await Until(() => !Field<bool>(window, "busy"));
            Check(CardText() == "开头。" + Unit && Find<TextBlock>(cards.Children[0]).Any(t => t.Text == RepetitionGuard.Notice)
                && Find<Button>(cards.Children[0]).Any(b => Equals(b.ToolTip, "换个模型重译") && Find<TextBlock>(b).Any(t => t.Text == "换个模型")),
                "a looping answer is stopped, says so, and offers another model in words");
        } finally { window.Close(); HistoryStore.PathOverride = previousPath; File.Delete(historyFile); }
    }
    // Keyboard focus needs a real window, so this one is shown off-screen.
    static async Task CheckSourceEditing()
    {
        var window = new MainWindow(new AppSettings { SaveHistory = false, MarkdownSource = true }, desktopIntegration: false) { Left = -4000, Top = 0, ShowActivated = true };
        window.SaveSettings = _ => { };
        try {
            window.Show(); window.Activate();
            var input = Field<TextBox>(window, "input");
            var preview = Field<RichTextBox>(window, "sourceView");
            const string source = "alpha **beta** gamma\n\nSee [docs](https://example.com/docs) here";
            window.SetVerificationContent(source, new List<TranslationResult> { new("A", "译文") }, "");
            await Task.Delay(100);
            Check(preview.IsVisible && !input.IsVisible, "source with text shows the preview when Markdown is on");

            Point PointAt(string word)
            {
                var run = Find<System.Windows.Documents.Run>(preview.Document).First(r => r.Text.Contains(word));
                var rect = run.ContentStart.GetPositionAtOffset(run.Text.IndexOf(word))!.GetCharacterRect(System.Windows.Documents.LogicalDirection.Forward);
                return preview.TranslatePoint(new Point(rect.X + 1, rect.Y + rect.Height / 2), preview);
            }
            Check(!window.EditSourceAt(PointAt("docs")) && preview.IsVisible, "clicking a link in the preview does not open the editor");
            Check(window.EditSourceAt(PointAt("gamma")) && input.IsVisible && input.IsKeyboardFocused && input.CaretIndex == source.IndexOf("gamma"),
                "clicking the preview opens the editor with the caret at the clicked word");
            System.Windows.Documents.EditingCommands.Backspace.Execute(null, input);
            Check(input.Text.StartsWith("alpha **beta**gamma"), "text can be deleted in the middle after clicking the preview");
            var card = Find<TextBox>(Field<StackPanel>(window, "cards")).First();
            card.Focus();
            await Task.Delay(50);
            Check(preview.IsVisible && !input.IsVisible && new System.Windows.Documents.TextRange(preview.Document.ContentStart, preview.Document.ContentEnd).Text.Contains("betagamma"),
                "leaving the editor renders the edited source again");
            int afterLink = input.Text.LastIndexOf("ere", StringComparison.Ordinal);
            Check(window.EditSourceAt(PointAt("ere")) && input.CaretIndex == afterLink,
                "clicking inside a word after a link skips the hidden URL");
        } finally { window.Close(); }
    }

    static async Task CheckLoadedStyles()
    {
        foreach (bool dark in new[] { false, true }) {
            Theme.Initialize(dark);
            var progress = new ProgressBar { Visibility = Visibility.Collapsed, IsIndeterminate = true };
            var button = new Button().Styled("DangerButton");
            var pageText = new TextBlock { Text = "tab body" };
            var tab = new TabItem { Header = "tab", Content = pageText };
            var tabs = new TabControl { Items = { tab } };
            var panel = new StackPanel { Children = { progress, button, tabs } };
            var host = new Window { Content = panel, Width = 240, Height = 160, ShowActivated = false,
                ShowInTaskbar = false, WindowStartupLocation = WindowStartupLocation.Manual, Left = -4000, Top = 0 };
            try {
                Theme.Attach(host);
                host.Show();
                await host.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                if (button.Foreground is not System.Windows.Media.SolidColorBrush ||
                    host.FindResource("ScrollThumb") is not System.Windows.Media.SolidColorBrush ||
                    host.FindResource("ScrollThumbStyle") is not Style || pageText.FontWeight != FontWeights.Normal)
                    throw new Exception("Palette, scroll thumb or tab content style failed");
                foreach (var radius in new[] { 0.0, 4.0, 12.0 }) {
                    Ui.SetCornerRadius(button, new CornerRadius(radius));
                    button.UpdateLayout();
                    if (((Border)button.Template.FindName("Bd", button)).CornerRadius != new CornerRadius(radius))
                        throw new Exception("Attached corner radius did not reach the button template");
                }
                progress.Visibility = Visibility.Visible;
                await host.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                if (progress.Template.FindName("Glow", progress) is not System.Windows.Shapes.Rectangle { IsLoaded: true })
                    throw new Exception("Progress template did not load after becoming visible");
            } finally { host.Close(); }
        }
        Theme.Initialize(false);
        Check(true, "light and dark templates survive first load, bounds changes and hidden-to-visible progress");
    }

    // A shortcut conflict remains visible while the OCR model loads.
    static async Task CheckShortcutConflicts()
    {
        var settings = new AppSettings { SaveHistory = false, Ocr = new() { Provider = "rapidocr", LocalPythonPath = @"C:\HandyTranslate-test-missing\python.exe" } };
        var window = new MainWindow(settings, desktopIntegration: false);
        var status = Field<TextBlock>(window, "status");
        window.SetVerificationContent("", new List<TranslationResult>(), "快捷键已被其他程序占用：Alt+Q");
        var warmup = (Task)window.GetType().GetMethod("WarmUpOcrAsync", Private)!.Invoke(window, null)!;
        await warmup;
        Check(status.Text.StartsWith("快捷键已被其他程序占用：Alt+Q；OCR 模型加载失败"), "OCR loading keeps the shortcut conflict message visible");
        window.Close();
        var keys = HotkeyManager.All.ToArray();
        for (int mask = 0; mask < 1 << keys.Length; mask++) {
            var unavailable = keys.Where((_, i) => (mask & (1 << i)) != 0).ToArray();
            var combination = new SettingsWindow(new AppSettings(), unavailable);
            var markedRows = Find<TextBlock>(combination).Where(t => t.Text == "被占用")
                .Select(t => ((Grid)t.Parent).Children.Cast<UIElement>().Single(child =>
                    Grid.GetRow(child) == Grid.GetRow(t) && Grid.GetColumn(child) == 2))
                .Select(box => ((ShortcutBox)box).Value).ToHashSet();
            foreach (var key in keys)
                if (markedRows.Contains(new ShortcutSettings().Get(key)) != unavailable.Contains(key))
                    throw new Exception($"Wrong shortcut mark for {key}, mask {mask}");
            combination.Close();
        }
        Check(true, "every subset of unavailable shortcuts marks exactly those rows");
        var marked = new SettingsWindow(new AppSettings(), new[] { Hotkey.Selection });
        Check(Find<TextBlock>(marked).Count(t => t.Text == "被占用") == 1, "settings mark the shortcut held by another program");
        Check(!Find<TextBlock>(new SettingsWindow(new AppSettings())).Any(t => t.Text == "被占用"), "no conflict mark when every shortcut is registered");

        // Recording a shortcut pauses the global ones, takes the pressed combination and saves it into the draft.
        var pauses = new List<bool>();
        var recorder = new SettingsWindow(new AppSettings(), null, pauses.Add);
        var boxes = Find<ShortcutBox>(recorder).ToArray();
        Check(boxes.Length == 5 && boxes[0].Value == "Alt+Q" && Equals(boxes[0].Content, "Alt+Q"), "settings list the five shortcuts as recorders");
        var commits = Field<List<Action>>(recorder, "saveFields");
        var recorderDraft = Field<AppSettings>(recorder, "draft");
        void Commit() { foreach (var commit in commits) commit(); }
        boxes[0].Start();
        Check(pauses.SequenceEqual(new[] { true }) && Equals(boxes[0].Content, "按下组合键…"), "recording pauses the global shortcuts");
        boxes[0].Press(Key.LeftCtrl, ModifierKeys.Control);
        Check(pauses.Count == 1, "a modifier alone keeps recording");
        boxes[0].Press(Key.Q, ModifierKeys.None);
        Check(pauses.Count == 1 && boxes[0].Value == "Alt+Q", "a combination without Ctrl, Alt or Win is refused");
        boxes[0].Press(Key.K, ModifierKeys.Control | ModifierKeys.Shift);
        Check(pauses.SequenceEqual(new[] { true, false }) && boxes[0].Value == "Ctrl+Shift+K" && Equals(boxes[0].Content, "Ctrl+Shift+K"), "the pressed combination is taken and the shortcuts resume");
        boxes[1].Start(); boxes[1].Press(Key.Escape, ModifierKeys.None);
        Check(boxes[1].Value == "Alt+W" && pauses.Count == 4, "Esc keeps the old shortcut");
        boxes[2].Start(); boxes[2].Press(Key.Delete, ModifierKeys.None);
        Check(boxes[2].Value == "" && Equals(boxes[2].Content, "未设置"), "Delete turns a shortcut off");
        Commit();
        Check(recorderDraft.Shortcuts.Selection == "Ctrl+Shift+K" && recorderDraft.Shortcuts.Input == "" && recorderDraft.Shortcuts.Capture == "Alt+W", "recorded shortcuts are saved");
        boxes[3].Start(); boxes[3].Press(Key.W, ModifierKeys.Alt);
        string? duplicate = null;
        try { Commit(); } catch (InvalidDataException ex) { duplicate = ex.Message; }
        Check(duplicate == HotkeyManager.Title(Hotkey.Capture) + "和" + HotkeyManager.Title(Hotkey.CaptureOcr) + "的快捷键相同", "two shortcuts with the same combination are refused on save");
        recorder.Close();

        // Custom shortcuts are registered with Windows; a turned-off one is not, and disposing releases them.
        var rare = new ShortcutSettings { Selection = "Ctrl+Alt+Shift+Win+F7", Capture = "Ctrl+Alt+Shift+Win+F8", Input = "", CaptureOcr = "Ctrl+Alt+Shift+Win+F9", Clipboard = "Ctrl+Alt+Shift+Win+F10" };
        Window first = new(), second = new(), third = new();
        var holder = new HotkeyManager(first, rare, _ => { });
        var rival = new HotkeyManager(second, rare, _ => { });
        var released = new HotkeyManager(third, new ShortcutSettings { Selection = "", Capture = "", Input = "Ctrl+Alt+Shift+Win+F7", CaptureOcr = "", Clipboard = "" }, _ => { });
        Check(holder.Failed.Count == 0 && rival.Failed.SequenceEqual(new[] { Hotkey.Selection, Hotkey.Capture, Hotkey.CaptureOcr, Hotkey.Clipboard })
            && released.Failed.SequenceEqual(new[] { Hotkey.Input }), "custom shortcuts are registered with Windows and a turned-off one is skipped");
        released.Dispose(); holder.Dispose();
        var after = new HotkeyManager(third, new ShortcutSettings { Selection = "", Capture = "", Input = "Ctrl+Alt+Shift+Win+F7", CaptureOcr = "", Clipboard = "" }, _ => { });
        Check(after.Failed.Count == 0, "replaced shortcuts are released");
        after.Dispose(); rival.Dispose(); first.Close(); second.Close(); third.Close();
    }

    // History opens during a running task; reusing a source waits for it, and a translation that finishes shows up.
    // Uses a temporary history file, never the user's.
    static async Task CheckHistoryWhileBusy()
    {
        string file = Path.Combine(Path.GetTempPath(), "HandyTranslate-history-test-" + Guid.NewGuid().ToString("N") + ".json");
        HistoryStore.PathOverride = file;
        var window = new MainWindow(new AppSettings { SaveHistory = false }, desktopIntegration: false) { Left = -4000, Top = 0 };
        try {
            HistoryStore.Add(new HistoryEntry { Source = "earlier source", Favorite = true, Target = "English", Results = new() { new("A", "earlier translation") } });
            window.Show();
            window.SetVerificationContent("running", new List<TranslationResult>(), "", busyState: true);
            var cancel = Field<Button>(window, "cancel");
            Check(cancel.Visibility == Visibility.Visible && !cancel.IsEnabled, "busy phases without a token disable cancellation");
            // History is an ordinary window: ShowHistory returns at once and the main window keeps working.
            Call(window, "ShowHistory");
            var history = Application.Current.Windows.OfType<HistoryWindow>().Single();
            try {
                var reuse = Find<Button>(history).Single(b => b.Content is StackPanel p && p.Children.OfType<TextBlock>().Any(t => t.Text == "使用原文"));
                var list = Field<ListBox>(history, "list");
                Check(history.IsVisible && history.Owner == null && list.Items.Count == 1 && !reuse.IsEnabled, "history opens while a task runs, with reuse waiting for it");
                var main = new System.Windows.Interop.WindowInteropHelper(window).Handle;
                Check(IsWindowEnabled(main) && window.IsEnabled, "the main window stays usable while history is open");
                Call(window, "ShowHistory");
                Check(Application.Current.Windows.OfType<HistoryWindow>().Count() == 1, "asking for history again brings the open window forward");
                HistoryStore.Add(new HistoryEntry { Source = "finished source", Target = "English", Results = new() { new("A", "finished translation") } });
                Check(list.Items.Count == 2, "a translation finished while history is open appears in the list");
                window.GetType().GetMethod("SetBusy", Private)!.Invoke(window, new object[] { false });
                Check(reuse.IsEnabled, "reuse becomes available when the task ends");
                var input = Field<TextBox>(window, "input");
                input.Text = "typed while history is open";
                Check(input.Text == "typed while history is open" && !input.IsReadOnly && input.IsEnabled, "the source can be edited while history is open");
                history.Clear(count => {
                    if (count != 1) throw new Exception("Wrong count in the confirmation");
                    HistoryStore.Add(new HistoryEntry { Source = "arrived during confirmation" });
                    return true;
                });
                Check(HistoryStore.Load().Count == 3, "a stale clear confirmation cannot delete an unconfirmed arrival");
                history.Clear(count => count == 2);
                Check(HistoryStore.Load() is [{ Favorite: true }], "fresh confirmation clears just the shown nonfavorites");
            } finally { history.Close(); }
            Check(Field<HistoryWindow?>(window, "openHistory") == null, "closing history forgets the window");
            Check(Field<TextBlock>(window, "status").Text == "", "opening history while busy shows no wait message");

            window.SetVerificationContent("running", new List<TranslationResult>(), "正在翻译…", busyState: true);
            var settingsInspected = new TaskCompletionSource();
            _ = window.Dispatcher.BeginInvoke(() => {
                var open = window.OwnedWindows.OfType<SettingsWindow>().ToArray();
                try {
                    Call(window, "ShowSettings"); // A second request, as from the tray menu, reuses the open window.
                    Check(open.Length == 1 && open[0].IsVisible && window.OwnedWindows.OfType<SettingsWindow>().Count() == 1, "settings open while a task runs, only once");
                    settingsInspected.SetResult();
                } catch (Exception ex) { settingsInspected.SetException(ex); }
                finally { foreach (var w in open) w.DialogResult = false; }
            }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
            Call(window, "ShowSettings");
            await settingsInspected.Task;
            Check(Field<TextBlock>(window, "status").Text == "正在翻译…" && Field<bool>(window, "busy"), "opening settings while busy keeps the task and its status");
        } finally { window.Close(); HistoryStore.PathOverride = null; File.Delete(file); }
    }

    // Copying a service keeps everything as entered; reading models fills the model field from the service's list.
    static async Task CheckServiceCopyAndModels()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        string endpoint = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/v1/chat/completions";
        var original = new TranslationService { Name = "接口甲", Endpoint = endpoint, Model = "model-a", ProtectedApiKey = Secrets.Protect("test-only-key") };
        var preferences = new SettingsWindow(new AppSettings { Services = new() { original } });
        var draft = Field<AppSettings>(preferences, "draft");
        var panels = Field<StackPanel>(preferences, "servicePanels");
        Button Labeled(DependencyObject root, string label) => Find<Button>(root).Single(b => b.Content is StackPanel p && p.Children.OfType<TextBlock>().Any(t => t.Text == label));
        TextBox ModelBox(DependencyObject root) => Find<TextBox>(root).Single(t => Equals(t.Tag, "例如 example-model"));

        Click(Labeled(panels.Children[0], "复制服务"));
        var copy = draft.Services[^1];
        var copyPanel = (Expander)panels.Children[1];
        Check(panels.Children.Count == 2 && draft.Services.Count == 2 && copy.Name == "接口甲 副本" && copy.Endpoint == endpoint && copy.Model == "model-a"
            && Secrets.Unprotect(copy.ProtectedApiKey) == "test-only-key" && copy.Id != original.Id, "copying a service keeps its endpoint, key and model");
        Check(copyPanel.IsExpanded && Find<PasswordBox>(copyPanel).Single().Password == "test-only-key", "the copy opens below the original with the key filled in");

        var listing = LoopbackChat.RespondGetAsync(listener, "{\"data\":[{\"id\":\"model-b\"},{\"id\":\"model-a\"}]}");
        Click(Labeled(copyPanel, "读取模型"));
        string head = await listing;
        var models = Find<ComboBox>(copyPanel).Single(c => Equals(c.ToolTip, "选择后填入上方的模型"));
        await Until(() => models.Visibility == Visibility.Visible);
        Check(head.StartsWith("GET /v1/models ") && head.Contains("Bearer test-only-key") && models.Items.Cast<string>().SequenceEqual(new[] { "model-a", "model-b" })
            && Equals(models.SelectedItem, "model-a"), "reading models lists them with the current model selected");
        models.SelectedItem = "model-b";
        Check(ModelBox(copyPanel).Text == "model-b" && ModelBox(panels.Children[0]).Text == "model-a", "choosing a listed model fills only that service's model");
        ModelBox(copyPanel).Text = "typed";
        Check(models.SelectedItem == null, "typing another model clears the list selection");
    }

    // With the vision model, an image is translated by the model itself while its text is recognized for the source box;
    // with image translation off, the recognized text goes to the text services as before.
    static async Task CheckImageTranslation()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        string endpoint = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/v1/chat/completions";
        var settings = new AppSettings { SaveHistory = false,
            Services = new() { new() { Name = "本地文本", Endpoint = endpoint, Model = "text-fixture" } },
            Ocr = new() { Provider = "vision", Endpoint = endpoint, Model = "vision-fixture" } };
        var window = new MainWindow(settings, desktopIntegration: false);
        IDataObject clipboard = new DataObject(DataFormats.Bitmap, TestImages.Text());
        window.ReadClipboard = () => clipboard;
        var input = Field<TextBox>(window, "input");
        var cards = Field<StackPanel>(window, "cards");
        var clipboardButton = Find<Button>(window).Single(b => Equals(b.ToolTip, "翻译剪贴板文本或图片 (Alt+C)"));
        static JsonElement LastMessage(JsonElement request) { var m = request.GetProperty("messages"); return m[m.GetArrayLength() - 1]; }
        static string Prompt(JsonElement request)
        {
            var content = LastMessage(request).GetProperty("content");
            return content.ValueKind == JsonValueKind.Array ? content[0].GetProperty("text").GetString()! : content.GetString()!;
        }
        static bool HasImage(JsonElement request) => LastMessage(request).GetProperty("content") is { ValueKind: JsonValueKind.Array } c
            && c[1].GetProperty("image_url").GetProperty("url").GetString()!.StartsWith("data:image/png;base64,");
        static string Answer(JsonElement request) =>
            request.GetProperty("model").GetString() == "text-fixture" ? "\"文本服务译文\"" : Prompt(request).Contains("不要翻译") ? "\"Recognized source\"" : "\"图片模型译文\"";

        var requests = new[] { LoopbackChat.RespondAsync(listener, Answer), LoopbackChat.RespondAsync(listener, Answer) };
        Click(clipboardButton);
        var direct = await Task.WhenAll(requests);
        await Until(() => !Field<bool>(window, "busy"));
        var translateRequest = direct.Single(r => !Prompt(r).Contains("不要翻译"));
        Check(direct.All(r => r.GetProperty("model").GetString() == "vision-fixture" && HasImage(r))
            && Prompt(translateRequest).Contains("翻译为简体中文（如果图片中的文字已经是 简体中文，则翻译为 English）"), "image translation sends the image to the vision model with the automatic target as a condition");
        Check(Find<TextBox>(cards).Select(t => t.Text).SequenceEqual(new[] { "图片模型译文" }) && Find<TextBlock>(cards).Any(t => t.Text == "图片翻译 · vision-fixture")
            && input.Text == "Recognized source" && !listener.Pending(), "the model's translation is shown and its transcription fills the source, without the text services");

        settings.Ocr.TranslateImage = false;
        var recognition = LoopbackChat.RespondAsync(listener, Answer);
        Click(clipboardButton);
        Check(Prompt(await recognition).Contains("不要翻译"), "with direct translation off the image is first transcribed");
        var textRequest = await LoopbackChat.RespondAsync(listener, Answer);
        await Until(() => !Field<bool>(window, "busy"));
        Check(Source(textRequest) == "Recognized source"
            && Find<TextBox>(cards).Any(t => t.Text == "文本服务译文"), "then the recognized text is translated by the text services");
        window.Close();
    }

    // The view toggle cycles bilingual → source → translation and reports each choice for saving.
    static void CheckHistoryView()
    {
        var entries = new List<HistoryEntry> { new() { Source = "Source text", Target = "简体中文", Results = new() { new("A", "译文甲"), new("B", "译文乙") } } };
        var saved = new List<string>();
        var history = new HistoryWindow(_ => { }, entries, view: HistoryViews.Both, setView: saved.Add);
        var texts = Field<List<MarkdownText>>(history, "texts");
        var toggle = Field<ToggleButton>(history, "viewToggle");
        var copy = Field<Button>(history, "copyButton");
        string Shown() => string.Join("|", texts.Select(t => Find<TextBox>(t).First().Text));
        string CopyLabel() => ((StackPanel)copy.Content).Children.OfType<TextBlock>().Last().Text;
        string Preview() => Find<TextBlock>(Field<ListBox>(history, "list")).Last().Text;
        void Next() { toggle.IsChecked = !toggle.IsChecked; toggle.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent)); }
        Check(Shown() == "Source text|译文甲|译文乙" && toggle.IsChecked == false && Preview() == "Source text", "history starts bilingual");
        Next();
        Check(Shown() == "Source text" && toggle.IsChecked == true && CopyLabel() == "复制原文" && saved.Last() == HistoryViews.Source, "second state shows only the source and copies it");
        Next();
        Check(Shown() == "译文甲|译文乙" && toggle.IsChecked == true && CopyLabel() == "复制译文" && Preview() == "译文甲" && saved.Last() == HistoryViews.Target,
            "third state shows only translations, also in the list");
        Next();
        Check(Shown() == "Source text|译文甲|译文乙" && toggle.IsChecked == false && saved.SequenceEqual(new[] { "source", "target", "both" }), "fourth click returns to bilingual");
        var reopened = new HistoryWindow(_ => { }, entries, view: HistoryViews.Target);
        Check(Field<List<MarkdownText>>(reopened, "texts").Count == 2, "saved view is used when history opens");
    }

    static async Task CheckTrayIdleCleanup()
    {
        var window = new MainWindow(new AppSettings { SaveHistory = false, MarkdownSource = true }, desktopIntegration: false) {
            Left = -30000, Top = 0, ShowActivated = false, ShowInTaskbar = false
        };
        var timer = Field<System.Windows.Threading.DispatcherTimer>(window, "idleCleanupTimer");
        var source = Field<TextBox>(window, "input");
        var preview = Field<RichTextBox>(window, "sourceView");
        var cards = Field<StackPanel>(window, "cards");
        timer.Interval = TimeSpan.FromMilliseconds(150);
        bool Pending() => Field<bool>(window, "idleCleanupNeeded");

        try {
            window.Show();
            window.Hide();
            Check(!Pending() && !timer.IsEnabled, "an untouched window has no idle collection scheduled");

            window.Show();
            window.SetVerificationContent("**source**", new List<TranslationResult> { new("A", "**result**") }, "");
            var document = preview.Document;
            var card = cards.Children[0];
            Call(window, "SetBusy", true);
            window.Hide();
            await Task.Delay(300);
            Check(Pending() && !timer.IsEnabled, "a busy hidden window postpones idle collection");

            Call(window, "SetBusy", false);
            Check(timer.IsEnabled, "finishing work while hidden starts the idle delay");
            window.Show();
            await Task.Delay(300);
            Check(Pending() && !timer.IsEnabled && ReferenceEquals(preview.Document, document), "showing the window cancels collection during the delay");

            window.Hide();
            await Until(() => !Pending());
            window.Show();
            Check(source.Text == "**source**" && preview.Visibility == Visibility.Visible &&
                ReferenceEquals(preview.Document, document) && ReferenceEquals(cards.Children[0], card),
                "tray collection preserves the source, preview and result when reopened");
            window.Hide();
            Check(!timer.IsEnabled && !Pending(), "hiding again without work leaves the one-shot timer stopped");

            window.Show();
            Call(window, "ClearPanel");
            Check(source.Text == "" && ReferenceEquals(preview.Document, document), "clearing the editor defers release of the stale preview");
            window.Hide();
            await Until(() => !Pending());
            Check(!ReferenceEquals(preview.Document, document) && preview.Document.Blocks.Count == 0,
                "tray collection detaches the empty editor's stale preview");

            window.Show();
            string speech = string.Concat(Enumerable.Repeat("This is a muted reading test. ", 20));
            window.SetVerificationContent("read", new List<TranslationResult> { new("A", speech) }, "");
            Click(Find<Button>(cards).Single(button => Equals(button.ToolTip, "朗读")));
            window.Hide();
            await Until(() => !Speech.Finished);
            Check(Pending() && !timer.IsEnabled, "hidden speech playback blocks idle collection");
            Call(window, "StopSpeech");
            Check(timer.IsEnabled, "stopping speech starts the idle delay again");
            await Until(() => !Pending());
        } finally {
            Call(window, "StopSpeech");
            timer.Stop();
            window.Close();
        }
    }

    static async Task Verify()
    {
        var before = UserDataHashes();
        using var listener = new TcpListener(IPAddress.Loopback, 0); listener.Start();
        int port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var settings = new AppSettings { SaveHistory = false, Services = new() {
            new() { Name = "本地测试", Endpoint = $"http://127.0.0.1:{port}/v1/chat/completions", Model = "fixture" }
        }, Ocr = new() { Provider = "windows", Language = "en-US" } };
        var window = new MainWindow(settings, desktopIntegration: false);
        var titleActions = Field<StackPanel>(window, "TitleActions").Children.Cast<Control>().ToArray();
        Check(titleActions.Length > 0 && titleActions.All(control => !control.Focusable),
            "title actions stay outside keyboard focus navigation");
        var input = Field<TextBox>(window, "input");
        var cards = Field<StackPanel>(window, "cards");
        var clear = Field<Button>(window, "clear");
        var clipboardButton = Find<Button>(window).Single(b => Equals(b.ToolTip, "翻译剪贴板文本或图片 (Alt+C)"));
        IDataObject clipboard = new DataObject(DataFormats.UnicodeText, "Clipboard translation fixture");
        window.ReadClipboard = () => clipboard;

        async Task<string> Respond() => Source(await LoopbackChat.RespondAsync(listener, "\"本地测试译文\""));
        var request = Respond(); Click(clipboardButton);
        Check(!clear.IsEnabled, "clear disabled while translation is pending");
        Call(window, "ClearPanel");
        Check(input.Text == "Clipboard translation fixture", "busy clear cannot erase an active request");
        Check(await request == "Clipboard translation fixture", "clipboard click submits fresh text without a second click");
        await Until(() => !Field<bool>(window, "busy"));
        Check(Find<TextBox>(cards).Any(b => b.Text == "本地测试译文"), "clipboard translation displays the response");
        Check(Find<TextBlock>(cards).Any(t => t.Text.EndsWith(" ms") && long.TryParse(t.Text[..^3], out _)), "the result card shows how long the service took");
        Click(clipboardButton);
        using (var pending = await listener.AcceptTcpClientAsync().WaitAsync(TimeSpan.FromSeconds(5))) {
            var cancel = Field<Button>(window, "cancel");
            Check(cancel.IsEnabled && cancel.Visibility == Visibility.Visible, "an in-flight request offers cancellation");
            Click(cancel);
            await Until(() => !Field<bool>(window, "busy"));
            Check(cancel.Visibility == Visibility.Collapsed && clear.IsEnabled &&
                Field<TextBlock>(window, "status").Text == "已取消", "cancellation restores the idle controls and status");
        }
        clipboard = new DataObject(); input.Text = "previous source"; Click(clipboardButton);
        Check(input.Text == "" && !listener.Pending(), "empty clipboard never resubmits previous input");

        clipboard = new DataObject(DataFormats.Bitmap, TestImages.Text());
        request = Respond(); Click(clipboardButton);
        Check((await request).Contains("Windows OCR", StringComparison.OrdinalIgnoreCase), "clipboard image is recognized then translated");
        await Until(() => !Field<bool>(window, "busy"));
        string targetFile = Path.Combine(Path.GetTempPath(), "HandyTranslate-target-" + Guid.NewGuid().ToString("N") + ".json");
        var previousPath = HistoryStore.PathOverride;
        var targetBox = Field<ComboBox>(window, "target");
        var originalTarget = targetBox.SelectedItem;
        string primary = settings.PrimaryLanguage, secondary = settings.SecondaryLanguage;
        bool saveHistory = settings.SaveHistory;
        try {
            HistoryStore.PathOverride = targetFile;
            settings.SaveHistory = true;
            foreach (var (first, second, chosen, shown) in new[] {
                ("简体中文", "English", "自动", "English"),
                ("Italiano", "English", "自动", "Italiano / English"),
                ("Italiano", "English", "日本語", "日本語") }) {
                settings.PrimaryLanguage = first; settings.SecondaryLanguage = second;
                targetBox.SelectedItem = chosen;
                Call(window, "SetSource", "中文");
                var reply = Respond();
                await (Task)window.GetType().GetMethod("TranslateAsync", Private)!.Invoke(window, null)!;
                Check(await reply == "中文" && HistoryStore.Load()[0].Target == shown,
                    $"history saves the display language for {first}/{chosen}");
            }
        } finally {
            settings.PrimaryLanguage = primary; settings.SecondaryLanguage = secondary; settings.SaveHistory = saveHistory;
            targetBox.SelectedItem = originalTarget; HistoryStore.PathOverride = previousPath; File.Delete(targetFile);
        }
        // Real synthesis and winmm playback with zeroed samples.
        Speech.Silent = true;
        string longText = string.Join(" ", Enumerable.Repeat("This is a muted speech playback test.", 20));
        window.SetVerificationContent("sample", new List<TranslationResult> { new("A", longText), new("B", longText) }, "");
        var speakers = Find<Button>(cards).Where(b => Equals(b.ToolTip, "朗读")).ToArray();
        Click(speakers[0]); Check(Equals(speakers[0].ToolTip, "停止朗读"), "first click shows stop immediately");
        await Until(() => !Speech.Finished);
        Check(Equals(speakers[0].ToolTip, "停止朗读"), "synthesized speech starts playing");
        var timer = System.Diagnostics.Stopwatch.StartNew();
        Click(speakers[0]);
        Check(timer.ElapsedMilliseconds < 500 && Speech.Finished && Equals(speakers[0].ToolTip, "朗读"), $"second click stops playback without blocking ({timer.ElapsedMilliseconds} ms)");
        Click(speakers[0]); Click(speakers[0]); await Task.Delay(2500);
        Check(Speech.Finished && Equals(speakers[0].ToolTip, "朗读"), "stopping during synthesis prevents playback");
        Click(speakers[0]); Click(speakers[1]);
        Check(Equals(speakers[0].ToolTip, "朗读") && Equals(speakers[1].ToolTip, "停止朗读"), "switching result stops previous playback and moves stop state");
        await Until(() => !Speech.Finished);
        Click(clear);
        Check(Speech.Finished && input.Text == "" && cards.Children.Count == 0 && Field<FrameworkElement>(window, "emptyState").Visibility == Visibility.Visible && Field<TextBlock>(window, "status").Text == "", "clear returns to initial panel and stops sound");
        Click(clear); Check(Speech.Finished, "clearing empty panel is harmless");
        window.SetVerificationContent("sample", new List<TranslationResult> { new("A", "Done.") }, "");
        var shortSpeaker = Find<Button>(cards).Single(b => Equals(b.ToolTip, "朗读"));
        Click(shortSpeaker); await Until(() => !Speech.Finished); await Until(() => Equals(shortSpeaker.ToolTip, "朗读"));
        Check(Speech.Finished, "natural speech completion restores button");
        Click(shortSpeaker); Check(Equals(shortSpeaker.ToolTip, "停止朗读"), "completed speech can play again");
        Click(clear);

        // Markdown toggles: one shared state for all result cards, saved through the injected setter only.
        AppSettings? saved = null;
        window.SaveSettings = s => saved = s;
        window.SetVerificationContent("**source**", new List<TranslationResult> { new("A", "**粗体** 与 `code`"), new("B", "| a | b |\n| - | - |\n| 1 | 2 |") }, "");
        var toggles = Find<ToggleButton>(cards).Where(t => Equals(t.ToolTip, "Markdown 渲染")).ToArray();
        Check(toggles.Length == 2 && toggles.All(t => t.IsChecked == false) && !Find<RichTextBox>(cards).Any(), "results start as plain text");
        toggles[0].IsChecked = true; toggles[0].RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        var views = Find<RichTextBox>(cards).ToArray();
        Check(saved?.MarkdownResults == true && toggles[1].IsChecked == true && views.Length == 2 && views.All(v => v.Visibility == Visibility.Visible), "one toggle renders every result and saves the state");
        Check(views[0].Document.Blocks.OfType<System.Windows.Documents.Paragraph>().Single().Inlines.OfType<System.Windows.Documents.Bold>().Any(), "bold markup renders as bold");
        Check(views[1].Document.Blocks.OfType<System.Windows.Documents.Table>().Single().RowGroups[0].Rows.Count == 2, "pipe table renders as a table");
        Check(Find<TextBox>(cards).All(t => t.Visibility == Visibility.Collapsed), "plain text is hidden while rendered");
        toggles[1].IsChecked = false; toggles[1].RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        Check(saved?.MarkdownResults == false && toggles[0].IsChecked == false && Find<TextBox>(cards).Any(t => t.Text == "**粗体** 与 `code`" && t.Visibility == Visibility.Visible), "turning it off restores the original text");
        var sourceToggle = Field<ToggleButton>(window, "sourceMarkdown");
        var sourceView = Field<RichTextBox>(window, "sourceView");
        sourceToggle.IsChecked = true; sourceToggle.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        Check(saved?.MarkdownSource == true && sourceView.Visibility == Visibility.Visible && input.Visibility == Visibility.Collapsed && input.Text == "**source**", "source toggle renders the source without changing it");
        Click(clear);
        Check(input.Visibility == Visibility.Visible && sourceView.Visibility == Visibility.Collapsed, "empty source shows the editor");
        sourceToggle.IsChecked = false; sourceToggle.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        await CheckLoadedStyles();
        await CheckSourceEditing();
        await CheckResultFolding();
        await CheckFailedRetry();
        await CheckLiveStreaming();
        await CheckModelPicker();
        await CheckUpdates();
        await CheckShortcutConflicts();
        await CheckHistoryWhileBusy();
        CheckHistoryView();
        await CheckServiceCopyAndModels();
        await CheckImageTranslation();
        var fresh = new SettingsWindow(new AppSettings());
        Check(Equals(Find<ComboBox>(fresh).Single(b => b.SelectedValuePath == "Tag").SelectedValue, "vision"), "new configuration defaults to the vision model");
        var preferences = new SettingsWindow(new AppSettings { Ocr = new() { Provider = "windows" } });
        preferences.SelectVerificationTab(1);
        var provider = Find<ComboBox>(preferences).Single(b => b.SelectedValuePath == "Tag");
        Check(Equals(provider.SelectedValue, "windows"), "a saved Windows OCR choice is kept");
        Click(Find<Button>(preferences).Single(b => Equals(b.Content, "设置 RapidOCR")));
        Check(Equals(provider.SelectedValue, "rapidocr"), "Windows OCR page opens RapidOCR setup");
        if (RapidOcrRuntime.InstalledPython() != null) {
            var install = Find<Button>(preferences).Single(b => Equals(b.Content, "检查组件"));
            var save = Field<Button>(preferences, "save");
            Click(install);
            Check(!save.IsEnabled && !provider.IsEnabled, "component operation prevents premature save or engine switch");
            await Until(() => install.IsEnabled);
            Check(Find<TextBlock>(preferences).Any(t => t.Text == "组件已就绪，保存后启用") && save.IsEnabled,
                "settings component button completes real verification and restores controls");
            Check(preferences.Result == null, "component installation does not save settings automatically");
        }
        await CheckTrayIdleCleanup();
        Check(before.OrderBy(p => p.Key).SequenceEqual(UserDataHashes().OrderBy(p => p.Key)), "settings and history remain byte-for-byte unchanged");
    }
}
