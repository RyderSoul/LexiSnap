using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace LexiSnap.Windows.Services
{
    public enum HotKeyAction
    {
        LookupSelection = 1,
        QuickInput = 2,
        OcrCapture = 3
    }

    public sealed class GlobalHotKeyService : IDisposable
    {
        private const int WM_HOTKEY = 0x0312;
        private const uint MOD_ALT = 0x0001;
        private const uint MOD_CONTROL = 0x0002;
        private const uint MOD_SHIFT = 0x0004;
        private const uint MOD_WIN = 0x0008;
        private const uint MOD_NOREPEAT = 0x4000;

        private const uint VK_D = 0x44;
        private const uint VK_L = 0x4C;
        private const uint VK_O = 0x4F;

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

        private readonly HwndSource _messageWindow;
        private readonly HashSet<int> _registeredIds = new();
        private readonly Action<HotKeyAction> _onHotKeyPressed;
        private bool _disposed;

        public List<string> RegistrationWarnings { get; } = new();
        public string LookupLabel { get; private set; } = "Alt+D";
        public string QuickInputLabel { get; private set; } = "Alt+Shift+L";
        public string OcrLabel { get; private set; } = "Alt+Shift+O";

        public GlobalHotKeyService(Action<HotKeyAction> onHotKeyPressed)
        {
            _onHotKeyPressed = onHotKeyPressed;

            var parameters = new HwndSourceParameters("LexiSnapHotKeyHost")
            {
                Width = 0,
                Height = 0,
                PositionX = 0,
                PositionY = 0,
                WindowStyle = 0,
                ParentWindow = new IntPtr(-3) // HWND_MESSAGE
            };

            _messageWindow = new HwndSource(parameters);
            _messageWindow.AddHook(WndProc);

            RegisterDefaults();
        }

        public void RegisterDefaults(
            string? lookupSpec = null,
            string? quickInputSpec = null,
            string? ocrSpec = null)
        {
            UnregisterAll();
            RegistrationWarnings.Clear();

            var (lookupMods, lookupVk, lookupLabel) = ParseHotKeySpec(lookupSpec, MOD_ALT, VK_D, "Alt+D");
            var (quickMods, quickVk, quickLabel) = ParseHotKeySpec(quickInputSpec, MOD_ALT | MOD_SHIFT, VK_L, "Alt+Shift+L");
            var (ocrMods, ocrVk, ocrLabel) = ParseHotKeySpec(ocrSpec, MOD_ALT | MOD_SHIFT, VK_O, "Alt+Shift+O");

            LookupLabel = lookupLabel;
            QuickInputLabel = quickLabel;
            OcrLabel = ocrLabel;

            TryRegister(HotKeyAction.LookupSelection, lookupMods | MOD_NOREPEAT, lookupVk, $"划词查词 ({lookupLabel})");
            TryRegister(HotKeyAction.QuickInput, quickMods | MOD_NOREPEAT, quickVk, $"唤起浮窗 ({quickLabel})");
            TryRegister(HotKeyAction.OcrCapture, ocrMods | MOD_NOREPEAT, ocrVk, $"截图 OCR ({ocrLabel})");
        }

        private void TryRegister(HotKeyAction action, uint modifiers, uint vk, string label)
        {
            int id = (int)action;
            if (RegisterHotKey(_messageWindow.Handle, id, modifiers, vk))
            {
                _registeredIds.Add(id);
            }
            else
            {
                int err = Marshal.GetLastWin32Error();
                RegistrationWarnings.Add($"快捷键 {label} 注册失败（可能被其他软件占用，Win32 错误 {err}）。");
            }
        }

        private void UnregisterAll()
        {
            if (_messageWindow.Handle == IntPtr.Zero)
            {
                return;
            }
            foreach (var id in _registeredIds)
            {
                UnregisterHotKey(_messageWindow.Handle, id);
            }
            _registeredIds.Clear();
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_HOTKEY)
            {
                int id = wParam.ToInt32();
                if (Enum.IsDefined(typeof(HotKeyAction), id))
                {
                    handled = true;
                    _onHotKeyPressed((HotKeyAction)id);
                }
            }
            return IntPtr.Zero;
        }

        private static (uint Mods, uint Vk, string Label) ParseHotKeySpec(
            string? spec,
            uint defaultMods,
            uint defaultVk,
            string defaultLabel)
        {
            if (string.IsNullOrWhiteSpace(spec))
            {
                return (defaultMods, defaultVk, defaultLabel);
            }

            uint mods = 0;
            uint vk = 0;
            var parts = spec.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            foreach (var rawPart in parts)
            {
                var p = rawPart.ToLowerInvariant();
                switch (p)
                {
                    case "alt":
                    case "opt":
                    case "option":
                        mods |= MOD_ALT;
                        break;
                    case "ctrl":
                    case "control":
                        mods |= MOD_CONTROL;
                        break;
                    case "shift":
                        mods |= MOD_SHIFT;
                        break;
                    case "win":
                    case "cmd":
                    case "command":
                    case "super":
                        mods |= MOD_WIN;
                        break;
                    default:
                        if (p.Length == 1)
                        {
                            char c = char.ToUpperInvariant(p[0]);
                            if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))
                            {
                                vk = c;
                            }
                        }
                        break;
                }
            }

            if (mods == 0 || vk == 0)
            {
                return (defaultMods, defaultVk, defaultLabel);
            }

            var displayParts = new List<string>();
            if ((mods & MOD_CONTROL) != 0) displayParts.Add("Ctrl");
            if ((mods & MOD_ALT) != 0) displayParts.Add("Alt");
            if ((mods & MOD_SHIFT) != 0) displayParts.Add("Shift");
            if ((mods & MOD_WIN) != 0) displayParts.Add("Win");
            displayParts.Add(((char)vk).ToString());
            return (mods, vk, string.Join("+", displayParts));
        }

        public void Dispose()
        {
            if (_disposed)
            {
                return;
            }
            _disposed = true;
            UnregisterAll();
            _messageWindow.RemoveHook(WndProc);
            _messageWindow.Dispose();
        }
    }
}
