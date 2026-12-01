// Developer checks for HandyTranslate. They never read the clipboard or change saved settings and history.
//   --self-test                  pure logic and a loopback HTTP round trip
//   --interaction-test [--isolated]  real WPF handlers; isolate to skip the installed OCR component
//   --runtime-test [directory]   RapidOCR download, verification and reuse (downloads ~128 MB)
//   --render-ui <directory>      off-screen screenshots of every window with sample data
internal static class Cli
{
    [STAThread]
    static int Main(string[] args)
    {
        Console.OutputEncoding = new System.Text.UTF8Encoding(false);
        try {
            string? argument = args.Skip(1).FirstOrDefault();
            switch (args.FirstOrDefault()) {
                case "--self-test": return WithTestData(SelfChecks.Run);
                case "--interaction-test" when argument == "--isolated": return WithTestData(InteractionChecks.Run);
                case "--interaction-test": return InteractionChecks.Run();
                case "--runtime-test": return RuntimeChecks.Run(argument);
                case "--render-ui" when argument != null: UiRenders.Render(argument); return 0;
                default: Console.Error.WriteLine("Usage: HandyTranslate.Cli --self-test | --interaction-test [--isolated] | --runtime-test [directory] | --render-ui <directory>"); return 2;
            }
        } catch (Exception e) {
            Console.Error.WriteLine(e.GetType().Name + ": " + e.Message);
            return 1;
        }
    }

    static int WithTestData(Func<int> run)
    {
        var fixture = System.IO.Directory.CreateTempSubdirectory("HandyTranslate-check-");
        var original = HandyTranslate.SettingsStore.DataDirectory;
        try {
            HandyTranslate.SettingsStore.DataDirectory = fixture.FullName;
            HandyTranslate.SettingsStore.Save(new HandyTranslate.AppSettings());
            System.IO.File.WriteAllText(System.IO.Path.Combine(fixture.FullName, "history.json"), "[]");
            return run();
        } finally {
            HandyTranslate.SettingsStore.DataDirectory = original;
            fixture.Delete(recursive: true);
        }
    }
}
