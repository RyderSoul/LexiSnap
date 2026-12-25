using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using LexiSnap.Windows.Interop;
using LexiSnap.Windows.Models;

namespace LexiSnap.Windows
{
    public static class Program
    {
        private const uint ATTACH_PARENT_PROCESS = 0xFFFFFFFF;

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool AttachConsole(uint dwProcessId);

        [STAThread]
        public static int Main(string[] args)
        {
            if (args.Any(a => string.Equals(a, "--smoke-test", StringComparison.OrdinalIgnoreCase)))
            {
                return RunSmokeTest();
            }

            var app = new App();
            app.InitializeComponent();
            return app.Run();
        }

        private static int RunSmokeTest()
        {
            if (!Console.IsOutputRedirected && !Console.IsErrorRedirected)
            {
                _ = AttachConsole(ATTACH_PARENT_PROCESS);
            }

            try
            {
                Console.OutputEncoding = Encoding.UTF8;
            }
            catch
            {
                // Ignore if console handle cannot change code page.
            }

            string tmpDir = Path.Combine(Path.GetTempPath(), $"lexisnap_win_smoke_{Guid.NewGuid():N}");
            try
            {
                Directory.CreateDirectory(tmpDir);

                // Strictly resolve bundled sample DB from AppContext.BaseDirectory only (never repo CWD).
                string? sampleDb = ResolveStrictBundledSampleDb();
                if (string.IsNullOrWhiteSpace(sampleDb) || !File.Exists(sampleDb))
                {
                    Console.Error.WriteLine($"[SmokeTest] FAILED: sample_ecdict.sqlite not found under BaseDir={AppContext.BaseDirectory}");
                    Console.Error.Flush();
                    return 1;
                }

                using var engine = new LexiSnapEngineClient(tmpDir, sampleDb);

                // Point VOCAB.md to an isolated temp path so real user files are never touched.
                var settings = engine.GetSettings();
                settings.VocabFilePath = Path.Combine(tmpDir, "smoke_vocab.md");
                engine.SaveSettings(settings);

                var status = engine.GetDictionaryStatus();
                if (!status.Available || status.EntryCount == 0)
                {
                    Console.Error.WriteLine($"[SmokeTest] FAILED: dictionary unavailable (sampleDb={sampleDb})");
                    Console.Error.Flush();
                    return 1;
                }

                var enLookup = engine.LookupLocal("adopted", "SmokeTest");
                if (enLookup.Dictionary is null
                    || !string.Equals(enLookup.Dictionary.Lemma, "adopt", StringComparison.OrdinalIgnoreCase))
                {
                    Console.Error.WriteLine(
                        $"[SmokeTest] FAILED: expected adopted->adopt, got lemma='{enLookup.Dictionary?.Lemma ?? "null"}'");
                    Console.Error.Flush();
                    return 1;
                }

                var zhLookup = engine.LookupLocal("采纳", "SmokeTest");
                bool hasAdoptReverse = zhLookup.ReverseDictionary?.Entries.Any(
                    entry => string.Equals(entry.Word, "adopt", StringComparison.OrdinalIgnoreCase)) == true;
                if (!hasAdoptReverse)
                {
                    Console.Error.WriteLine("[SmokeTest] FAILED: expected reverse lookup 采纳->adopt");
                    Console.Error.Flush();
                    return 1;
                }

                // Verify incremental UTF-8 SSE parser across split multi-byte Chinese bytes.
                using var sseParser = new RustSseParser();
                byte[] sseBytes = Encoding.UTF8.GetBytes("data: {\"choices\":[{\"delta\":{\"content\":\"采纳\"}}]}\n\ndata: [DONE]\n\n");
                int cjkStart = Array.IndexOf(sseBytes, (byte)0xE9);
                int split = cjkStart > 0 ? cjkStart + 2 : Math.Min(41, sseBytes.Length - 1);
                var ev1 = sseParser.FeedBytes(sseBytes.AsSpan(0, split));
                var ev2 = sseParser.FeedBytes(sseBytes.AsSpan(split));
                var ev3 = sseParser.Finish();
                var allEvents = ev1.Concat(ev2).Concat(ev3).ToList();
                bool sseOk = allEvents.Any(ev => ev.Type == SseEventType.Delta && ev.Text.Contains("采纳", StringComparison.Ordinal))
                    && allEvents.Any(ev => ev.Type == SseEventType.Done);
                if (!sseOk)
                {
                    Console.Error.WriteLine("[SmokeTest] FAILED: Rust SSE parser UTF-8 split check failed");
                    Console.Error.Flush();
                    return 1;
                }

                Console.WriteLine(
                    $"[SmokeTest] OK | dict={status.EntryCount} entries | adopted->{enLookup.Dictionary.Lemma} ({enLookup.Dictionary.ElapsedMicros}us) | 采纳->adopt ({zhLookup.ReverseDictionary?.ElapsedMicros ?? 0}us) | sse=ok");
                Console.Out.Flush();
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[SmokeTest] FAILED: {ex}");
                Console.Error.Flush();
                return 1;
            }
            finally
            {
                try
                {
                    if (Directory.Exists(tmpDir))
                    {
                        Directory.Delete(tmpDir, recursive: true);
                    }
                }
                catch
                {
                    // Best-effort cleanup.
                }
            }
        }

        internal static string? ResolveStrictBundledSampleDb()
        {
            var baseDir = AppContext.BaseDirectory;
            var candidates = new[]
            {
                Path.Combine(baseDir, "Resources", "sample_ecdict.sqlite"),
                Path.Combine(baseDir, "sample_ecdict.sqlite")
            };

            return candidates.FirstOrDefault(File.Exists);
        }
    }
}
