using System;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Interop;

namespace HandyTranslate;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        // The installer starts the new version with --updated once it has replaced the files; the old one may still be
        // exiting, so it waits for the running copy instead of reporting it. --background starts in the tray.
        bool updated = args.Contains("--updated"), background = args.Contains("--background");
        using var mutex = new Mutex(false, "Local\\HandyTranslate.Desktop");
        bool owned;
        try { owned = mutex.WaitOne(updated ? TimeSpan.FromSeconds(30) : TimeSpan.Zero); }
        catch (AbandonedMutexException) { owned = true; }
        if (!owned) {
            if (!updated) MessageBox.Show(AppInfo.Name + "已在运行，可按 Alt+E 打开。", AppInfo.Name);
            return 0;
        }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try {
            // App-level resources also cover popups such as tooltips and combo box drop-downs.
            Theme.Initialize(); Theme.Attach(app.Resources);
            SettingsStore.MoveLegacyData();
            var window = new MainWindow(SettingsStore.Load());
            window.EnableUpdates(new UpdateController(new Updater(), Updater.CurrentVersion), updated);
            if (background) {
                // Creating the window handle sets up the tray icon and shortcuts without showing the window.
                new WindowInteropHelper(window).EnsureHandle();
                app.Run();
            } else app.Run(window);
            return 0;
        } catch (Exception ex) {
            MessageBox.Show("启动失败：" + ex.Message, AppInfo.Name, MessageBoxButton.OK, MessageBoxImage.Error);
            return 1;
        }
    }
}
