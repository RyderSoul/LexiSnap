using System;
using System.IO;
using System.Linq;
using System.Media;
using System.Threading;
using System.Threading.Tasks;
using Windows.Media.SpeechSynthesis;
using Windows.Storage.Streams;

namespace LexiSnap.Windows.Services
{
    public sealed class SpeechService : IDisposable
    {
        private readonly object _playLock = new();
        private SoundPlayer? _player;
        private MemoryStream? _audioStream;
        private CancellationTokenSource? _cts;
        private bool _disposed;

        public async Task SpeakAsync(string text, string? voiceLanguage = "en-US", float rate = 0.48f)
        {
            var trimmed = (text ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(trimmed) || _disposed)
            {
                return;
            }

            CancellationToken token;
            lock (_playLock)
            {
                StopInternal();
                _cts = new CancellationTokenSource();
                token = _cts.Token;
            }

            try
            {
                using var synth = new SpeechSynthesizer();
                SelectVoice(synth, voiceLanguage, trimmed);

                // Map LexiSnap 0.0..1.0 rate (0.48 default) onto WinRT SpeakingRate (0.5..6.0, 1.0 = normal).
                double winrtRate = Math.Clamp(rate * 2.0, 0.6, 2.0);
                synth.Options.SpeakingRate = winrtRate;

                using var speechStream = await synth.SynthesizeTextToStreamAsync(trimmed);
                if (token.IsCancellationRequested || _disposed)
                {
                    return;
                }

                uint size = (uint)Math.Min(speechStream.Size, int.MaxValue);
                if (size == 0)
                {
                    return;
                }

                var wavBytes = new byte[size];
                using (var reader = new DataReader(speechStream.GetInputStreamAt(0)))
                {
                    await reader.LoadAsync(size);
                    reader.ReadBytes(wavBytes);
                }

                if (token.IsCancellationRequested || _disposed)
                {
                    return;
                }

                lock (_playLock)
                {
                    if (token.IsCancellationRequested || _disposed)
                    {
                        return;
                    }
                    StopPlaybackOnly();
                    _audioStream = new MemoryStream(wavBytes, writable: false);
                    _player = new SoundPlayer(_audioStream);
                    _player.Play();
                }
            }
            catch
            {
                // Ignore audio device / missing voice pack errors cleanly.
            }
        }

        public void Stop()
        {
            lock (_playLock)
            {
                StopInternal();
            }
        }

        private void StopInternal()
        {
            if (_cts is not null)
            {
                try { _cts.Cancel(); } catch { }
                _cts.Dispose();
                _cts = null;
            }
            StopPlaybackOnly();
        }

        private void StopPlaybackOnly()
        {
            if (_player is not null)
            {
                try { _player.Stop(); } catch { }
                _player.Dispose();
                _player = null;
            }
            if (_audioStream is not null)
            {
                _audioStream.Dispose();
                _audioStream = null;
            }
        }

        private static void SelectVoice(SpeechSynthesizer synth, string? preferredLanguage, string text)
        {
            var voices = SpeechSynthesizer.AllVoices;
            if (voices is null || voices.Count == 0)
            {
                return;
            }

            bool hasCjk = text.Any(c => c >= '\u4e00' && c <= '\u9fff');
            string targetLang = !string.IsNullOrWhiteSpace(preferredLanguage)
                ? preferredLanguage.Trim()
                : (hasCjk ? "zh-CN" : "en-US");

            // If speaking English text (e.g. reverse lookup candidate), ensure we don't pick a Chinese voice unless no English voice exists.
            if (!hasCjk && targetLang.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
            {
                targetLang = "en-US";
            }

            var exact = voices.FirstOrDefault(v =>
                string.Equals(v.Language, targetLang, StringComparison.OrdinalIgnoreCase));
            if (exact is not null)
            {
                synth.Voice = exact;
                return;
            }

            var prefix = targetLang.Split('-')[0];
            var byPrefix = voices.FirstOrDefault(v =>
                v.Language.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));
            if (byPrefix is not null)
            {
                synth.Voice = byPrefix;
            }
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            Stop();
        }
    }
}
