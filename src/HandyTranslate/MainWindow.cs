using System;
using System.Collections.Generic;
using System.Linq;
using System.IO;
using System.Runtime;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Automation;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace HandyTranslate;

public sealed class MainWindow : ShellWindow
{
    AppSettings settings;
    readonly TextBox input = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 112, MaxHeight = 260, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Tag = "输入要翻译的文本" };
    readonly ComboBox target = new() { MinWidth = 118, VerticalAlignment = VerticalAlignment.Center };
    readonly StackPanel cards = new();
    readonly Border emptyState = new();
    readonly Button clipboardTool, captureTool, ocrTool;
    readonly TextBlock status = Theme.Text("", 12, "TextFaint");
    readonly ProgressBar progress = new() { Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(14, 0, 14, 0) };
    readonly List<TextBlock> toolLabels = new();
    readonly Button translate;
    readonly Button cancel;
    readonly Button clear;
    readonly RichTextBox sourceView = MarkdownView.Create(16);
    readonly ToggleButton sourceMarkdown;
    readonly List<(ToggleButton Toggle, MarkdownText Body)> resultViews = new();
    readonly Button modelPicker;
    readonly TextBlock modelPickerLabel = new() { VerticalAlignment = VerticalAlignment.Center, MaxWidth = 220, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(7, 0, 6, 0) };
    // One popup serves the title bar's model list and each result's "another model" list.
    readonly Popup menu = new() { StaysOpen = false, AllowsTransparency = true, Placement = PlacementMode.Custom, PopupAnimation = PopupAnimation.Fade };
    UIElement? menuOwner;
    long menuClosedAt;
    const double MenuInset = 8; // Room around the menu for its shadow.
    readonly DispatcherTimer speechTimer = new() { Interval = TimeSpan.FromMilliseconds(150) };
    Button? speakingButton;
    CancellationTokenSource? speechCancel;
    internal Func<IDataObject?> ReadClipboard { get; set; } = Clipboard.GetDataObject;
    internal Action<AppSettings> SaveSettings { get; set; } = SettingsStore.Save;
    CancellationTokenSource? active;
    CancellationTokenSource? warmup;
    HotkeyManager? hotkeys;
    HistoryWindow? openHistory;
    Forms.NotifyIcon? tray;
    bool quitting;
    bool busy;
    bool idleCleanupNeeded;
    bool hasSourcePreview;
    bool trayMenuVisible;
    int pendingSpeech;
    readonly DispatcherTimer idleCleanupTimer = new(DispatcherPriority.ApplicationIdle) { Interval = TimeSpan.FromSeconds(30) };
    DispatcherOperation? idleCollection;
    // Layout shared by the source card and the result cards.
    const double CardRadius = 14, ScrollGutter = 16, ShadowRoom = 12;
    readonly ScrollBar sourceBar = new() { Orientation = Orientation.Vertical, HorizontalAlignment = HorizontalAlignment.Right, Visibility = Visibility.Collapsed, SmallChange = 24, Cursor = Cursors.Arrow };
    Grid composerHost = null!, sourceArea = null!;
    // Updates: checked a minute after start and then every few hours while AutoUpdate is on; a downloaded one is
    // installed once the window is hidden and nothing is running, or right away from the About page.
    internal UpdateController? Updates { get; private set; }
    readonly DispatcherTimer updateTimer = new() { Interval = TimeSpan.FromMinutes(1) };
    internal static readonly TimeSpan UpdateInterval = TimeSpan.FromHours(6);
    bool justUpdated;
    /// <summary>Starts the downloaded installer and exits; the installer starts the new version (in the tray when background).</summary>
    internal Action<string, bool> LaunchInstaller { get; set; }

    public MainWindow(AppSettings settings) : this(settings, true) { }
    internal MainWindow(AppSettings settings, bool desktopIntegration) : base(AppInfo.Name, dialog: false)
    {
        this.settings = settings;
        Title = AppInfo.Name;
        Width = 820; Height = 660; MinWidth = 520; MinHeight = 460;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;

        var pickerContent = new StackPanel { Orientation = Orientation.Horizontal };
        pickerContent.Children.Add(Theme.Glyph(Theme.IconLayers, 13, "TextMuted"));
        pickerContent.Children.Add(modelPickerLabel);
        pickerContent.Children.Add(Theme.Glyph(Theme.IconChevronDown, 9, "TextFaint"));
        modelPicker = new Button { Content = pickerContent, Height = 32, MinHeight = 0, Padding = new Thickness(9, 0, 9, 0), Margin = new Thickness(0, 0, 4, 0) }.Styled("Ghost").Ref(ForegroundProperty, "Text");
        modelPicker.Click += (_, _) => OpenModelMenu();
        AddTitleAction(modelPicker);
        UpdateModelPicker();
        menu.Closed += (_, _) => menuClosedAt = Environment.TickCount64;
        menu.CustomPopupPlacementCallback = (popup, owner, _) => {
            // Right-aligned under the control; the sizes here are in device pixels.
            double inset = MenuInset * VisualTreeHelper.GetDpi(this).DpiScaleX;
            return new[] { new CustomPopupPlacement(new Point(owner.Width - popup.Width + inset, owner.Height - inset + 4), PopupPrimaryAxis.Horizontal) };
        };
        var pin = new ToggleButton { Content = Theme.IconPin, ToolTip = "窗口置顶", Margin = new Thickness(2, 0, 2, 0) }.Styled("IconToggle");
        pin.Checked += (_, _) => { Topmost = true; pin.Content = Theme.IconPinned; pin.ToolTip = "取消置顶"; };
        pin.Unchecked += (_, _) => { Topmost = false; pin.Content = Theme.IconPin; pin.ToolTip = "窗口置顶"; };
        AddTitleAction(pin);
        AddTitleAction(Theme.IconButton(Theme.IconHistory, "历史与收藏", (_, _) => ShowHistory()));
        clear = Theme.IconButton(Theme.IconClear, "清除当前面板", (_, _) => {
            try { ClearPanel(); } catch (Exception ex) { SetStatus("清除失败：" + ex.Message); }
        });
        AddTitleAction(clear);
        AddTitleAction(Theme.IconButton(Theme.IconSettings, "设置", (_, _) => ShowSettings()));
        speechTimer.Tick += (_, _) => {
            try { if (Speech.Finished) StopSpeech(); }
            catch (Exception ex) { speechTimer.Stop(); SetStatus("无法获取朗读状态：" + ex.Message); }
        };

        var root = new DockPanel { Margin = new Thickness(20, 6, 20, 20) };
        Body = root;

        // Composer card: source header, input (or its rendered Markdown), then tools + target language + translate.
        input.Styled("Composer"); input.Padding = new Thickness(21, 4, 21, 6);
        var composerGrid = new Grid();
        for (int i = 0; i < 3; i++) composerGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        sourceMarkdown = Theme.MarkdownToggle(settings.MarkdownSource);
        sourceMarkdown.Click += (_, _) => { settings.MarkdownSource = sourceMarkdown.IsChecked == true; Persist(); UpdateSourceView(); };
        Button? sourceCopy = null, sourceSpeak = null;
        sourceCopy = Theme.IconButton(Theme.IconCopy, "复制", (_, _) => CopyText(input.Text, sourceCopy!));
        sourceSpeak = Theme.IconButton(Theme.IconSpeak, "朗读", (_, _) => ToggleSpeech(sourceSpeak!, settings.MarkdownSource ? MarkdownView.PlainText(input.Text) : input.Text));
        var sourceHeader = Header(Theme.Dot("TextFaint"), "原文", "TextMuted", sourceMarkdown, sourceCopy, sourceSpeak);
        sourceHeader.Margin = new Thickness(18, 12, 10, 0);
        composerGrid.Children.Add(sourceHeader);
        var sourceArea = new Grid();
        sourceArea.Children.Add(input);
        sourceView.Margin = new Thickness(18, 4, 18, 6); sourceView.MinHeight = 102; sourceView.MaxHeight = 250;
        sourceView.VerticalScrollBarVisibility = ScrollBarVisibility.Auto; sourceView.Visibility = Visibility.Collapsed;
        sourceArea.Children.Add(sourceView);
        // With Markdown on, the source shows the preview except while it is edited: clicking the preview
        // opens the editor at that spot, and moving focus elsewhere in the window renders it again.
        sourceView.PreviewMouseLeftButtonDown += (_, e) => { if (EditSourceAt(e.GetPosition(sourceView))) e.Handled = true; };
        input.TextChanged += (_, _) => NoteActivity();
        input.LostKeyboardFocus += (_, e) => { if (e.NewFocus != null) UpdateSourceView(); }; // Switching apps keeps the editor.
        Grid.SetRow(sourceArea, 1); composerGrid.Children.Add(sourceArea);
        var footer = new DockPanel { Margin = new Thickness(10, 4, 10, 10) };
        Grid.SetRow(footer, 2); composerGrid.Children.Add(footer);
        var send = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(send, Dock.Right); footer.Children.Add(send);
        send.Children.Add(Theme.Text("译为", 12.5, "TextFaint").With(t => { t.VerticalAlignment = VerticalAlignment.Center; t.Margin = new Thickness(0, 0, 8, 0); }));
        target.Items.Add("自动");
        foreach (var name in Languages.Common) target.Items.Add(name);
        target.SelectedIndex = 0; send.Children.Add(target);
        translate = new Button { Content = Theme.IconText(Theme.IconSend, "翻译", 13), Margin = new Thickness(8, 0, 0, 0), MinWidth = 92, ToolTip = "翻译 (Ctrl+Enter)" }.Styled("Primary");
        translate.Click += async (_, _) => await TranslateAsync();
        send.Children.Add(translate);
        cancel = new Button { Content = Theme.IconText(Theme.IconCancel, "取消", 11), Margin = new Thickness(8, 0, 0, 0), MinWidth = 96, Visibility = Visibility.Collapsed, ToolTip = "取消 (Esc)" };
        cancel.Click += (_, _) => active?.Cancel();
        send.Children.Add(cancel);
        var tools = new WrapPanel { VerticalAlignment = VerticalAlignment.Center };
        footer.Children.Add(tools);
        tools.Children.Add(clipboardTool = Tool(Theme.IconPaste, "剪贴板翻译", "", async (_, _) => await TranslateClipboardAsync()));
        tools.Children.Add(captureTool = Tool(Theme.IconCrop, "截图翻译", "", async (_, _) => await CaptureAsync(true)));
        tools.Children.Add(ocrTool = Tool(Theme.IconScan, "截图 OCR", "", async (_, _) => await CaptureAsync(false)));
        tools.Children.Add(Tool(Theme.IconImage, "图片 OCR", "识别图片文件中的文字", async (_, _) => await OpenImageAsync()));
        composerGrid.Children.Add(progress); Grid.SetRow(progress, 2);
        var composer = Theme.Card(composerGrid, new Thickness(0), CardRadius);
        // The source's and the results' scroll bars share one column in the window margin, right of the cards:
        // both cards keep the same width and neither bar sits inside a card.
        var composerHost = new Grid { Margin = new Thickness(0, 0, -ScrollGutter, 0) };
        composer.Margin = new Thickness(0, 0, ScrollGutter, 0);
        composerHost.Children.Add(composer); composerHost.Children.Add(sourceBar);
        DockPanel.SetDock(composerHost, Dock.Top); root.Children.Add(composerHost);
        input.VerticalScrollBarVisibility = ScrollBarVisibility.Hidden;
        sourceView.VerticalScrollBarVisibility = ScrollBarVisibility.Hidden;
        sourceBar.Scroll += (_, e) => ActiveSource.ScrollToVerticalOffset(e.NewValue);
        input.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, _) => SyncSourceBar()));
        sourceView.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, _) => SyncSourceBar()));
        sourceView.IsVisibleChanged += (_, _) => SyncSourceBar();
        composerHost.SizeChanged += (_, _) => SyncSourceBar();
        this.composerHost = composerHost; this.sourceArea = sourceArea;

        status.Margin = new Thickness(6, 10, 6, 4); status.TextTrimming = TextTrimming.CharacterEllipsis; status.TextWrapping = TextWrapping.NoWrap;
        DockPanel.SetDock(status, Dock.Top); root.Children.Add(status);

        var results = new Grid { Margin = new Thickness(0, 6, 0, 0) };
        // The list reaches into the window margin by the shadow's size on every side, so card shadows are drawn whole;
        // the cards themselves line up with the source card, and the bar sits in the gutter beside them.
        var scroll = new ScrollViewer { Content = cards, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Margin = new Thickness(-ShadowRoom, -ShadowRoom, -ScrollGutter, -ShadowRoom), Tag = new Thickness(0, ShadowRoom, 2, ShadowRoom) }.Styled("OverlayScroll");
        cards.Margin = new Thickness(ShadowRoom, ShadowRoom, ScrollGutter, ShadowRoom);
        // Cards cut off at the top or bottom edge fade out instead of ending in a hard straight line.
        scroll.ScrollChanged += (_, _) => FadeEdges(scroll);
        scroll.SizeChanged += (_, _) => FadeEdges(scroll);
        results.Children.Add(scroll);
        results.Children.Add(emptyState);
        ShowShortcutLabels();
        root.Children.Add(results);

        // Narrow windows keep icon-only tools (labels stay available as tooltips).
        root.SizeChanged += (_, _) => { var mode = root.ActualWidth < 680 ? Visibility.Collapsed : Visibility.Visible; foreach (var label in toolLabels) label.Visibility = mode; };
        PreviewKeyDown += async (_, e) => { if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Control) != 0) { e.Handled = true; await TranslateAsync(); } else if (e.Key == Key.Escape) { if (busy) active?.Cancel(); else Hide(); } };
        if (desktopIntegration) SourceInitialized += (_, _) => InitializeDesktop();
        // Sign-out, shutdown and installer (Restart Manager) close requests must exit instead of hiding to the tray.
        if (Application.Current != null) Application.Current.SessionEnding += (_, _) => { quitting = true; ScheduleIdleCleanup(); };
        idleCleanupTimer.Tick += (_, _) => OnIdleCleanup();
        IsVisibleChanged += (_, _) => ScheduleIdleCleanup();
        Closing += (_, e) => { if (!quitting) { e.Cancel = true; Hide(); } };
        Closed += (_, _) => {
            quitting = true;
            ScheduleIdleCleanup();
            updateTimer.Stop();
            try { StopSpeech(); } finally { active?.Cancel(); warmup?.Cancel(); hotkeys?.Dispose(); tray?.Dispose(); OcrEngine.Shutdown(); }
        };
        LaunchInstaller = (installer, background) => { Updater.Install(installer, background); Quit(); };
        updateTimer.Tick += (_, _) => UpdateTick();
    }

    void Quit() { quitting = true; Close(); Application.Current?.Shutdown(); }

    /// <summary>The source editor, or its rendered Markdown while that is shown.</summary>
    System.Windows.Controls.Primitives.TextBoxBase ActiveSource => sourceView.Visibility == Visibility.Visible ? sourceView : input;

    /// <summary>The source's scroll bar sits beside the card, level with the text, and follows the visible view.</summary>
    void SyncSourceBar()
    {
        var box = ActiveSource;
        double viewport = box.ViewportHeight, extent = box.ExtentHeight;
        bool needed = viewport > 0 && extent > viewport + 0.5 && sourceArea.Visibility == Visibility.Visible;
        sourceBar.Visibility = needed ? Visibility.Visible : Visibility.Collapsed;
        if (!needed) return;
        sourceBar.Maximum = extent - viewport; sourceBar.ViewportSize = viewport; sourceBar.LargeChange = viewport; sourceBar.Value = box.VerticalOffset;
        double top = box.TranslatePoint(new Point(0, 0), composerHost).Y;
        sourceBar.Margin = new Thickness(0, top, 2, Math.Max(0, composerHost.ActualHeight - top - box.ActualHeight));
    }

    /// <summary>Fades the list's top edge once it is scrolled and its bottom edge while more follows.</summary>
    static void FadeEdges(ScrollViewer scroll)
    {
        double height = scroll.ActualHeight, fade = ShadowRoom + 10;
        bool top = scroll.VerticalOffset > 0.5, bottom = scroll.VerticalOffset < scroll.ScrollableHeight - 0.5;
        if (height <= fade * 2 || (!top && !bottom)) { scroll.OpacityMask = null; return; }
        var mask = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(0, 1) };
        mask.GradientStops.Add(new GradientStop(top ? Colors.Transparent : Colors.Black, 0));
        mask.GradientStops.Add(new GradientStop(Colors.Black, fade / height));
        mask.GradientStops.Add(new GradientStop(Colors.Black, 1 - fade / height));
        mask.GradientStops.Add(new GradientStop(bottom ? Colors.Transparent : Colors.Black, 1));
        mask.Freeze();
        scroll.OpacityMask = mask;
    }

    /// <summary>Called by the app at start, not by renders or checks, so only the real app reaches GitHub.</summary>
    /// <param name="updated">Started by the installer after an update: the tray says so once.</param>
    internal void EnableUpdates(UpdateController updates, bool updated)
    {
        Updates = updates;
        justUpdated = updated;
        new Updater().RemoveOld(updates.Current);
        updateTimer.Start();
    }

    /// <summary>Every minute: check when due, and install a downloaded update once nothing would be interrupted.</summary>
    internal void UpdateTick()
    {
        if (Updates is not { } updates || !settings.AutoUpdate) return;
        if (updates.State == UpdateController.Phase.Ready) {
            if (updates.Installer is { } installer && CanInstallQuietly()) InstallUpdate(installer, background: true);
            return;
        }
        if (!updates.Busy && (updates.LastChecked is not { } last || DateTime.Now - last >= UpdateInterval)) _ = updates.CheckAsync();
    }

    /// <summary>Hidden in the tray with no task, speech, menu or other window open.</summary>
    internal bool CanInstallQuietly() =>
        !quitting && !IsVisible && !busy && speechCancel == null && pendingSpeech == 0 && !trayMenuVisible && openHistory == null &&
        !OwnedWindows.OfType<Window>().Any(window => window.IsVisible);

    void InstallUpdate(string installer, bool background)
    {
        try { LaunchInstaller(installer, background); }
        catch (Exception ex) { SetStatus("无法启动更新：" + ex.Message); }
    }

    /// <summary>Card header: marker and title on the left, icon controls on the right.</summary>
    static DockPanel Header(UIElement marker, string title, string titleBrush, params UIElement[] controls) => Header(marker, title, titleBrush, null, controls);
    /// <param name="note">Faint text right after the title, such as the time a service took.</param>
    static DockPanel Header(UIElement marker, string title, string titleBrush, string? note, params UIElement[] controls)
    {
        var header = new DockPanel();
        if (controls.Length > 0) {
            var panel = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, -6, -8, -6) };
            foreach (var control in controls) panel.Children.Add(control);
            DockPanel.SetDock(panel, Dock.Right); header.Children.Add(panel);
        }
        var label = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        label.Children.Add(marker);
        label.Children.Add(Theme.Text(title, 12.5, titleBrush, FontWeights.SemiBold).With(t => { t.Margin = new Thickness(8, 0, 0, 0); t.VerticalAlignment = VerticalAlignment.Center; t.TextTrimming = TextTrimming.CharacterEllipsis; t.TextWrapping = TextWrapping.NoWrap; }));
        if (note != null) label.Children.Add(Theme.Text(note, 12, "TextFaint").With(t => { t.Margin = new Thickness(10, 0, 0, 0); t.VerticalAlignment = VerticalAlignment.Center; t.TextWrapping = TextWrapping.NoWrap; }));
        header.Children.Add(label);
        return header;
    }
    Button Tool(string glyph, string label, string tip, RoutedEventHandler action)
    {
        var content = new StackPanel { Orientation = Orientation.Horizontal };
        content.Children.Add(Theme.Glyph(glyph, 15));
        var text = new TextBlock { Text = label, Margin = new Thickness(7, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        toolLabels.Add(text); content.Children.Add(text);
        var b = new Button { Content = content, ToolTip = tip, Margin = new Thickness(0, 0, 2, 0), Padding = new Thickness(9, 0, 9, 0) }.Styled("Ghost");
        b.Click += action; return b;
    }
    /// <summary>The picker shows the one service that translates, or how many do; the tooltip names them all.</summary>
    void UpdateModelPicker()
    {
        var chosen = settings.TranslatingServices();
        modelPickerLabel.Text = !settings.Services.Any(s => s.Enabled) ? "未启用服务" : chosen.Count == 1 ? chosen[0].Name : $"{chosen.Count} 个模型";
        modelPicker.ToolTip = chosen.Count == 0 ? "选择参与翻译的模型" : "参与翻译：" + string.Join("、", chosen.Select(s => s.Name));
    }
    /// <summary>
    /// Opens <see cref="menu"/> under <paramref name="owner"/> with a faint title and the rows <paramref name="fill"/> adds.
    /// A click on the owner that just closed the menu does not open it again.
    /// </summary>
    void OpenMenu(FrameworkElement owner, string title, Action<StackPanel> fill)
    {
        if (ReferenceEquals(menuOwner, owner) && Environment.TickCount64 - menuClosedAt < 300) return;
        menuOwner = owner;
        menu.Child = MenuContent(title, fill); menu.PlacementTarget = owner; menu.IsOpen = true;
    }
    FrameworkElement MenuContent(string title, Action<StackPanel> fill)
    {
        var list = new StackPanel { MinWidth = 236 };
        list.Children.Add(Theme.Text(title, 12, "TextFaint").With(t => t.Margin = new Thickness(10, 4, 10, 6)));
        fill(list);
        var host = new Grid { Margin = new Thickness(MenuInset) };
        host.Children.Add(Theme.Card(list, new Thickness(5), 10));
        // The popup is outside the window's tree, so it gets the palette, styles and font itself.
        Theme.Attach(host);
        TextElement.SetFontFamily(host, Theme.UiFont); TextElement.SetFontSize(host, 13);
        TextOptions.SetTextFormattingMode(host, TextFormattingMode.Display);
        return host;
    }
    static Button MenuRow(UIElement content, Action click, string? tip = null)
    {
        var row = new Button { Content = content, ToolTip = tip, HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(10, 0, 10, 0), MinHeight = 34, Focusable = false }
            .Styled("Ghost").Ref(ForegroundProperty, "Text");
        Ui.SetCornerRadius(row, new CornerRadius(6));
        row.Click += (_, _) => click();
        return row;
    }
    static StackPanel MenuLabel(UIElement marker, string text)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal };
        panel.Children.Add(marker);
        panel.Children.Add(new TextBlock { Text = text, Margin = new Thickness(9, 0, 0, 1), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis });
        return panel;
    }
    void AddManageRow(StackPanel list)
    {
        list.Children.Add(new Border { Height = 1, Margin = new Thickness(4, 5, 4, 5) }.Ref(Border.BackgroundProperty, "Stroke"));
        list.Children.Add(MenuRow(MenuLabel(Theme.Glyph(Theme.IconSettings, 13, "TextMuted").With(g => g.Width = 16), "管理服务…"), () => { menu.IsOpen = false; ShowSettings(); }));
    }
    /// <summary>
    /// The title bar's list of enabled services. Ticking one adds it to the next translations and the list stays open,
    /// so several can be changed at once; the last ticked one cannot be unticked.
    /// </summary>
    void OpenModelMenu() => OpenMenu(modelPicker, ModelMenuTitle, FillModelMenu);
    const string ModelMenuTitle = "参与翻译的模型（可多选）";
    /// <summary>The model list as it appears in the popup, for renders.</summary>
    internal FrameworkElement ModelMenuContent() => MenuContent(ModelMenuTitle, FillModelMenu);
    void FillModelMenu(StackPanel list)
    {
        var enabled = settings.Services.Where(s => s.Enabled).ToList();
        if (enabled.Count == 0) list.Children.Add(Theme.Text("没有已启用的服务", 12.5, "TextMuted").With(t => t.Margin = new Thickness(10, 4, 10, 6)));
        var hint = Theme.Text("至少保留一个参与翻译的模型", 12, "Warning").With(t => { t.Margin = new Thickness(10, 2, 10, 4); t.Visibility = Visibility.Collapsed; });
        foreach (var service in enabled) {
            var check = Theme.Glyph(Theme.IconCheck, 10).Ref(TextBlock.ForegroundProperty, "OnAccent");
            var box = new Border { Width = 16, Height = 16, CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1), Child = check, VerticalAlignment = VerticalAlignment.Center };
            void Paint()
            {
                check.Visibility = service.Selected ? Visibility.Visible : Visibility.Hidden;
                box.Ref(Border.BackgroundProperty, service.Selected ? "Accent" : "Surface").Ref(Border.BorderBrushProperty, service.Selected ? "Accent" : "StrokeStrong");
            }
            Paint();
            var label = new StackPanel { Orientation = Orientation.Horizontal };
            label.Children.Add(box);
            label.Children.Add(Theme.ServiceDot(service.Name).With(d => d.Margin = new Thickness(10, 0, 0, 0)));
            label.Children.Add(new TextBlock { Text = service.Name, Margin = new Thickness(8, 0, 0, 1), VerticalAlignment = VerticalAlignment.Center, MaxWidth = 300, TextTrimming = TextTrimming.CharacterEllipsis });
            var row = MenuRow(label, () => {
                if (service.Selected && settings.TranslatingServices().Count == 1) { hint.Visibility = Visibility.Visible; return; }
                hint.Visibility = Visibility.Collapsed;
                service.Selected = !service.Selected; Paint();
                Persist(); UpdateModelPicker();
            }, service.Model);
            row.SetValue(AutomationProperties.NameProperty, service.Name);
            list.Children.Add(row);
        }
        list.Children.Add(hint);
        AddManageRow(list);
    }
    /// <summary>A result's list of the other enabled services; choosing one translates the same text with it, in that card's place.</summary>
    void OpenSwitchMenu(Button owner, RunItem item) => OpenMenu(owner, "用这段原文重译一次", list => {
        var others = settings.Services.Where(s => s.Enabled && s.Id != item.Service.Id).ToList(); // Saving settings replaces the service objects, not their ids.
        if (others.Count == 0) list.Children.Add(Theme.Text("没有其他已启用的服务", 12.5, "TextMuted").With(t => t.Margin = new Thickness(10, 4, 10, 6)));
        foreach (var service in others)
            list.Children.Add(MenuRow(MenuLabel(Theme.ServiceDot(service.Name), service.Name), async () => {
                menu.IsOpen = false;
                if (busy) { SetStatus("请等待当前任务完成"); return; }
                await RetryAsync(item, service);
            }, service.Model).With(r => r.SetValue(AutomationProperties.NameProperty, service.Name)));
        AddManageRow(list);
    });
    FrameworkElement BuildEmptyState()
    {
        var panel = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 0, 24) };
        var mark = Theme.Mark(44); mark.Opacity = 0.9; mark.HorizontalAlignment = HorizontalAlignment.Center; panel.Children.Add(mark);
        var selection = settings.Shortcuts.Label(Hotkey.Selection);
        panel.Children.Add(Theme.Text(selection.Length > 0 ? $"选中文字，按 {selection} 翻译" : "选中文字后，在设置中为划词翻译设一个快捷键", 15, "Text", FontWeights.SemiBold).With(t => { t.HorizontalAlignment = HorizontalAlignment.Center; t.Margin = new Thickness(0, 14, 0, 4); }));
        var grid = new Grid { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 18, 0, 0) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(28) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var shortcuts = new[] { (Hotkey.Capture, "截图翻译"), (Hotkey.CaptureOcr, "截图 OCR"), (Hotkey.Clipboard, "剪贴板翻译"), (Hotkey.Input, "输入翻译") };
        for (int i = 0; i < shortcuts.Length; i++) {
            if (i % 2 == 0) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 4) };
            var label = settings.Shortcuts.Label(shortcuts[i].Item1);
            row.Children.Add(Theme.Kbd(label.Length > 0 ? label : "未设置").With(k => k.MinWidth = 52));
            row.Children.Add(Theme.Text(shortcuts[i].Item2, 12.5, "TextMuted").With(t => { t.Margin = new Thickness(10, 0, 0, 0); t.VerticalAlignment = VerticalAlignment.Center; }));
            Grid.SetRow(row, i / 2); Grid.SetColumn(row, i % 2 * 2); grid.Children.Add(row);
        }
        panel.Children.Add(grid);
        return panel;
    }
    void InitializeDesktop()
    {
        RegisterHotkeys(report: true);
        using (var iconStream = Theme.IconStream())
            tray = new Forms.NotifyIcon { Icon = new System.Drawing.Icon(iconStream, Forms.SystemInformation.SmallIconSize), Text = AppInfo.Name, Visible = true };
        tray.ContextMenuStrip = BuildTrayMenu(); tray.DoubleClick += (_, _) => Dispatcher.Invoke(ShowApp);
        if (justUpdated) tray.ShowBalloonTip(5000, AppInfo.Name, $"已更新到 {Updater.CurrentVersion.ToString(3)}", Forms.ToolTipIcon.Info);
        _ = WarmUpOcrAsync();
    }
    /// <summary>Registers the shortcuts in the current settings, replacing any registered before.</summary>
    void RegisterHotkeys(bool report)
    {
        hotkeys?.Dispose(); hotkeys = null;
        try {
            hotkeys = new HotkeyManager(this, settings.Shortcuts, key => Dispatcher.InvokeAsync(async () => await HandleHotkey(key)));
            if (report && hotkeys.Failed.Count > 0) SetStatus("快捷键已被其他程序占用：" + string.Join("、", hotkeys.Failed.Select(settings.Shortcuts.Label)));
        }
        catch (Exception ex) { SetStatus("快捷键注册失败：" + ex.Message); }
    }
    Forms.ContextMenuStrip BuildTrayMenu()
    {
        var menu = new Forms.ContextMenuStrip();
        TrayMenuStyle.Apply(menu);
        string? Label(Hotkey key) => settings.Shortcuts.Label(key) is { Length: > 0 } label ? label : null;
        menu.Items.Add(TrayMenuStyle.Item("输入翻译", Label(Hotkey.Input), () => Dispatcher.Invoke(ShowApp)));
        menu.Items.Add(TrayMenuStyle.Item("截图翻译", Label(Hotkey.Capture), () => Dispatcher.InvokeAsync(async () => await CaptureAsync(true))));
        menu.Items.Add(TrayMenuStyle.Item("截图 OCR", Label(Hotkey.CaptureOcr), () => Dispatcher.InvokeAsync(async () => await CaptureAsync(false))));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(TrayMenuStyle.Item("设置", null, () => Dispatcher.Invoke(ShowSettings)));
        menu.Items.Add(TrayMenuStyle.Item("退出", null, () => Dispatcher.Invoke(Quit)));
        menu.VisibleChanged += (_, _) => {
            trayMenuVisible = menu.Visible;
            ScheduleIdleCleanup();
        };
        return menu;
    }
    /// <summary>Shows the configured shortcuts in tooltips, the empty results area and the tray menu.</summary>
    void ShowShortcutLabels()
    {
        clipboardTool.ToolTip = "翻译剪贴板文本或图片" + settings.Shortcuts.Hint(Hotkey.Clipboard);
        captureTool.ToolTip = "截图翻译" + settings.Shortcuts.Hint(Hotkey.Capture);
        ocrTool.ToolTip = "截图识别文字" + settings.Shortcuts.Hint(Hotkey.CaptureOcr);
        emptyState.Child = BuildEmptyState();
        if (tray is { ContextMenuStrip: var old }) { tray.ContextMenuStrip = BuildTrayMenu(); old?.Dispose(); }
    }
    async Task WarmUpOcrAsync()
    {
        warmup?.Cancel();
        var cancellation = new CancellationTokenSource(); warmup = cancellation;
        if (!IsVisible) ScheduleIdleCleanup();
        // The loading notice only uses an empty status bar, so it never hides a message such as a shortcut conflict.
        const string Loading = "正在加载 OCR 模型…";
        bool localModel = settings.Ocr.Provider.Equals("rapidocr", StringComparison.OrdinalIgnoreCase);
        if (localModel && !busy && status.Text.Length == 0) SetStatus(Loading);
        try {
            await OcrEngine.WarmUpAsync(settings.Ocr, cancellation.Token);
            if (status.Text == Loading) SetStatus("");
        } catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { if (status.Text == Loading) SetStatus(""); }
          catch (Exception ex) {
            if (busy || quitting) return;
            string failure = "OCR 模型加载失败：" + ex.Message;
            SetStatus(status.Text.Length == 0 || status.Text == Loading ? failure : status.Text + "；" + failure);
        }
        finally {
            if (ReferenceEquals(warmup, cancellation)) {
                warmup = null;
                if (!IsVisible) ScheduleIdleCleanup();
            }
            cancellation.Dispose();
        }
    }
    async Task HandleHotkey(Hotkey key)
    {
        try {
            if (busy) { SetStatus("请等待当前任务完成"); return; }
            switch (key) {
                case Hotkey.Selection:
                    string selected; SetBusy(true);
                    try { selected = await NativeDesktop.ReadSelectionAsync(settings.Shortcuts.CopyHint); } finally { SetBusy(false); }
                    ShowApp(); SetSource(selected);
                    if (string.IsNullOrWhiteSpace(selected)) SetStatus("未获取到选中的文字"); else await TranslateAsync(); break;
                case Hotkey.Capture: await CaptureAsync(true); break;
                case Hotkey.Input: ShowApp(); ClearPanel(); break;
                case Hotkey.CaptureOcr: await CaptureAsync(false); break;
                case Hotkey.Clipboard: ShowApp(); await TranslateClipboardAsync(); break;
            }
        } catch (Exception ex) { ShowApp(); SetStatus("操作失败：" + ex.Message); }
    }
    void ShowApp() { Show(); if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal; Activate(); if (!IsKeyboardFocusWithin) input.Focus(); }
    async Task TranslateClipboardAsync()
    {
        if (busy) { SetStatus("请等待当前任务完成"); return; }
        try {
            // Always read fresh content; never fall back to the previous input when the clipboard is empty.
            var clipboard = ReadClipboard();
            if (clipboard?.GetDataPresent(DataFormats.Bitmap) == true) {
                var bitmap = clipboard.GetData(DataFormats.Bitmap) as BitmapSource;
                if (bitmap == null) { SetSource(""); SetStatus("无法读取剪贴板图片"); return; }
                await RecognizeImageAsync(EncodePng(bitmap), thenTranslate: true); return;
            }
            if (clipboard?.GetDataPresent(DataFormats.UnicodeText) != true) { SetSource(""); SetStatus("剪贴板中没有文本或图片"); return; }
            SetSource(clipboard.GetData(DataFormats.UnicodeText) as string ?? "");
            if (string.IsNullOrWhiteSpace(input.Text)) { SetStatus("剪贴板为空"); return; }
            await TranslateAsync();
        } catch (Exception ex) { SetStatus("无法读取剪贴板：" + ex.Message); }
    }
    async Task OpenImageAsync()
    {
        if (busy) { SetStatus("请等待当前任务完成"); return; }
        var dialog = new Microsoft.Win32.OpenFileDialog {
            Title = "选择图片", Filter = "图片文件|*.png;*.jpg;*.jpeg;*.bmp;*.tif;*.tiff;*.gif|所有文件|*.*", CheckFileExists = true, Multiselect = false
        };
        byte[]? image = null;
        SetBusy(true);
        try {
            if (dialog.ShowDialog(this) != true) return;
            using var stream = File.OpenRead(dialog.FileName);
            var bitmap = BitmapDecoder.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad).Frames[0];
            image = EncodePng(bitmap);
        } catch (Exception ex) { SetStatus("无法打开图片：" + ex.Message); }
        finally { SetBusy(false); }
        if (image != null) await RecognizeImageAsync(image, false);
    }
    static byte[] EncodePng(BitmapSource bitmap)
    {
        var encoder = new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var stream = new MemoryStream(); encoder.Save(stream); return stream.ToArray();
    }
    void SetStatus(string message) => status.Text = message;
    void NoteActivity()
    {
        idleCleanupNeeded = true;
        if (!IsVisible) ScheduleIdleCleanup();
    }

    bool CanRunIdleCleanup() =>
        idleCleanupNeeded && !quitting && !IsVisible && !busy && warmup == null &&
        speechCancel == null && pendingSpeech == 0 && !trayMenuVisible && openHistory == null &&
        !OwnedWindows.OfType<Window>().Any(window => window.IsVisible);

    void ScheduleIdleCleanup()
    {
        idleCleanupTimer.Stop();
        idleCollection?.Abort();
        idleCollection = null;
        if (CanRunIdleCleanup()) idleCleanupTimer.Start();
    }

    void OnIdleCleanup()
    {
        idleCleanupTimer.Stop();
        if (!CanRunIdleCleanup()) return;
        if (hasSourcePreview && string.IsNullOrWhiteSpace(input.Text)) {
            hasSourcePreview = false;
            sourceView.Document = new FlowDocument();
            // Let WPF detach the discarded document before collecting its layout objects.
            idleCollection = Dispatcher.BeginInvoke(DispatcherPriority.ApplicationIdle, new Action(CollectIdleMemory));
        } else CollectIdleMemory();
    }

    void CollectIdleMemory()
    {
        idleCollection = null;
        if (!CanRunIdleCleanup()) return;
        idleCleanupNeeded = false;
        GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(2, GCCollectionMode.Forced, blocking: true, compacting: true);
    }

    void SetBusy(bool value)
    {
        busy = value;
        if (value) NoteActivity();
        else if (!IsVisible) ScheduleIdleCleanup();
        clear.IsEnabled = !value;
        translate.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
        cancel.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        cancel.IsEnabled = value && active != null;
        progress.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        openHistory?.SetReuseAvailable(!value);
    }
    void ClearCards()
    {
        NoteActivity();
        StopSpeech();
        cards.Children.Clear(); resultViews.Clear(); emptyState.Visibility = Visibility.Visible;
    }
    void ClearPanel()
    {
        if (busy) return;
        ClearCards(); SetSource(""); SetStatus(""); input.Focus();
    }
    /// <summary>Sets the source text from outside the editor and refreshes the rendered view.</summary>
    void SetSource(string text) { input.Text = text; UpdateSourceView(); }
    /// <summary>Shows the preview when Markdown is on and there is text; otherwise the editor.</summary>
    void UpdateSourceView()
    {
        bool render = settings.MarkdownSource && !string.IsNullOrWhiteSpace(input.Text);
        if (render) {
            MarkdownView.Show(sourceView, input.Text);
            hasSourcePreview = true;
            NoteActivity();
        }
        sourceView.Visibility = render ? Visibility.Visible : Visibility.Collapsed;
        input.Visibility = render ? Visibility.Collapsed : Visibility.Visible;
    }
    /// <summary>Opens the editor at the source position under <paramref name="point"/> in the preview; links keep their click.</summary>
    internal bool EditSourceAt(Point point)
    {
        var position = sourceView.GetPositionFromPoint(point, true);
        if (position == null || InLink(position)) return false;
        EditSource(MarkdownView.SourceOffset(input.Text, sourceView.Document.ContentStart, position));
        return true;
    }
    void EditSource(int caret)
    {
        sourceView.Visibility = Visibility.Collapsed; input.Visibility = Visibility.Visible;
        input.Focus(); input.Select(Math.Clamp(caret, 0, input.Text.Length), 0);
        Dispatcher.BeginInvoke(() => { int line = input.GetLineIndexFromCharacterIndex(input.CaretIndex); if (line >= 0) input.ScrollToLine(line); }, DispatcherPriority.Loaded);
    }
    static bool InLink(TextPointer position)
    {
        for (var element = position.Parent as FrameworkContentElement; element != null; element = element.Parent as FrameworkContentElement)
            if (element is Hyperlink) return true;
        return false;
    }
    void SetResultMarkdown(bool on)
    {
        NoteActivity();
        settings.MarkdownResults = on; Persist();
        foreach (var (toggle, body) in resultViews) { toggle.IsChecked = on; body.Markdown = on; }
    }
    void Persist()
    {
        try { SaveSettings(settings); } catch (Exception ex) { SetStatus("设置保存失败：" + ex.Message); }
    }
    void CopyText(string text, Button button)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        try { Clipboard.SetText(text); SetStatus("已复制"); Flash(button); }
        catch (Exception ex) { SetStatus("复制失败：" + ex.Message); }
    }
    void ResetSpeechButton()
    {
        speechTimer.Stop();
        if (speakingButton != null) {
            speakingButton.Content = Theme.IconSpeak;
            speakingButton.ToolTip = "朗读";
            speakingButton.ClearValue(ForegroundProperty);
            speakingButton = null;
        }
    }
    void StopSpeech()
    {
        bool hadSpeech = speechCancel != null;
        speechCancel?.Cancel(); speechCancel = null;
        Speech.Stop(); ResetSpeechButton();
        if (hadSpeech && !IsVisible) ScheduleIdleCleanup();
    }
    async void ToggleSpeech(Button button, string text)
    {
        bool stop = ReferenceEquals(button, speakingButton);
        StopSpeech();
        if (stop || string.IsNullOrWhiteSpace(text)) return;
        // The button shows stop while the text is synthesized, so a second click cancels before playback.
        speakingButton = button;
        button.Content = Theme.IconStop; button.ToolTip = "停止朗读";
        button.Ref(ForegroundProperty, "AccentText");
        var cancellation = new CancellationTokenSource(); speechCancel = cancellation;
        pendingSpeech++;
        NoteActivity();
        try {
            await Speech.SpeakAsync(text, cancellation.Token);
            if (ReferenceEquals(speechCancel, cancellation)) speechTimer.Start();
        } catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
          catch (Exception ex) { if (ReferenceEquals(speechCancel, cancellation)) { StopSpeech(); SetStatus("朗读失败：" + ex.Message); } }
        finally {
            pendingSpeech--;
            if (!IsVisible) ScheduleIdleCleanup();
        }
    }
    async Task TranslateAsync()
    {
        if (busy) return;
        string text = input.Text.Trim();
        if (text.Length == 0) { SetStatus("请输入要翻译的文本"); return; }
        var services = settings.TranslatingServices();
        if (services.Count == 0) { SetStatus(settings.Services.Any(s => s.Enabled) ? "没有参与翻译的模型，请在右上角勾选" : "没有已启用的翻译服务，请在设置中添加"); return; }
        string language = (string?)target.SelectedItem ?? "自动", shown = language;
        if (language == "自动") {
            language = TranslationEngine.ResolveTarget(text, settings);
            // A non-Chinese primary language resolves to a conditional prompt phrase; history shows the pair instead.
            shown = ShownTarget(language);
        }
        active = new CancellationTokenSource(); SetBusy(true); ClearCards();
        SetStatus("正在翻译…");
        var run = new TranslationRun(text, language, shown);
        // Each service's answer shows in a card while it arrives; the finished card takes that card's place.
        var live = services.ToDictionary(s => s, _ => new LiveCard());
        var show = services.ToDictionary(s => s, s => OnUi(partial => ShowLive(live[s], s.Name, partial)));
        try {
            await TranslationEngine.TranslateAsync(text, language, services, (service, result) => Dispatcher.Invoke(() => {
                var item = new RunItem(run, service, result); run.Items.Add(item); item.Card = AddCard(result, item: item, position: TakeLive(live[service]));
            }), active.Token, settings.StreamOutput, (service, partial) => show[service](partial));
            SetStatus(active.IsCancellationRequested ? "已取消" : FailureStatus(run));
            if (settings.SaveHistory && run.Items.Any(i => i.Result.Error == null)) SaveRun(run);
        } catch (OperationCanceledException) { SetStatus("已取消"); }
          catch (Exception ex) { SetStatus("翻译失败：" + ex.Message); }
        finally { foreach (var card in live.Values) StopLive(card); active.Dispose(); active = null; SetBusy(false); }
    }
    /// <summary>One translation request and its results, kept so a failed service can be asked again.</summary>
    sealed class TranslationRun(string text, string language, string shown)
    {
        public string Text { get; } = text;
        public string Language { get; } = language;
        public string Shown { get; } = shown;
        public List<RunItem> Items { get; } = new();
        /// <summary>The history entry this run was saved as, if any.</summary>
        public HistoryEntry? Saved { get; set; }
    }
    sealed class RunItem(TranslationRun run, TranslationService service, TranslationResult result)
    {
        public TranslationRun Run { get; } = run;
        public TranslationService Service { get; set; } = service;
        public TranslationResult Result { get; set; } = result;
        public FrameworkElement? Card { get; set; }
        public bool Dismissed { get; set; }
    }
    static string FailureStatus(TranslationRun run)
    {
        int failed = run.Items.Count(i => i.Result.Error != null && !i.Dismissed);
        return failed > 0 ? $"{failed} 个服务失败" : "";
    }
    void SaveRun(TranslationRun run)
    {
        var entry = new HistoryEntry { Source = run.Text, Target = run.Shown, Results = run.Items.Select(i => i.Result).ToList() };
        try { HistoryStore.Add(entry); run.Saved = entry; }
        catch (Exception ex) { SetStatus("历史记录保存失败：" + ex.Message); }
    }
    /// <summary>
    /// Asks the failed service again, or <paramref name="other"/> instead, with the same text and target, and puts the
    /// answer where the old card was. History keeps the run's entry and gets the new answer in place of the old one.
    /// </summary>
    async Task RetryAsync(RunItem item, TranslationService? other = null)
    {
        if (busy || item.Card == null) return;
        var run = item.Run;
        var service = other ?? item.Service;
        var oldCard = item.Card;
        active = new CancellationTokenSource(); SetBusy(true);
        oldCard.Opacity = 0.55; oldCard.IsHitTestVisible = false;
        SetStatus(other == null ? $"正在重试 {service.Name}…" : $"正在用 {service.Name} 重译…");
        TranslationResult? result = null;
        // The answer streams into a card that takes the old card's place once the first text arrives.
        var live = new LiveCard();
        var show = OnUi(partial => {
            if (live.Done) return;
            int? at = null;
            if (live.Card == null && cards.Children.Contains(oldCard)) { at = cards.Children.IndexOf(oldCard); cards.Children.Remove(oldCard); }
            ShowLive(live, service.Name, partial, at);
        });
        try {
            await TranslationEngine.TranslateAsync(run.Text, run.Language, new[] { service }, (_, r) => result = r, active.Token, settings.StreamOutput, (_, partial) => show(partial));
        } catch (OperationCanceledException) { }
          catch (Exception ex) { result = new(service.Name, "", ex.Message); }
        finally { active.Dispose(); active = null; SetBusy(false); }
        // The old card goes back where the live one was; it is then replaced like any other, or kept if cancelled.
        if (TakeLive(live) is int livePosition) cards.Children.Insert(livePosition, oldCard);
        if (result == null || !cards.Children.Contains(oldCard)) {
            oldCard.Opacity = 1; oldCard.IsHitTestVisible = true; SetStatus("已取消"); return;
        }
        // Another service that fails does not throw away a translation the card already had.
        if (other != null && result.Error != null && item.Result.Error == null) {
            oldCard.Opacity = 1; oldCard.IsHitTestVisible = true; SetStatus($"{service.Name} 重译失败：{result.Error}"); return;
        }
        int index = run.Items.IndexOf(item);
        item.Result = result; item.Service = service;
        int position = cards.Children.IndexOf(oldCard);
        cards.Children.Remove(oldCard);
        item.Card = AddCard(result, item: item, position: position);
        SetStatus(FailureStatus(run));
        if (result.Error != null || !settings.SaveHistory) return;
        if (run.Saved == null) { SaveRun(run); return; }
        try {
            var saved = run.Saved;
            HistoryStore.Update(items => {
                var entry = items.FirstOrDefault(e => HistoryStore.Same(e, saved));
                if (entry != null && index < entry.Results.Count) entry.Results[index] = result;
            });
        } catch (Exception ex) { SetStatus("历史记录保存失败：" + ex.Message); }
    }
    void Dismiss(FrameworkElement card, RunItem? item)
    {
        if (item != null) { item.Dismissed = true; SetStatus(FailureStatus(item.Run)); }
        cards.Children.Remove(card);
        NoteActivity();
        if (cards.Children.Count == 0) emptyState.Visibility = Visibility.Visible;
    }
    /// <summary>About four lines of result text; the last one fades out.</summary>
    internal const double CollapsedResultHeight = 96;
    /// <param name="item">For a translation result: lets a failed card ask its service again.</param>
    /// <param name="position">Where the card goes among the others; at the end when null.</param>
    FrameworkElement AddCard(TranslationResult result, string? glyph = null, RunItem? item = null, int? position = null)
    {
        bool failed = result.Error != null;
        // Translations can carry Markdown; OCR output (cards with a glyph) is shown as recognized.
        bool markdown = !failed && glyph == null;
        var controls = new List<UIElement>();
        if (item != null) {
            // An answer cut off for repeating itself puts the way out in words; otherwise it is one more icon.
            Button switcher = result.Warning != null
                ? new Button { Content = Theme.IconText(Theme.IconSwitch, "换个模型", 12), ToolTip = "换个模型重译", Height = 28, MinHeight = 0, Padding = new Thickness(9, 0, 9, 0), Margin = new Thickness(2, 0, 4, 0) }
                    .Styled("Ghost").Ref(ForegroundProperty, "AccentText").Ref(BackgroundProperty, "AccentSoft")
                : Theme.IconButton(Theme.IconSwitch, "换个模型重译", (_, _) => { });
            switcher.Click += (_, _) => OpenSwitchMenu(switcher, item);
            controls.Add(switcher);
        }
        ToggleButton? toggle = null;
        if (markdown) {
            toggle = Theme.MarkdownToggle(settings.MarkdownResults);
            toggle.Click += (_, _) => SetResultMarkdown(toggle.IsChecked == true);
            controls.Add(toggle);
        }
        if (!failed) {
            Button? copy = null, speak = null;
            copy = Theme.IconButton(Theme.IconCopy, "复制", (_, _) => CopyText(result.Text, copy!));
            speak = Theme.IconButton(Theme.IconSpeak, "朗读", (_, _) => ToggleSpeech(speak!, markdown && settings.MarkdownResults ? MarkdownView.PlainText(result.Text) : result.Text));
            controls.Add(copy); controls.Add(speak);
        }
        FrameworkElement? card = null;
        if (failed) controls.Add(Theme.IconButton(Theme.IconClose, "关闭", (_, _) => Dismiss(card!, item)).With(b => b.FontSize = 10));
        UIElement marker = failed ? Theme.Glyph(Theme.IconError, 13, "Danger")
            : glyph != null ? Theme.Glyph(glyph, 13, "AccentText")
            : Theme.ServiceDot(result.ServiceName);
        var panel = new DockPanel();
        string? elapsed = Timing(result);
        var header = Header(marker, result.ServiceName, failed ? "Danger" : "TextMuted", elapsed, controls.ToArray());
        header.Margin = new Thickness(0, 0, 0, 8);
        DockPanel.SetDock(header, Dock.Top); panel.Children.Add(header);
        UIElement content;
        // A failed card is clicked as a whole to retry, so its message is not a text box that would take the click.
        if (failed) content = Theme.Text(result.Error!, 13.5, "Danger").With(t => t.TextWrapping = TextWrapping.Wrap);
        else {
            var body = new MarkdownText(result.Text, 15.5, markdown && settings.MarkdownResults);
            if (toggle != null) resultViews.Add((toggle, body));
            content = body;
        }
        // Clicking the header row folds a long result to its first few lines, so the cards below come into view.
        if (result.Warning != null && !failed) {
            var warning = MenuLabel(Theme.Glyph(Theme.IconWarning, 12), result.Warning);
            warning.Margin = new Thickness(0, 8, 0, 0);
            warning.SetResourceReference(TextElement.ForegroundProperty, "Warning");
            ((TextBlock)warning.Children[1]).FontSize = 12.5;
            DockPanel.SetDock(warning, Dock.Bottom); panel.Children.Add(warning);
        }
        var fold = new Collapsible(content, CollapsedResultHeight);
        panel.Children.Add(fold);
        header.Background = System.Windows.Media.Brushes.Transparent;
        card = Theme.Card(panel, new Thickness(18, 14, 18, 16), CardRadius, shadow: !failed);
        if (failed && card is Border border) border.Ref(Border.BackgroundProperty, "DangerSoft").Ref(Border.BorderBrushProperty, "DangerStroke");
        if (failed && item != null) {
            // Clicking anywhere on a failed translation asks that service again.
            card.Cursor = Cursors.Hand; card.ToolTip = "点击重试";
            card.MouseLeftButtonDown += async (_, e) => { e.Handled = true; await RetryAsync(item); };
        } else if (!failed) {
            header.Cursor = Cursors.Hand;
            header.MouseLeftButtonDown += (_, e) => { fold.Collapsed = !fold.Collapsed; e.Handled = true; };
        }
        card.Margin = new Thickness(0, 0, 0, 12);
        if (position is int at && at >= 0 && at <= cards.Children.Count) cards.Children.Insert(at, card); else cards.Children.Add(card);
        emptyState.Visibility = Visibility.Collapsed;
        return card;
    }
    /// <summary>A streamed answer shows when its first text arrived and when it finished; other answers show the total.</summary>
    internal static string? Timing(TranslationResult result) =>
        result.ElapsedMs is not long ms ? null : result.FirstTextMs is long first && result.Error == null ? $"首字 {first} ms · 完成 {ms} ms" : $"{ms} ms";

    /// <summary>A card that shows an answer while it is still arriving; the finished card takes its place.</summary>
    sealed class LiveCard
    {
        public FrameworkElement? Card;
        public TextBlock? Body, State;
        public bool Done;
    }
    /// <summary>
    /// Runs <paramref name="apply"/> on the UI thread with the latest text; calls from worker threads that come faster
    /// than the window draws are merged into one.
    /// </summary>
    Action<string> OnUi(Action<string> apply)
    {
        var gate = new object();
        string? pending = null; bool scheduled = false;
        return text => {
            lock (gate) { pending = text; if (scheduled) return; scheduled = true; }
            Dispatcher.BeginInvoke(DispatcherPriority.Background, () => {
                string latest;
                lock (gate) { latest = pending!; scheduled = false; }
                apply(latest);
            });
        };
    }
    void ShowLive(LiveCard live, string name, string text, int? position = null)
    {
        if (live.Done) return;
        if (live.Card != null) { live.Body!.Text = text; return; }
        var panel = new DockPanel();
        var header = Header(Theme.ServiceDot(name), name, "TextMuted", "正在生成…");
        live.State = (TextBlock)((StackPanel)header.Children[0]).Children[2];
        header.Margin = new Thickness(0, 0, 0, 8);
        DockPanel.SetDock(header, Dock.Top); panel.Children.Add(header);
        live.Body = Theme.Text(text, 15.5, "Text").With(t => t.TextWrapping = TextWrapping.Wrap);
        panel.Children.Add(live.Body);
        live.Card = Theme.Card(panel, new Thickness(18, 14, 18, 16), CardRadius);
        live.Card.Margin = new Thickness(0, 0, 0, 12);
        if (position is int at && at >= 0 && at <= cards.Children.Count) cards.Children.Insert(at, live.Card); else cards.Children.Add(live.Card);
        emptyState.Visibility = Visibility.Collapsed;
    }
    /// <summary>Ends a live card and removes it; returns where it was, for the finished card.</summary>
    int? TakeLive(LiveCard live)
    {
        live.Done = true;
        if (live.Card == null || !cards.Children.Contains(live.Card)) return null;
        int at = cards.Children.IndexOf(live.Card);
        cards.Children.Remove(live.Card);
        return at;
    }
    /// <summary>A cancelled answer keeps the text that had arrived.</summary>
    static void StopLive(LiveCard live)
    {
        if (live.Done) return;
        live.Done = true;
        if (live.State != null) live.State.Text = "已取消";
    }
    static void Flash(Button button)
    {
        button.Content = Theme.IconCheck; button.Ref(ForegroundProperty, "AccentText");
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.2) };
        timer.Tick += (_, _) => { timer.Stop(); button.Content = Theme.IconCopy; button.ClearValue(ForegroundProperty); };
        timer.Start();
    }
    async Task CaptureAsync(bool thenTranslate)
    {
        if (busy) { SetStatus("请等待当前任务完成"); return; }
        byte[]? image;
        SetBusy(true);
        Hide();
        try { await Task.Delay(120); image = await CaptureOverlay.CaptureAsync(); }
        catch (Exception ex) { ShowApp(); SetBusy(false); SetStatus("截图失败：" + ex.Message); return; }
        ShowApp(); SetBusy(false); if (image == null) { SetStatus(""); return; }
        await RecognizeImageAsync(image, thenTranslate);
    }
    async Task RecognizeImageAsync(byte[] image, bool thenTranslate)
    {
        if (busy) { SetStatus("请等待当前任务完成"); return; }
        if (thenTranslate && settings.Ocr.Provider == "vision" && settings.Ocr.TranslateImage) { await TranslateImageAsync(image); return; }
        active = new CancellationTokenSource(); SetBusy(true); SetStatus("正在识别文字…");
        string? recognized = null;
        bool recognizing = true;
        // A vision model's transcription fills the source box as it arrives.
        var showSource = OnUi(partial => { if (recognizing) SetSource(partial); });
        try {
            OcrResult result;
            try { result = await OcrEngine.RecognizeAsync(image, settings.Ocr, active.Token, settings.StreamOutput, showSource); }
            finally { recognizing = false; }
            recognized = result.Text; SetSource(result.Text);
            if (string.IsNullOrWhiteSpace(result.Text)) SetStatus("未识别到文字");
            else if (!thenTranslate) { ClearCards(); AddCard(new TranslationResult("识别结果 · " + result.Provider, result.Text), Theme.IconScan); SetStatus(""); }
        } catch (OperationCanceledException) { SetStatus("已取消"); }
          catch (Exception ex) { SetStatus("识别失败：" + ex.Message); }
        finally { active.Dispose(); active = null; SetBusy(false); }
        if (thenTranslate && !string.IsNullOrWhiteSpace(recognized)) await TranslateAsync();
    }
    /// <summary>
    /// Sends the image itself to the vision model for translation. The model also transcribes it in parallel, so the
    /// source box and history get the original text and it can be translated again with the text services.
    /// </summary>
    async Task TranslateImageAsync(byte[] image)
    {
        if (busy) { SetStatus("请等待当前任务完成"); return; }
        string language = (string?)target.SelectedItem ?? "自动";
        // The text is not known yet, so the automatic target is given to the model as a condition.
        if (language == "自动") language = $"{settings.PrimaryLanguage}（如果图片中的文字已经是 {settings.PrimaryLanguage}，则翻译为 {settings.SecondaryLanguage}）";
        string shown = ShownTarget(language);
        var ocr = settings.Ocr; // Settings saved meanwhile apply to the next image.
        var cancellation = new CancellationTokenSource(); active = cancellation;
        SetBusy(true); ClearCards(); SetSource(""); SetStatus("正在翻译图片…");
        string name = "图片翻译 · " + ocr.Model;
        TranslationResult? result = null;
        string? recognized = null, recognitionError = null;
        bool stream = settings.StreamOutput, recognizing = true;
        var live = new LiveCard();
        var show = OnUi(partial => ShowLive(live, name, partial));
        var showSource = OnUi(partial => { if (recognizing) SetSource(partial); });
        async Task Translate()
        {
            var clock = System.Diagnostics.Stopwatch.StartNew();
            long? first = null;
            try {
                var (text, streamed) = await OcrEngine.TranslateImageAsync(image, language, ocr, cancellation.Token, stream, partial => { first ??= clock.ElapsedMilliseconds; show(partial); });
                result = new(name, text) { ElapsedMs = clock.ElapsedMilliseconds, FirstTextMs = streamed ? first : null };
            }
            catch (Exception ex) when (ex is not OperationCanceledException) { result = new(name, "", ex.Message) { ElapsedMs = clock.ElapsedMilliseconds }; }
            AddCard(result, position: TakeLive(live));
        }
        async Task Recognize()
        {
            try { recognized = (await OcrEngine.RecognizeAsync(image, ocr, cancellation.Token, stream, showSource)).Text; recognizing = false; SetSource(recognized); }
            catch (Exception ex) when (ex is not OperationCanceledException) { recognitionError = ex.Message; }
            finally { recognizing = false; }
        }
        try {
            await Task.WhenAll(Translate(), Recognize());
            SetStatus(result!.Error != null ? "图片翻译失败" : recognitionError != null ? "原文识别失败：" + recognitionError : "");
            if (settings.SaveHistory && result.Error == null) {
                try { HistoryStore.Add(new HistoryEntry { Source = string.IsNullOrWhiteSpace(recognized) ? "（图片）" : recognized, Target = shown, Results = new() { result } }); }
                catch (Exception ex) { SetStatus("历史记录保存失败：" + ex.Message); }
            }
        } catch (OperationCanceledException) { SetStatus("已取消"); }
        finally { StopLive(live); cancellation.Dispose(); active = null; SetBusy(false); }
    }
    /// <summary>The target as history shows it: a conditional phrase is shown as the language pair.</summary>
    string ShownTarget(string language) =>
        language == settings.PrimaryLanguage || language == settings.SecondaryLanguage ? language : $"{settings.PrimaryLanguage} / {settings.SecondaryLanguage}";
    /// <param name="translations">Shows the results as translation cards, with their per-result controls.</param>
    internal void SetVerificationContent(string text, IReadOnlyList<TranslationResult> results, string message, bool busyState = false, bool translations = false)
    {
        SetSource(text); ClearCards();
        var run = new TranslationRun(text, "简体中文", "简体中文");
        foreach (var result in results) {
            if (!translations) { AddCard(result); continue; }
            var service = settings.Services.FirstOrDefault(s => s.Name == result.ServiceName) ?? new TranslationService { Name = result.ServiceName };
            var item = new RunItem(run, service, result); run.Items.Add(item); item.Card = AddCard(result, item: item);
        }
        SetStatus(message);
        if (busyState) SetBusy(true);
    }
    /// <summary>
    /// Settings can be changed while a task runs: the running task keeps the services it started with,
    /// and the OCR warm-up waits for a running recognition to release the worker.
    /// </summary>
    void ShowSettings()
    {
        ShowApp();
        NoteActivity();
        if (OwnedWindows.OfType<SettingsWindow>().FirstOrDefault() is { } open) { open.Activate(); return; }
        // Shortcuts pause while one is recorded, or pressing it would run it instead.
        var window = new SettingsWindow(settings, hotkeys?.Failed,
            paused => { if (paused) { hotkeys?.Dispose(); hotkeys = null; } else if (tray != null) RegisterHotkeys(report: false); }, Updates) { Owner = this };
        try {
            bool saved = window.ShowDialog() == true;
            if (window.InstallRequested is { } installer) { InstallUpdate(installer, background: false); return; }
            if (saved && window.Result != null) {
                bool shortcutsChanged = System.Text.Json.JsonSerializer.Serialize(window.Result.Shortcuts) != System.Text.Json.JsonSerializer.Serialize(settings.Shortcuts);
                settings = window.Result;
                UpdateModelPicker();
                if (shortcutsChanged) {
                    if (tray != null) RegisterHotkeys(report: true);
                    ShowShortcutLabels();
                }
                if (!busy) SetStatus("设置已保存"); // A running task's status stays until it reports its own outcome.
                _ = WarmUpOcrAsync();
            }
        } finally { if (!IsVisible) ScheduleIdleCleanup(); }
    }
    /// <summary>
    /// History is an ordinary window beside the main one, not a dialog: both stay usable, so a new translation can be
    /// compared with earlier ones. Only reusing a source waits for a running task to finish. A second request
    /// brings the open window forward.
    /// </summary>
    void ShowHistory()
    {
        NoteActivity();
        if (openHistory is { } open) {
            if (open.WindowState == WindowState.Minimized) open.WindowState = WindowState.Normal;
            open.Activate();
            return;
        }
        try {
            var window = new HistoryWindow(text => { if (!busy) { SetSource(text); ShowApp(); } }, settings.MarkdownResults, SetResultMarkdown,
                settings.HistoryView, view => { settings.HistoryView = view; Persist(); });
            // Not owned, so whichever window was clicked last comes to the front.
            if (IsVisible && WindowState == WindowState.Normal) {
                window.WindowStartupLocation = WindowStartupLocation.Manual;
                window.Left = Left + (ActualWidth - window.Width) / 2;
                window.Top = Top + Math.Max(0, (ActualHeight - window.Height) / 2);
            } else window.WindowStartupLocation = WindowStartupLocation.CenterScreen;
            window.SetReuseAvailable(!busy);
            window.Closed += (_, _) => {
                openHistory = null;
                if (!IsVisible) ScheduleIdleCleanup();
            };
            openHistory = window;
            window.Show();
        } catch (Exception ex) { openHistory = null; SetStatus("读取历史失败：" + ex.Message); }
    }
}
