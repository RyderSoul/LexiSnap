using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using LexiSnap.Windows.Interop;
using LexiSnap.Windows.Models;
using LexiSnap.Windows.Services;
using Microsoft.Win32;

namespace LexiSnap.Windows.Views
{
    public partial class SettingsWindow : Window
    {
        private readonly LexiSnapEngineClient _engine;
        private readonly AIStreamService _aiService;
        private readonly UpdateCheckService _updateService;
        private IReadOnlyList<string> _hotKeyWarnings;
        private readonly Action _onSettingsSaved;

        private string _lastKnownOrigin = string.Empty;
        private string? _latestReleaseUrl;
        private AppSettings _loadedSettings = new();

        public SettingsWindow(
            LexiSnapEngineClient engine,
            AIStreamService aiService,
            UpdateCheckService updateService,
            IReadOnlyList<string> hotKeyWarnings,
            Action onSettingsSaved)
        {
            InitializeComponent();
            _engine = engine;
            _aiService = aiService;
            _updateService = updateService;
            _hotKeyWarnings = hotKeyWarnings;
            _onSettingsSaved = onSettingsSaved;

            LoadFromEngine();
        }

        public void RefreshHotKeyWarnings(IReadOnlyList<string> warnings)
        {
            _hotKeyWarnings = warnings;
            if (_hotKeyWarnings.Count > 0)
            {
                HotKeyWarningText.Text = string.Join("\n", _hotKeyWarnings);
                HotKeyWarningText.Visibility = Visibility.Visible;
            }
            else
            {
                HotKeyWarningText.Visibility = Visibility.Collapsed;
            }
        }

        public void LoadFromEngine()
        {
            _loadedSettings = _engine.GetSettings();

            BaseUrlTextBox.Text = _loadedSettings.ApiBaseUrl;
            _lastKnownOrigin = ExtractOrigin(_loadedSettings.ApiBaseUrl);
            ApiKeyPasswordBox.Password = _loadedSettings.ApiKey;
            DomainClearedHintText.Visibility = Visibility.Collapsed;

            ModelComboBox.ItemsSource = new[] { _loadedSettings.Model };
            ModelComboBox.Text = _loadedSettings.Model;

            CustomPromptTextBox.Text = _loadedSettings.CustomPrompt;
            AutoStreamWordsCheckBox.IsChecked = _loadedSettings.AutoStreamAIForWords;
            AutoStreamOcrCheckBox.IsChecked = _loadedSettings.AutoStreamAIForOCR;

            EcdictPathTextBox.Text = _loadedSettings.EcdictDbPath;
            VocabPathTextBox.Text = _loadedSettings.VocabFilePath;

            SpeechVoiceComboBox.Text = string.IsNullOrWhiteSpace(_loadedSettings.SpeechVoice)
                ? "en-US"
                : _loadedSettings.SpeechVoice;
            SpeechRateSlider.Value = Math.Clamp(_loadedSettings.SpeechRate, 0.30, 0.80);
            SpeechRateLabel.Text = $"语速：{SpeechRateSlider.Value:F2}";

            AutoStartCheckBox.IsChecked = AutoStartService.IsEnabled();

            RefreshHotKeyWarnings(_hotKeyWarnings);

            UpdateStatusText.Text = $"当前版本：v{_updateService.CurrentVersion}（仓库：{UpdateCheckService.RepoOwner}/{UpdateCheckService.RepoName}）";
            RefreshLocalStatuses();
        }

        private void RefreshLocalStatuses()
        {
            try
            {
                var dict = _engine.GetDictionaryStatus();
                if (dict.Available)
                {
                    var kind = dict.IsSample ? "内置精简词库" : "完整离线词库";
                    EcdictStatusText.Text = $"状态：已加载 {kind}（{dict.EntryCount:N0} 词条）· {dict.Path}";
                }
                else
                {
                    EcdictStatusText.Text = "状态：未找到可用离线词典";
                }
            }
            catch (Exception ex)
            {
                EcdictStatusText.Text = $"词典状态检查失败：{ex.Message}";
            }

            try
            {
                var vocab = _engine.GetVocabSummary();
                if (vocab.Available)
                {
                    VocabSummaryText.Text =
                        $"状态：已连接（追踪 {vocab.TrackedCount} 词 · 易混 {vocab.ConfusableCount} 词 · 生词池 {vocab.InboxCount} 词）";
                }
                else
                {
                    VocabSummaryText.Text = "状态：未检测到 VOCAB.md 文件";
                }
            }
            catch (Exception ex)
            {
                VocabSummaryText.Text = $"VOCAB.md 状态读取失败：{ex.Message}";
            }
        }

        private AppSettings BuildDraftSettings()
        {
            EnforceOriginKeySafety();
            var draft = _loadedSettings.Clone();
            draft.ApiBaseUrl = BaseUrlTextBox.Text.Trim();
            draft.ApiKey = ApiKeyPasswordBox.Password.Trim();
            draft.Model = string.IsNullOrWhiteSpace(ModelComboBox.Text) ? "gpt-4o-mini" : ModelComboBox.Text.Trim();
            draft.CustomPrompt = CustomPromptTextBox.Text ?? string.Empty;
            draft.AutoStreamAIForWords = AutoStreamWordsCheckBox.IsChecked == true;
            draft.AutoStreamAIForOCR = AutoStreamOcrCheckBox.IsChecked == true;
            draft.EcdictDbPath = EcdictPathTextBox.Text.Trim();
            draft.VocabFilePath = VocabPathTextBox.Text.Trim();
            draft.SpeechVoice = string.IsNullOrWhiteSpace(SpeechVoiceComboBox.Text) ? "en-US" : SpeechVoiceComboBox.Text.Trim();
            draft.SpeechRate = (float)SpeechRateSlider.Value;
            return draft;
        }

        private void BaseUrlTextBox_LostFocus(object sender, RoutedEventArgs e)
        {
            EnforceOriginKeySafety();
        }

        private void EnforceOriginKeySafety()
        {
            var newOrigin = ExtractOrigin(BaseUrlTextBox.Text);
            bool originClearedOrInvalid = string.IsNullOrEmpty(newOrigin) && !string.IsNullOrEmpty(_lastKnownOrigin);
            bool originChanged = !string.IsNullOrEmpty(_lastKnownOrigin)
                && !string.IsNullOrEmpty(newOrigin)
                && !string.Equals(_lastKnownOrigin, newOrigin, StringComparison.OrdinalIgnoreCase);

            if (originClearedOrInvalid || originChanged)
            {
                if (!string.IsNullOrEmpty(ApiKeyPasswordBox.Password))
                {
                    ApiKeyPasswordBox.Password = string.Empty;
                    DomainClearedHintText.Text = originClearedOrInvalid
                        ? "检测到 Base URL 被清空或格式无效，已自动清空旧 API Key 以防误发。"
                        : $"检测到 AI 网关源地址变更（{_lastKnownOrigin} → {newOrigin}），已自动清空旧 API Key 以防泄露。";
                    DomainClearedHintText.Visibility = Visibility.Visible;
                }
            }

            _lastKnownOrigin = newOrigin;
        }

        private static string ExtractOrigin(string rawUrl)
        {
            var trimmed = (rawUrl ?? string.Empty).Trim();
            if (string.IsNullOrEmpty(trimmed))
            {
                return string.Empty;
            }
            if (!trimmed.Contains("://", StringComparison.Ordinal))
            {
                var lower = trimmed.ToLowerInvariant();
                bool isLocal = lower.StartsWith("localhost", StringComparison.Ordinal)
                    || lower.StartsWith("127.0.0.1", StringComparison.Ordinal)
                    || lower.StartsWith("0.0.0.0", StringComparison.Ordinal)
                    || lower.StartsWith("[::1]", StringComparison.Ordinal);
                trimmed = (isLocal ? "http://" : "https://") + trimmed;
            }
            if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri) || string.IsNullOrEmpty(uri.Host))
            {
                return string.Empty;
            }
            return $"{uri.Scheme.ToLowerInvariant()}://{uri.Host.ToLowerInvariant()}:{uri.Port}";
        }

        private static SolidColorBrush BrushFromHex(string hex) =>
            new((Color)ColorConverter.ConvertFromString(hex)!);

        private async void FetchModelsButton_Click(object sender, RoutedEventArgs e)
        {
            FetchModelsButton.IsEnabled = false;
            AiTestStatusText.Foreground = BrushFromHex("#94A3B8");
            AiTestStatusText.Text = "正在从上游拉取可用模型列表...";

            var draft = BuildDraftSettings();
            var (ok, models, error) = await _aiService.FetchAvailableModelsAsync(draft.ApiBaseUrl, draft.ApiKey);

            if (ok)
            {
                var current = ModelComboBox.Text.Trim();
                ModelComboBox.ItemsSource = models;
                if (!string.IsNullOrEmpty(current) && models.Contains(current, StringComparer.OrdinalIgnoreCase))
                {
                    ModelComboBox.Text = current;
                }
                else if (models.Count > 0)
                {
                    ModelComboBox.SelectedIndex = 0;
                }
                ModelComboBox.IsDropDownOpen = true;
                AiTestStatusText.Foreground = BrushFromHex("#4ADE80");
                AiTestStatusText.Text = $"已获取 {models.Count} 个可用模型。";
            }
            else
            {
                AiTestStatusText.Foreground = BrushFromHex("#F87171");
                AiTestStatusText.Text = $"获取模型失败：{error}";
            }

            FetchModelsButton.IsEnabled = true;
        }

        private async void TestConnectionButton_Click(object sender, RoutedEventArgs e)
        {
            TestConnectionButton.IsEnabled = false;
            AiTestStatusText.Foreground = BrushFromHex("#94A3B8");
            AiTestStatusText.Text = "正在使用当前草稿测试 AI 连接...";

            var draft = BuildDraftSettings();
            var (ok, msg) = await _aiService.TestConnectionAsync(_engine, draft);

            AiTestStatusText.Foreground = BrushFromHex(ok ? "#4ADE80" : "#F87171");
            AiTestStatusText.Text = msg;
            TestConnectionButton.IsEnabled = true;
        }

        private void BrowseEcdictButton_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new OpenFileDialog
            {
                Title = "选择离线 ECDICT SQLite 词典",
                Filter = "SQLite 词典 (*.db;*.sqlite)|*.db;*.sqlite|所有文件 (*.*)|*.*"
            };
            if (dialog.ShowDialog(this) == true)
            {
                EcdictPathTextBox.Text = dialog.FileName;
            }
        }

        private void BrowseVocabButton_Click(object sender, RoutedEventArgs e)
        {
            var dialog = new OpenFileDialog
            {
                Title = "选择个人 VOCAB.md 词库文件",
                Filter = "Markdown 文件 (*.md)|*.md|所有文件 (*.*)|*.*"
            };
            if (dialog.ShowDialog(this) == true)
            {
                VocabPathTextBox.Text = dialog.FileName;
            }
        }

        private void SpeechRateSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
        {
            if (SpeechRateLabel is not null)
            {
                SpeechRateLabel.Text = $"语速：{e.NewValue:F2}";
            }
        }

        public async Task TriggerUpdateCheckAsync()
        {
            CheckUpdateButton.IsEnabled = false;
            OpenReleaseButton.Visibility = Visibility.Collapsed;
            UpdateStatusText.Foreground = BrushFromHex("#94A3B8");
            UpdateStatusText.Text = "正在检查 GitHub 最新版本...";

            var result = await _updateService.CheckForUpdatesAsync();
            if (result.IsSuccess && result.HasUpdate && result.LatestRelease is not null)
            {
                _latestReleaseUrl = result.LatestRelease.WindowsDownloadUrl ?? result.LatestRelease.HtmlUrl;
                UpdateStatusText.Foreground = BrushFromHex("#38BDF8");
                UpdateStatusText.Text = result.Message;
                OpenReleaseButton.Content = result.LatestRelease.WindowsDownloadUrl is not null
                    ? "下载 Windows 安装包"
                    : "打开发布页";
                OpenReleaseButton.Visibility = Visibility.Visible;
            }
            else if (result.IsSuccess)
            {
                UpdateStatusText.Foreground = BrushFromHex("#4ADE80");
                UpdateStatusText.Text = result.Message;
            }
            else
            {
                UpdateStatusText.Foreground = BrushFromHex("#F87171");
                UpdateStatusText.Text = result.Message;
            }

            CheckUpdateButton.IsEnabled = true;
        }

        private async void CheckUpdateButton_Click(object sender, RoutedEventArgs e)
        {
            await TriggerUpdateCheckAsync();
        }

        private void OpenReleaseButton_Click(object sender, RoutedEventArgs e)
        {
            if (string.IsNullOrWhiteSpace(_latestReleaseUrl))
            {
                return;
            }
            try
            {
                Process.Start(new ProcessStartInfo(_latestReleaseUrl) { UseShellExecute = true });
            }
            catch (Exception ex)
            {
                UpdateStatusText.Text = $"无法打开浏览器：{ex.Message}";
            }
        }

        private void SaveButton_Click(object sender, RoutedEventArgs e)
        {
            try
            {
                var draft = BuildDraftSettings();
                _engine.SaveSettings(draft);
                _loadedSettings = draft;

                var (autoOk, autoMsg) = AutoStartService.SetEnabled(AutoStartCheckBox.IsChecked == true);
                RefreshLocalStatuses();
                _onSettingsSaved();

                SaveStatusText.Foreground = BrushFromHex(autoOk ? "#4ADE80" : "#FBBF24");
                SaveStatusText.Text = autoOk ? "设置已保存。" : $"核心设置已保存，但{autoMsg}";
            }
            catch (Exception ex)
            {
                SaveStatusText.Foreground = BrushFromHex("#F87171");
                SaveStatusText.Text = $"保存失败：{ex.Message}";
            }
        }

        private void CloseButton_Click(object sender, RoutedEventArgs e)
        {
            Close();
        }
    }
}
