using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace LexiSnap.Windows.Views
{
    public sealed class CaptureRegionResult
    {
        public bool Cancelled { get; init; }
        public int PhysicalX { get; init; }
        public int PhysicalY { get; init; }
        public int PhysicalWidth { get; init; }
        public int PhysicalHeight { get; init; }
    }

    public partial class ScreenCaptureOverlay : Window
    {
        private bool _isDragging;
        private Point _startDip;
        private Point _currentDip;

        public CaptureRegionResult Result { get; private set; } = new() { Cancelled = true };

        public ScreenCaptureOverlay()
        {
            InitializeComponent();

            Left = SystemParameters.VirtualScreenLeft;
            Top = SystemParameters.VirtualScreenTop;
            Width = SystemParameters.VirtualScreenWidth;
            Height = SystemParameters.VirtualScreenHeight;

            Loaded += (_, _) =>
            {
                Activate();
                Focus();
                double primaryCenterX = (SystemParameters.PrimaryScreenWidth / 2.0) - SystemParameters.VirtualScreenLeft;
                Canvas.SetLeft(HintBanner, Math.Max(20, primaryCenterX - 200));
                Canvas.SetTop(HintBanner, Math.Max(24, -SystemParameters.VirtualScreenTop + 28));
            };
        }

        private void Window_KeyDown(object sender, KeyEventArgs e)
        {
            if (e.Key == Key.Escape)
            {
                Result = new CaptureRegionResult { Cancelled = true };
                Close();
            }
        }

        private void Window_MouseRightButtonDown(object sender, MouseButtonEventArgs e)
        {
            Result = new CaptureRegionResult { Cancelled = true };
            Close();
        }

        private void Window_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            _isDragging = true;
            _startDip = e.GetPosition(OverlayCanvas);
            _currentDip = _startDip;

            SelectionRect.Visibility = Visibility.Visible;
            SizeBadge.Visibility = Visibility.Visible;
            UpdateSelectionVisual();
            CaptureMouse();
        }

        private void Window_MouseMove(object sender, MouseEventArgs e)
        {
            if (!_isDragging)
            {
                return;
            }
            _currentDip = e.GetPosition(OverlayCanvas);
            UpdateSelectionVisual();
        }

        private void Window_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (!_isDragging)
            {
                return;
            }
            _isDragging = false;
            ReleaseMouseCapture();

            _currentDip = e.GetPosition(OverlayCanvas);
            var dipLeft = Math.Min(_startDip.X, _currentDip.X);
            var dipTop = Math.Min(_startDip.Y, _currentDip.Y);
            var dipRight = Math.Max(_startDip.X, _currentDip.X);
            var dipBottom = Math.Max(_startDip.Y, _currentDip.Y);

            if ((dipRight - dipLeft) < 6 || (dipBottom - dipTop) < 6)
            {
                Result = new CaptureRegionResult { Cancelled = true };
                Close();
                return;
            }

            // Convert DIP points directly to physical screen pixels (multi-monitor DPI-aware).
            var topLeftPhysical = PointToScreen(new Point(dipLeft, dipTop));
            var bottomRightPhysical = PointToScreen(new Point(dipRight, dipBottom));

            int x = (int)Math.Round(topLeftPhysical.X);
            int y = (int)Math.Round(topLeftPhysical.Y);
            int w = (int)Math.Round(bottomRightPhysical.X - topLeftPhysical.X);
            int h = (int)Math.Round(bottomRightPhysical.Y - topLeftPhysical.Y);

            Result = new CaptureRegionResult
            {
                Cancelled = w < 6 || h < 6,
                PhysicalX = x,
                PhysicalY = y,
                PhysicalWidth = Math.Max(0, w),
                PhysicalHeight = Math.Max(0, h)
            };
            Close();
        }

        private void UpdateSelectionVisual()
        {
            double x = Math.Min(_startDip.X, _currentDip.X);
            double y = Math.Min(_startDip.Y, _currentDip.Y);
            double w = Math.Abs(_currentDip.X - _startDip.X);
            double h = Math.Abs(_currentDip.Y - _startDip.Y);

            Canvas.SetLeft(SelectionRect, x);
            Canvas.SetTop(SelectionRect, y);
            SelectionRect.Width = w;
            SelectionRect.Height = h;

            SizeBadgeText.Text = $"{(int)Math.Round(w)} × {(int)Math.Round(h)}";
            Canvas.SetLeft(SizeBadge, x);
            Canvas.SetTop(SizeBadge, Math.Max(4, y - 26));
        }
    }
}
