using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using LexiSnap.Windows.Models;

namespace LexiSnap.Windows.Interop
{
    public sealed class RustSseParser : IDisposable
    {
        private readonly LexiSnapSseParserSafeHandle _handle;

        public RustSseParser()
        {
            var h = LexiSnapCoreNative.lexisnap_sse_parser_new();
            if (h is null || h.IsInvalid)
            {
                h?.Dispose();
                throw new LexiSnapCoreException("无法创建 Rust SSE 解析器句柄。");
            }
            _handle = h;
        }

        public void Dispose()
        {
            _handle.Dispose();
        }

        private LexiSnapSseParserSafeHandle EnsureHandle()
        {
            if (_handle.IsClosed || _handle.IsInvalid)
            {
                throw new ObjectDisposedException(nameof(RustSseParser));
            }
            return _handle;
        }

        public List<SseEvent> FeedBytes(ReadOnlySpan<byte> data)
        {
            if (data.IsEmpty)
            {
                return new List<SseEvent>();
            }
            var handle = EnsureHandle();
            ref byte firstByte = ref MemoryMarshal.GetReference(data);
            var ptr = LexiSnapCoreNative.lexisnap_sse_parser_feed_bytes(handle, ref firstByte, (nuint)data.Length);
            return LexiSnapEngineClient.DecodeEnvelope<List<SseEvent>>(ptr);
        }

        public List<SseEvent> Feed(string chunk)
        {
            if (string.IsNullOrEmpty(chunk))
            {
                return new List<SseEvent>();
            }
            var handle = EnsureHandle();
            var ptr = LexiSnapCoreNative.lexisnap_sse_parser_feed(handle, chunk);
            return LexiSnapEngineClient.DecodeEnvelope<List<SseEvent>>(ptr);
        }

        public List<SseEvent> Finish()
        {
            var handle = EnsureHandle();
            var ptr = LexiSnapCoreNative.lexisnap_sse_parser_finish(handle);
            return LexiSnapEngineClient.DecodeEnvelope<List<SseEvent>>(ptr);
        }
    }
}
