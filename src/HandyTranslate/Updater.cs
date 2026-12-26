using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace HandyTranslate;

/// <summary>A release newer than the running version, with the Windows installer chosen for this install.</summary>
public sealed record AppRelease(Version Version, Uri Installer, string Sha256, long Size, Uri Page, string Name);

/// <summary>
/// Reads the latest GitHub release (drafts and pre-releases are never offered there), downloads its Windows installer
/// and checks it against the SHA-256 GitHub publishes for the asset before anything runs it.
/// </summary>
public sealed class Updater
{
    public static readonly Uri LatestRelease = new("https://api.github.com/repos/Liu-Bot24/handy-translate/releases/latest");
    public static readonly Uri ProjectPage = new("https://github.com/Liu-Bot24/handy-translate");
    public static readonly Uri ReleasesPage = new("https://github.com/Liu-Bot24/handy-translate/releases");
    const long MaxInstaller = 300L * 1024 * 1024, MaxFeed = 2 * 1024 * 1024;

    /// <summary>The running version, from the assembly's informational version ("1.3.0+commit").</summary>
    public static Version CurrentVersion { get; } =
        ParseVersion(typeof(Updater).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion) ?? new Version(0, 0, 0);

    /// <summary>
    /// Null for the full package, which carries its own .NET. For the small package, which runs on the shared .NET
    /// desktop runtime: whether that runtime of a major version is installed here.
    /// </summary>
    public static Func<int, bool>? InstalledSharedRuntime { get; } =
        File.Exists(Path.Combine(AppContext.BaseDirectory, "hostfxr.dll")) ? null : HasDesktopRuntime;

    /// <summary>The small package is offered only when this says its runtime is installed; see InstalledSharedRuntime.</summary>
    public Func<int, bool>? SharedRuntime { get; init; } = InstalledSharedRuntime;

    readonly Uri feed;
    readonly HttpClient client;
    /// <summary>Where installers are downloaded; emptied of old ones on start.</summary>
    public string Folder { get; }

    public Updater(Uri? feed = null, string? folder = null)
    {
        this.feed = feed ?? LatestRelease;
        Folder = folder ?? Path.Combine(Path.GetTempPath(), "HandyTranslate-Update");
        client = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("HandyTranslate/" + CurrentVersion.ToString(3));
    }

    /// <summary>"v1.3.0", "1.3.0+abc" and "1.3" all read as 1.3.0.</summary>
    public static Version? ParseVersion(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var core = text.Trim().TrimStart('v', 'V').Split('+', '-')[0];
        if (!Version.TryParse(core, out var version)) return null;
        return new Version(version.Major, version.Minor, Math.Max(0, version.Build));
    }

    /// <summary>The latest release when it is newer than <paramref name="current"/>, otherwise null.</summary>
    public async Task<AppRelease?> CheckAsync(Version current, CancellationToken token)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));
        using var request = new HttpRequestMessage(HttpMethod.Get, feed);
        request.Headers.Accept.ParseAdd("application/vnd.github+json");
        HttpResponseMessage response;
        try { response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token); }
        catch (OperationCanceledException) when (!token.IsCancellationRequested) { throw new InvalidOperationException("连接 GitHub 超时"); }
        catch (HttpRequestException) { throw new InvalidOperationException("无法连接 GitHub，请检查网络"); }
        using (response) {
            if (response.StatusCode == HttpStatusCode.NotFound) throw new InvalidOperationException("GitHub 上还没有正式版本");
            if (response.StatusCode is HttpStatusCode.Forbidden or HttpStatusCode.TooManyRequests) throw new InvalidOperationException("GitHub 暂时限制了查询次数，请稍后再试");
            if (!response.IsSuccessStatusCode) throw new InvalidOperationException($"GitHub 返回 HTTP {(int)response.StatusCode}");
            var body = await ReadLimitedAsync(response, MaxFeed, timeout.Token);
            return Parse(body, current, SharedRuntime);
        }
    }

    static async Task<byte[]> ReadLimitedAsync(HttpResponseMessage response, long limit, CancellationToken token)
    {
        await using var stream = await response.Content.ReadAsStreamAsync(token);
        using var buffer = new MemoryStream();
        var chunk = new byte[81920];
        int read;
        while ((read = await stream.ReadAsync(chunk, token)) > 0) {
            if (buffer.Length + read > limit) throw new InvalidOperationException("GitHub 的回应过大");
            buffer.Write(chunk, 0, read);
        }
        return buffer.ToArray();
    }

    /// <summary>
    /// The full package, HandyTranslate-Setup-x.exe, works everywhere. An install of the small package takes the small
    /// one, HandyTranslate-Setup-x-dotnetN.exe, when the .NET N desktop runtime is installed, so an update that moves
    /// to a newer .NET switches to the full package instead of installing an app that cannot start.
    /// </summary>
    internal static AppRelease? Parse(byte[] json, Version current, Func<int, bool>? sharedRuntime = null)
    {
        JsonElement root;
        try { root = JsonDocument.Parse(json).RootElement; }
        catch (JsonException) { throw new InvalidOperationException("无法读取 GitHub 的版本信息"); }
        if (root.ValueKind != JsonValueKind.Object) throw new InvalidOperationException("无法读取 GitHub 的版本信息");
        if (Flag(root, "draft") || Flag(root, "prerelease")) return null;
        var version = ParseVersion(Text(root, "tag_name")) ?? throw new InvalidOperationException("无法识别最新版本号");
        if (version <= current) return null;
        var list = root.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array
            ? assets.EnumerateArray().Where(a => a.ValueKind == JsonValueKind.Object).ToList() : new List<JsonElement>();
        string small = $"HandyTranslate-Setup-{version.ToString(3)}-dotnet", full = $"HandyTranslate-Setup-{version.ToString(3)}.exe";
        var asset = sharedRuntime == null ? default : list.FirstOrDefault(a => Text(a, "name") is { } n && n.StartsWith(small, StringComparison.Ordinal)
            && n.EndsWith(".exe", StringComparison.Ordinal) && int.TryParse(n[small.Length..^4], out var major) && major > 0 && sharedRuntime(major));
        if (asset.ValueKind != JsonValueKind.Object) asset = list.FirstOrDefault(a => Text(a, "name") == full);
        if (asset.ValueKind != JsonValueKind.Object) throw new InvalidOperationException($"新版本 {version.ToString(3)} 还没有 Windows 安装包");
        var digest = Text(asset, "digest") ?? "";
        if (!digest.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase) || digest.Length != 71 || !digest[7..].All(Uri.IsHexDigit))
            throw new InvalidOperationException("新版本的安装包没有校验值，未下载");
        long size = asset.TryGetProperty("size", out var s) && s.TryGetInt64(out var value) ? value : 0;
        if (size <= 0 || size > MaxInstaller) throw new InvalidOperationException("新版本的安装包大小异常，未下载");
        if (!Uri.TryCreate(Text(asset, "browser_download_url"), UriKind.Absolute, out var download) || download.Scheme != Uri.UriSchemeHttps && !download.IsLoopback)
            throw new InvalidOperationException("新版本的下载地址无效");
        var page = Uri.TryCreate(Text(root, "html_url"), UriKind.Absolute, out var html) ? html : ReleasesPage;
        return new AppRelease(version, download, digest[7..].ToLowerInvariant(), size, page, Text(asset, "name")!);
    }

    static bool HasDesktopRuntime(int major) =>
        HasDesktopRuntime(Path.GetFullPath(Path.Combine(RuntimeEnvironment.GetRuntimeDirectory(), "..", "..", "..")), major);

    // Avoid downloading a small update for a stale directory or preview. Setup makes the final decision
    // by running its own apphost, which also checks architecture, host selection and framework compatibility.
    internal static bool HasDesktopRuntime(string root, int major)
    {
        IEnumerable<Version> Versions(string framework, params string[] files)
        {
            var parent = Path.Combine(root, "shared", framework);
            if (!Directory.Exists(parent)) yield break;
            foreach (var dir in Directory.EnumerateDirectories(parent, $"{major}.0.*"))
                if (Version.TryParse(Path.GetFileName(dir), out var v) && v.Build >= 0 && v.Revision < 0
                    && files.All(f => File.Exists(Path.Combine(dir, f)))) yield return v;
        }

        try {
            var core = Versions("Microsoft.NETCore.App", "coreclr.dll", "hostpolicy.dll").Max();
            return core != null && Versions("Microsoft.WindowsDesktop.App", "Microsoft.WindowsDesktop.App.runtimeconfig.json",
                "PresentationFramework.dll", "PresentationCore.dll", "WindowsBase.dll", "System.Windows.Forms.dll").Any(v => v <= core);
        } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { return false; }
    }

    static string? Text(JsonElement element, string name) => element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;
    static bool Flag(JsonElement element, string name) => element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;

    /// <summary>Downloads the installer, or reuses one already downloaded; it is kept only when size and SHA-256 match.</summary>
    public async Task<string> DownloadAsync(AppRelease release, IProgress<double>? progress, CancellationToken token)
    {
        Directory.CreateDirectory(Folder);
        var path = Path.Combine(Folder, release.Name);
        if (File.Exists(path) && new FileInfo(path).Length == release.Size && await HashAsync(path, token) == release.Sha256) return path;
        var partial = path + ".part";
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromMinutes(20));
        try {
            using var response = await client.GetAsync(release.Installer, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
            if (!response.IsSuccessStatusCode) throw new InvalidOperationException($"下载失败（HTTP {(int)response.StatusCode}）");
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var source = await response.Content.ReadAsStreamAsync(timeout.Token))
            await using (var target = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None)) {
                var chunk = new byte[81920];
                long total = 0; int read;
                while ((read = await source.ReadAsync(chunk, timeout.Token)) > 0) {
                    total += read;
                    if (total > release.Size) throw new InvalidOperationException("下载的安装包大小不符，已丢弃");
                    hash.AppendData(chunk, 0, read);
                    await target.WriteAsync(chunk.AsMemory(0, read), timeout.Token);
                    progress?.Report((double)total / release.Size);
                }
                if (total != release.Size) throw new InvalidOperationException("下载不完整，请稍后再试");
            }
            if (Convert.ToHexString(hash.GetHashAndReset()).ToLowerInvariant() != release.Sha256)
                throw new InvalidOperationException("下载的安装包校验失败，已丢弃");
            File.Move(partial, path, overwrite: true);
            return path;
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested) { throw new InvalidOperationException("下载超时，请稍后再试"); }
        catch (HttpRequestException) { throw new InvalidOperationException("下载中断，请检查网络"); }
        finally { try { File.Delete(partial); } catch (IOException) { } catch (UnauthorizedAccessException) { } }
    }

    static async Task<string> HashAsync(string path, CancellationToken token)
    {
        await using var stream = File.OpenRead(path);
        return Convert.ToHexString(await SHA256.HashDataAsync(stream, token)).ToLowerInvariant();
    }

    /// <summary>Deletes downloaded installers for the running version or older.</summary>
    public void RemoveOld(Version current)
    {
        try {
            if (!Directory.Exists(Folder)) return;
            foreach (var file in Directory.GetFiles(Folder, "HandyTranslate-Setup-*")) {
                var name = Path.GetFileName(file)["HandyTranslate-Setup-".Length..].Replace(".exe.part", "").Replace(".exe", "");
                if (ParseVersion(name) is not { } version || version <= current) File.Delete(file);
            }
        } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }

    /// <summary>
    /// Runs the installer without its wizard. It replaces the program files (settings, keys and history stay in
    /// %LOCALAPPDATA%\HandyTranslate), then starts the app again; <paramref name="background"/> starts it in the tray.
    /// </summary>
    public static void Install(string installer, bool background) =>
        Process.Start(new ProcessStartInfo(installer, $"/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /RELAUNCH={(background ? 2 : 1)}") { UseShellExecute = false })?.Dispose();
}

/// <summary>Update state shared by the main window, which checks on a schedule, and the About page.</summary>
public sealed class UpdateController
{
    public enum Phase { Idle, Checking, UpToDate, Downloading, Ready, Failed }
    readonly Updater updater;
    readonly Version current;
    Task? running;

    public UpdateController(Updater updater, Version current) { this.updater = updater; this.current = current; }

    public Phase State { get; private set; }
    public AppRelease? Release { get; private set; }
    public string? Installer { get; private set; }
    public double Progress { get; private set; }
    public string Error { get; private set; } = "";
    public DateTime? LastChecked { get; private set; }
    public Version Current => current;
    public bool Busy => State is Phase.Checking or Phase.Downloading;
    public event Action? Changed;

    public string Status => State switch {
        Phase.Checking => "正在检查更新…",
        Phase.UpToDate => $"已是最新版本（{LastChecked:HH:mm} 检查）",
        Phase.Downloading => $"正在下载 {Release!.Version.ToString(3)}… {Progress:P0}",
        Phase.Ready => $"新版本 {Release!.Version.ToString(3)} 已下载",
        Phase.Failed => "检查更新失败：" + Error,
        _ => ""
    };

    /// <summary>Checks GitHub and downloads a newer installer. A check already running is joined, not repeated.</summary>
    public Task CheckAsync()
    {
        if (running is { IsCompleted: false }) return running;
        if (State == Phase.Ready) return Task.CompletedTask;
        return running = RunAsync();
    }

    async Task RunAsync()
    {
        Set(Phase.Checking);
        try {
            var release = await updater.CheckAsync(current, CancellationToken.None);
            LastChecked = DateTime.Now;
            if (release == null) { Set(Phase.UpToDate); return; }
            Release = release; Progress = 0; Set(Phase.Downloading);
            long reported = -1;
            var progress = new Progress<double>(value => {
                Progress = value;
                long percent = (long)(value * 100);
                if (percent != reported) { reported = percent; Changed?.Invoke(); }
            });
            Installer = await updater.DownloadAsync(release, progress, CancellationToken.None);
            Set(Phase.Ready);
        } catch (Exception ex) {
            LastChecked = DateTime.Now; // a failed check waits the full interval too
            Error = ex.Message;
            Set(Phase.Failed);
        }
    }

    void Set(Phase phase) { State = phase; Changed?.Invoke(); }

    /// <summary>Puts the controller in a fixed state for UI renders and checks.</summary>
    internal void SetForVerification(Phase phase, AppRelease? release = null, string? installer = null, double progress = 0, string error = "")
    {
        Release = release; Installer = installer; Progress = progress; Error = error;
        LastChecked = new DateTime(2026, 12, 7, 19, 30, 0);
        Set(phase);
    }
}
