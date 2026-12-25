using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;

namespace LexiSnap.Windows.Services
{
    public sealed class GitHubReleaseInfo
    {
        public string Version { get; init; } = string.Empty;
        public string TagName { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Notes { get; init; } = string.Empty;
        public string HtmlUrl { get; init; } = string.Empty;
        public string? WindowsDownloadUrl { get; init; }
        public string? Sha256Url { get; init; }
        public string PublishedAt { get; init; } = string.Empty;
    }

    public sealed class UpdateCheckResult
    {
        public bool IsSuccess { get; init; }
        public bool HasUpdate { get; init; }
        public string CurrentVersion { get; init; } = string.Empty;
        public GitHubReleaseInfo? LatestRelease { get; init; }
        public string Message { get; init; } = string.Empty;
    }

    public sealed class UpdateCheckService : IDisposable
    {
        public const string RepoOwner = "RyderSoul";
        public const string RepoName = "LexiSnap";

        private readonly HttpClient _httpClient;

        public string CurrentVersion { get; }

        public UpdateCheckService()
        {
            var assembly = Assembly.GetExecutingAssembly();
            var infoVersion = assembly
                .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?
                .InformationalVersion;
            if (!string.IsNullOrWhiteSpace(infoVersion))
            {
                int plusIdx = infoVersion.IndexOf('+');
                var cleaned = plusIdx >= 0 ? infoVersion[..plusIdx] : infoVersion;
                CurrentVersion = NormalizeVersion(cleaned);
            }
            else
            {
                var version = assembly.GetName().Version;
                CurrentVersion = version is not null
                    ? $"{version.Major}.{version.Minor}.{Math.Max(0, version.Build)}"
                    : "0.2.0";
            }

            _httpClient = new HttpClient
            {
                Timeout = TimeSpan.FromSeconds(15)
            };
        }

        public void Dispose()
        {
            _httpClient.Dispose();
        }

        public async Task<UpdateCheckResult> CheckForUpdatesAsync(CancellationToken cancellationToken = default)
        {
            var apiUrl = $"https://api.github.com/repos/{RepoOwner}/{RepoName}/releases/latest";
            using var request = new HttpRequestMessage(HttpMethod.Get, apiUrl);
            request.Headers.TryAddWithoutValidation("Accept", "application/vnd.github+json");
            request.Headers.TryAddWithoutValidation("User-Agent", $"LexiSnap-Windows/{CurrentVersion}");

            try
            {
                using var response = await _httpClient.SendAsync(request, cancellationToken).ConfigureAwait(false);
                if ((int)response.StatusCode == 404)
                {
                    return new UpdateCheckResult
                    {
                        IsSuccess = false,
                        HasUpdate = false,
                        CurrentVersion = CurrentVersion,
                        Message = "未找到可访问的发布版本（HTTP 404）。"
                    };
                }

                if (!response.IsSuccessStatusCode)
                {
                    return new UpdateCheckResult
                    {
                        IsSuccess = false,
                        CurrentVersion = CurrentVersion,
                        Message = $"GitHub API 返回 HTTP {(int)response.StatusCode}"
                    };
                }

                var json = await response.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
                var dto = JsonSerializer.Deserialize<GitHubReleaseDto>(json);
                if (dto is null || string.IsNullOrWhiteSpace(dto.TagName))
                {
                    return new UpdateCheckResult
                    {
                        IsSuccess = false,
                        CurrentVersion = CurrentVersion,
                        Message = "无法解析 GitHub Release 响应。"
                    };
                }

                var remoteVersion = NormalizeVersion(dto.TagName);
                var localVersion = NormalizeVersion(CurrentVersion);

                var winZip = dto.Assets?.FirstOrDefault(a =>
                    a.Name.Contains("windows", StringComparison.OrdinalIgnoreCase)
                    && a.Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase));

                var shaAsset = winZip is not null
                    ? dto.Assets?.FirstOrDefault(a => string.Equals(a.Name, winZip.Name + ".sha256", StringComparison.OrdinalIgnoreCase))
                    : null;

                var release = new GitHubReleaseInfo
                {
                    Version = remoteVersion,
                    TagName = dto.TagName,
                    Title = string.IsNullOrWhiteSpace(dto.Name) ? dto.TagName : dto.Name,
                    Notes = dto.Body ?? string.Empty,
                    HtmlUrl = string.IsNullOrWhiteSpace(dto.HtmlUrl)
                        ? $"https://github.com/{RepoOwner}/{RepoName}/releases"
                        : dto.HtmlUrl,
                    WindowsDownloadUrl = winZip?.BrowserDownloadUrl,
                    Sha256Url = shaAsset?.BrowserDownloadUrl,
                    PublishedAt = dto.PublishedAt ?? string.Empty
                };

                if (CompareVersions(remoteVersion, localVersion) > 0)
                {
                    return new UpdateCheckResult
                    {
                        IsSuccess = true,
                        HasUpdate = true,
                        CurrentVersion = CurrentVersion,
                        LatestRelease = release,
                        Message = $"发现新版本 {release.TagName}（当前 v{CurrentVersion}）。"
                    };
                }

                return new UpdateCheckResult
                {
                    IsSuccess = true,
                    HasUpdate = false,
                    CurrentVersion = CurrentVersion,
                    LatestRelease = release,
                    Message = $"当前已是最新版本 v{CurrentVersion}。"
                };
            }
            catch (Exception ex)
            {
                return new UpdateCheckResult
                {
                    IsSuccess = false,
                    CurrentVersion = CurrentVersion,
                    Message = $"检查更新失败：{ex.Message}"
                };
            }
        }

        public static string NormalizeVersion(string raw)
        {
            var trimmed = (raw ?? string.Empty).Trim();
            if (trimmed.StartsWith("v", StringComparison.OrdinalIgnoreCase))
            {
                trimmed = trimmed[1..];
            }
            var dashIdx = trimmed.IndexOf('-');
            if (dashIdx >= 0)
            {
                trimmed = trimmed[..dashIdx];
            }
            return trimmed;
        }

        public static int CompareVersions(string left, string right)
        {
            var lParts = ParseParts(left);
            var rParts = ParseParts(right);
            var maxLen = Math.Max(lParts.Length, rParts.Length);
            for (int i = 0; i < maxLen; i++)
            {
                var l = i < lParts.Length ? lParts[i] : 0;
                var r = i < rParts.Length ? rParts[i] : 0;
                if (l != r)
                {
                    return l.CompareTo(r);
                }
            }
            return 0;
        }

        private static int[] ParseParts(string version)
        {
            return NormalizeVersion(version)
                .Split('.', StringSplitOptions.RemoveEmptyEntries)
                .Select(p => int.TryParse(p, out var n) ? n : 0)
                .ToArray();
        }

        private sealed class GitHubReleaseDto
        {
            [JsonPropertyName("tag_name")]
            public string TagName { get; set; } = string.Empty;

            [JsonPropertyName("name")]
            public string Name { get; set; } = string.Empty;

            [JsonPropertyName("body")]
            public string Body { get; set; } = string.Empty;

            [JsonPropertyName("html_url")]
            public string HtmlUrl { get; set; } = string.Empty;

            [JsonPropertyName("published_at")]
            public string? PublishedAt { get; set; }

            [JsonPropertyName("assets")]
            public List<GitHubAssetDto>? Assets { get; set; }
        }

        private sealed class GitHubAssetDto
        {
            [JsonPropertyName("name")]
            public string Name { get; set; } = string.Empty;

            [JsonPropertyName("browser_download_url")]
            public string BrowserDownloadUrl { get; set; } = string.Empty;
        }
    }
}
