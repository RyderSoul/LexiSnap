using System;
using Microsoft.Win32;

namespace LexiSnap.Windows.Services
{
    public static class AutoStartService
    {
        private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "LexiSnap";

        public static bool IsEnabled()
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable: false);
                var val = key?.GetValue(ValueName) as string;
                return !string.IsNullOrWhiteSpace(val);
            }
            catch
            {
                return false;
            }
        }

        public static (bool Ok, string Message) SetEnabled(bool enable)
        {
            try
            {
                using var key = Registry.CurrentUser.CreateSubKey(RunKeyPath, writable: true);
                if (key is null)
                {
                    return (false, "无法打开开机启动注册表项。");
                }

                if (enable)
                {
                    var exePath = Environment.ProcessPath;
                    if (string.IsNullOrWhiteSpace(exePath))
                    {
                        return (false, "无法获取当前可执行文件路径。");
                    }
                    key.SetValue(ValueName, $"\"{exePath}\"");
                    return (true, "已开启开机自启。");
                }
                else
                {
                    key.DeleteValue(ValueName, throwOnMissingValue: false);
                    return (true, "已关闭开机自启。");
                }
            }
            catch (Exception ex)
            {
                return (false, $"更新开机自启失败：{ex.Message}");
            }
        }
    }
}
