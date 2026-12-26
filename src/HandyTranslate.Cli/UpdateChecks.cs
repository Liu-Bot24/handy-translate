using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using HandyTranslate;

// The updater against a loopback copy of GitHub's "latest release" answer: which releases are offered, and that only
// an installer matching GitHub's size and SHA-256 is kept.
internal static class UpdateChecks
{
    /// <summary>Serves GET requests by path until disposed.</summary>
    internal sealed class Feed : IDisposable
    {
        readonly TcpListener listener = new(IPAddress.Loopback, 0);
        readonly CancellationTokenSource stop = new();
        public readonly Dictionary<string, (int Status, byte[] Body)> Routes = new();
        public int Requests;
        public Feed() { listener.Start(); _ = Serve(); }
        public Uri Url(string path) => new($"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}{path}");
        async Task Serve()
        {
            while (!stop.IsCancellationRequested) {
                TcpClient client;
                try { client = await listener.AcceptTcpClientAsync(stop.Token); } catch { return; }
                _ = Task.Run(async () => {
                    using (client) {
                        var stream = client.GetStream();
                        var head = new List<byte>(); var one = new byte[1];
                        while (head.Count < 8192 && !(head.Count >= 4 && head[^4] == '\r' && head[^3] == '\n' && head[^2] == '\r' && head[^1] == '\n')) {
                            if (await stream.ReadAsync(one) == 0) return;
                            head.Add(one[0]);
                        }
                        Interlocked.Increment(ref Requests);
                        var path = Encoding.ASCII.GetString(head.ToArray()).Split(' ')[1];
                        var (status, body) = Routes.TryGetValue(path, out var route) ? route : (404, Array.Empty<byte>());
                        await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {status} X\r\nContent-Type: application/octet-stream\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n"));
                        await stream.WriteAsync(body);
                    }
                });
            }
        }
        public void Dispose() { stop.Cancel(); listener.Stop(); }
    }

    internal static string Release(string tag, Uri installer, byte[] bytes, string? name = null, bool prerelease = false, string? digest = null) => JsonSerializer.Serialize(new {
        tag_name = tag, html_url = "https://github.com/Liu-Bot24/handy-translate/releases/tag/" + tag, draft = false, prerelease,
        assets = new[] {
            new { name = "HandyTranslate-" + tag.TrimStart('v') + ".dmg", size = 10L, digest = "sha256:" + new string('0', 64), browser_download_url = "https://example.com/x.dmg" },
            new { name = name ?? $"HandyTranslate-Setup-{tag.TrimStart('v')}.exe", size = (long)bytes.Length,
                  digest = digest ?? "sha256:" + Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant(), browser_download_url = installer.AbsoluteUri }
        }
    });

    public static async Task Run(Action<bool, string> check)
    {
        check(Updater.ParseVersion("v1.3.0") == new Version(1, 3, 0) && Updater.ParseVersion("1.3.0+3c33304") == new Version(1, 3, 0)
            && Updater.ParseVersion("1.3") == new Version(1, 3, 0) && Updater.ParseVersion("latest") == null && Updater.CurrentVersion >= new Version(1, 3, 0),
            "versions read from tags and the running build");

        var installer = Encoding.UTF8.GetBytes(string.Concat(Enumerable.Repeat("pretend installer ", 20000)));
        using var feed = new Feed();
        var folder = Directory.CreateTempSubdirectory("HandyTranslate-update-check-").FullName;
        try {
            var updater = new Updater(feed.Url("/latest"), folder);
            var current = new Version(1, 3, 0);
            async Task<string> Fails(Func<Task> action) { try { await action(); return ""; } catch (InvalidOperationException ex) { return ex.Message; } }
            void Answer(string json) => feed.Routes["/latest"] = (200, Encoding.UTF8.GetBytes(json));
            feed.Routes["/setup.exe"] = (200, installer);

            Answer(Release("v1.3.0", feed.Url("/setup.exe"), installer));
            check(await updater.CheckAsync(current, default) == null, "the running version is not offered again");
            Answer(Release("v1.2.1", feed.Url("/setup.exe"), installer));
            check(await updater.CheckAsync(current, default) == null, "an older release is never offered");
            Answer(Release("v1.3.1", feed.Url("/setup.exe"), installer, prerelease: true));
            check(await updater.CheckAsync(current, default) == null, "a pre-release is not offered");
            Answer(Release("v1.3.1", feed.Url("/setup.exe"), installer));
            var release = await updater.CheckAsync(current, default);
            check(release is { Size: > 0 } r && r.Version == new Version(1, 3, 1) && r.Installer == feed.Url("/setup.exe") && r.Sha256.Length == 64,
                "a newer release is offered with its Windows installer, not the Mac one");

            // Which installer an install takes: the full package carries .NET; the small one needs the shared runtime.
            string Assets(params string[] names) => JsonSerializer.Serialize(new { tag_name = "v1.3.1", draft = false, prerelease = false,
                assets = names.Select(n => new { name = n, size = (long)installer.Length, browser_download_url = feed.Url("/setup.exe").AbsoluteUri,
                    digest = "sha256:" + Convert.ToHexString(SHA256.HashData(installer)).ToLowerInvariant() }).ToArray() });
            string? Pick(string json, Func<int, bool>? runtime) { try { return Updater.Parse(Encoding.UTF8.GetBytes(json), current, runtime)?.Name; } catch (InvalidOperationException ex) { return ex.Message; } }
            var both = Assets("HandyTranslate-Setup-1.3.1.exe", "HandyTranslate-Setup-1.3.1-dotnet10.exe");
            check(Pick(both, null) == "HandyTranslate-Setup-1.3.1.exe" && Pick(Assets("HandyTranslate-Setup-1.3.1-dotnet10.exe"), null)!.Contains("还没有 Windows 安装包"),
                "an install of the full package always updates with the full package");
            check(Pick(both, m => m == 10) == "HandyTranslate-Setup-1.3.1-dotnet10.exe" && Pick(both, _ => false) == "HandyTranslate-Setup-1.3.1.exe"
                && Pick(Assets("HandyTranslate-Setup-1.3.1.exe", "HandyTranslate-Setup-1.3.1-dotnet11.exe"), m => m == 10) == "HandyTranslate-Setup-1.3.1.exe",
                "the small package stays small only while the .NET runtime it needs is installed, otherwise it takes the full package");
            check(Updater.InstalledSharedRuntime is { } installed && installed(Environment.Version.Major) && !installed(99),
                "an app on the shared runtime finds the .NET desktop runtime it runs on");
            void Framework(string framework, string version, params string[] files)
            {
                var dir = Directory.CreateDirectory(Path.Combine(folder, "shared", framework, version));
                foreach (var file in files) File.WriteAllText(Path.Combine(dir.FullName, file), "fixture");
            }
            string? PickLocal() => Pick(both, m => Updater.HasDesktopRuntime(folder, m));
            string[] wpf = ["Microsoft.WindowsDesktop.App.runtimeconfig.json", "PresentationFramework.dll",
                "PresentationCore.dll", "WindowsBase.dll", "System.Windows.Forms.dll"];
            Framework("Microsoft.WindowsDesktop.App", "10.0.0-preview.1", wpf);
            Framework("Microsoft.WindowsDesktop.App", "10.0.2");
            Framework("Microsoft.NETCore.App", "10.0.1", "coreclr.dll", "hostpolicy.dll");
            check(PickLocal() == "HandyTranslate-Setup-1.3.1.exe", "a preview and empty stable desktop folder require the full update");
            Framework("Microsoft.WindowsDesktop.App", "10.0.2", wpf);
            check(PickLocal() == "HandyTranslate-Setup-1.3.1.exe", "a missing matching core runtime requires the full update");
            Framework("Microsoft.NETCore.App", "10.0.3", "coreclr.dll", "hostpolicy.dll");
            check(PickLocal() == "HandyTranslate-Setup-1.3.1-dotnet10.exe", "a newer core patch can serve the stable desktop runtime");

            Answer(Release("v1.3.1", feed.Url("/setup.exe"), installer, name: "HandyTranslate-1.3.1.zip"));
            check((await Fails(() => updater.CheckAsync(current, default))).Contains("还没有 Windows 安装包"), "a release without a Windows installer says so");
            Answer(Release("v1.3.1", feed.Url("/setup.exe"), installer, digest: ""));
            check((await Fails(() => updater.CheckAsync(current, default))).Contains("没有校验值"), "an installer without GitHub's checksum is not downloaded");
            Answer("<html>rate limited</html>");
            check((await Fails(() => updater.CheckAsync(current, default))).Contains("无法读取"), "an answer that is not JSON is reported");
            feed.Routes["/latest"] = (403, Array.Empty<byte>());
            check((await Fails(() => updater.CheckAsync(current, default))).Contains("限制"), "GitHub's rate limit is reported in plain words");

            double last = 0;
            var path = await updater.DownloadAsync(release!, new Progress<double>(v => last = v), default);
            check(File.ReadAllBytes(path).SequenceEqual(installer) && Path.GetFileName(path) == "HandyTranslate-Setup-1.3.1.exe" && Path.GetDirectoryName(path) == folder,
                "the installer is downloaded into the update folder");
            int before = feed.Requests;
            check(await updater.DownloadAsync(release!, null, default) == path && feed.Requests == before, "an installer already downloaded and intact is reused");

            File.Delete(path);
            var tampered = (byte[])installer.Clone(); tampered[100] ^= 1;
            feed.Routes["/setup.exe"] = (200, tampered);
            check((await Fails(() => updater.DownloadAsync(release!, null, default))).Contains("校验失败") && Directory.GetFiles(folder).Length == 0,
                "a download that does not match GitHub's SHA-256 is discarded");
            feed.Routes["/setup.exe"] = (200, installer[..1000]);
            check((await Fails(() => updater.DownloadAsync(release!, null, default))).Contains("不完整") && Directory.GetFiles(folder).Length == 0, "a short download is discarded");
            feed.Routes["/setup.exe"] = (200, installer.Concat(new byte[10]).ToArray());
            check((await Fails(() => updater.DownloadAsync(release!, null, default))).Contains("大小不符") && Directory.GetFiles(folder).Length == 0, "a longer download is discarded");

            File.WriteAllText(Path.Combine(folder, "HandyTranslate-Setup-1.2.1.exe"), "old");
            File.WriteAllText(Path.Combine(folder, "HandyTranslate-Setup-1.3.0.exe.part"), "old");
            File.WriteAllText(Path.Combine(folder, "HandyTranslate-Setup-1.3.0-dotnet10.exe"), "old");
            File.WriteAllText(Path.Combine(folder, "HandyTranslate-Setup-1.3.1.exe"), "new");
            File.WriteAllText(Path.Combine(folder, "HandyTranslate-Setup-1.3.1-dotnet10.exe"), "new");
            updater.RemoveOld(current);
            check(Directory.GetFiles(folder).Select(Path.GetFileName).Order(StringComparer.Ordinal).SequenceEqual(new[] { "HandyTranslate-Setup-1.3.1-dotnet10.exe", "HandyTranslate-Setup-1.3.1.exe" }),
                "installers for the running version or older are removed on start");
            File.Delete(Path.Combine(folder, "HandyTranslate-Setup-1.3.1-dotnet10.exe"));

            // The controller runs check and download as one step and ends ready with the verified file.
            File.Delete(Path.Combine(folder, "HandyTranslate-Setup-1.3.1.exe"));
            feed.Routes["/setup.exe"] = (200, installer);
            Answer(Release("v1.3.1", feed.Url("/setup.exe"), installer));
            var controller = new UpdateController(updater, current);
            var phases = new List<UpdateController.Phase>();
            controller.Changed += () => { lock (phases) phases.Add(controller.State); };
            var first = controller.CheckAsync();
            check(ReferenceEquals(first, controller.CheckAsync()), "a second check while one runs joins it");
            await first;
            check(controller.State == UpdateController.Phase.Ready && controller.Installer is { } file && File.ReadAllBytes(file).SequenceEqual(installer)
                && controller.Status == "新版本 1.3.1 已下载" && phases.First() == UpdateController.Phase.Checking && phases.Contains(UpdateController.Phase.Downloading),
                "a found update is downloaded and then ready to install");
            Answer(Release("v1.3.0", feed.Url("/setup.exe"), installer));
            var latest = new UpdateController(updater, current);
            await latest.CheckAsync();
            check(latest.State == UpdateController.Phase.UpToDate && latest.Status.StartsWith("已是最新版本") && latest.LastChecked != null, "no newer release reads as up to date");
            feed.Routes["/latest"] = (500, Array.Empty<byte>());
            var failing = new UpdateController(updater, current);
            await failing.CheckAsync();
            check(failing.State == UpdateController.Phase.Failed && failing.Status == "检查更新失败：GitHub 返回 HTTP 500" && !failing.Busy, "a failed check says why and can be retried");
            // Offline after a good check: the failed attempt counts as the last check, so the next one waits the full interval.
            var lastGood = latest.LastChecked;
            await Task.Delay(30);
            await latest.CheckAsync();
            check(latest.State == UpdateController.Phase.Failed && latest.LastChecked > lastGood, "a failed check after a good one restarts the wait");
        } finally {
            Directory.Delete(folder, recursive: true);
        }
    }
}
