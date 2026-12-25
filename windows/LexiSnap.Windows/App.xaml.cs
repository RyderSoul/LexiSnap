using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using LexiSnap.Windows.Interop;
using LexiSnap.Windows.Services;
using LexiSnap.Windows.Views;
using Forms = System.Windows.Forms;
using Drawing = System.Drawing;

namespace LexiSnap.Windows
{
    public partial class App : Application
    {
        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool DestroyIcon(IntPtr hIcon);

        private Mutex? _singleInstanceMutex;
        private LexiSnapEngineClient? _engine;
        private AIStreamService? _aiService;
        private UpdateCheckService? _updateService;
        private SpeechService? _speechService;
        private OcrService? _ocrService;
        private SelectionCaptureService? _selectionCapture;
        private GlobalHotKeyService? _hotKeyService;
        private FloatingLookupWindow? _floatingWindow;
        private SettingsWindow? _settingsWindow;
        private Forms.NotifyIcon? _notifyIcon;
        private Forms.ToolStripItem? _trayQuickItem;
        private Forms.ToolStripItem? _trayLookupItem;
        private Forms.ToolStripItem? _trayOcrItem;
        private Drawing.Icon? _trayIcon;
        private bool _ocrInProgress;

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);

            bool createdNew;
            _singleInstanceMutex = new Mutex(true, @"Local\LexiSnap.Windows.SingleInstance", out createdNew);
            if (!createdNew)
            {
                MessageBox.Show("LexiSnap 已在系统托盘运行中。", "LexiSnap", MessageBoxButton.OK, MessageBoxImage.Information);
                Shutdown();
                return;
            }

            try
            {
                var sampleDb = ResolveBundledSampleDb();
                _engine = new LexiSnapEngineClient(bundledSampleDb: sampleDb);
                _aiService = new AIStreamService();
                _updateService = new UpdateCheckService();
                _speechService = new SpeechService();
                _ocrService = new OcrService();
                _selectionCapture = new SelectionCaptureService();

                _floatingWindow = new FloatingLookupWindow(
                    _engine,
                    _aiService,
                    _speechService,
                    OpenSettingsWindow,
                    () => _ = TriggerOcrLookupAsync());

                var settings = _engine.GetSettings();
                _hotKeyService = new GlobalHotKeyService(OnHotKeyTriggered);
                _hotKeyService.RegisterDefaults(
                    settings.HotkeyLookup,
                    settings.HotkeyQuickInput,
                    settings.HotkeyOcr);

                SetupTrayIcon();
                UpdateTrayHotKeyLabels();
            }
            catch (Exception ex)
            {
                MessageBox.Show($"LexiSnap 启动失败：\n{ex.Message}", "LexiSnap", MessageBoxButton.OK, MessageBoxImage.Error);
                Shutdown(1);
            }
        }

        public static string? ResolveBundledSampleDb()
        {
            var strict = Program.ResolveStrictBundledSampleDb();
            if (!string.IsNullOrEmpty(strict))
            {
                return strict;
            }

            var baseDir = AppContext.BaseDirectory;
            var devFallbacks = new[]
            {
                Path.GetFullPath(Path.Combine(baseDir, "..", "..", "Resources", "sample_ecdict.sqlite")),
                Path.Combine(Environment.CurrentDirectory, "Resources", "sample_ecdict.sqlite")
            };

            return devFallbacks.FirstOrDefault(File.Exists);
        }

        private void SetupTrayIcon()
        {
            _trayIcon = LoadTrayIcon();
            var menu = new Forms.ContextMenuStrip();
            _trayQuickItem = menu.Items.Add("唤起快速查词 (Alt+Shift+L)", null, (_, _) => Dispatcher.Invoke(OpenQuickInput));
            _trayLookupItem = menu.Items.Add("划词查词 (Alt+D)", null, (_, _) => Dispatcher.Invoke(() => _ = TriggerSelectionLookupAsync()));
            _trayOcrItem = menu.Items.Add("区域截图离线 OCR (Alt+Shift+O)", null, (_, _) => Dispatcher.Invoke(() => _ = TriggerOcrLookupAsync()));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("偏好设置...", null, (_, _) => Dispatcher.Invoke(OpenSettingsWindow));
            menu.Items.Add("检查 GitHub 更新", null, (_, _) => Dispatcher.Invoke(OpenSettingsAndCheckUpdates));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("退出 LexiSnap", null, (_, _) => Dispatcher.Invoke(() => Shutdown()));

            _notifyIcon = new Forms.NotifyIcon
            {
                Icon = _trayIcon ?? Drawing.SystemIcons.Application,
                Text = "LexiSnap — 毫秒级离线查词与 AI 精解",
                ContextMenuStrip = menu,
                Visible = true
            };
            _notifyIcon.DoubleClick += (_, _) => Dispatcher.Invoke(OpenQuickInput);
        }

        private void UpdateTrayHotKeyLabels()
        {
            if (_hotKeyService is null)
            {
                return;
            }
            if (_trayQuickItem is not null)
            {
                _trayQuickItem.Text = $"唤起快速查词 ({_hotKeyService.QuickInputLabel})";
            }
            if (_trayLookupItem is not null)
            {
                _trayLookupItem.Text = $"划词查词 ({_hotKeyService.LookupLabel})";
            }
            if (_trayOcrItem is not null)
            {
                _trayOcrItem.Text = $"区域截图离线 OCR ({_hotKeyService.OcrLabel})";
            }
        }

        private static Drawing.Icon? LoadTrayIcon()
        {
            try
            {
                var pngPath = Path.Combine(AppContext.BaseDirectory, "Resources", "AppIcon.png");
                if (!File.Exists(pngPath))
                {
                    return null;
                }
                using var src = new Drawing.Bitmap(pngPath);
                using var resized = new Drawing.Bitmap(src, new Drawing.Size(32, 32));
                var hIcon = resized.GetHicon();
                try
                {
                    using var tempIcon = Drawing.Icon.FromHandle(hIcon);
                    return (Drawing.Icon)tempIcon.Clone();
                }
                finally
                {
                    DestroyIcon(hIcon);
                }
            }
            catch
            {
                return null;
            }
        }

        private void OnHotKeyTriggered(HotKeyAction action)
        {
            Dispatcher.Invoke(() =>
            {
                switch (action)
                {
                    case HotKeyAction.LookupSelection:
                        _ = TriggerSelectionLookupAsync();
                        break;
                    case HotKeyAction.QuickInput:
                        OpenQuickInput();
                        break;
                    case HotKeyAction.OcrCapture:
                        _ = TriggerOcrLookupAsync();
                        break;
                }
            });
        }

        private void OpenQuickInput()
        {
            _floatingWindow?.ShowNearCursor(activateInput: true);
        }

        private async Task TriggerSelectionLookupAsync()
        {
            if (_selectionCapture is null || _floatingWindow is null)
            {
                return;
            }

            var captured = await _selectionCapture.CaptureSelectionAsync();
            if (captured.SkippedBusy)
            {
                return;
            }
            if (captured.SecureInputBlocked)
            {
                _floatingWindow.ShowNearCursor(activateInput: false);
                _floatingWindow.ShowToast("检测到密码输入框，已跳过自动取词以保护隐私。");
                return;
            }
            if (captured.PreservedNonTextClipboard)
            {
                _floatingWindow.ShowNearCursor(activateInput: true);
                _floatingWindow.ShowToast("剪贴板包含图片/文件或富文本，已保护原剪贴板未覆盖；可直接输入查词。");
                return;
            }
            if (captured.UncertainSource)
            {
                _floatingWindow.ShowNearCursor(activateInput: false);
                _floatingWindow.ShowToast("取词期间焦点或状态不稳定，已取消自动取词以防误采。");
                return;
            }

            if (string.IsNullOrWhiteSpace(captured.Text))
            {
                _floatingWindow.ShowNearCursor(activateInput: true);
                return;
            }

            _floatingWindow.PerformLookup(captured.Text, sourceApp: captured.SourceApp, isFromOcr: false);
            _floatingWindow.ShowNearCursor(activateInput: false);
        }

        private async Task TriggerOcrLookupAsync()
        {
            if (_ocrInProgress || _ocrService is null || _floatingWindow is null)
            {
                return;
            }
            _ocrInProgress = true;

            try
            {
                if (_floatingWindow.IsVisible)
                {
                    _floatingWindow.HidePanel();
                }

                var overlay = new ScreenCaptureOverlay();
                overlay.ShowDialog();
                var region = overlay.Result;

                if (region.Cancelled || region.PhysicalWidth < 6 || region.PhysicalHeight < 6)
                {
                    return;
                }

                // Wait briefly so Windows compositor removes the dimming overlay before screen capture.
                await Task.Delay(90);

                byte[] pngBytes = OcrService.CaptureScreenRegionPng(
                    region.PhysicalX,
                    region.PhysicalY,
                    region.PhysicalWidth,
                    region.PhysicalHeight);

                var ocrResult = await _ocrService.RecognizePngAsync(pngBytes);
                if (!ocrResult.Ok)
                {
                    _floatingWindow.ShowNearCursor(activateInput: false);
                    _floatingWindow.ShowToast(ocrResult.Error, isError: true, durationMs: 4500);
                    return;
                }

                _floatingWindow.PerformLookup(ocrResult.Text, sourceApp: $"离线 OCR ({ocrResult.EngineLanguage})", isFromOcr: true);
                _floatingWindow.ShowNearCursor(activateInput: false);
            }
            catch (Exception ex)
            {
                _floatingWindow.ShowNearCursor(activateInput: false);
                _floatingWindow.ShowToast($"区域截图 OCR 失败：{ex.Message}", isError: true, durationMs: 4500);
            }
            finally
            {
                _ocrInProgress = false;
            }
        }

        private void OnSettingsSaved()
        {
            _floatingWindow?.ReloadSettings();
            if (_engine is not null && _hotKeyService is not null)
            {
                var updated = _engine.GetSettings();
                _hotKeyService.RegisterDefaults(
                    updated.HotkeyLookup,
                    updated.HotkeyQuickInput,
                    updated.HotkeyOcr);
                UpdateTrayHotKeyLabels();
                _settingsWindow?.RefreshHotKeyWarnings(_hotKeyService.RegistrationWarnings.ToArray());
            }
        }

        private void OpenSettingsWindow()
        {
            if (_engine is null || _aiService is null || _updateService is null)
            {
                return;
            }

            if (_settingsWindow is not null && _settingsWindow.IsLoaded)
            {
                _settingsWindow.RefreshHotKeyWarnings(_hotKeyService?.RegistrationWarnings.ToArray() ?? Array.Empty<string>());
                _settingsWindow.LoadFromEngine();
                _settingsWindow.Activate();
                return;
            }

            _settingsWindow = new SettingsWindow(
                _engine,
                _aiService,
                _updateService,
                _hotKeyService?.RegistrationWarnings.ToArray() ?? Array.Empty<string>(),
                onSettingsSaved: OnSettingsSaved);
            _settingsWindow.Closed += (_, _) => _settingsWindow = null;
            _settingsWindow.Show();
            _settingsWindow.Activate();
        }

        private void OpenSettingsAndCheckUpdates()
        {
            OpenSettingsWindow();
            if (_settingsWindow is not null)
            {
                _ = _settingsWindow.TriggerUpdateCheckAsync();
            }
        }

        protected override void OnExit(ExitEventArgs e)
        {
            // Stop active AI streams & unhook WinEvents BEFORE disposing the Rust engine.
            _floatingWindow?.ShutdownAndStopStreams();

            if (_notifyIcon is not null)
            {
                _notifyIcon.Visible = false;
                _notifyIcon.Dispose();
                _notifyIcon = null;
            }
            _trayIcon?.Dispose();
            _hotKeyService?.Dispose();
            _selectionCapture?.Dispose();
            _speechService?.Dispose();
            _updateService?.Dispose();
            _aiService?.Dispose();
            _engine?.Dispose();
            _singleInstanceMutex?.Dispose();
            base.OnExit(e);
        }
    }
}
