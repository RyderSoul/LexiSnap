using System;
using System.Collections.Generic;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace LexiSnap.Windows.Models
{
    public sealed class LexiSnapCoreException : Exception
    {
        public LexiSnapCoreException(string message) : base(message) { }
        public LexiSnapCoreException(string message, Exception inner) : base(message, inner) { }
    }

    public sealed class FfiEnvelope<T>
    {
        [JsonPropertyName("ok")]
        public bool Ok { get; set; }

        [JsonPropertyName("data")]
        public T? Data { get; set; }

        [JsonPropertyName("error")]
        public string? Error { get; set; }
    }

    public sealed class DictionaryEntry
    {
        [JsonPropertyName("word")]
        public string Word { get; set; } = string.Empty;

        [JsonPropertyName("phonetic")]
        public string Phonetic { get; set; } = string.Empty;

        [JsonPropertyName("definition")]
        public string Definition { get; set; } = string.Empty;

        [JsonPropertyName("translation")]
        public string Translation { get; set; } = string.Empty;

        [JsonPropertyName("concise_translation")]
        public List<string> ConciseTranslation { get; set; } = new();

        [JsonPropertyName("pos")]
        public string Pos { get; set; } = string.Empty;

        [JsonPropertyName("collins")]
        public int Collins { get; set; }

        [JsonPropertyName("oxford")]
        public bool Oxford { get; set; }

        [JsonPropertyName("tags")]
        public List<string> Tags { get; set; } = new();

        [JsonPropertyName("bnc")]
        public int Bnc { get; set; }

        [JsonPropertyName("frq")]
        public int Frq { get; set; }

        [JsonPropertyName("exchange")]
        public string Exchange { get; set; } = string.Empty;

        [JsonPropertyName("exchange_summary")]
        public List<string> ExchangeSummary { get; set; } = new();

        [JsonIgnore]
        public string DisplayTranslation =>
            ConciseTranslation.Count > 0
                ? string.Join("；", ConciseTranslation)
                : Translation.Replace("\\n", "；").Replace("\n", "；").Trim();
    }

    public sealed class DictionaryLookupResult
    {
        [JsonPropertyName("query")]
        public string Query { get; set; } = string.Empty;

        [JsonPropertyName("matched_word")]
        public string MatchedWord { get; set; } = string.Empty;

        [JsonPropertyName("lemma")]
        public string? Lemma { get; set; }

        [JsonPropertyName("entry")]
        public DictionaryEntry Entry { get; set; } = new();

        [JsonPropertyName("base_entry")]
        public DictionaryEntry? BaseEntry { get; set; }

        [JsonPropertyName("elapsed_micros")]
        public ulong ElapsedMicros { get; set; }

        [JsonIgnore]
        public DictionaryEntry PrimaryEntry => BaseEntry ?? Entry;
    }

    public sealed class ReverseLookupResult
    {
        [JsonPropertyName("query")]
        public string Query { get; set; } = string.Empty;

        [JsonPropertyName("entries")]
        public List<DictionaryEntry> Entries { get; set; } = new();

        [JsonPropertyName("elapsed_micros")]
        public ulong ElapsedMicros { get; set; }
    }

    [JsonConverter(typeof(VocabTierJsonConverter))]
    public enum VocabTier
    {
        Guessing = 1,
        Recognize = 2,
        Active = 3,
        Mastered = 4
    }

    public sealed class VocabTierJsonConverter : JsonConverter<VocabTier>
    {
        public override VocabTier Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            var value = reader.GetString();
            return value switch
            {
                "guessing" => VocabTier.Guessing,
                "recognize" => VocabTier.Recognize,
                "active" => VocabTier.Active,
                "mastered" => VocabTier.Mastered,
                _ => VocabTier.Guessing
            };
        }

        public override void Write(Utf8JsonWriter writer, VocabTier value, JsonSerializerOptions options)
        {
            var str = value switch
            {
                VocabTier.Guessing => "guessing",
                VocabTier.Recognize => "recognize",
                VocabTier.Active => "active",
                VocabTier.Mastered => "mastered",
                _ => "guessing"
            };
            writer.WriteStringValue(str);
        }
    }

    public sealed class ConfusableEntry
    {
        [JsonPropertyName("word")]
        public string Word { get; set; } = string.Empty;

        [JsonPropertyName("real_meaning")]
        public string RealMeaning { get; set; } = string.Empty;

        [JsonPropertyName("confused_with")]
        public string ConfusedWith { get; set; } = string.Empty;

        [JsonPropertyName("distinction")]
        public string Distinction { get; set; } = string.Empty;

        [JsonPropertyName("status")]
        public string Status { get; set; } = string.Empty;
    }

    public sealed class TrackedWordEntry
    {
        [JsonPropertyName("raw_term")]
        public string RawTerm { get; set; } = string.Empty;

        [JsonPropertyName("keys")]
        public List<string> Keys { get; set; } = new();

        [JsonPropertyName("meaning")]
        public string Meaning { get; set; } = string.Empty;

        [JsonPropertyName("category")]
        public string Category { get; set; } = string.Empty;

        [JsonPropertyName("note")]
        public string Note { get; set; } = string.Empty;

        [JsonPropertyName("tier")]
        public VocabTier Tier { get; set; } = VocabTier.Guessing;

        [JsonPropertyName("tier_badge")]
        public string TierBadge { get; set; } = string.Empty;

        [JsonPropertyName("last_seen")]
        public string LastSeen { get; set; } = string.Empty;

        [JsonPropertyName("next_review")]
        public string NextReview { get; set; } = string.Empty;
    }

    public sealed class VocabMatch
    {
        [JsonPropertyName("confusable")]
        public ConfusableEntry? Confusable { get; set; }

        [JsonPropertyName("tracked")]
        public TrackedWordEntry? Tracked { get; set; }

        [JsonPropertyName("in_inbox")]
        public bool InInbox { get; set; }

        [JsonPropertyName("vocab_file_available")]
        public bool VocabFileAvailable { get; set; }
    }

    public sealed class VocabSummary
    {
        [JsonPropertyName("available")]
        public bool Available { get; set; }

        [JsonPropertyName("path")]
        public string Path { get; set; } = string.Empty;

        [JsonPropertyName("confusable_count")]
        public int ConfusableCount { get; set; }

        [JsonPropertyName("tracked_count")]
        public int TrackedCount { get; set; }

        [JsonPropertyName("tier1_count")]
        public int Tier1Count { get; set; }

        [JsonPropertyName("tier2_count")]
        public int Tier2Count { get; set; }

        [JsonPropertyName("tier3_count")]
        public int Tier3Count { get; set; }

        [JsonPropertyName("tier4_count")]
        public int Tier4Count { get; set; }

        [JsonPropertyName("inbox_count")]
        public int InboxCount { get; set; }
    }

    [JsonConverter(typeof(AddInboxStatusJsonConverter))]
    public enum AddInboxStatus
    {
        Added,
        AlreadyExists,
        FileNotFound,
        SectionNotFound,
        Error
    }

    public sealed class AddInboxStatusJsonConverter : JsonConverter<AddInboxStatus>
    {
        public override AddInboxStatus Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            return reader.GetString() switch
            {
                "added" => AddInboxStatus.Added,
                "already_exists" => AddInboxStatus.AlreadyExists,
                "file_not_found" => AddInboxStatus.FileNotFound,
                "section_not_found" => AddInboxStatus.SectionNotFound,
                _ => AddInboxStatus.Error
            };
        }

        public override void Write(Utf8JsonWriter writer, AddInboxStatus value, JsonSerializerOptions options)
        {
            var str = value switch
            {
                AddInboxStatus.Added => "added",
                AddInboxStatus.AlreadyExists => "already_exists",
                AddInboxStatus.FileNotFound => "file_not_found",
                AddInboxStatus.SectionNotFound => "section_not_found",
                _ => "error"
            };
            writer.WriteStringValue(str);
        }
    }

    public sealed class AddInboxResult
    {
        [JsonPropertyName("status")]
        public AddInboxStatus Status { get; set; }

        [JsonPropertyName("message")]
        public string Message { get; set; } = string.Empty;

        [JsonPropertyName("appended_line")]
        public string? AppendedLine { get; set; }
    }

    [JsonConverter(typeof(AIModeJsonConverter))]
    public enum AIMode
    {
        ExplainWordPlain,
        Translate,
        Polish,
        Summarize,
        ExplainSentencePlain,
        ExplainError
    }

    public static class AIModeExtensions
    {
        public static string DisplayName(this AIMode mode) => mode switch
        {
            AIMode.ExplainWordPlain => "词典精解",
            AIMode.Translate => "翻译",
            AIMode.Polish => "润色",
            AIMode.Summarize => "总结",
            AIMode.ExplainSentencePlain => "句法拆解",
            AIMode.ExplainError => "代码/报错",
            _ => "翻译"
        };

        public static string WireValue(this AIMode mode) => mode switch
        {
            AIMode.ExplainWordPlain => "explain_word_plain",
            AIMode.Translate => "translate",
            AIMode.Polish => "polish",
            AIMode.Summarize => "summarize",
            AIMode.ExplainSentencePlain => "explain_sentence_plain",
            AIMode.ExplainError => "explain_error",
            _ => "translate"
        };
    }

    public sealed class AIModeJsonConverter : JsonConverter<AIMode>
    {
        public override AIMode Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            return reader.GetString() switch
            {
                "explain_word_plain" => AIMode.ExplainWordPlain,
                "translate" => AIMode.Translate,
                "polish" => AIMode.Polish,
                "summarize" => AIMode.Summarize,
                "explain_sentence_plain" => AIMode.ExplainSentencePlain,
                "explain_error" => AIMode.ExplainError,
                _ => AIMode.Translate
            };
        }

        public override void Write(Utf8JsonWriter writer, AIMode value, JsonSerializerOptions options)
        {
            writer.WriteStringValue(value.WireValue());
        }
    }

    [JsonConverter(typeof(RouteKindJsonConverter))]
    public enum RouteKind
    {
        LocalThenAi,
        AiDirect
    }

    public sealed class RouteKindJsonConverter : JsonConverter<RouteKind>
    {
        public override RouteKind Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            return reader.GetString() switch
            {
                "local_then_ai" => RouteKind.LocalThenAi,
                "ai_direct" => RouteKind.AiDirect,
                _ => RouteKind.AiDirect
            };
        }

        public override void Write(Utf8JsonWriter writer, RouteKind value, JsonSerializerOptions options)
        {
            writer.WriteStringValue(value == RouteKind.LocalThenAi ? "local_then_ai" : "ai_direct");
        }
    }

    public sealed class QueryRoute
    {
        [JsonPropertyName("kind")]
        public RouteKind Kind { get; set; }

        [JsonPropertyName("default_ai_mode")]
        public AIMode DefaultAIMode { get; set; }

        [JsonPropertyName("normalized_query")]
        public string NormalizedQuery { get; set; } = string.Empty;

        [JsonPropertyName("is_chinese")]
        public bool IsChinese { get; set; }

        [JsonPropertyName("word_count")]
        public int WordCount { get; set; }
    }

    public sealed class AppSettings
    {
        [JsonPropertyName("api_base_url")]
        public string ApiBaseUrl { get; set; } = "https://api.openai.com/v1";

        [JsonPropertyName("api_key")]
        public string ApiKey { get; set; } = string.Empty;

        [JsonPropertyName("model")]
        public string Model { get; set; } = "gpt-4o-mini";

        [JsonPropertyName("custom_prompt")]
        public string CustomPrompt { get; set; } = string.Empty;

        [JsonPropertyName("auto_stream_ai_for_words")]
        public bool AutoStreamAIForWords { get; set; } = true;

        [JsonPropertyName("auto_stream_ai_for_ocr")]
        public bool AutoStreamAIForOCR { get; set; } = false;

        [JsonPropertyName("vocab_file_path")]
        public string VocabFilePath { get; set; } = string.Empty;

        [JsonPropertyName("ecdict_db_path")]
        public string EcdictDbPath { get; set; } = string.Empty;

        [JsonPropertyName("speech_voice")]
        public string SpeechVoice { get; set; } = "en-US";

        [JsonPropertyName("speech_rate")]
        public float SpeechRate { get; set; } = 0.48f;

        [JsonPropertyName("hotkey_lookup")]
        public string HotkeyLookup { get; set; } = "alt+d";

        [JsonPropertyName("hotkey_ocr")]
        public string HotkeyOcr { get; set; } = "alt+shift+o";

        [JsonPropertyName("hotkey_quick_input")]
        public string HotkeyQuickInput { get; set; } = "alt+shift+l";

        public AppSettings Clone() => new()
        {
            ApiBaseUrl = ApiBaseUrl,
            ApiKey = ApiKey,
            Model = Model,
            CustomPrompt = CustomPrompt,
            AutoStreamAIForWords = AutoStreamAIForWords,
            AutoStreamAIForOCR = AutoStreamAIForOCR,
            VocabFilePath = VocabFilePath,
            EcdictDbPath = EcdictDbPath,
            SpeechVoice = SpeechVoice,
            SpeechRate = SpeechRate,
            HotkeyLookup = HotkeyLookup,
            HotkeyOcr = HotkeyOcr,
            HotkeyQuickInput = HotkeyQuickInput
        };
    }

    public sealed class LocalLookupResponse
    {
        [JsonPropertyName("query")]
        public string Query { get; set; } = string.Empty;

        [JsonPropertyName("route")]
        public QueryRoute Route { get; set; } = new();

        [JsonPropertyName("dictionary")]
        public DictionaryLookupResult? Dictionary { get; set; }

        [JsonPropertyName("reverse_dictionary")]
        public ReverseLookupResult? ReverseDictionary { get; set; }

        [JsonPropertyName("vocab")]
        public VocabMatch Vocab { get; set; } = new();

        [JsonPropertyName("lookup_count")]
        public uint LookupCount { get; set; }

        [JsonPropertyName("source_app")]
        public string? SourceApp { get; set; }

        [JsonPropertyName("elapsed_micros")]
        public ulong ElapsedMicros { get; set; }

        [JsonPropertyName("dictionary_available")]
        public bool DictionaryAvailable { get; set; }
    }

    public sealed class DictionaryStatus
    {
        [JsonPropertyName("available")]
        public bool Available { get; set; }

        [JsonPropertyName("path")]
        public string Path { get; set; } = string.Empty;

        [JsonPropertyName("entry_count")]
        public ulong EntryCount { get; set; }

        [JsonPropertyName("is_sample")]
        public bool IsSample { get; set; }
    }

    public sealed class AIRequestSpec
    {
        [JsonPropertyName("url")]
        public string Url { get; set; } = string.Empty;

        [JsonPropertyName("headers")]
        public List<List<string>> Headers { get; set; } = new();

        [JsonPropertyName("body_json")]
        public string BodyJson { get; set; } = string.Empty;

        [JsonPropertyName("mode")]
        public AIMode Mode { get; set; }
    }

    public enum SseEventType
    {
        Delta,
        Reasoning,
        Done,
        Error
    }

    [JsonConverter(typeof(SseEventJsonConverter))]
    public sealed class SseEvent
    {
        public SseEventType Type { get; init; }
        public string Text { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
    }

    public sealed class SseEventJsonConverter : JsonConverter<SseEvent>
    {
        public override SseEvent Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            using var doc = JsonDocument.ParseValue(ref reader);
            var root = doc.RootElement;
            var typeStr = root.TryGetProperty("type", out var tProp) ? tProp.GetString() : null;
            return typeStr switch
            {
                "delta" => new SseEvent
                {
                    Type = SseEventType.Delta,
                    Text = root.TryGetProperty("text", out var v) ? (v.GetString() ?? string.Empty) : string.Empty
                },
                "reasoning" => new SseEvent
                {
                    Type = SseEventType.Reasoning,
                    Text = root.TryGetProperty("text", out var v) ? (v.GetString() ?? string.Empty) : string.Empty
                },
                "done" => new SseEvent
                {
                    Type = SseEventType.Done
                },
                "error" => new SseEvent
                {
                    Type = SseEventType.Error,
                    Message = root.TryGetProperty("message", out var v) ? (v.GetString() ?? "Unknown SSE error") : "Unknown SSE error"
                },
                _ => new SseEvent
                {
                    Type = SseEventType.Error,
                    Message = $"Unknown SSE event type: {typeStr ?? "null"}"
                }
            };
        }

        public override void Write(Utf8JsonWriter writer, SseEvent value, JsonSerializerOptions options)
        {
            writer.WriteStartObject();
            switch (value.Type)
            {
                case SseEventType.Delta:
                    writer.WriteString("type", "delta");
                    writer.WriteString("text", value.Text);
                    break;
                case SseEventType.Reasoning:
                    writer.WriteString("type", "reasoning");
                    writer.WriteString("text", value.Text);
                    break;
                case SseEventType.Done:
                    writer.WriteString("type", "done");
                    break;
                default:
                    writer.WriteString("type", "error");
                    writer.WriteString("message", value.Message);
                    break;
            }
            writer.WriteEndObject();
        }
    }

    public sealed class LookupHistoryEntry
    {
        [JsonPropertyName("term")]
        public string Term { get; set; } = string.Empty;

        [JsonPropertyName("count")]
        public uint Count { get; set; }

        [JsonPropertyName("last_looked_up")]
        public string LastLookedUp { get; set; } = string.Empty;
    }

    internal sealed class AddInboxPayload
    {
        [JsonPropertyName("date")]
        public string? Date { get; set; }

        [JsonPropertyName("source")]
        public string Source { get; set; } = string.Empty;

        [JsonPropertyName("term")]
        public string Term { get; set; } = string.Empty;

        [JsonPropertyName("meaning")]
        public string Meaning { get; set; } = string.Empty;
    }

    internal sealed class BuildAIRequestPayload
    {
        [JsonPropertyName("query")]
        public string Query { get; set; } = string.Empty;

        [JsonPropertyName("mode")]
        public AIMode Mode { get; set; }

        [JsonPropertyName("context_hint")]
        public string? ContextHint { get; set; }

        [JsonPropertyName("settings_override")]
        public AppSettings? SettingsOverride { get; set; }
    }
}
