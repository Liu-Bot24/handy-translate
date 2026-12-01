using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace HandyTranslate;

public sealed class HistoryWindow : ShellWindow
{
    List<HistoryEntry> entries;
    readonly bool persistent; // False for sample data: changes stay in memory.
    bool reuseAvailable = true;
    readonly ListBox list = new() { Padding = new Thickness(6) };
    readonly StackPanel detail = new() { Margin = new Thickness(22, 4, 22, 22) };
    readonly TextBlock listEmpty = Theme.Text("", 12.5, "TextFaint").With(t => { t.HorizontalAlignment = HorizontalAlignment.Center; t.VerticalAlignment = VerticalAlignment.Center; t.TextAlignment = TextAlignment.Center; });
    readonly TextBlock meta = Theme.Text("", 12, "TextFaint").With(t => { t.VerticalAlignment = VerticalAlignment.Center; t.TextWrapping = TextWrapping.NoWrap; t.TextTrimming = TextTrimming.CharacterEllipsis; });
    readonly CheckBox favoritesOnly = new() { Content = Theme.IconText(Theme.IconStar, "仅看收藏", 12) };
    readonly TextBlock status = Theme.Text("", 12, "TextFaint").With(t => t.Margin = new Thickness(4, 10, 4, 0));
    readonly Button favorite, reuseButton, copyButton, deleteButton;
    readonly ToggleButton markdownToggle, viewToggle;
    readonly List<MarkdownText> texts = new();
    readonly Action<string> reuse;
    string view;
    public HistoryWindow(Action<string> reuse, bool markdown, Action<bool> setMarkdown, string view, Action<string> setView) : this(reuse, HistoryStore.Load(), markdown, setMarkdown, view, setView)
    {
        // A translation that finishes while this window is open shows up here.
        persistent = true;
        HistoryStore.Added += Reload;
        Closed += (_, _) => HistoryStore.Added -= Reload;
    }
    internal HistoryWindow(Action<string> reuse, List<HistoryEntry> initialEntries, bool markdown = false, Action<bool>? setMarkdown = null,
        string view = HistoryViews.Both, Action<string>? setView = null) : base("历史与收藏", dialog: true)
    {
        this.reuse = reuse; entries = initialEntries; this.view = view;
        // Bilingual → source only → translation only; saved like the Markdown toggle.
        viewToggle = new ToggleButton { Content = new TextBlock { FontFamily = Theme.UiFont, FontWeight = FontWeights.SemiBold, FontSize = 13 }, Margin = new Thickness(2, 0, 2, 0), Focusable = false }.Styled("IconToggle");
        viewToggle.Click += (_, _) => {
            this.view = this.view == HistoryViews.Both ? HistoryViews.Source : this.view == HistoryViews.Source ? HistoryViews.Target : HistoryViews.Both;
            setView?.Invoke(this.view);
            Refresh();
        };
        // Shares its state with the result cards in the main window.
        markdownToggle = Theme.MarkdownToggle(markdown);
        markdownToggle.Click += (_, _) => {
            bool on = markdownToggle.IsChecked == true;
            foreach (var text in texts) text.Markdown = on;
            setMarkdown?.Invoke(on);
        };
        Title = "历史与收藏 · " + AppInfo.Name; Width = 920; Height = 620; MinWidth = 640; MinHeight = 420; WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var root = new DockPanel { Margin = new Thickness(20, 6, 20, 14) }; Body = root;

        var top = new DockPanel { Margin = new Thickness(0, 0, 0, 12) }; DockPanel.SetDock(top, Dock.Top); root.Children.Add(top);
        var clear = Theme.TextButton("清空未收藏", (_, _) => Clear(count => MessageBox.Show(this,
            $"清空 {count} 条未收藏的记录？", "清空历史", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes), "DangerButton", Theme.IconDelete);
        DockPanel.SetDock(clear, Dock.Right); top.Children.Add(clear);
        favoritesOnly.Styled("Chip").With(c => c.HorizontalAlignment = HorizontalAlignment.Left);
        top.Children.Add(favoritesOnly); favoritesOnly.Checked += (_, _) => Refresh(); favoritesOnly.Unchecked += (_, _) => Refresh();
        DockPanel.SetDock(status, Dock.Bottom); root.Children.Add(status);

        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(290) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        root.Children.Add(grid);
        var listHost = new Grid(); listHost.Children.Add(list); listHost.Children.Add(listEmpty);
        grid.Children.Add(Theme.Card(listHost, new Thickness(0), 12, shadow: false));

        var detailPanel = new DockPanel();
        var actions = new DockPanel { Margin = new Thickness(22, 14, 14, 6) }; DockPanel.SetDock(actions, Dock.Top); detailPanel.Children.Add(actions);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal }; DockPanel.SetDock(buttons, Dock.Right); actions.Children.Add(buttons);
        favorite = Theme.IconButton(Theme.IconStar, "收藏", (_, _) => ToggleFavorite());
        reuseButton = Theme.TextButton("使用原文", (_, _) => { if (Selected is { } entry && reuseAvailable) { reuse(entry.Source); Close(); } }, "Ghost", Theme.IconReuse);
        ToolTipService.SetShowOnDisabled(reuseButton, true);
        copyButton = Theme.TextButton("复制译文", (_, _) => Copy(), "Ghost", Theme.IconCopy);
        deleteButton = Theme.IconButton(Theme.IconDelete, "删除", (_, _) => Delete());
        buttons.Children.Add(viewToggle); buttons.Children.Add(markdownToggle); buttons.Children.Add(favorite); buttons.Children.Add(reuseButton); buttons.Children.Add(copyButton); buttons.Children.Add(deleteButton);
        actions.Children.Add(meta);
        detailPanel.Children.Add(new ScrollViewer { Content = detail, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
        var detailCard = Theme.Card(detailPanel, new Thickness(0), 12, shadow: false);
        Grid.SetColumn(detailCard, 2); grid.Children.Add(detailCard);

        list.SelectionChanged += (_, _) => ShowDetail();
        Refresh();
    }
    HistoryEntry? Selected => (list.SelectedItem as ListBoxItem)?.Tag as HistoryEntry;
    /// <summary>While the main window is recognizing or translating, its source cannot be replaced; browsing stays available.</summary>
    internal void SetReuseAvailable(bool available)
    {
        reuseAvailable = available;
        reuseButton.IsEnabled = available && Selected != null;
        reuseButton.ToolTip = available ? null : "当前任务完成后可用";
    }
    void Reload()
    {
        try { entries = HistoryStore.Load(); Refresh(); }
        catch (Exception ex) { status.Text = "读取历史失败：" + ex.Message; }
    }
    void Refresh()
    {
        var selected = Selected; list.Items.Clear();
        foreach (var entry in entries.Where(e => favoritesOnly.IsChecked != true || e.Favorite).OrderByDescending(e => e.Time)) {
            var item = new ListBoxItem { Tag = entry, Content = ListRow(entry) };
            list.Items.Add(item); if (selected != null && HistoryStore.Same(selected, entry)) list.SelectedItem = item;
        }
        if (list.SelectedIndex < 0 && list.Items.Count > 0) list.SelectedIndex = 0;
        listEmpty.Text = entries.Count == 0 ? "暂无记录" : "暂无收藏";
        listEmpty.Visibility = list.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        status.Text = $"{entries.Count} 条记录，{entries.Count(e => e.Favorite)} 条收藏";
        ShowDetail();
    }
    void UpdateViewControls()
    {
        ((TextBlock)viewToggle.Content).Text = view == HistoryViews.Source ? "原" : view == HistoryViews.Target ? "译" : "双";
        viewToggle.ToolTip = view == HistoryViews.Source ? "仅原文 · 点击只看译文" : view == HistoryViews.Target ? "仅译文 · 点击显示双语" : "双语 · 点击只看原文";
        viewToggle.IsChecked = view != HistoryViews.Both;
        copyButton.Content = Theme.IconText(Theme.IconCopy, view == HistoryViews.Source ? "复制原文" : "复制译文", 13);
    }
    /// <summary>The list previews the translation when only translations are shown, otherwise the source.</summary>
    UIElement ListRow(HistoryEntry entry)
    {
        var panel = new StackPanel();
        var line = new DockPanel();
        if (entry.Favorite) { var star = Theme.Glyph(Theme.IconStarFill, 11, "Star"); DockPanel.SetDock(star, Dock.Right); line.Children.Add(star); }
        line.Children.Add(Theme.Text(entry.Time.ToLocalTime().ToString("MM-dd HH:mm") + "  →  " + entry.Target, 11.5, "TextFaint").With(t => t.TextWrapping = TextWrapping.NoWrap));
        panel.Children.Add(line);
        string shown = view == HistoryViews.Target ? entry.Results.FirstOrDefault(r => r.Error == null)?.Text ?? entry.Source : entry.Source;
        var preview = shown.Replace('\r', ' ').Replace('\n', ' ');
        if (preview.Length > 120) preview = preview[..120] + "…";
        panel.Children.Add(Theme.Text(preview, 13, "Text").With(t => { t.Margin = new Thickness(0, 4, 0, 0); t.MaxHeight = 40; t.TextTrimming = TextTrimming.CharacterEllipsis; }));
        return panel;
    }
    void ShowDetail()
    {
        var entry = Selected; detail.Children.Clear(); texts.Clear();
        UpdateViewControls();
        foreach (var button in new Control[] { markdownToggle, favorite, copyButton, deleteButton }) button.IsEnabled = entry != null;
        reuseButton.IsEnabled = entry != null && reuseAvailable;
        if (entry == null) {
            meta.Text = "";
            detail.Children.Add(Theme.Text(entries.Count == 0 ? "暂无记录" : "选择一条记录", 13, "TextFaint").With(t => { t.HorizontalAlignment = HorizontalAlignment.Center; t.Margin = new Thickness(0, 120, 0, 0); }));
            return;
        }
        meta.Text = entry.Time.ToLocalTime().ToString("yyyy-MM-dd HH:mm") + " · 译为 " + entry.Target;
        favorite.Content = entry.Favorite ? Theme.IconStarFill : Theme.IconStar;
        if (entry.Favorite) favorite.Ref(ForegroundProperty, "Star"); else favorite.ClearValue(ForegroundProperty);
        favorite.ToolTip = entry.Favorite ? "取消收藏" : "收藏";
        bool markdown = markdownToggle.IsChecked == true;
        if (view != HistoryViews.Target) {
            detail.Children.Add(SectionLabel("原文"));
            // Shown alone, the source reads as body text rather than as context for the translations.
            texts.Add(view == HistoryViews.Source ? new MarkdownText(entry.Source, 15, markdown) : new MarkdownText(entry.Source, 14, markdown, "TextMuted"));
            detail.Children.Add(texts[^1]);
        }
        if (view == HistoryViews.Source) return;
        foreach (var result in entry.Results) {
            bool failed = result.Error != null;
            var head = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, detail.Children.Count == 0 ? 0 : 20, 0, 8) };
            head.Children.Add(failed ? Theme.Glyph(Theme.IconError, 12, "Danger") : Theme.ServiceDot(result.ServiceName));
            head.Children.Add(Theme.Text(result.ServiceName, 12.5, failed ? "Danger" : "TextMuted", FontWeights.SemiBold).With(t => t.Margin = new Thickness(8, 0, 0, 0)));
            detail.Children.Add(head);
            if (failed) { detail.Children.Add(MarkdownView.PassWheel(new TextBox { Text = result.Error!, FontSize = 15 }.Styled("ReadOnlyText").Ref(ForegroundProperty, "Danger"))); continue; }
            texts.Add(new MarkdownText(result.Text, 15, markdown));
            detail.Children.Add(texts[^1]);
        }
    }
    static UIElement SectionLabel(string text) => Theme.Text(text, 12.5, "TextFaint", FontWeights.SemiBold).With(t => t.Margin = new Thickness(0, 0, 0, 8));
    /// <summary>Applies a change to the saved history (not this window's copy alone), then shows the result.</summary>
    void Mutate(Action<List<HistoryEntry>> change)
    {
        try {
            if (persistent) entries = HistoryStore.Update(change); else change(entries);
            Refresh();
        } catch (Exception ex) { status.Text = "保存历史失败：" + ex.Message; }
    }
    void ToggleFavorite()
    {
        if (Selected is not { } entry) return;
        bool favorite = !entry.Favorite;
        Mutate(items => { foreach (var item in items.Where(e => HistoryStore.Same(e, entry))) item.Favorite = favorite; });
    }
    void Copy() { if (Selected is not { } entry) return; try { var text = view == HistoryViews.Source ? entry.Source : string.Join("\n\n", entry.Results.Where(r => r.Error == null).Select(r => r.Text)); if (text.Length > 0) { Clipboard.SetText(text); status.Text = "已复制"; } } catch (Exception ex) { status.Text = "复制失败：" + ex.Message; } }
    void Delete() { if (Selected is { } entry && MessageBox.Show(this, "删除这条记录？", "删除记录", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes) Mutate(items => items.RemoveAll(e => HistoryStore.Same(e, entry))); }
    internal void Clear(Func<int, bool> confirm)
    {
        static IEnumerable<(DateTimeOffset, string)> Candidates(List<HistoryEntry> rows) =>
            rows.Where(e => !e.Favorite).Select(e => (e.Time, e.Source));
        var confirmed = Candidates(entries).ToArray();
        if (confirmed.Length == 0 || !confirm(confirmed.Length)) return;
        Mutate(items => {
            if (!Candidates(items).SequenceEqual(confirmed))
                throw new InvalidOperationException("历史记录已变化，请重新确认要清空的记录");
            items.RemoveAll(e => !e.Favorite);
        });
    }
}
