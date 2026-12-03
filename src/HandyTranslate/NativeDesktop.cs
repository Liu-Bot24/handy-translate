using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Interop;

namespace HandyTranslate;

public enum Hotkey { Selection = 1, Capture, Input, CaptureOcr, Clipboard }

/// <summary>A global shortcut as saved in settings, such as "Alt+Q" or "Ctrl+Shift+F2".</summary>
public sealed record KeyChord(uint Modifiers, string Key)
{
    // RegisterHotKey modifier flags.
    public const uint Alt = 0x1, Ctrl = 0x2, Shift = 0x4, Win = 0x8;
    static readonly (string Name, uint Mask)[] Names = { ("Ctrl", Ctrl), ("Alt", Alt), ("Shift", Shift), ("Win", Win) };

    static bool ValidKey(string key) =>
        key.Length == 1 && (key[0] is >= 'A' and <= 'Z' or >= '0' and <= '9') ||
        key.Length is 2 or 3 && key[0] == 'F' && int.TryParse(key.AsSpan(1), out var n) && n is >= 1 and <= 12 && key[1] != '0';

    public static KeyChord? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var parts = text.Split('+').Select(p => p.Trim()).ToArray();
        uint mask = 0;
        foreach (var part in parts[..^1]) {
            var match = Names.FirstOrDefault(n => n.Name.Equals(part, StringComparison.OrdinalIgnoreCase));
            if (match.Mask == 0 || (mask & match.Mask) != 0) return null;
            mask |= match.Mask;
        }
        var key = parts[^1].ToUpperInvariant();
        return ValidKey(key) ? new KeyChord(mask, key) : null;
    }

    /// <summary>The key pressed in the shortcut recorder.</summary>
    public static KeyChord? FromKey(System.Windows.Input.Key key, System.Windows.Input.ModifierKeys modifiers)
    {
        string name = key switch {
            >= System.Windows.Input.Key.A and <= System.Windows.Input.Key.Z => ((char)('A' + (key - System.Windows.Input.Key.A))).ToString(),
            >= System.Windows.Input.Key.D0 and <= System.Windows.Input.Key.D9 => ((char)('0' + (key - System.Windows.Input.Key.D0))).ToString(),
            >= System.Windows.Input.Key.F1 and <= System.Windows.Input.Key.F12 => "F" + (key - System.Windows.Input.Key.F1 + 1),
            _ => ""
        };
        if (name.Length == 0) return null;
        uint mask = 0;
        if (modifiers.HasFlag(System.Windows.Input.ModifierKeys.Control)) mask |= Ctrl;
        if (modifiers.HasFlag(System.Windows.Input.ModifierKeys.Alt)) mask |= Alt;
        if (modifiers.HasFlag(System.Windows.Input.ModifierKeys.Shift)) mask |= Shift;
        if (modifiers.HasFlag(System.Windows.Input.ModifierKeys.Windows)) mask |= Win;
        return new KeyChord(mask, name);
    }

    /// <summary>Shift alone would take the key from ordinary typing everywhere.</summary>
    public bool HasCommandModifier => (Modifiers & ~Shift) != 0;
    public uint VirtualKey => Key.Length == 1 ? Key[0] : (uint)(0x70 + int.Parse(Key.AsSpan(1)) - 1);
    public override string ToString() => string.Join("+", Names.Where(n => (Modifiers & n.Mask) != 0).Select(n => n.Name).Append(Key));
}

/// <summary>Registers the global shortcuts from settings on a window.</summary>
public sealed class HotkeyManager : IDisposable
{
    const uint ModNoRepeat = 0x4000;
    const int WmHotkey = 0x312;
    private readonly IntPtr handle;
    private readonly HwndSource source;
    private readonly Action<Hotkey> callback;
    private readonly List<Hotkey> registered = new();
    private bool disposed;
    public IReadOnlyList<Hotkey> Failed { get; }
    public static string Title(Hotkey key) => key switch {
        Hotkey.Selection => "划词翻译", Hotkey.Capture => "截图翻译", Hotkey.Input => "输入翻译", Hotkey.CaptureOcr => "截图 OCR", _ => "剪贴板翻译"
    };
    public static IEnumerable<Hotkey> All => Enum.GetValues<Hotkey>();

    public HotkeyManager(Window owner, ShortcutSettings shortcuts, Action<Hotkey> callback)
    {
        this.callback = callback;
        handle = new WindowInteropHelper(owner).EnsureHandle();
        source = HwndSource.FromHwnd(handle) ?? throw new InvalidOperationException("快捷键初始化失败");
        source.AddHook(Hook);
        var failed = new List<Hotkey>();
        foreach (var key in All)
        {
            if (shortcuts.Chord(key) is not { } chord) continue;
            if (RegisterHotKey(handle, (int)key, chord.Modifiers | ModNoRepeat, chord.VirtualKey)) registered.Add(key);
            else failed.Add(key);
        }
        Failed = failed.AsReadOnly();
    }
    private IntPtr Hook(IntPtr hwnd, int message, IntPtr wparam, IntPtr lparam, ref bool handled)
    {
        if (message == WmHotkey && !disposed) { handled = true; callback((Hotkey)wparam.ToInt32()); }
        return IntPtr.Zero;
    }
    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        foreach (var key in registered) UnregisterHotKey(handle, (int)key);
        source.RemoveHook(Hook);
    }
    [DllImport("user32.dll", SetLastError = true)] private static extern bool RegisterHotKey(IntPtr hwnd, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hwnd, int id);
}

public static class NativeDesktop
{
    private static readonly SemaphoreSlim SelectionGate = new(1, 1);

    // Must be called on the WPF dispatcher before activating the translation window.
    public static async Task<string> ReadSelectionAsync(string copyHint)
    {
        await SelectionGate.WaitAsync();
        try
        {
            var foreground = GetForegroundWindow();
            if (foreground == IntPtr.Zero) return "";
            GetWindowThreadProcessId(foreground, out var foregroundPid);
            if (foregroundPid == (uint)Environment.ProcessId) return "";
            try
            {
                var focused = AutomationElement.FocusedElement;
                if (focused is not null && !focused.Current.IsPassword && focused.Current.ProcessId == foregroundPid &&
                    focused.TryGetCurrentPattern(TextPattern.Pattern, out var pattern))
                {
                    var text = string.Join(Environment.NewLine, ((TextPattern)pattern).GetSelection().Select(r => r.GetText(-1)));
                    if (!string.IsNullOrWhiteSpace(text)) return text;
                }
                // Do not send Copy into a password field, even if its app supports copying.
                if (focused?.Current.IsPassword == true) return "";
            }
            catch (Exception ex) when (ex is ElementNotAvailableException or InvalidOperationException or COMException)
            { /* Some applications do not expose UI Automation TextPattern; Copy is the fallback. */ }

            // Wait for the initiating shortcut's modifiers to be released before synthesizing Ctrl+C.
            for (int i = 0; i < 50 && ModifiersDown(); i++) await Task.Delay(20);
            if (ModifiersDown() || GetForegroundWindow() != foreground) return "";
            var previous = SnapshotClipboard(copyHint);
            Clipboard.Clear();
            uint ourSequence = GetClipboardSequenceNumber();
            bool selectionCopied = false;
            try
            {
                if (GetForegroundWindow() != foreground) return "";
                var input = new[] { Key(0x11), Key(0x43), Key(0x43, true), Key(0x11, true) };
                if (SendInput((uint)input.Length, input, Marshal.SizeOf<INPUT>()) != input.Length)
                    throw new InvalidOperationException("无法读取选中文字，请" + copyHint);
                for (int i = 0; i < 40; i++)
                {
                    await Task.Delay(20);
                    var sequence = GetClipboardSequenceNumber();
                    if (sequence == ourSequence) continue;
                    var clipboardOwner = GetClipboardOwner();
                    GetWindowThreadProcessId(clipboardOwner, out var ownerPid);
                    // Never mistake a clipboard manager or unrelated app's new content for the selection.
                    if (!IsSelectionClipboardOwner(foregroundPid, ownerPid)) return "";
                    ourSequence = sequence;
                    selectionCopied = true;
                    try
                    {
                        var selected = Clipboard.ContainsText() ? Clipboard.GetText() : "";
                        // Reject content if another application took clipboard ownership while reading.
                        return RefreshSelectionSequence(foregroundPid, ref ourSequence) ? selected : "";
                    }
                    catch (COMException)
                    {
                        RefreshSelectionSequence(foregroundPid, ref ourSequence);
                        return "";
                    }
                }
                return "";
            }
            finally
            {
                // If another application changed the clipboard, leave that newer content untouched.
                for (int attempt = 0; attempt < 4; attempt++)
                {
                    // Check on EVERY attempt: another app may complete Copy during retry delay.
                    GetWindowThreadProcessId(GetClipboardOwner(), out var currentOwnerPid);
                    if (!CanRestoreClipboard(ourSequence, GetClipboardSequenceNumber(),
                            foregroundPid, currentOwnerPid, selectionCopied)) break;
                    try
                    {
                        if (previous is null) Clipboard.Clear(); else Clipboard.SetDataObject(previous, true);
                        break;
                    }
                    catch (COMException) when (attempt < 3) { await Task.Delay(30); }
                }
            }
        }
        finally { SelectionGate.Release(); }
    }

    private static bool RefreshSelectionSequence(uint foregroundPid, ref uint sequence)
    {
        // GetText may trigger OLE delayed rendering, which increments the sequence again.
        // Adopt that sequence only while the source still owns the clipboard.
        GetWindowThreadProcessId(GetClipboardOwner(), out var ownerPid);
        if (!IsSelectionClipboardOwner(foregroundPid, ownerPid)) return false;
        sequence = GetClipboardSequenceNumber();
        return true;
    }

    // Pure policies without clipboard access, so the self-test can check them.
    internal static bool IsSelectionClipboardOwner(uint foregroundPid, uint clipboardOwnerPid) =>
        foregroundPid != 0 && foregroundPid == clipboardOwnerPid;

    internal static bool CanRestoreClipboard(uint observedSequence, uint currentSequence,
        uint foregroundPid, uint clipboardOwnerPid, bool selectionCopied) =>
        observedSequence == currentSequence &&
        (!selectionCopied || IsSelectionClipboardOwner(foregroundPid, clipboardOwnerPid));

    private static DataObject? SnapshotClipboard(string copyHint)
    {
        var original = Clipboard.GetDataObject();
        if (original is null) return null;
        var snapshot = new DataObject();
        foreach (var format in original.GetFormats(false))
        {
            var data = original.GetData(format, false);
            if (data is null) throw new InvalidOperationException("无法读取选中文字，请" + copyHint);
            // Materialize streams before the original clipboard owner loses ownership.
            if (data is System.IO.Stream stream)
            {
                var copy = new System.IO.MemoryStream();
                var oldPosition = stream.CanSeek ? stream.Position : 0;
                if (stream.CanSeek) stream.Position = 0;
                stream.CopyTo(copy); copy.Position = 0;
                if (stream.CanSeek) stream.Position = oldPosition;
                data = copy;
            }
            snapshot.SetData(format, data, false);
        }
        return snapshot;
    }

    private static bool ModifiersDown() => (GetAsyncKeyState(0x12) & 0x8000) != 0 ||
        (GetAsyncKeyState(0x11) & 0x8000) != 0 || (GetAsyncKeyState(0x10) & 0x8000) != 0 ||
        (GetAsyncKeyState(0x5B) & 0x8000) != 0 || (GetAsyncKeyState(0x5C) & 0x8000) != 0;
    private static INPUT Key(ushort key, bool up = false) => new() { type = 1, data = new INPUTUNION { keyboard = new KEYBDINPUT { virtualKey = key, flags = up ? 2u : 0 } } };
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint type; public INPUTUNION data; }
    // The mouse member is never used; it gives the union the size SendInput expects.
    [StructLayout(LayoutKind.Explicit)] private struct INPUTUNION
    {
        [FieldOffset(0)] public KEYBDINPUT keyboard;
        [FieldOffset(0)] public MOUSEINPUT mouse;
    }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT { public ushort virtualKey, scanCode; public uint flags, time; public UIntPtr extraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct MOUSEINPUT { public int x, y; public uint mouseData, flags, time; public UIntPtr extraInfo; }
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern IntPtr GetClipboardOwner();
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
}
