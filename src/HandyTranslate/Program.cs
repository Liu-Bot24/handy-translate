using System;
using System.Threading;
using System.Windows;

namespace HandyTranslate;

public static class Program
{
    [STAThread]
    public static int Main()
    {
        using var mutex = new Mutex(true, "Local\\HandyTranslate.Desktop", out bool created);
        if (!created) { MessageBox.Show(AppInfo.Name + "已在运行，可按 Alt+E 打开。", AppInfo.Name); return 0; }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try {
            // App-level resources also cover popups such as tooltips and combo box drop-downs.
            Theme.Initialize(); Theme.Attach(app.Resources);
            SettingsStore.MoveLegacyData();
            app.Run(new MainWindow(SettingsStore.Load()));
            return 0;
        } catch (Exception ex) {
            MessageBox.Show("启动失败：" + ex.Message, AppInfo.Name, MessageBoxButton.OK, MessageBoxImage.Error);
            return 1;
        }
    }
}
