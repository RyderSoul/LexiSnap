using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace LexiSnap.Windows.Interop
{
    internal sealed class LexiSnapEngineSafeHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public LexiSnapEngineSafeHandle() : base(ownsHandle: true) { }

        protected override bool ReleaseHandle()
        {
            LexiSnapCoreNative.lexisnap_engine_free(handle);
            return true;
        }
    }

    internal sealed class LexiSnapSseParserSafeHandle : SafeHandleZeroOrMinusOneIsInvalid
    {
        public LexiSnapSseParserSafeHandle() : base(ownsHandle: true) { }

        protected override bool ReleaseHandle()
        {
            LexiSnapCoreNative.lexisnap_sse_parser_free(handle);
            return true;
        }
    }

    internal static class LexiSnapCoreNative
    {
        private const string DllName = "lexisnap_core";

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern LexiSnapEngineSafeHandle lexisnap_engine_new(
            [MarshalAs(UnmanagedType.LPUTF8Str)] string dataDir,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string? bundledSampleDb);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern void lexisnap_engine_free(IntPtr handle);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern void lexisnap_string_free(IntPtr ptr);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_lookup_local(
            LexiSnapEngineSafeHandle handle,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string query,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string? sourceApp);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_add_to_vocab_inbox(
            LexiSnapEngineSafeHandle handle,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string payloadJson);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_vocab_summary(LexiSnapEngineSafeHandle handle);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_dictionary_status(LexiSnapEngineSafeHandle handle);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_top_history(LexiSnapEngineSafeHandle handle, uint limit);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_get_settings(LexiSnapEngineSafeHandle handle);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_save_settings(
            LexiSnapEngineSafeHandle handle,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string settingsJson);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_build_ai_request(
            LexiSnapEngineSafeHandle handle,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string payloadJson);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern LexiSnapSseParserSafeHandle lexisnap_sse_parser_new();

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_sse_parser_feed(
            LexiSnapSseParserSafeHandle handle,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string chunk);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_sse_parser_feed_bytes(
            LexiSnapSseParserSafeHandle handle,
            ref byte data,
            nuint len);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern IntPtr lexisnap_sse_parser_finish(LexiSnapSseParserSafeHandle handle);

        [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
        internal static extern void lexisnap_sse_parser_free(IntPtr handle);
    }
}
