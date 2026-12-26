using System;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;
using System.Windows.Interop;

namespace HandyTranslate;

public static class Program
{
    static string stage = "加载桌面组件";

    [STAThread]
    public static int Main(string[] args)
    {
        // Keep the entry point free of WPF types: resolving them can fail before the body of Run executes.
        bool probe = args is ["--check-runtime"];
        try {
            if (probe) return CheckRuntime();
            AppDomain.CurrentDomain.UnhandledException += (_, e) => {
                if (e.ExceptionObject is Exception ex) StartupError.Write(stage, ex);
            };
            return Run(args);
        } catch (Exception ex) {
            if (!probe) StartupError.Show(stage, ex);
            return 1;
        }
    }

    // Setup runs the actual x64 apphost from a temporary folder. Never touch the mutex, user data or tray here.
    static int CheckRuntime()
    {
        _ = new ResourceDictionary();
        _ = new System.Windows.Media.DrawingVisual();
        _ = typeof(System.Windows.Forms.NotifyIcon).Assembly.GetName();
        return RuntimeInformation.ProcessArchitecture == Architecture.X64 ? 0 : 1;
    }

    static int Run(string[] args)
    {
        // The installer starts the new version with --updated once it has replaced the files; the old one may still be
        // exiting, so it waits for the running copy instead of reporting it. --background starts in the tray.
        bool updated = args.Contains("--updated"), background = args.Contains("--background");
        stage = "检查运行实例";
        using var mutex = new Mutex(false, "Local\\HandyTranslate.Desktop");
        bool owned;
        try { owned = mutex.WaitOne(updated ? TimeSpan.FromSeconds(30) : TimeSpan.Zero); }
        catch (AbandonedMutexException) { owned = true; }
        if (!owned) {
            if (!updated) MessageBox.Show(AppInfo.Name + "已在运行，可按 Alt+E 打开。", AppInfo.Name);
            return 0;
        }
        stage = "初始化 WPF";
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        stage = "加载主题";
        Theme.Initialize(); Theme.Attach(app.Resources);
        stage = "读取设置";
        SettingsStore.MoveLegacyData();
        var settings = SettingsStore.Load();
        stage = "创建主窗口";
        var window = new MainWindow(settings);
        stage = "初始化更新";
        window.EnableUpdates(new UpdateController(new Updater(), Updater.CurrentVersion), updated);
        if (background) {
            stage = "初始化托盘和快捷键";
            new WindowInteropHelper(window).EnsureHandle();
            stage = "运行中";
            app.Run();
        } else {
            stage = "显示主窗口";
            window.ContentRendered += (_, _) => stage = "运行中";
            app.Run(window);
        }
        return 0;
    }
}
