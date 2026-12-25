using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using LexiSnap.Windows.Interop;
using LexiSnap.Windows.Models;

namespace LexiSnap.Windows.Services
{
    public sealed class AIStreamService : IDisposable
    {
        private readonly HttpClient _httpClient;
        private readonly bool _ownsClient;

        public AIStreamService(HttpClient? httpClient = null)
        {
            if (httpClient is not null)
            {
                _httpClient = httpClient;
                _ownsClient = false;
            }
            else
            {
                var handler = new HttpClientHandler
                {
                    UseProxy = true,
                    UseDefaultCredentials = false
                };
                _httpClient = new HttpClient(handler)
                {
                    Timeout = Timeout.InfiniteTimeSpan
                };
                _ownsClient = true;
            }
        }

        public void Dispose()
        {
            if (_ownsClient)
            {
                _httpClient.Dispose();
            }
        }

        public async IAsyncEnumerable<SseEvent> StreamAsync(
            AIRequestSpec spec,
            [EnumeratorCancellation] CancellationToken cancellationToken = default)
        {
            if (!Uri.TryCreate(spec.Url, UriKind.Absolute, out var uri))
            {
                throw new LexiSnapCoreException($"无效的 AI 网关地址：{spec.Url}");
            }

            using var request = new HttpRequestMessage(HttpMethod.Post, uri);
            request.Content = new StringContent(spec.BodyJson, Encoding.UTF8, "application/json");

            foreach (var pair in spec.Headers)
            {
                if (pair.Count != 2)
                {
                    continue;
                }
                var headerName = pair[0];
                var headerValue = pair[1];
                if (string.Equals(headerName, "Content-Type", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                request.Headers.TryAddWithoutValidation(headerName, headerValue);
            }

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(60));

            using var response = await _httpClient.SendAsync(
                request,
                HttpCompletionOption.ResponseHeadersRead,
                timeoutCts.Token).ConfigureAwait(false);

            using var parser = new RustSseParser();

            if (!response.IsSuccessStatusCode)
            {
                var statusCode = (int)response.StatusCode;
                var errorBytes = await ReadBoundedBytesAsync(response.Content, 16_384, timeoutCts.Token).ConfigureAwait(false);
                var parsedError = TryExtractErrorMessage(parser, errorBytes);
                throw new LexiSnapCoreException($"HTTP {statusCode}：{parsedError}");
            }

            await using var responseStream = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
            var buffer = new byte[4096];
            var receivedValidContent = false;
            var sawDone = false;
            const int MaxStreamChars = 65_536;
            int totalChars = 0;

            while (true)
            {
                cancellationToken.ThrowIfCancellationRequested();

                int bytesRead;
                using (var chunkIdleCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken))
                {
                    chunkIdleCts.CancelAfter(TimeSpan.FromSeconds(30));
                    try
                    {
                        bytesRead = await responseStream.ReadAsync(
                            buffer.AsMemory(0, buffer.Length),
                            chunkIdleCts.Token).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
                    {
                        throw new LexiSnapCoreException("AI 流式响应超时（超过 30 秒未收到新数据）。");
                    }
                }

                if (bytesRead <= 0)
                {
                    break;
                }

                var events = parser.FeedBytes(buffer.AsSpan(0, bytesRead));
                foreach (var ev in events)
                {
                    switch (ev.Type)
                    {
                        case SseEventType.Delta:
                        case SseEventType.Reasoning:
                            receivedValidContent = true;
                            totalChars += ev.Text.Length;
                            if (totalChars > MaxStreamChars)
                            {
                                yield return new SseEvent
                                {
                                    Type = SseEventType.Delta,
                                    Text = "\n\n[输出超过 65,536 字符上限，已自动截断]"
                                };
                                yield return new SseEvent { Type = SseEventType.Done };
                                yield break;
                            }
                            yield return ev;
                            break;
                        case SseEventType.Done:
                            sawDone = true;
                            if (!receivedValidContent)
                            {
                                throw new LexiSnapCoreException("网关返回了空响应（未包含模型输出内容）。");
                            }
                            yield return ev;
                            yield break;
                        case SseEventType.Error:
                            throw new LexiSnapCoreException(string.IsNullOrWhiteSpace(ev.Message) ? "上游返回错误" : ev.Message);
                    }
                }
            }

            var trailing = parser.Finish();
            foreach (var ev in trailing)
            {
                switch (ev.Type)
                {
                    case SseEventType.Delta:
                    case SseEventType.Reasoning:
                        receivedValidContent = true;
                        yield return ev;
                        break;
                    case SseEventType.Done:
                        sawDone = true;
                        yield return ev;
                        break;
                    case SseEventType.Error:
                        throw new LexiSnapCoreException(string.IsNullOrWhiteSpace(ev.Message) ? "上游返回错误" : ev.Message);
                }
            }

            if (!receivedValidContent && !sawDone)
            {
                throw new LexiSnapCoreException("网关返回 HTTP 200 但未包含有效 SSE 流事件，请检查 Base URL 是否兼容 OpenAI Chat Completions 接口。");
            }
        }

        public async Task<(bool Ok, string Message)> TestConnectionAsync(
            LexiSnapEngineClient engine,
            AppSettings? draftSettings = null,
            CancellationToken cancellationToken = default)
        {
            try
            {
                var spec = engine.BuildAIRequest(
                    query: "Hello",
                    mode: AIMode.Translate,
                    contextHint: null,
                    settingsOverride: draftSettings);

                var output = new StringBuilder();
                var reasoning = new StringBuilder();

                await foreach (var ev in StreamAsync(spec, cancellationToken).ConfigureAwait(false))
                {
                    if (ev.Type == SseEventType.Delta)
                    {
                        output.Append(ev.Text);
                        if (output.Length >= 40)
                        {
                            return (true, $"连接成功：{output}...");
                        }
                    }
                    else if (ev.Type == SseEventType.Reasoning)
                    {
                        reasoning.Append(ev.Text);
                        if (reasoning.Length >= 60)
                        {
                            return (true, "连接成功（已收到推理流）");
                        }
                    }
                }

                if (output.Length > 0)
                {
                    return (true, $"连接成功：{output}");
                }
                if (reasoning.Length > 0)
                {
                    return (true, "连接成功（网关已返回推理流）");
                }
                return (false, "网关未返回有效模型输出内容，请检查模型名称与 Base URL。");
            }
            catch (OperationCanceledException)
            {
                return (false, "连接测试已取消或超时。");
            }
            catch (Exception ex)
            {
                return (false, ex.Message);
            }
        }

        public static string NormalizeModelsUrl(string rawBaseUrl)
        {
            var trimmed = (rawBaseUrl ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(trimmed))
            {
                return "https://api.openai.com/v1/models";
            }

            string withScheme;
            if (trimmed.Contains("://", StringComparison.Ordinal))
            {
                withScheme = trimmed;
            }
            else
            {
                var lower = trimmed.ToLowerInvariant();
                var isLocal = lower.StartsWith("localhost", StringComparison.Ordinal)
                    || lower.StartsWith("127.0.0.1", StringComparison.Ordinal)
                    || lower.StartsWith("0.0.0.0", StringComparison.Ordinal)
                    || lower.StartsWith("[::1]", StringComparison.Ordinal)
                    || lower.StartsWith("::1", StringComparison.Ordinal);
                withScheme = (isLocal ? "http://" : "https://") + trimmed;
            }

            var suffixIdx = withScheme.IndexOfAny(new[] { '?', '#' });
            var basePart = suffixIdx >= 0 ? withScheme[..suffixIdx] : withScheme;
            var suffix = suffixIdx >= 0 ? withScheme[suffixIdx..] : string.Empty;

            var cleaned = basePart.TrimEnd('/');
            const string chatSuffix = "/chat/completions";
            if (cleaned.EndsWith(chatSuffix, StringComparison.OrdinalIgnoreCase))
            {
                cleaned = cleaned[..^chatSuffix.Length];
            }
            if (cleaned.EndsWith("/models", StringComparison.OrdinalIgnoreCase))
            {
                return cleaned + suffix;
            }

            var schemeIdx = cleaned.IndexOf("://", StringComparison.Ordinal);
            if (schemeIdx >= 0)
            {
                var afterScheme = cleaned[(schemeIdx + 3)..];
                if (!afterScheme.Contains('/'))
                {
                    return $"{cleaned}/v1/models{suffix}";
                }
            }

            return $"{cleaned}/models{suffix}";
        }

        public async Task<(bool Ok, List<string> Models, string Error)> FetchAvailableModelsAsync(
            string baseUrl,
            string apiKey,
            CancellationToken cancellationToken = default)
        {
            var urlString = NormalizeModelsUrl(baseUrl);
            if (!Uri.TryCreate(urlString, UriKind.Absolute, out var uri))
            {
                return (false, new List<string>(), $"无效的网关地址：{urlString}");
            }

            using var request = new HttpRequestMessage(HttpMethod.Get, uri);
            request.Headers.TryAddWithoutValidation("Accept", "application/json");

            var cleanKey = (apiKey ?? string.Empty).Trim();
            while (cleanKey.StartsWith("bearer ", StringComparison.OrdinalIgnoreCase))
            {
                cleanKey = cleanKey[7..].Trim();
            }
            if (!string.IsNullOrEmpty(cleanKey))
            {
                request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {cleanKey}");
            }

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(15));

            try
            {
                using var response = await _httpClient.SendAsync(request, timeoutCts.Token).ConfigureAwait(false);
                var body = await response.Content.ReadAsStringAsync(timeoutCts.Token).ConfigureAwait(false);

                if (!response.IsSuccessStatusCode)
                {
                    var detail = ExtractJsonError(body) ?? "无法获取模型列表";
                    return (false, new List<string>(), $"HTTP {(int)response.StatusCode}：{detail}");
                }

                using var doc = JsonDocument.Parse(body);
                var root = doc.RootElement;
                var ids = new List<string>();

                if (root.TryGetProperty("data", out var dataProp) && dataProp.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in dataProp.EnumerateArray())
                    {
                        if (item.TryGetProperty("id", out var idProp) && idProp.ValueKind == JsonValueKind.String)
                        {
                            var id = idProp.GetString()?.Trim();
                            if (!string.IsNullOrEmpty(id))
                            {
                                ids.Add(id);
                            }
                        }
                    }
                }
                else if (root.TryGetProperty("models", out var modelsProp) && modelsProp.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in modelsProp.EnumerateArray())
                    {
                        string? name = null;
                        if (item.TryGetProperty("name", out var nProp) && nProp.ValueKind == JsonValueKind.String)
                        {
                            name = nProp.GetString();
                        }
                        else if (item.TryGetProperty("id", out var idProp) && idProp.ValueKind == JsonValueKind.String)
                        {
                            name = idProp.GetString();
                        }
                        if (!string.IsNullOrWhiteSpace(name))
                        {
                            ids.Add(name.Trim());
                        }
                    }
                }

                var unique = ids
                    .Distinct(StringComparer.Ordinal)
                    .OrderBy(x => x, StringComparer.OrdinalIgnoreCase)
                    .ToList();

                if (unique.Count == 0)
                {
                    return (false, new List<string>(), "上游接口未返回任何可用模型。");
                }
                return (true, unique, string.Empty);
            }
            catch (OperationCanceledException)
            {
                return (false, new List<string>(), "获取模型列表超时。");
            }
            catch (Exception ex)
            {
                return (false, new List<string>(), ex.Message);
            }
        }

        private static async Task<byte[]> ReadBoundedBytesAsync(HttpContent content, int maxBytes, CancellationToken ct)
        {
            await using var stream = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            using var ms = new MemoryStream();
            var buf = new byte[2048];
            while (ms.Length < maxBytes)
            {
                var toRead = (int)Math.Min(buf.Length, maxBytes - ms.Length);
                var read = await stream.ReadAsync(buf.AsMemory(0, toRead), ct).ConfigureAwait(false);
                if (read <= 0)
                {
                    break;
                }
                ms.Write(buf, 0, read);
            }
            return ms.ToArray();
        }

        private static string TryExtractErrorMessage(RustSseParser parser, byte[] errorBytes)
        {
            try
            {
                var events = parser.FeedBytes(errorBytes);
                events.AddRange(parser.Finish());
                var err = events.FirstOrDefault(e => e.Type == SseEventType.Error && !string.IsNullOrWhiteSpace(e.Message));
                if (err is not null)
                {
                    return err.Message;
                }
            }
            catch
            {
                // Fall back to raw text snippet below.
            }

            var text = Encoding.UTF8.GetString(errorBytes).Trim();
            var jsonErr = ExtractJsonError(text);
            if (!string.IsNullOrWhiteSpace(jsonErr))
            {
                return jsonErr;
            }
            if (string.IsNullOrEmpty(text))
            {
                return "请求被拒绝";
            }
            return text.Length > 200 ? text[..200] : text;
        }

        private static string? ExtractJsonError(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
            {
                return null;
            }
            try
            {
                using var doc = JsonDocument.Parse(raw);
                var root = doc.RootElement;
                if (root.TryGetProperty("error", out var errProp))
                {
                    if (errProp.ValueKind == JsonValueKind.Object
                        && errProp.TryGetProperty("message", out var msgProp)
                        && msgProp.ValueKind == JsonValueKind.String)
                    {
                        return msgProp.GetString();
                    }
                    if (errProp.ValueKind == JsonValueKind.String)
                    {
                        return errProp.GetString();
                    }
                }
                if (root.TryGetProperty("message", out var topMsg) && topMsg.ValueKind == JsonValueKind.String)
                {
                    return topMsg.GetString();
                }
            }
            catch
            {
                // Not valid JSON.
            }
            return null;
        }
    }
}
