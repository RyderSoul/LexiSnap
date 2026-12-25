using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;
using Drawing = System.Drawing;
using DrawingImaging = System.Drawing.Imaging;

namespace LexiSnap.Windows.Services
{
    public sealed class OcrRecognitionResult
    {
        public bool Ok { get; init; }
        public string Text { get; init; } = string.Empty;
        public string Error { get; init; } = string.Empty;
        public string EngineLanguage { get; init; } = string.Empty;
    }

    public sealed class OcrService
    {
        private static readonly Regex CjkSpaceRegex = new(
            @"(?<=[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef])\s+(?=[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef])",
            RegexOptions.Compiled);

        public static byte[] CaptureScreenRegionPng(int physicalX, int physicalY, int physicalWidth, int physicalHeight)
        {
            if (physicalWidth < 4 || physicalHeight < 4)
            {
                throw new ArgumentException("框选区域过小，无法进行 OCR 识别。");
            }

            using var bitmap = new Drawing.Bitmap(physicalWidth, physicalHeight, DrawingImaging.PixelFormat.Format32bppArgb);
            using (var graphics = Drawing.Graphics.FromImage(bitmap))
            {
                graphics.CopyFromScreen(
                    physicalX,
                    physicalY,
                    0,
                    0,
                    new Drawing.Size(physicalWidth, physicalHeight),
                    Drawing.CopyPixelOperation.SourceCopy);
            }

            using var ms = new MemoryStream();
            bitmap.Save(ms, DrawingImaging.ImageFormat.Png);
            return ms.ToArray();
        }

        public async Task<OcrRecognitionResult> RecognizePngAsync(byte[] pngBytes)
        {
            if (pngBytes is null || pngBytes.Length == 0)
            {
                return new OcrRecognitionResult { Ok = false, Error = "截图数据为空。" };
            }

            try
            {
                using var ras = new InMemoryRandomAccessStream();
                using (var outputStream = ras.GetOutputStreamAt(0))
                using (var writer = new DataWriter(outputStream))
                {
                    writer.WriteBytes(pngBytes);
                    await writer.StoreAsync();
                    await writer.FlushAsync();
                    writer.DetachStream();
                }

                ras.Seek(0);
                var decoder = await BitmapDecoder.CreateAsync(ras);

                uint maxDim = OcrEngine.MaxImageDimension;
                SoftwareBitmap softwareBitmap;
                if (maxDim > 0 && (decoder.PixelWidth > maxDim || decoder.PixelHeight > maxDim))
                {
                    double scale = Math.Min(
                        (double)maxDim / decoder.PixelWidth,
                        (double)maxDim / decoder.PixelHeight);
                    var transform = new BitmapTransform
                    {
                        ScaledWidth = Math.Max(1u, (uint)Math.Floor(decoder.PixelWidth * scale)),
                        ScaledHeight = Math.Max(1u, (uint)Math.Floor(decoder.PixelHeight * scale)),
                        InterpolationMode = BitmapInterpolationMode.Fant
                    };
                    softwareBitmap = await decoder.GetSoftwareBitmapAsync(
                        BitmapPixelFormat.Bgra8,
                        BitmapAlphaMode.Premultiplied,
                        transform,
                        ExifOrientationMode.RespectExifOrientation,
                        ColorManagementMode.DoNotColorManage);
                }
                else
                {
                    softwareBitmap = await decoder.GetSoftwareBitmapAsync(
                        BitmapPixelFormat.Bgra8,
                        BitmapAlphaMode.Premultiplied);
                }

                using (softwareBitmap)
                {
                    var engines = ResolveEngines();
                    if (engines.Count == 0)
                    {
                        return new OcrRecognitionResult
                        {
                            Ok = false,
                            Error = "未检测到可用的 Windows 离线 OCR 语言包，请在 Windows「设置 → 时间和语言 → 语言和区域」安装中文或英文语言功能（OCR）。"
                        };
                    }

                    string bestText = string.Empty;
                    string bestLang = string.Empty;

                    foreach (var (langTag, engine) in engines)
                    {
                        var ocrResult = await engine.RecognizeAsync(softwareBitmap);
                        var normalized = NormalizeOcrText(ocrResult);
                        if (string.IsNullOrWhiteSpace(normalized))
                        {
                            continue;
                        }

                        // Prefer Chinese+English engine when CJK characters are present; otherwise prefer longer clean result.
                        if (string.IsNullOrEmpty(bestText)
                            || (ContainsCjk(normalized) && !ContainsCjk(bestText))
                            || normalized.Length > bestText.Length + 4)
                        {
                            bestText = normalized;
                            bestLang = langTag;
                        }

                        // If zh-Hans already recognized clear CJK or solid text, no need for extra pass unless empty.
                        if (langTag.StartsWith("zh", StringComparison.OrdinalIgnoreCase) && ContainsCjk(normalized))
                        {
                            break;
                        }
                    }

                    if (string.IsNullOrWhiteSpace(bestText))
                    {
                        return new OcrRecognitionResult
                        {
                            Ok = false,
                            Error = "区域内未识别到文字。"
                        };
                    }

                    return new OcrRecognitionResult
                    {
                        Ok = true,
                        Text = bestText,
                        EngineLanguage = bestLang
                    };
                }
            }
            catch (Exception ex)
            {
                return new OcrRecognitionResult
                {
                    Ok = false,
                    Error = $"离线 OCR 识别失败：{ex.Message}"
                };
            }
        }

        private static List<(string Tag, OcrEngine Engine)> ResolveEngines()
        {
            var list = new List<(string Tag, OcrEngine Engine)>();
            var addedTags = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            var preferredTags = new[] { "zh-Hans-CN", "zh-CN", "en-US", "en-GB" };
            foreach (var tag in preferredTags)
            {
                TryAddLanguageEngine(tag, list, addedTags);
            }

            foreach (var available in OcrEngine.AvailableRecognizerLanguages)
            {
                if (list.Count >= 2)
                {
                    break;
                }
                TryAddLanguageEngine(available.LanguageTag, list, addedTags);
            }

            if (list.Count == 0)
            {
                try
                {
                    var fallback = OcrEngine.TryCreateFromUserProfileLanguages();
                    if (fallback is not null)
                    {
                        list.Add((fallback.RecognizerLanguage?.LanguageTag ?? "user-profile", fallback));
                    }
                }
                catch
                {
                    // TryCreateFromUserProfileLanguages may fail in unpackaged desktop contexts.
                }
            }

            return list;
        }

        private static void TryAddLanguageEngine(
            string languageTag,
            List<(string Tag, OcrEngine Engine)> target,
            HashSet<string> addedTags)
        {
            if (addedTags.Contains(languageTag))
            {
                return;
            }
            try
            {
                var lang = new Language(languageTag);
                if (!OcrEngine.IsLanguageSupported(lang))
                {
                    return;
                }
                var engine = OcrEngine.TryCreateFromLanguage(lang);
                if (engine is not null)
                {
                    addedTags.Add(languageTag);
                    target.Add((languageTag, engine));
                }
            }
            catch
            {
                // Ignore unsupported language tags.
            }
        }

        private static string NormalizeOcrText(OcrResult result)
        {
            if (result.Lines is null || result.Lines.Count == 0)
            {
                return (result.Text ?? string.Empty).Trim();
            }

            var sb = new StringBuilder();
            foreach (var line in result.Lines)
            {
                var cleaned = CjkSpaceRegex.Replace(line.Text ?? string.Empty, string.Empty).Trim();
                if (string.IsNullOrEmpty(cleaned))
                {
                    continue;
                }
                if (sb.Length > 0)
                {
                    sb.AppendLine();
                }
                sb.Append(cleaned);
            }
            return sb.ToString().Trim();
        }

        private static bool ContainsCjk(string text)
        {
            return text.Any(c => c >= '\u4e00' && c <= '\u9fff');
        }
    }
}
