using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using LexiSnap.Windows.Interop;
using LexiSnap.Windows.Models;
using LexiSnap.Windows.Services;
using Forms = System.Windows.Forms;
using Drawing = System.Drawing;

namespace LexiSnap.Windows.Views
{
    public partial class FloatingLookupWindow : Window
    {
        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int WS_EX_TOOLWINDOW = 0x00000080;

        private const int SW_SHOWNOACTIVATE = 4;
        private static readonly IntPtr HWND_TOPMOST = new(-1);
        private const uint SWP_NOSIZE = 0x0001;
        private const uint SWP_NOMOVE = 0x0002;
        private const uint SWP_NOACTIVATE = 0x0010;

        private const uint EVENT_SYSTEM_FOREGROUND = 0x0003;
        private const uint WINEVENT_OUTOFCONTEXT = 0x0000;
        private const uint WINEVENT_SKIPOWNPROCESS = 0x0002;

        private delegate void WinEventDelegate(
            IntPtr hWinEventHook,
            uint eventType,
            IntPtr hwnd,
            int idObject,
            int idChild,
            uint dwEventThread,
            uint dwmsEventTime);

        [DllImport("user32.dll")]
        private static extern IntPtr SetWinEventHook(
            uint eventMin,
            uint eventMax,
            IntPtr hmodWinEventProc,
            WinEventDelegate lpfnWinEventProc,
            uint idProcess,
            uint idThread,
            uint dwFlags);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool UnhookWinEvent(IntPtr hWinEventHook);

        [DllImport("user32.dll")]
        private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll")]
        private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetCursorPos(out POINT lpPoint);

        [StructLayout(LayoutKind.Sequential)]
        private struct POINT
        {
            public int X;
            public int Y;
        }

        private readonly LexiSnapEngineClient _engine;
        private readonly AIStreamService _aiService;
        private readonly SpeechService _speechService;
        private readonly Action _onOpenSettings;
        private readonly Action _onTriggerOcr;

        private AppSettings _settings;
        private LocalLookupResponse? _currentResponse;
        private AIMode _selectedMode = AIMode.ExplainWordPlain;
        private bool _isPinned;
        private bool _isStreaming;
        private long _streamGeneration;
        private CancellationTokenSource? _streamCts;
        private CancellationTokenSource? _toastCts;
        private readonly StringBuilder _aiOutputBuilder = new();
        private readonly StringBuilder _reasoningBuilder = new();
        private readonly WinEventDelegate _winEventDelegate;
        private IntPtr _foregroundHook = IntPtr.Zero;
        private long _lastShownTick;

        public FloatingLookupWindow(
            LexiSnapEngineClient engine,
            AIStreamService aiService,
            SpeechService speechService,
            Action onOpenSettings,
            Action onTriggerOcr)
        {
            InitializeComponent();
            _engine = engine;
            _aiService = aiService;
            _speechService = speechService;
            _onOpenSettings = onOpenSettings;
            _onTriggerOcr = onTriggerOcr;
            _settings = _engine.GetSettings();
            _winEventDelegate = OnForegroundWindowChanged;

            HighlightSelectedMode();
        }

        public void ReloadSettings()
        {
            _settings = _engine.GetSettings();
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            SetNoActivateStyle(enable: true);
            if (_foregroundHook == IntPtr.Zero)
            {
                _foregroundHook = SetWinEventHook(
                    EVENT_SYSTEM_FOREGROUND,
                    EVENT_SYSTEM_FOREGROUND,
                    IntPtr.Zero,
                    _winEventDelegate,
                    0,
                    0,
                    WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
            }
        }

        protected override void OnClosed(EventArgs e)
        {
            ShutdownAndStopStreams();
            base.OnClosed(e);
        }

        public void ShutdownAndStopStreams()
        {
            CancelStreaming();
            if (_toastCts is not null)
            {
                try { _toastCts.Cancel(); } catch { }
                _toastCts.Dispose();
                _toastCts = null;
            }
            if (_foregroundHook != IntPtr.Zero)
            {
                UnhookWinEvent(_foregroundHook);
                _foregroundHook = IntPtr.Zero;
            }
        }

        private void OnForegroundWindowChanged(
            IntPtr hWinEventHook,
            uint eventType,
            IntPtr hwnd,
            int idObject,
            int idChild,
            uint dwEventThread,
            uint dwmsEventTime)
        {
            if (!_isPinned && IsVisible && (Environment.TickCount64 - _lastShownTick) > 250)
            {
                Dispatcher.BeginInvoke(() =>
                {
                    if (!_isPinned && IsVisible)
                    {
                        HidePanel();
                    }
                });
            }
        }

        private void SetNoActivateStyle(bool enable)
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            if (hwnd == IntPtr.Zero)
            {
                return;
            }
            int exStyle = GetWindowLong(hwnd, GWL_EXSTYLE);
            int updated = enable
                ? (exStyle | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW)
                : ((exStyle & ~WS_EX_NOACTIVATE) | WS_EX_TOOLWINDOW);
            if (updated != exStyle)
            {
                SetWindowLong(hwnd, GWL_EXSTYLE, updated);
            }
        }

        public void ShowNearCursor(bool activateInput)
        {
            PositionNearCursor();
            _lastShownTick = Environment.TickCount64;

            if (activateInput)
            {
                SetNoActivateStyle(enable: false);
                ShowActivated = true;
                if (!IsVisible)
                {
                    Show();
                }
                Activate();
                SearchTextBox.Focus();
                SearchTextBox.SelectAll();
            }
            else
            {
                SetNoActivateStyle(enable: true);
                if (!IsVisible)
                {
                    ShowActivated = false;
                    Show();
                }
                var hwnd = new WindowInteropHelper(this).Handle;
                if (hwnd != IntPtr.Zero)
                {
                    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
        }

        public void HidePanel()
        {
            CancelStreaming();
            SetNoActivateStyle(enable: true);
            Hide();
        }

        private void PositionNearCursor()
        {
            GetCursorPos(out var pt);
            var screen = Forms.Screen.FromPoint(new Drawing.Point(pt.X, pt.Y));
            var workArea = screen.WorkingArea;

            var dpi = VisualTreeHelper.GetDpi(this);
            double scaleX = dpi.DpiScaleX > 0 ? dpi.DpiScaleX : 1.0;
            double scaleY = dpi.DpiScaleY > 0 ? dpi.DpiScaleY : 1.0;

            double cursorX = pt.X / scaleX;
            double cursorY = pt.Y / scaleY;

            double areaLeft = workArea.Left / scaleX;
            double areaTop = workArea.Top / scaleY;
            double areaRight = workArea.Right / scaleX;
            double areaBottom = workArea.Bottom / scaleY;

            double winWidth = ActualWidth > 100 ? ActualWidth : Width;
            double winHeight = ActualHeight > 100 ? ActualHeight : 360;

            const double margin = 12;
            double left = cursorX + 14;
            double top = cursorY + 18;

            if (left + winWidth + margin > areaRight)
            {
                left = cursorX - winWidth - 14;
            }
            if (left < areaLeft + margin)
            {
                left = areaLeft + margin;
            }

            if (top + winHeight + margin > areaBottom)
            {
                top = areaBottom - winHeight - margin;
            }
            if (top < areaTop + margin)
            {
                top = areaTop + margin;
            }

            Left = left;
            Top = top;
        }

        public void PerformLookup(string query, string? sourceApp = null, bool isFromOcr = false)
        {
            var trimmed = (query ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(trimmed))
            {
                return;
            }

            CancelStreaming();
            _settings = _engine.GetSettings();
            SearchTextBox.Text = trimmed;

            LocalLookupResponse response;
            try
            {
                response = _engine.LookupLocal(trimmed, sourceApp);
            }
            catch (Exception ex)
            {
                ShowToast($"查词失败：{ex.Message}", isError: true);
                return;
            }

            _currentResponse = response;
            _selectedMode = response.Route.DefaultAIMode;
            HighlightSelectedMode();

            RenderLookupResponse(response, isFromOcr);

            bool shouldAutoStream;
            if (isFromOcr)
            {
                // Privacy default: OCR stays offline unless user explicitly enables auto_stream_ai_for_ocr.
                shouldAutoStream = _settings.AutoStreamAIForOCR;
            }
            else if (response.Route.Kind == RouteKind.AiDirect)
            {
                shouldAutoStream = true;
            }
            else
            {
                shouldAutoStream = _settings.AutoStreamAIForWords;
            }

            if (shouldAutoStream && HasUsableAiConfig())
            {
                StartAIStream(_selectedMode);
            }
            else
            {
                _aiOutputBuilder.Clear();
                _reasoningBuilder.Clear();
                AiOutputTextBox.Text = string.Empty;
                ReasoningTextBox.Text = string.Empty;
                ReasoningExpander.Visibility = Visibility.Collapsed;

                if (isFromOcr && !_settings.AutoStreamAIForOCR)
                {
                    AiStatusText.Text = "离线 OCR 默认不自动上传 AI，点击「▶ 请求 AI」或上方模式即可精解";
                }
                else if (!HasUsableAiConfig())
                {
                    AiStatusText.Text = "未配置 AI API Key（可在设置中配置，或仅使用离线词典）";
                }
                else
                {
                    AiStatusText.Text = "点击「▶ 请求 AI」或切换上方模式开始流式精解";
                }
                AiStreamToggleButton.Content = "▶ 请求 AI";
            }
        }

        private void RenderLookupResponse(LocalLookupResponse response, bool isFromOcr)
        {
            EmptyStatePanel.Visibility = Visibility.Collapsed;
            AiSectionCard.Visibility = Visibility.Visible;
            SourceAppBadge.Text = string.IsNullOrWhiteSpace(response.SourceApp)
                ? (isFromOcr ? "来自离线 OCR" : string.Empty)
                : $"来自 {response.SourceApp}";

            // 1. English -> Chinese Offline Dictionary Card
            if (response.Dictionary is not null)
            {
                var dict = response.Dictionary;
                var primary = dict.PrimaryEntry;

                EnglishDictCard.Visibility = Visibility.Visible;
                HeadwordText.Text = primary.Word;

                if (!string.IsNullOrWhiteSpace(dict.Lemma)
                    && !string.Equals(dict.Query, dict.Lemma, StringComparison.OrdinalIgnoreCase))
                {
                    LemmaBadgeText.Text = $"{dict.Query} → {dict.Lemma}";
                    LemmaBadgeText.Visibility = Visibility.Visible;
                }
                else
                {
                    LemmaBadgeText.Visibility = Visibility.Collapsed;
                }

                PhoneticText.Text = string.IsNullOrWhiteSpace(primary.Phonetic) ? string.Empty : $"/{primary.Phonetic}/";
                double ms = response.ElapsedMicros / 1000.0;
                LookupMetaText.Text = $"第 {response.LookupCount} 次查询 · {ms:F2} ms";

                var badges = new List<string>();
                if (!string.IsNullOrWhiteSpace(primary.Pos)) badges.Add(primary.Pos);
                if (primary.Oxford) badges.Add("Oxford 3000");
                if (primary.Collins > 0) badges.Add($"Collins {primary.Collins}★");
                if (primary.Tags.Count > 0) badges.AddRange(primary.Tags.Take(5));
                if (badges.Count > 0)
                {
                    TagsBadgeText.Text = string.Join(" · ", badges);
                    TagsBadgeText.Visibility = Visibility.Visible;
                }
                else
                {
                    TagsBadgeText.Visibility = Visibility.Collapsed;
                }

                TranslationTextBox.Text = string.IsNullOrWhiteSpace(primary.DisplayTranslation)
                    ? primary.Definition
                    : primary.DisplayTranslation;

                if (primary.ExchangeSummary.Count > 0)
                {
                    ExchangeSummaryText.Text = "词形：" + string.Join(" · ", primary.ExchangeSummary);
                    ExchangeSummaryText.Visibility = Visibility.Visible;
                }
                else
                {
                    ExchangeSummaryText.Visibility = Visibility.Collapsed;
                }
            }
            else
            {
                EnglishDictCard.Visibility = Visibility.Collapsed;
            }

            // 2. Chinese -> English Reverse Offline Dictionary Card
            ReverseEntriesPanel.Children.Clear();
            if (response.ReverseDictionary is not null && response.ReverseDictionary.Entries.Count > 0)
            {
                ReverseDictCard.Visibility = Visibility.Visible;
                double ms = response.ReverseDictionary.ElapsedMicros / 1000.0;
                ReverseHeaderText.Text = $"离线中译英候选（{response.ReverseDictionary.Entries.Count} 条 · {ms:F2} ms · 点击深查）";

                foreach (var entry in response.ReverseDictionary.Entries)
                {
                    ReverseEntriesPanel.Children.Add(BuildReverseEntryCard(entry));
                }
            }
            else
            {
                ReverseDictCard.Visibility = Visibility.Collapsed;
            }

            // 3. Personal VOCAB.md Card
            RenderVocabSection(response);
        }

        private static SolidColorBrush BrushFromHex(string hex) =>
            new((Color)ColorConverter.ConvertFromString(hex)!);

        private UIElement BuildReverseEntryCard(DictionaryEntry entry)
        {
            var border = new Border
            {
                Background = BrushFromHex("#0F172A"),
                BorderBrush = BrushFromHex("#334155"),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(10, 7, 10, 7),
                Margin = new Thickness(0, 0, 0, 6),
                Cursor = Cursors.Hand
            };

            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var leftStack = new StackPanel();
            var titlePanel = new WrapPanel();
            titlePanel.Children.Add(new TextBlock
            {
                Text = entry.Word,
                Foreground = BrushFromHex("#F8FAFC"),
                FontWeight = FontWeights.SemiBold,
                FontSize = 14,
                Margin = new Thickness(0, 0, 8, 0)
            });
            if (!string.IsNullOrWhiteSpace(entry.Phonetic))
            {
                titlePanel.Children.Add(new TextBlock
                {
                    Text = $"/{entry.Phonetic}/",
                    Foreground = BrushFromHex("#94A3B8"),
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center
                });
            }
            leftStack.Children.Add(titlePanel);
            leftStack.Children.Add(new TextBlock
            {
                Text = entry.DisplayTranslation,
                Foreground = BrushFromHex("#CBD5E1"),
                FontSize = 12,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 3, 0, 0)
            });

            var speakBtn = new Button
            {
                Content = "🔊",
                ToolTip = $"朗读 {entry.Word}",
                Style = (Style)FindResource("IconButtonStyle"),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(8, 0, 0, 0)
            };
            speakBtn.Click += (_, e) =>
            {
                e.Handled = true;
                _ = _speechService.SpeakAsync(entry.Word, _settings.SpeechVoice, _settings.SpeechRate);
            };
            Grid.SetColumn(speakBtn, 1);

            grid.Children.Add(leftStack);
            grid.Children.Add(speakBtn);
            border.Child = grid;

            border.MouseLeftButtonUp += (_, _) =>
            {
                PerformLookup(entry.Word, sourceApp: "中译英反查");
            };

            return border;
        }

        private void RenderVocabSection(LocalLookupResponse response)
        {
            var vocab = response.Vocab;
            bool showVocab = vocab.Confusable is not null
                || vocab.Tracked is not null
                || vocab.VocabFileAvailable
                || response.Dictionary is not null
                || (response.ReverseDictionary?.Entries.Count > 0);

            if (!showVocab)
            {
                VocabCard.Visibility = Visibility.Collapsed;
                return;
            }

            VocabCard.Visibility = Visibility.Visible;

            if (vocab.Confusable is not null)
            {
                ConfusableBanner.Visibility = Visibility.Visible;
                ConfusableDetailText.Text =
                    $"{vocab.Confusable.Word}：{vocab.Confusable.RealMeaning}\n" +
                    $"易混词：{vocab.Confusable.ConfusedWith} · {vocab.Confusable.Distinction}";
            }
            else
            {
                ConfusableBanner.Visibility = Visibility.Collapsed;
            }

            if (vocab.Tracked is not null)
            {
                TrackedBanner.Visibility = Visibility.Visible;
                TrackedHeaderText.Text = $"已收录 · {vocab.Tracked.TierBadge}（{vocab.Tracked.RawTerm}）";
                var detail = vocab.Tracked.Meaning;
                if (!string.IsNullOrWhiteSpace(vocab.Tracked.NextReview))
                {
                    detail += $" · 下次复习：{vocab.Tracked.NextReview}";
                }
                TrackedDetailText.Text = detail;
            }
            else
            {
                TrackedBanner.Visibility = Visibility.Collapsed;
            }

            if (!vocab.VocabFileAvailable)
            {
                VocabStatusHintText.Text = "未配置 VOCAB.md（可在设置中指定）";
                AddToVocabButton.IsEnabled = false;
                AddToVocabButton.Content = "+ 加入 VOCAB.md";
            }
            else if (vocab.InInbox)
            {
                VocabStatusHintText.Text = "已在 VOCAB.md 生词池中";
                AddToVocabButton.IsEnabled = false;
                AddToVocabButton.Content = "✓ 已在生词池";
            }
            else
            {
                VocabStatusHintText.Text = "一键写入个人 VOCAB.md 生词池";
                AddToVocabButton.IsEnabled = true;
                AddToVocabButton.Content = "+ 加入 VOCAB.md 生词池";
            }
        }

        private bool HasUsableAiConfig()
        {
            if (!string.IsNullOrWhiteSpace(_settings.ApiKey))
            {
                return true;
            }
            var lower = (_settings.ApiBaseUrl ?? string.Empty).ToLowerInvariant();
            return lower.Contains("localhost") || lower.Contains("127.0.0.1");
        }

        private void StartAIStream(AIMode mode)
        {
            if (_currentResponse is null)
            {
                return;
            }

            CancelStreaming();

            long myGeneration = Interlocked.Increment(ref _streamGeneration);
            _streamCts = new CancellationTokenSource();
            var ct = _streamCts.Token;

            _isStreaming = true;
            _aiOutputBuilder.Clear();
            _reasoningBuilder.Clear();
            AiOutputTextBox.Text = string.Empty;
            ReasoningTextBox.Text = string.Empty;
            ReasoningExpander.Visibility = Visibility.Collapsed;
            AiStatusText.Text = $"正在流式请求 {mode.DisplayName()} ({_settings.Model})...";
            AiStreamToggleButton.Content = "■ 停止";

            string query = _currentResponse.Query;
            string? contextHint = BuildContextHint(_currentResponse);

            _ = Task.Run(async () =>
            {
                try
                {
                    var spec = _engine.BuildAIRequest(query, mode, contextHint);
                    await foreach (var ev in _aiService.StreamAsync(spec, ct).ConfigureAwait(false))
                    {
                        if (ct.IsCancellationRequested || Volatile.Read(ref _streamGeneration) != myGeneration)
                        {
                            return;
                        }

                        await Dispatcher.InvokeAsync(() =>
                        {
                            if (Volatile.Read(ref _streamGeneration) != myGeneration)
                            {
                                return;
                            }
                            if (ev.Type == SseEventType.Delta)
                            {
                                _aiOutputBuilder.Append(ev.Text);
                                AiOutputTextBox.Text = _aiOutputBuilder.ToString();
                                AiOutputTextBox.ScrollToEnd();
                            }
                            else if (ev.Type == SseEventType.Reasoning)
                            {
                                _reasoningBuilder.Append(ev.Text);
                                ReasoningTextBox.Text = _reasoningBuilder.ToString();
                                ReasoningExpander.Visibility = Visibility.Visible;
                            }
                        });
                    }

                    await Dispatcher.InvokeAsync(() =>
                    {
                        if (Volatile.Read(ref _streamGeneration) != myGeneration)
                        {
                            return;
                        }
                        AiStatusText.Text = $"{mode.DisplayName()}完成（{_settings.Model}）";
                    });
                }
                catch (OperationCanceledException)
                {
                    await Dispatcher.InvokeAsync(() =>
                    {
                        if (Volatile.Read(ref _streamGeneration) != myGeneration)
                        {
                            return;
                        }
                        AiStatusText.Text = "已停止流式输出";
                    });
                }
                catch (Exception ex)
                {
                    await Dispatcher.InvokeAsync(() =>
                    {
                        if (Volatile.Read(ref _streamGeneration) != myGeneration)
                        {
                            return;
                        }
                        AiStatusText.Text = $"AI 请求失败：{ex.Message}";
                    });
                }
                finally
                {
                    await Dispatcher.InvokeAsync(() =>
                    {
                        if (Volatile.Read(ref _streamGeneration) == myGeneration)
                        {
                            _isStreaming = false;
                            AiStreamToggleButton.Content = "▶ 重新请求";
                        }
                    });
                }
            }, ct);
        }

        private void CancelStreaming()
        {
            Interlocked.Increment(ref _streamGeneration);
            if (_streamCts is not null)
            {
                try { _streamCts.Cancel(); } catch { }
                _streamCts.Dispose();
                _streamCts = null;
            }
            _isStreaming = false;
            AiStreamToggleButton.Content = "▶ 请求 AI";
        }

        private static string? BuildContextHint(LocalLookupResponse response)
        {
            if (response.Dictionary is not null)
            {
                var p = response.Dictionary.PrimaryEntry;
                return $"Offline ECDICT: {p.Word} /{p.Phonetic}/ {p.DisplayTranslation}";
            }
            if (response.ReverseDictionary is not null && response.ReverseDictionary.Entries.Count > 0)
            {
                var top = string.Join(", ", response.ReverseDictionary.Entries.Take(4).Select(e => e.Word));
                return $"Offline reverse candidates: {top}";
            }
            return null;
        }

        private void HighlightSelectedMode()
        {
            var activeBg = BrushFromHex("#0284C7");
            var inactiveBg = BrushFromHex("#1E293B");
            var activeFg = Brushes.White;
            var inactiveFg = BrushFromHex("#CBD5E1");

            foreach (var child in AiModePanel.Children.OfType<Button>())
            {
                var isSelected = string.Equals(child.Tag as string, _selectedMode.WireValue(), StringComparison.Ordinal);
                child.Background = isSelected ? activeBg : inactiveBg;
                child.Foreground = isSelected ? activeFg : inactiveFg;
            }
        }

        public void ShowToast(string message, bool isError = false, int durationMs = 3000)
        {
            _toastCts?.Cancel();
            _toastCts?.Dispose();
            _toastCts = new CancellationTokenSource();
            var ct = _toastCts.Token;

            ToastBar.Background = BrushFromHex(isError ? "#7F1D1D" : "#0F2942");
            ToastText.Foreground = BrushFromHex(isError ? "#FECACA" : "#E0F2FE");
            ToastText.Text = message;
            ToastBar.Visibility = Visibility.Visible;

            _ = Task.Delay(durationMs, ct).ContinueWith(t =>
            {
                if (!t.IsCanceled)
                {
                    Dispatcher.Invoke(() => ToastBar.Visibility = Visibility.Collapsed);
                }
            }, TaskScheduler.Default);
        }

        private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (e.ButtonState == MouseButtonState.Pressed)
            {
                DragMove();
            }
        }

        private void PinButton_Click(object sender, RoutedEventArgs e)
        {
            _isPinned = !_isPinned;
            PinButton.Foreground = _isPinned
                ? BrushFromHex("#38BDF8")
                : BrushFromHex("#CBD5E1");
            PinButton.Background = _isPinned
                ? BrushFromHex("#0F2942")
                : Brushes.Transparent;
            ShowToast(_isPinned ? "已固定浮窗（不会自动隐藏）" : "已取消固定");
        }

        private void OcrButton_Click(object sender, RoutedEventArgs e)
        {
            _onTriggerOcr();
        }

        private void SettingsButton_Click(object sender, RoutedEventArgs e)
        {
            _onOpenSettings();
        }

        private void CloseButton_Click(object sender, RoutedEventArgs e)
        {
            HidePanel();
        }

        private void Window_PreviewKeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Escape)
            {
                e.Handled = true;
                HidePanel();
            }
        }

        private void Window_Deactivated(object sender, EventArgs e)
        {
            if (!_isPinned && IsVisible)
            {
                HidePanel();
            }
        }

        private void SearchTextBox_PreviewMouseDown(object sender, MouseButtonEventArgs e)
        {
            SetNoActivateStyle(enable: false);
            if (!IsActive)
            {
                Activate();
            }
            SearchTextBox.Focus();
        }

        private void SearchTextBox_KeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Enter)
            {
                e.Handled = true;
                PerformLookup(SearchTextBox.Text, sourceApp: "快速输入");
            }
        }

        private void SearchButton_Click(object sender, RoutedEventArgs e)
        {
            PerformLookup(SearchTextBox.Text, sourceApp: "快速输入");
        }

        private void SpeakPrimaryButton_Click(object sender, RoutedEventArgs e)
        {
            if (_currentResponse is null)
            {
                return;
            }

            string textToSpeak;
            if (_currentResponse.Dictionary is not null)
            {
                textToSpeak = _currentResponse.Dictionary.PrimaryEntry.Word;
            }
            else if (_currentResponse.ReverseDictionary is not null && _currentResponse.ReverseDictionary.Entries.Count > 0)
            {
                // Chinese -> English reverse lookup speaks the top matched English candidate automatically.
                textToSpeak = _currentResponse.ReverseDictionary.Entries[0].Word;
            }
            else
            {
                textToSpeak = _currentResponse.Query;
            }

            _ = _speechService.SpeakAsync(textToSpeak, _settings.SpeechVoice, _settings.SpeechRate);
        }

        private void AddToVocabButton_Click(object sender, RoutedEventArgs e)
        {
            if (_currentResponse is null)
            {
                return;
            }

            string term;
            string meaning;
            if (_currentResponse.Dictionary is not null)
            {
                var p = _currentResponse.Dictionary.PrimaryEntry;
                term = _currentResponse.Dictionary.Lemma ?? p.Word;
                meaning = p.DisplayTranslation;
            }
            else if (_currentResponse.ReverseDictionary is not null && _currentResponse.ReverseDictionary.Entries.Count > 0)
            {
                var first = _currentResponse.ReverseDictionary.Entries[0];
                term = first.Word;
                meaning = string.IsNullOrWhiteSpace(first.DisplayTranslation)
                    ? _currentResponse.Query
                    : first.DisplayTranslation;
            }
            else
            {
                term = _currentResponse.Query;
                meaning = _aiOutputBuilder.Length > 0
                    ? _aiOutputBuilder.ToString().Split('\n')[0].Trim()
                    : "待补充释义";
            }

            if (meaning.Length > 80)
            {
                meaning = meaning[..80] + "...";
            }

            try
            {
                var source = string.IsNullOrWhiteSpace(_currentResponse.SourceApp) ? "LexiSnap Windows" : _currentResponse.SourceApp;
                var result = _engine.AddToVocabInbox(source, term, meaning);
                if (result.Status == AddInboxStatus.Added || result.Status == AddInboxStatus.AlreadyExists)
                {
                    _currentResponse.Vocab.InInbox = true;
                    RenderVocabSection(_currentResponse);
                    ShowToast(result.Message, isError: false);
                }
                else
                {
                    ShowToast(result.Message, isError: true);
                }
            }
            catch (Exception ex)
            {
                ShowToast($"写入 VOCAB.md 失败：{ex.Message}", isError: true);
            }
        }

        private void AiModeButton_Click(object sender, RoutedEventArgs e)
        {
            if (sender is not Button btn || btn.Tag is not string wire)
            {
                return;
            }
            _selectedMode = wire switch
            {
                "explain_word_plain" => AIMode.ExplainWordPlain,
                "translate" => AIMode.Translate,
                "polish" => AIMode.Polish,
                "summarize" => AIMode.Summarize,
                "explain_sentence_plain" => AIMode.ExplainSentencePlain,
                "explain_error" => AIMode.ExplainError,
                _ => AIMode.Translate
            };
            HighlightSelectedMode();
            StartAIStream(_selectedMode);
        }

        private void AiStreamToggleButton_Click(object sender, RoutedEventArgs e)
        {
            if (_isStreaming)
            {
                CancelStreaming();
            }
            else
            {
                StartAIStream(_selectedMode);
            }
        }

        private void CopyAiButton_Click(object sender, RoutedEventArgs e)
        {
            var text = AiOutputTextBox.Text;
            if (string.IsNullOrWhiteSpace(text))
            {
                ShowToast("暂无可复制的 AI 内容");
                return;
            }
            try
            {
                Clipboard.SetText(text);
                ShowToast("已复制 AI 输出到剪贴板");
            }
            catch (Exception ex)
            {
                ShowToast($"复制失败：{ex.Message}", isError: true);
            }
        }
    }
}
