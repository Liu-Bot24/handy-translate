using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace HandyTranslate;

internal static class StartupError
{
    // Creating the settings directory on an early failure would prevent legacy data migration on the next launch.
    internal const string FileName = "HandyTranslate-startup.log";

    internal static bool Write(string stage, Exception error, string? directory = null)
    {
        try {
            directory ??= Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrEmpty(directory)) return false;
            var report = new StringBuilder()
                .AppendLine($"{DateTimeOffset.Now:O} HandyTranslate {typeof(Program).Assembly.GetName().Version}")
                .AppendLine($"Windows {Environment.OSVersion.Version} ({RuntimeInformation.OSArchitecture}), .NET {Environment.Version} ({RuntimeInformation.ProcessArchitecture})")
                .AppendLine(stage);
            // Messages, exception data, file paths and command lines may contain private text.
            int depth = 0;
            for (Exception? e = error; e != null && depth++ < 8; e = e.InnerException) {
                report.AppendLine($"{e.GetType().FullName} 0x{e.HResult:X8}");
                foreach (var frame in new StackTrace(e, false).GetFrames()) {
                    var method = frame.GetMethod();
                    if (method?.DeclaringType?.Assembly != typeof(Program).Assembly) continue;
                    report.AppendLine($"  {method.DeclaringType.Name}.{method.Name}");
                    break;
                }
            }
            File.WriteAllText(Path.Combine(directory, FileName), report.ToString());
            return true;
        } catch {
            // An unavailable profile or locked log must not prevent the error dialog.
            return false;
        }
    }

    internal static void Show(string stage, Exception error)
    {
        var hint = Write(stage, error)
            ? $@"诊断日志已保存到 %LOCALAPPDATA%\{FileName}"
            : "无法保存诊断日志，请查看事件查看器中的“Windows 日志 → 应用程序”。";
        var reason = error.GetBaseException();
        var title = stage == "运行中" ? "随手译意外退出" : "随手译启动失败";
        MessageBoxW(IntPtr.Zero, $"{stage}（{reason.GetType().Name}，0x{reason.HResult:X8}）\n\n{hint}", title, 0x10);
    }

    // WPF may itself have failed to load.
    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int MessageBoxW(IntPtr owner, string text, string caption, uint type);
}
