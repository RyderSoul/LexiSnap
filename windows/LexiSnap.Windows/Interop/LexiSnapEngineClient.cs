using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using LexiSnap.Windows.Models;

namespace LexiSnap.Windows.Interop
{
    public sealed class LexiSnapEngineClient : IDisposable
    {
        private readonly LexiSnapEngineSafeHandle _handle;

        internal static readonly JsonSerializerOptions JsonOptions = new()
        {
            PropertyNameCaseInsensitive = false
        };

        public static string DefaultDataDirectory
        {
            get
            {
                var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
                if (string.IsNullOrWhiteSpace(appData))
                {
                    appData = AppContext.BaseDirectory;
                }
                return Path.Combine(appData, "LexiSnap");
            }
        }

        public LexiSnapEngineClient(string? dataDir = null, string? bundledSampleDb = null)
        {
            var targetDir = string.IsNullOrWhiteSpace(dataDir) ? DefaultDataDirectory : dataDir;
            Directory.CreateDirectory(targetDir);

            var rawHandle = LexiSnapCoreNative.lexisnap_engine_new(targetDir, bundledSampleDb);
            if (rawHandle is null || rawHandle.IsInvalid)
            {
                rawHandle?.Dispose();
                throw new LexiSnapCoreException("无法初始化 LexiSnap Rust 核心引擎 (lexisnap_engine_new returned null)。");
            }
            _handle = rawHandle;
        }

        public void Dispose()
        {
            _handle.Dispose();
        }

        private LexiSnapEngineSafeHandle EnsureHandle()
        {
            if (_handle.IsClosed || _handle.IsInvalid)
            {
                throw new ObjectDisposedException(nameof(LexiSnapEngineClient));
            }
            return _handle;
        }

        internal static T DecodeEnvelope<T>(IntPtr rawPtr)
        {
            if (rawPtr == IntPtr.Zero)
            {
                throw new LexiSnapCoreException("核心引擎返回了空指针。");
            }

            string? json;
            try
            {
                json = Marshal.PtrToStringUTF8(rawPtr);
            }
            finally
            {
                LexiSnapCoreNative.lexisnap_string_free(rawPtr);
            }

            if (string.IsNullOrEmpty(json))
            {
                throw new LexiSnapCoreException("核心引擎返回了空 UTF-8 响应。");
            }

            FfiEnvelope<T>? envelope;
            try
            {
                envelope = JsonSerializer.Deserialize<FfiEnvelope<T>>(json, JsonOptions);
            }
            catch (Exception ex)
            {
                // Avoid echoing raw JSON so API keys cannot leak into logs or error toasts.
                throw new LexiSnapCoreException($"解析核心引擎响应失败：{ex.Message}", ex);
            }

            if (envelope is null)
            {
                throw new LexiSnapCoreException("核心引擎 JSON 封包为空。");
            }

            if (envelope.Ok && envelope.Data is not null)
            {
                return envelope.Data;
            }

            throw new LexiSnapCoreException(envelope.Error ?? "核心引擎返回未知错误。");
        }

        public LocalLookupResponse LookupLocal(string query, string? sourceApp = null)
        {
            var handle = EnsureHandle();
            var ptr = LexiSnapCoreNative.lexisnap_lookup_local(handle, query ?? string.Empty, sourceApp);
            return DecodeEnvelope<LocalLookupResponse>(ptr);
        }

        public AppSettings GetSettings()
        {
            var handle = EnsureHandle();
            var ptr = LexiSnapCoreNative.lexisnap_get_settings(handle);
            return DecodeEnvelope<AppSettings>(ptr);
        }

        public void SaveSettings(AppSettings settings)
        {
            var handle = EnsureHandle();
            var json = JsonSerializer.Serialize(settings, JsonOptions);
            var ptr = LexiSnapCoreNative.lexisnap_save_settings(handle, json);
            _ = DecodeEnvelope<bool>(ptr);
        }

        public DictionaryStatus GetDictionaryStatus()
        {
            var handle = EnsureHandle();
            var ptr = LexiSnapCoreNative.lexisnap_dictionary_status(handle);
            return DecodeEnvelope<DictionaryStatus>(ptr);
        }

        public VocabSummary GetVocabSummary()
        {
            var handle = EnsureHandle();
            var ptr = LexiSnapCoreNative.lexisnap_vocab_summary(handle);
            return DecodeEnvelope<VocabSummary>(ptr);
        }

        public List<LookupHistoryEntry> GetTopHistory(int limit = 20)
        {
            var handle = EnsureHandle();
            var clamped = (uint)Math.Max(1, limit);
            var ptr = LexiSnapCoreNative.lexisnap_top_history(handle, clamped);
            return DecodeEnvelope<List<LookupHistoryEntry>>(ptr);
        }

        public AddInboxResult AddToVocabInbox(string source, string term, string meaning, string? date = null)
        {
            var handle = EnsureHandle();
            var payload = new AddInboxPayload
            {
                Date = date,
                Source = source,
                Term = term,
                Meaning = meaning
            };
            var json = JsonSerializer.Serialize(payload, JsonOptions);
            var ptr = LexiSnapCoreNative.lexisnap_add_to_vocab_inbox(handle, json);
            return DecodeEnvelope<AddInboxResult>(ptr);
        }

        public AIRequestSpec BuildAIRequest(
            string query,
            AIMode mode,
            string? contextHint = null,
            AppSettings? settingsOverride = null)
        {
            var handle = EnsureHandle();
            var payload = new BuildAIRequestPayload
            {
                Query = query,
                Mode = mode,
                ContextHint = contextHint,
                SettingsOverride = settingsOverride
            };
            var json = JsonSerializer.Serialize(payload, JsonOptions);
            var ptr = LexiSnapCoreNative.lexisnap_build_ai_request(handle, json);
            return DecodeEnvelope<AIRequestSpec>(ptr);
        }
    }
}
