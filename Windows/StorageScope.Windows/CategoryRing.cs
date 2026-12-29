using System.Windows;
using System.Windows.Media;

namespace StorageScope.Windows;

/// Visual companion to the amount and the accessible category links next to it.
public sealed class CategoryRing : FrameworkElement
{
    private IReadOnlyList<CategoryResult> _categories = [];

    public void Show(IReadOnlyList<CategoryResult> categories)
    {
        _categories = categories;
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        var center = new Point(ActualWidth / 2, ActualHeight / 2);
        var radius = Math.Min(center.X, center.Y) - 6;
        if (radius <= 0) return;
        var total = _categories.Sum(item => (double)item.Bytes);
        if (total <= 0) return;
        var start = -Math.PI / 2;
        Point At(double angle) => new(center.X + radius * Math.Cos(angle), center.Y + radius * Math.Sin(angle));
        foreach (var category in _categories.Where(item => item.Bytes > 0))
        {
            var pen = new Pen(category.IconBrush, 9);
            if (category.Bytes >= total) { dc.DrawEllipse(null, pen, center, radius, radius); return; }
            var sweep = 2 * Math.PI * category.Bytes / total;
            var path = new StreamGeometry();
            using (var context = path.Open())
            {
                context.BeginFigure(At(start), false, false);
                context.ArcTo(At(start + sweep), new Size(radius, radius), 0, sweep > Math.PI,
                    SweepDirection.Clockwise, true, false);
            }
            path.Freeze();
            dc.DrawGeometry(null, pen, path);
            start += sweep;
        }
    }
}
