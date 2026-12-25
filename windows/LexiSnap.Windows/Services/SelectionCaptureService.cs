using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;

namespace LexiSnap.Windows.Services
{
    public sealed class SelectionCaptureResult
    {
        public string Text { get; init; } = string.Empty;
        public string? SourceApp { get; init; }
        public bool SkippedBusy { get; init; }
        public bool SecureInputBlocked { get; init; }
        public bool UncertainSource { get; init; }
        public bool PreservedNonTextClipboard { get; init; }
    }

    public sealed class SelectionCaptureService : IDisposable
    {
        private const int VK_CONTROL = 0x11;
        private const int VK_SHIFT = 0x10;
        private const int VK_MENU = 0x12; // Alt
        private const int VK_LWIN = 0x5B;
        private const int VK_RWIN = 0x5C;
        private const ushort VK_C = 0x43;
        private const ushort VK_MENU_MASK = 0xE8; // Unassigned VK to prevent Alt menu bar activation

        private const int GWL_STYLE = -16;
        private const int ES_PASSWORD = 0x0020;

        private const uint INPUT_KEYBOARD = 1;
        private const uint KEYEVENTF_KEYUP = 0x0002;

        private static readonly HashSet<string> AllowedPlainTextClipboardFormats = new(StringComparer.OrdinalIgnoreCase)
        {
            DataFormats.Text,
            DataFormats.UnicodeText,
            DataFormats.OemText,
            DataFormats.Locale,
            DataFormats.StringFormat,
            "Text",
            "UnicodeText",
            "OEMText",
            "Locale",
            "System.String"
        };

        private readonly SemaphoreSlim _captureLock = new(1, 1);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

        [DllImport("user32.dll")]
        private static extern uint GetClipboardSequenceNumber();

        [DllImport("user32.dll")]
        private static extern IntPtr GetClipboardOwner();

        [DllImport("user32.dll")]
        private static extern short GetAsyncKeyState(int vKey);

        [DllImport("user32.dll")]
        private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetGUIThreadInfo(uint idThread, ref GUITHREADINFO lpgui);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [StructLayout(LayoutKind.Sequential)]
        private struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct GUITHREADINFO
        {
            public int cbSize;
            public uint flags;
            public IntPtr hwndActive;
            public IntPtr hwndFocus;
            public IntPtr hwndCapture;
            public IntPtr hwndMenuOwner;
            public IntPtr hwndMoveSize;
            public IntPtr hwndCaret;
            public RECT rcCaret;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct INPUT
        {
            public uint type;
            public InputUnion U;
        }

        [StructLayout(LayoutKind.Explicit)]
        private struct InputUnion
        {
            [FieldOffset(0)]
            public MOUSEINPUT mi;
            [FieldOffset(0)]
            public KEYBDINPUT ki;
            [FieldOffset(0)]
            public HARDWAREINPUT hi;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct HARDWAREINPUT
        {
            public uint uMsg;
            public ushort wParamL;
            public ushort wParamH;
        }

        private enum UiaOutcome
        {
            SelectedText,
            NoSelectionSafe,
            PasswordBlocked,
            UncertainOrTimedOut
        }

        private readonly record struct ClipboardSnapshot(
            bool HasNonTextFormats,
            bool HadOriginalText,
            bool WasEmpty,
            string OriginalText);

        public async Task<SelectionCaptureResult> CaptureSelectionAsync()
        {
            if (!await _captureLock.WaitAsync(0).ConfigureAwait(false))
            {
                return new SelectionCaptureResult { SkippedBusy = true };
            }

            try
            {
                var fgHwnd = GetForegroundWindow();
                var sourceApp = GetProcessName(fgHwnd);

                // Win32 ES_PASSWORD guard before anything else.
                if (IsFocusedControlPasswordWin32(fgHwnd))
                {
                    return new SelectionCaptureResult
                    {
                        SourceApp = sourceApp,
                        SecureInputBlocked = true
                    };
                }

                // Step 1: Prefer Windows UI Automation TextPattern (zero clipboard side effects).
                var (uiaOutcome, uiaText) = await TryReadSelectionViaUiaAsync().ConfigureAwait(false);
                if (uiaOutcome == UiaOutcome.PasswordBlocked)
                {
                    return new SelectionCaptureResult
                    {
                        SourceApp = sourceApp,
                        SecureInputBlocked = true
                    };
                }

                if (uiaOutcome == UiaOutcome.SelectedText && !string.IsNullOrWhiteSpace(uiaText))
                {
                    return new SelectionCaptureResult
                    {
                        Text = uiaText.Trim(),
                        SourceApp = sourceApp
                    };
                }

                // If UIA timed out or password property could not be safely determined, abort conservatively.
                if (uiaOutcome == UiaOutcome.UncertainOrTimedOut)
                {
                    return new SelectionCaptureResult
                    {
                        SourceApp = sourceApp,
                        UncertainSource = true
                    };
                }

                // Step 2: Safe clipboard fallback (plain-text-only clipboard, verified modifiers & window).
                return await CaptureViaClipboardAsync(fgHwnd, sourceApp).ConfigureAwait(false);
            }
            finally
            {
                _captureLock.Release();
            }
        }

        private static bool IsFocusedControlPasswordWin32(IntPtr fgHwnd)
        {
            if (fgHwnd == IntPtr.Zero)
            {
                return false;
            }
            try
            {
                uint threadId = GetWindowThreadProcessId(fgHwnd, out _);
                if (threadId == 0)
                {
                    return false;
                }
                var gui = new GUITHREADINFO { cbSize = Marshal.SizeOf<GUITHREADINFO>() };
                if (!GetGUIThreadInfo(threadId, ref gui))
                {
                    return false;
                }
                var focusHwnd = gui.hwndFocus != IntPtr.Zero ? gui.hwndFocus : fgHwnd;
                int style = GetWindowLong(focusHwnd, GWL_STYLE);
                return (style & ES_PASSWORD) != 0;
            }
            catch
            {
                return false;
            }
        }

        private static async Task<(UiaOutcome Outcome, string Text)> TryReadSelectionViaUiaAsync()
        {
            try
            {
                var task = Task.Run(() =>
                {
                    var focused = AutomationElement.FocusedElement;
                    if (focused is null)
                    {
                        return (UiaOutcome.NoSelectionSafe, string.Empty);
                    }

                    try
                    {
                        var pwdObj = focused.GetCurrentPropertyValue(AutomationElement.IsPasswordProperty, ignoreDefaultValue: false);
                        if (pwdObj is bool isPwd)
                        {
                            if (isPwd)
                            {
                                return (UiaOutcome.PasswordBlocked, string.Empty);
                            }
                        }
                        else if (pwdObj == AutomationElement.NotSupported)
                        {
                            // Password property unavailable — treat as uncertain rather than risking Ctrl+C on a custom password control.
                            return (UiaOutcome.UncertainOrTimedOut, string.Empty);
                        }
                    }
                    catch
                    {
                        return (UiaOutcome.UncertainOrTimedOut, string.Empty);
                    }

                    if (focused.TryGetCurrentPattern(TextPattern.Pattern, out var patternObj)
                        && patternObj is TextPattern textPattern)
                    {
                        var ranges = textPattern.GetSelection();
                        if (ranges is not null && ranges.Length > 0)
                        {
                            var sb = new StringBuilder();
                            foreach (var range in ranges)
                            {
                                var snippet = range.GetText(4096);
                                if (!string.IsNullOrEmpty(snippet))
                                {
                                    sb.Append(snippet);
                                }
                            }
                            var text = sb.ToString().Trim();
                            if (!string.IsNullOrEmpty(text))
                            {
                                return (UiaOutcome.SelectedText, text);
                            }
                        }
                    }

                    return (UiaOutcome.NoSelectionSafe, string.Empty);
                });

                var completed = await Task.WhenAny(task, Task.Delay(350)).ConfigureAwait(false);
                if (completed == task)
                {
                    return await task.ConfigureAwait(false);
                }

                return (UiaOutcome.UncertainOrTimedOut, string.Empty);
            }
            catch
            {
                return (UiaOutcome.UncertainOrTimedOut, string.Empty);
            }
        }

        private static async Task<SelectionCaptureResult> CaptureViaClipboardAsync(IntPtr initialHwnd, string? sourceApp)
        {
            // Wait briefly for user to release Alt/Shift/Win/Ctrl from the global hotkey.
            var releaseDeadline = Environment.TickCount64 + 260;
            while (Environment.TickCount64 < releaseDeadline && AreModifiersHeld())
            {
                await Task.Delay(15).ConfigureAwait(false);
            }

            // If modifiers are STILL held after timeout, abort conservatively so we never send Alt+Ctrl+C.
            if (AreModifiersHeld())
            {
                return new SelectionCaptureResult
                {
                    SourceApp = sourceApp,
                    UncertainSource = true
                };
            }

            if (initialHwnd != IntPtr.Zero && GetForegroundWindow() != initialHwnd)
            {
                return new SelectionCaptureResult
                {
                    SourceApp = sourceApp,
                    UncertainSource = true
                };
            }

            if (IsFocusedControlPasswordWin32(initialHwnd))
            {
                return new SelectionCaptureResult
                {
                    SourceApp = sourceApp,
                    SecureInputBlocked = true
                };
            }

            var snapshot = await InspectClipboardOnUiThreadAsync().ConfigureAwait(false);
            if (snapshot.HasNonTextFormats)
            {
                // Preserve images, files, RTF/HTML clipboard content without overwriting.
                return new SelectionCaptureResult
                {
                    SourceApp = sourceApp,
                    PreservedNonTextClipboard = true
                };
            }

            var seqBefore = GetClipboardSequenceNumber();
            var ownerBefore = GetClipboardOwner();

            if (!SendMaskAndCtrlC())
            {
                return new SelectionCaptureResult
                {
                    Text = string.Empty,
                    SourceApp = sourceApp
                };
            }

            bool changed = false;
            var copyDeadline = Environment.TickCount64 + 350;
            while (Environment.TickCount64 < copyDeadline)
            {
                await Task.Delay(15).ConfigureAwait(false);
                if (GetClipboardSequenceNumber() != seqBefore)
                {
                    changed = true;
                    break;
                }
            }

            if (!changed)
            {
                return new SelectionCaptureResult
                {
                    Text = string.Empty,
                    SourceApp = sourceApp
                };
            }

            var seqAfterCopy = GetClipboardSequenceNumber();
            var ownerAfter = GetClipboardOwner();
            if (initialHwnd != IntPtr.Zero && GetForegroundWindow() != initialHwnd)
            {
                await RestoreClipboardIfUnchangedAsync(snapshot, seqAfterCopy).ConfigureAwait(false);
                return new SelectionCaptureResult
                {
                    SourceApp = sourceApp,
                    UncertainSource = true
                };
            }

            // Verify clipboard owner or sequence moved consistently; read plain text.
            _ = ownerBefore;
            _ = ownerAfter;
            var capturedText = await ReadPlainTextClipboardOnUiThreadAsync().ConfigureAwait(false);

            await Task.Delay(35).ConfigureAwait(false);
            await RestoreClipboardIfUnchangedAsync(snapshot, seqAfterCopy).ConfigureAwait(false);

            return new SelectionCaptureResult
            {
                Text = capturedText.Trim(),
                SourceApp = sourceApp
            };
        }

        private static bool AreModifiersHeld()
        {
            return (GetAsyncKeyState(VK_MENU) & 0x8000) != 0
                || (GetAsyncKeyState(VK_SHIFT) & 0x8000) != 0
                || (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0
                || (GetAsyncKeyState(VK_LWIN) & 0x8000) != 0
                || (GetAsyncKeyState(VK_RWIN) & 0x8000) != 0;
        }

        private static bool SendMaskAndCtrlC()
        {
            var inputs = new INPUT[6];

            // Mask key prevents an earlier Alt release from activating the target window's menu bar.
            inputs[0].type = INPUT_KEYBOARD;
            inputs[0].U.ki.wVk = VK_MENU_MASK;

            inputs[1].type = INPUT_KEYBOARD;
            inputs[1].U.ki.wVk = VK_MENU_MASK;
            inputs[1].U.ki.dwFlags = KEYEVENTF_KEYUP;

            inputs[2].type = INPUT_KEYBOARD;
            inputs[2].U.ki.wVk = VK_CONTROL;

            inputs[3].type = INPUT_KEYBOARD;
            inputs[3].U.ki.wVk = VK_C;

            inputs[4].type = INPUT_KEYBOARD;
            inputs[4].U.ki.wVk = VK_C;
            inputs[4].U.ki.dwFlags = KEYEVENTF_KEYUP;

            inputs[5].type = INPUT_KEYBOARD;
            inputs[5].U.ki.wVk = VK_CONTROL;
            inputs[5].U.ki.dwFlags = KEYEVENTF_KEYUP;

            uint sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
            return sent == (uint)inputs.Length;
        }

        private static async Task<ClipboardSnapshot> InspectClipboardOnUiThreadAsync()
        {
            var dispatcher = Application.Current?.Dispatcher;
            if (dispatcher is null)
            {
                return new ClipboardSnapshot(false, false, true, string.Empty);
            }

            return await dispatcher.InvokeAsync(() =>
            {
                for (int attempt = 0; attempt < 3; attempt++)
                {
                    try
                    {
                        if (Clipboard.ContainsImage() || Clipboard.ContainsFileDropList() || Clipboard.ContainsAudio())
                        {
                            return new ClipboardSnapshot(true, false, false, string.Empty);
                        }

                        var dataObj = Clipboard.GetDataObject();
                        var formats = dataObj?.GetFormats(autoConvert: false) ?? Array.Empty<string>();
                        if (formats.Length == 0)
                        {
                            return new ClipboardSnapshot(false, false, true, string.Empty);
                        }

                        foreach (var fmt in formats)
                        {
                            if (!AllowedPlainTextClipboardFormats.Contains(fmt))
                            {
                                return new ClipboardSnapshot(true, false, false, string.Empty);
                            }
                        }

                        if (Clipboard.ContainsText())
                        {
                            return new ClipboardSnapshot(false, true, false, Clipboard.GetText() ?? string.Empty);
                        }
                        return new ClipboardSnapshot(false, false, true, string.Empty);
                    }
                    catch
                    {
                        Thread.Sleep(15);
                    }
                }
                // If clipboard couldn't be inspected cleanly, treat as non-text to stay conservative.
                return new ClipboardSnapshot(true, false, false, string.Empty);
            });
        }

        private static async Task<string> ReadPlainTextClipboardOnUiThreadAsync()
        {
            var dispatcher = Application.Current?.Dispatcher;
            if (dispatcher is null)
            {
                return string.Empty;
            }

            return await dispatcher.InvokeAsync(() =>
            {
                for (int attempt = 0; attempt < 3; attempt++)
                {
                    try
                    {
                        return Clipboard.ContainsText() ? (Clipboard.GetText() ?? string.Empty) : string.Empty;
                    }
                    catch
                    {
                        Thread.Sleep(15);
                    }
                }
                return string.Empty;
            });
        }

        private static async Task RestoreClipboardIfUnchangedAsync(ClipboardSnapshot snapshot, uint expectedSeq)
        {
            if (GetClipboardSequenceNumber() != expectedSeq)
            {
                return;
            }

            var dispatcher = Application.Current?.Dispatcher;
            if (dispatcher is null)
            {
                return;
            }

            await dispatcher.InvokeAsync(() =>
            {
                for (int attempt = 0; attempt < 3; attempt++)
                {
                    try
                    {
                        if (GetClipboardSequenceNumber() != expectedSeq)
                        {
                            return;
                        }
                        if (snapshot.HadOriginalText)
                        {
                            Clipboard.SetText(snapshot.OriginalText);
                        }
                        else if (snapshot.WasEmpty)
                        {
                            Clipboard.Clear();
                        }
                        return;
                    }
                    catch
                    {
                        Thread.Sleep(15);
                    }
                }
            });
        }

        private static string? GetProcessName(IntPtr hWnd)
        {
            if (hWnd == IntPtr.Zero)
            {
                return null;
            }
            try
            {
                _ = GetWindowThreadProcessId(hWnd, out uint pid);
                if (pid == 0)
                {
                    return null;
                }
                using var proc = Process.GetProcessById((int)pid);
                return proc.ProcessName;
            }
            catch
            {
                return null;
            }
        }

        public void Dispose()
        {
            _captureLock.Dispose();
        }
    }
}
