using System.Windows;
using System.Windows.Media;
using Pickleball.Core;

namespace Pickleball.Windows;

// Holiday drawing: a port of HolidayEffects.swift's draw side. State comes from the
// shared frame's HolidaySnapshot; nothing here advances gameplay or decor.
// CoreGraphics draws y-up and WPF y-down, so screen-space offsets go through Up().
public sealed partial class RallyScene
{
    private Holiday? HolidayKind => Appearances.HolidayOf(preset);
    private double HolidayTime => Frame.Holiday?.Time ?? 0;

    private static double Hash(int i, int salt) => HolidayRng.Hash(i, salt);
    private static Point Up(Point c, double dx, double dy) => new(c.X + dx, c.Y - dy);
    private static SolidColorBrush B(double r, double g, double b, double a = 1) =>
        Palette.Brush(Palette.Rgb(r, g, b, Math.Clamp(a, 0, 1)));
    private static SolidColorBrush B(Color color, double a) => Palette.Brush(Color.FromArgb(
        (byte)Math.Round(Math.Clamp(a, 0, 1) * color.A), color.R, color.G, color.B));
    private static Pen RoundPen(Brush brush, double width)
    {
        var pen = new Pen(brush, width) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round };
        pen.Freeze(); return pen;
    }
    private static SolidColorBrush FireworkColor(int tint, double alpha) => (tint % 4) switch
    {
        0 => B(1, .25, .28, alpha),
        1 => B(1, 1, 1, alpha),
        2 => B(.38, .58, 1, alpha),
        _ => B(1, .85, .35, alpha)
    };
    private static SolidColorBrush Patriot(int i, double alpha) => (((i % 3) + 3) % 3) switch
    {
        0 => B(1, .22, .25, alpha),
        1 => B(1, 1, 1, alpha),
        _ => B(.35, .55, 1, alpha)
    };

    /// <summary>A soft radial halo standing in for a CoreGraphics shadow blur.</summary>
    private static void Glow(DrawingContext dc, Point center, double inner, double blur, Color color, double alpha)
    {
        var outer = inner + Math.Max(.5, blur);
        var solid = Color.FromArgb((byte)Math.Round(Math.Clamp(alpha * .6, 0, 1) * 255), color.R, color.G, color.B);
        var clear = Color.FromArgb(0, color.R, color.G, color.B);
        var brush = new RadialGradientBrush(new GradientStopCollection
            { new(solid, 0), new(solid, inner / outer), new(clear, 1) });
        brush.Freeze(); dc.DrawEllipse(brush, null, center, outer, outer);
    }

    // MARK: Shapes

    /// <summary>Heart centered on <paramref name="c"/>; <paramref name="size"/> is its half-width.</summary>
    private static Geometry Heart(Point c, double size, double rotation = 0)
    {
        var cos = Math.Cos(rotation); var sin = Math.Sin(rotation);
        Point L(double x, double y) => new(c.X + (x * cos - y * sin) * size, c.Y - (x * sin + y * cos) * size);
        var geometry = new StreamGeometry();
        using (var ctx = geometry.Open())
        {
            ctx.BeginFigure(L(0, -.9), true, true);
            ctx.BezierTo(L(-.55, -.45), L(-1, -.2), L(-1, .25), true, true);
            ctx.BezierTo(L(-1, .85), L(-.2, 1), L(0, .55), true, true);
            ctx.BezierTo(L(.2, 1), L(1, .85), L(1, .25), true, true);
            ctx.BezierTo(L(1, -.2), L(.55, -.45), L(0, -.9), true, true);
        }
        geometry.Freeze(); return geometry;
    }

    /// <summary>Star with <paramref name="points"/> tips (4 = sparkle, 5 = flag star) in screen space.</summary>
    private static Geometry Star(Point c, double radius, int points, double inner, double rotation = 0) =>
        Path(Enumerable.Range(0, points * 2).Select(i =>
        {
            var a = rotation + Math.PI / 2 + i * Math.PI / points; var r = i % 2 == 0 ? radius : radius * inner;
            return Up(c, Math.Cos(a) * r, Math.Sin(a) * r);
        }), true);

    /// <summary>A closed outline given in feet around a court-space center, projected.</summary>
    private Geometry CourtShape(Vec3 center, IEnumerable<(double X, double Z)> feet, double height = 0) =>
        Path(feet.Select(f => P(new(center.X + f.X / Court.FeetPerX, center.Y + height, center.Z + f.Z / Court.FeetPerZ))), true);

    private static IEnumerable<(double, double)> HeartFeet(double size, bool flip = false) => Enumerable.Range(0, 40).Select(i =>
    {
        var t = i / 40.0 * Math.PI * 2; var u = Math.Pow(Math.Sin(t), 3);
        var v = (13 * Math.Cos(t) - 5 * Math.Cos(2 * t) - 2 * Math.Cos(3 * t) - Math.Cos(4 * t)) / 16;
        return (u * size, (flip ? -v : v) * size);
    });

    private static IEnumerable<(double, double)> StarFeet(double radius, double rotation) => Enumerable.Range(0, 10).Select(i =>
    {
        var a = rotation + Math.PI / 2 + i * Math.PI / 5; var r = i % 2 == 0 ? radius : radius * .42;
        return (Math.Cos(a) * r, Math.Sin(a) * r);
    });

    // MARK: Sky (behind the court and the widget rail)

    private void DrawHolidaySky(DrawingContext dc)
    {
        if (HolidayKind is not { } holiday) return;
        var w = ActualWidth; var h = ActualHeight; var time = HolidayTime;
        var sky = Frame.Holiday?.Sky ?? []; var fireworks = Frame.Holiday?.Fireworks ?? [];
        Point Pt(double x, double y) => new(x * w, (1 - y) * h);
        switch (holiday)
        {
            case Holiday.Valentines:
                // Soft bokeh, then hearts drifting up on a breeze
                for (var i = 0; i < 14; i++)
                {
                    var c = Pt(Hash(i, 31), .15 + .85 * Hash(i, 32)); var r = h * (.03 + .06 * Hash(i, 33));
                    dc.DrawEllipse(B(1, .55, .75, .05 + .04 * Math.Sin(time * .6 + i)), null, c, r, r);
                }
                var hearts = new[] { B(1, .25, .45, .55), B(1, .60, .78, .50), B(.95, .08, .22, .50) };
                foreach (var p in sky)
                    dc.DrawGeometry(hearts[p.Tint % 3], null,
                        Heart(Pt(p.X + Math.Sin(time * 1.2 + p.Phase) * .012, p.Y), p.Size * h, Math.Sin(time + p.Phase) * .3));
                break;
            case Holiday.Halloween:
            {
                DrawStars(dc, 40, Pt, h, time);
                // Harvest moon with a halo and craters
                var moon = Pt(.84, .80); var mr = h * .085;
                Glow(dc, moon, mr, mr * 1.2, Palette.Rgb(1, .85, .55), .9);
                dc.DrawEllipse(B(1, .92, .70), null, moon, mr, mr);
                foreach (var (dx, dy, cr) in new[] { (-.35, .25, .18), (.30, -.20, .24), (.05, .45, .10), (-.10, -.40, .12) })
                    dc.DrawEllipse(B(.85, .72, .48, .55), null, Up(moon, dx * mr, dy * mr), cr * mr, cr * mr);
                foreach (var p in sky)
                    DrawBat(dc, Pt(p.X, p.Y + Math.Sin(time * 2 + p.Phase) * .01), p.Size * h, Math.Sin(time * 11 + p.Phase), p.Vx > 0);
                // Low green fog along the floor
                var top = (1 - (.28 + .02 * Math.Sin(time * .5))) * h;
                var fog = new LinearGradientBrush(Palette.Rgb(.40, 1, .45, 0), Palette.Rgb(.40, 1, .45, .16), 90);
                fog.Freeze(); dc.DrawRectangle(fog, null, new Rect(0, top, w, h - top));
                break;
            }
            case Holiday.Christmas:
                DrawStars(dc, 30, Pt, h, time);
                foreach (var p in sky)
                {
                    var r = Math.Max(1, p.Size * h);
                    dc.DrawEllipse(B(1, 1, 1, .55 + .35 * Hash((int)(p.Phase * 100), 5)), null,
                        Pt(p.X + Math.Sin(time * .8 + p.Phase) * .01, p.Y), r, r);
                }
                break;
            case Holiday.FourthOfJuly:
                DrawStars(dc, 50, Pt, h, time);
                foreach (var f in fireworks) DrawFirework(dc, f, Pt, h);
                break;
        }
    }

    private static void DrawStars(DrawingContext dc, int count, Func<double, double, Point> pt, double scale, double time)
    {
        for (var i = 0; i < count; i++)
        {
            var r = scale / 720 * (.6 + 1.4 * Hash(i, 3));
            dc.DrawEllipse(B(1, 1, .95, .35 + .3 * Math.Sin(time * (1 + 2 * Hash(i, 4)) + i)), null,
                pt(Hash(i, 1), .45 + .55 * Hash(i, 2)), r, r);
        }
    }

    private static void DrawBat(DrawingContext dc, Point c, double s, double flap, bool facingRight)
    {
        Point L(double x, double y) => new(c.X + (facingRight ? x : -x), c.Y - y);
        var lift = flap * .55; var geometry = new StreamGeometry { FillRule = FillRule.Nonzero };
        using (var ctx = geometry.Open())
        {
            foreach (var side in new[] { -1.0, 1.0 })
            {
                ctx.BeginFigure(L(0, 0), true, true);
                ctx.QuadraticBezierTo(L(side * s * .5, s * (.55 + lift)), L(side * s * 1.1, s * (.35 + lift)), true, true);
                ctx.QuadraticBezierTo(L(side * s * .95, s * (.1 + lift)), L(side * s * .75, s * (.05 + lift * .5)), true, true);
                ctx.QuadraticBezierTo(L(side * s * .6, s * (.1 + lift * .5)), L(side * s * .45, s * (-.05 + lift * .3)), true, true);
                ctx.QuadraticBezierTo(L(side * s * .25, s * .05), L(0, -s * .1), true, true);
            }
            // Ears
            foreach (var side in new[] { -1.0, 1.0 })
            {
                ctx.BeginFigure(L(side * s * .12, s * .12), true, true);
                ctx.PolyLineTo(new[] { L(side * s * .08, s * .3), L(side * s * .02, s * .14) }, true, true);
            }
        }
        geometry.Freeze();
        var fill = B(.02, .01, .03, .95);
        dc.DrawGeometry(fill, null, geometry);
        dc.DrawEllipse(fill, null, L(0, -s * .02), s * .16, s * .2);
    }

    private static void DrawFirework(DrawingContext dc, Firework f, Func<double, double, Point> pt, double scale)
    {
        if (f.Age < f.Fuse)
        {
            // Rising shell with a short sparkling tail
            var rise = f.Age / f.Fuse; var y = f.BurstY * (1 - (1 - rise) * (1 - rise));
            for (var j = 0; j < 6; j++)
            {
                var ty = y - j * .012; if (ty <= 0) continue;
                var r = scale * .0035 * (1 - j / 7.0);
                dc.DrawEllipse(B(1, .85, .55, .9 - j * .14), null, pt(f.X + Math.Sin(j * 2.1 + f.Age * 20) * .002, ty), r, r);
            }
            return;
        }
        var k = Math.Min(1, (f.Age - f.Fuse) / Firework.Bloom);
        var spread = 1 - (1 - k) * (1 - k) * (1 - k);
        var fade = 1 - Court.Smoothstep((k - .35) / .65);
        var center = pt(f.X, f.BurstY); var radius = f.Radius * scale * spread; var droop = scale * .05 * k * k;
        if (k < .25)
        {
            // Flash at the moment of the burst
            var flash = scale * f.Radius * .5 * (1 - k / .25);
            dc.DrawEllipse(B(1, 1, .9, .35 * (1 - k / .25)), null, center, flash, flash);
        }
        for (var s = 0; s < f.Sparks; s++)
        {
            var a = (double)s / f.Sparks * Math.PI * 2 + f.Tint;
            var tip = Up(center, Math.Cos(a) * radius, Math.Sin(a) * radius - droop);
            var tail = Up(center, Math.Cos(a) * radius * .72, Math.Sin(a) * radius * .72 - droop * .6);
            var tint = s % 3 == 0 ? f.Tint + 1 : f.Tint;
            dc.DrawLine(RoundPen(FireworkColor(tint, .9 * fade), Math.Max(1.2, scale * .0045)), tail, tip);
            var twinkle = .5 + .5 * Math.Sin(f.Age * 25 + s);
            var r = Math.Max(1, scale * .0042) * (.6 + .6 * twinkle);
            dc.DrawEllipse(FireworkColor(tint, fade), null, tip, r, r);
        }
    }

    // MARK: Court decals (inside the court clip, under the lines)

    private void DrawHolidayCourt(DrawingContext dc)
    {
        if (HolidayKind is not { } holiday) return;
        var time = HolidayTime;
        var nearMid = (Court.KitchenNearZ + .5) / 2; var farMid = (Court.KitchenFarZ + .5) / 2;
        switch (holiday)
        {
            case Holiday.Valentines:
            {
                var outline = new Pen(B(1, .95, .97, .45), 1.5); outline.Freeze();
                foreach (var (z, flip) in new[] { (nearMid, false), (farMid, true) })
                    dc.DrawGeometry(B(1, .92, .95, .20), outline, CourtShape(new(0, 0, z), HeartFeet(2.6, flip)));
                // Scattered little hearts in the service boxes
                var small = B(1, .55, .72, .30);
                for (var i = 0; i < 24; i++)
                {
                    var z = i < 12 ? Hash(i, 41) * (Court.KitchenNearZ - .04) + .02
                                   : Court.KitchenFarZ + .02 + Hash(i, 41) * (1 - Court.KitchenFarZ - .04);
                    dc.DrawGeometry(small, null, CourtShape(new(-.92 + 1.84 * Hash(i, 42), 0, z), HeartFeet(.55, i >= 12)));
                }
                break;
            }
            case Holiday.Halloween:
            {
                // Cobwebs in the four corners
                var web = new StreamGeometry();
                using (var ctx = web.Open())
                    foreach (var (cx, cz) in new[] { (-1.0, 0.0), (1.0, 0.0), (-1.0, 1.0), (1.0, 1.0) })
                    {
                        var sx = cx < 0 ? 1 : -1; var sz = cz == 0 ? 1 : -1;
                        Point At(double a, double r) => P(new(cx + sx * Math.Cos(a) * r / Court.FeetPerX, 0, cz + sz * Math.Sin(a) * r / Court.FeetPerZ));
                        const int spokes = 6; const double radius = 4.5;
                        for (var s = 0; s <= spokes; s++)
                        {
                            var a = (double)s / spokes * Math.PI / 2;
                            ctx.BeginFigure(At(a, 0), false, false); ctx.LineTo(At(a, radius), true, false);
                        }
                        for (var ring = 1; ring <= 4; ring++)
                        {
                            var r = radius * ring / 4.6;
                            ctx.BeginFigure(At(0, r), false, false);
                            for (var s = 1; s <= spokes; s++)
                            {
                                var a0 = (s - 1.0) / spokes * Math.PI / 2; var a1 = (double)s / spokes * Math.PI / 2;
                                ctx.QuadraticBezierTo(At((a0 + a1) / 2, r * .82), At(a1, r), true, false);
                            }
                        }
                    }
                web.Freeze();
                var pen = new Pen(B(.90, .92, .95, .28), .8); pen.Freeze();
                dc.DrawGeometry(null, pen, web);
                // Glowing pumpkin-orange eyes peeking from the kitchen shadows
                var eye = Enumerable.Range(0, 12).Select(n => { var t = n / 12.0 * Math.PI * 2; return (Math.Cos(t) * .22, Math.Sin(t) * .12); }).ToArray();
                for (var i = 0; i < 3; i++)
                {
                    var blink = Math.Sin(time * .7 + i * 2.3) > -.85 ? 1 : .1;
                    var c = new Vec3(-.7 + .7 * i, 0, i == 1 ? farMid + .04 : nearMid - .04);
                    foreach (var dx in new[] { -.35, .35 })
                        dc.DrawGeometry(B(1, .85, .2, .35 * blink), null, CourtShape(c with { X = c.X + dx / Court.FeetPerX }, eye));
                }
                break;
            }
            case Holiday.Christmas:
            {
                // Snowflake decals dusting the service boxes
                var pen = new Pen(B(1, 1, 1, .18), 1); pen.Freeze();
                for (var i = 0; i < 16; i++)
                {
                    var z = i < 8 ? Hash(i, 51) * (Court.KitchenNearZ - .06) + .03
                                  : Court.KitchenFarZ + .03 + Hash(i, 51) * (1 - Court.KitchenFarZ - .06);
                    DrawFlake(dc, pen, new(-.9 + 1.8 * Hash(i, 52), 0, z), .6 + .6 * Hash(i, 53), Hash(i, 54) * Math.PI);
                }
                break;
            }
            case Holiday.FourthOfJuly:
            {
                // Kitchen stripes (red surface + white bands) and starry service boxes: a flag on court
                const int bands = 7; var white = B(1, .97, .95, .92);
                for (var b = 1; b < bands; b += 2)
                {
                    var z0 = Court.KitchenNearZ + (Court.KitchenFarZ - Court.KitchenNearZ) * b / bands;
                    var z1 = Court.KitchenNearZ + (Court.KitchenFarZ - Court.KitchenNearZ) * (b + 1) / bands;
                    dc.DrawGeometry(white, null, Quad(-1, z0, 1, z1));
                }
                var star = B(1, 1, 1, .88);
                for (var row = 0; row < 6; row++)
                    for (var col = 0; col < 9; col++)
                    {
                        var i = row * 9 + col;
                        var x = -.9 + 1.8 * (col + (row % 2 == 0 ? .25 : .75)) / 9;
                        var near = row < 3; var span = near ? Court.KitchenNearZ : 1 - Court.KitchenFarZ; var floor = near ? 0 : Court.KitchenFarZ;
                        var z = floor + span * (row % 3 + .5) / 3;
                        dc.DrawGeometry(star, null, CourtShape(new(x, 0, z), StarFeet(.55, Hash(i, 61) * .2)));
                    }
                break;
            }
        }
    }

    private void DrawFlake(DrawingContext dc, Pen pen, Vec3 center, double radius, double rotation)
    {
        Point At(double dx, double dz) => P(new(center.X + dx / Court.FeetPerX, center.Y, center.Z + dz / Court.FeetPerZ));
        var geometry = new StreamGeometry();
        using (var ctx = geometry.Open())
            for (var arm = 0; arm < 6; arm++)
            {
                var a = rotation + arm * Math.PI / 3;
                ctx.BeginFigure(At(0, 0), false, false); ctx.LineTo(At(Math.Cos(a) * radius, Math.Sin(a) * radius), true, false);
                foreach (var (along, length) in new[] { (.45, .28), (.72, .2) })
                {
                    var bx = Math.Cos(a) * radius * along; var bz = Math.Sin(a) * radius * along;
                    foreach (var side in new[] { -1.0, 1.0 })
                    {
                        ctx.BeginFigure(At(bx, bz), false, false);
                        ctx.LineTo(At(bx + Math.Cos(a + side * Math.PI / 4) * radius * length, bz + Math.Sin(a + side * Math.PI / 4) * radius * length), true, false);
                    }
                }
            }
        geometry.Freeze(); dc.DrawGeometry(null, pen, geometry);
    }

    /// <summary>Red dashes over the white court lines: candy canes.</summary>
    private void DrawCandyCane(DrawingContext dc, IEnumerable<Geometry> lines)
    {
        if (HolidayKind != Holiday.Christmas) return;
        const double width = 2.5; var dash = Math.Max(3, ActualHeight * .009) / width;
        var pen = new Pen(B(.90, .06, .12, .95), width)
        {
            DashStyle = new DashStyle(new[] { dash, dash }, -HolidayTime * dash * .8),
            DashCap = PenLineCap.Flat
        };
        pen.Freeze();
        foreach (var line in lines) dc.DrawGeometry(null, pen, line);
    }

    // MARK: Net decorations (drawn with the net)

    private void DrawHolidayNet(DrawingContext dc)
    {
        if (HolidayKind is not { } holiday) return;
        var time = HolidayTime; var scale = ActualHeight;
        Point Top(double wx, double below = 0) => P(new(wx, Court.NetTopY(wx) - below / Court.FeetPerY, .5));
        switch (holiday)
        {
            case Holiday.Valentines:
            {
                var thread = new Pen(B(1, .85, .9, .6), .7); thread.Freeze();
                for (var i = 0; i < 11; i++)
                {
                    var wx = -.9 + 1.8 * i / 10; var c = Top(wx, .35);
                    dc.DrawLine(thread, Top(wx), c);
                    dc.DrawGeometry(i % 2 == 0 ? B(.95, .08, .25) : B(1, .92, .95), null,
                        Heart(c, scale * .007, Math.Sin(time * 1.6 + i) * .15));
                }
                break;
            }
            case Holiday.Halloween:
            {
                // A spider bobbing on its thread
                var anchor = Top(.55); var body = Top(.55, .9 + .5 * Math.Sin(time * .9));
                var thread = new Pen(B(.9, .92, .95, .6), .6); thread.Freeze();
                dc.DrawLine(thread, anchor, body);
                var r = Math.Max(2, scale * .0075); var black = B(.02, .01, .03);
                var legs = RoundPen(black, Math.Max(.7, r * .22));
                foreach (var side in new[] { -1.0, 1.0 })
                    for (var leg = 0; leg < 4; leg++)
                    {
                        var a = (leg - 1.5) * .45 + Math.Sin(time * 6 + leg) * .08;
                        var knee = Up(body, side * r * 1.5 * Math.Cos(a), r * 1.2 + r * 1.5 * Math.Sin(a));
                        var foot = Up(body, side * r * 2.6 * Math.Cos(a), -r * .5 + r * 2 * Math.Sin(a));
                        dc.DrawLine(legs, body, knee); dc.DrawLine(legs, knee, foot);
                    }
                dc.DrawEllipse(black, null, body, r, r * 1.2);
                var red = B(1, .15, .1);
                dc.DrawEllipse(red, null, Up(body, -r * .3, r * .35), r * .15, r * .15);
                dc.DrawEllipse(red, null, Up(body, r * .3, r * .35), r * .15, r * .15);
                break;
            }
            case Holiday.Christmas:
            {
                // Twinkling string lights draped along the tape
                const int n = 24;
                var wire = new StreamGeometry();
                using (var ctx = wire.Open())
                {
                    ctx.BeginFigure(Top(-1, .1), false, false);
                    for (var i = 0; i < n; i++)
                    {
                        var a = -1 + 2.0 * i / n; var b = -1 + 2.0 * (i + 1) / n;
                        ctx.QuadraticBezierTo(Top((a + b) / 2, .55), Top(b, .1), true, true);
                    }
                }
                wire.Freeze();
                dc.DrawGeometry(null, RoundPen(B(.05, .20, .08, .9), Math.Max(.8, scale * .0016)), wire);
                var bulbs = new[] { Palette.Rgb(1, .15, .15), Palette.Rgb(.2, 1, .35), Palette.Rgb(1, .82, .2), Palette.Rgb(.3, .6, 1) };
                for (var i = 0; i < n; i++)
                {
                    var c = Top(-1 + 2 * (i + .5) / n, .42);
                    var glow = .55 + .45 * Math.Sin(time * 2.5 + i * 1.7);
                    var r = Math.Max(1.2, scale * .0055); var bulb = Up(c, 0, -r * .1);
                    Glow(dc, bulb, r, r * 3 * glow, bulbs[i % 4], glow);
                    dc.DrawEllipse(B(bulbs[i % 4], .35 + .65 * glow), null, bulb, r * .75, r);
                }
                break;
            }
            case Holiday.FourthOfJuly:
            {
                // Bunting pennants
                const int n = 12;
                for (var i = 0; i < n; i++)
                {
                    var a = -1 + 2.0 * i / n; var b = -1 + 2.0 * (i + 1) / n;
                    var flutter = Math.Sin(time * 3 + i) * .06;
                    dc.DrawGeometry(Patriot(i, .95), null, Path(new[] { Top(a), Top(b), Top((a + b) / 2 + flutter / 4, .9) }, true));
                }
                break;
            }
        }
    }

    // MARK: Floor bursts (live impacts)

    /// <summary>Floor bursts (bounces) draw under the net and sprites; airborne contact bursts draw
    /// with the trail on their own side of the net, so the net never covers a near-side burst.</summary>
    private void DrawHolidayBursts(DrawingContext dc, bool floor, bool behind = false)
    {
        if (HolidayKind is not { } holiday || Frame.Holiday is not { } snapshot) return;
        double Ppf(Vec3 p) => projection!.PixelsPerFoot(p);
        foreach (var burst in snapshot.Bursts)
        {
            if (burst.Bounce != floor || (!floor && projection!.IsBehindNet(burst.Position) != behind)) continue;
            var k = burst.Age / HolidayEffects.BurstDuration; var fade = 1 - Court.Smoothstep(k); var pos = burst.Position;
            switch (holiday, burst.Bounce)
            {
                case (Holiday.Valentines, true):
                    for (var i = 0; i < 6; i++)
                    {
                        var a = burst.Spin + i * Math.PI / 3; var d = .3 + 1.4 * Court.Smoothstep(k * 1.3);
                        var p = new Vec3(pos.X + Math.Cos(a) * d / Court.FeetPerX, k * 1.2 / Court.FeetPerY, pos.Z + Math.Sin(a) * d / Court.FeetPerZ);
                        dc.DrawGeometry(i % 2 == 0 ? B(1, .2, .45, .85 * fade) : B(1, .75, .85, .85 * fade), null,
                            Heart(P(p), Ppf(p) * .32 * (1 - .4 * k)));
                    }
                    break;
                case (Holiday.Valentines, false):
                {
                    var p = pos with { Y = pos.Y + k * 2 / Court.FeetPerY };
                    dc.DrawGeometry(B(palette.Team(burst.Facing), .8 * fade), null, Heart(P(p), Ppf(p) * (.25 + .35 * k), Math.Sin(k * 8) * .2));
                    break;
                }
                case (Holiday.Halloween, true):
                {
                    var grow = .35 + .65 * Court.Smoothstep(Math.Min(1, k * 3));
                    var blob = Enumerable.Range(0, 20).Select(i =>
                    {
                        var t = i / 20.0 * Math.PI * 2; var r = grow * (.55 + .35 * Hash(i + (int)(burst.Spin * 10), 71));
                        return (Math.Cos(t) * r, Math.Sin(t) * r);
                    });
                    var slime = B(.45, 1, .25, .45 * fade);
                    dc.DrawGeometry(slime, null, CourtShape(pos with { Y = 0 }, blob));
                    for (var d = 0; d < 5; d++)
                    {
                        var a = burst.Spin + d * 1.3; var dist = grow * (.9 + .5 * Hash(d, 72));
                        var p = new Vec3(pos.X + Math.Cos(a) * dist / Court.FeetPerX, 0, pos.Z + Math.Sin(a) * dist / Court.FeetPerZ);
                        var r = Ppf(p) * .08; dc.DrawEllipse(slime, null, P(p), r, r * .5);
                    }
                    break;
                }
                case (Holiday.Halloween, false):
                {
                    // A tiny ghost floats up out of the paddle: boo!
                    var p = new Vec3(pos.X + Math.Sin(k * 9) * .25 / Court.FeetPerX, pos.Y + k * 2.5 / Court.FeetPerY, pos.Z);
                    DrawGhostling(dc, P(p), Ppf(p) * .42, .75 * fade);
                    break;
                }
                case (Holiday.Christmas, true):
                {
                    var pen = new Pen(B(1, 1, 1, .85 * fade), 1.5); pen.Freeze();
                    DrawFlake(dc, pen, pos with { Y = 0 }, .4 + 1.1 * Court.Smoothstep(k * 1.4), burst.Spin + k);
                    break;
                }
                case (Holiday.Christmas, false):
                    dc.DrawGeometry(B(1, .85, .3, .9 * fade), null, Star(P(pos), Ppf(pos) * (.3 + .6 * k), 4, .22, k * 2));
                    break;
                case (Holiday.FourthOfJuly, true):
                    for (var i = 0; i < 14; i++)
                    {
                        var a = burst.Spin + i * Math.PI * 2 / 14;
                        var r0 = .15 + 1.3 * Court.Smoothstep(k); var r1 = .45 + 1.6 * Court.Smoothstep(k);
                        dc.DrawLine(RoundPen(Patriot(i, .9 * fade), 1.8),
                            P(new(pos.X + Math.Cos(a) * r0 / Court.FeetPerX, 0, pos.Z + Math.Sin(a) * r0 / Court.FeetPerZ)),
                            P(new(pos.X + Math.Cos(a) * r1 / Court.FeetPerX, 0, pos.Z + Math.Sin(a) * r1 / Court.FeetPerZ)));
                    }
                    break;
                case (Holiday.FourthOfJuly, false):
                {
                    var c = P(pos); var reach = Ppf(pos) * (.2 + .9 * Court.Smoothstep(k)); var r = Math.Max(.8, Ppf(pos) * .06);
                    for (var i = 0; i < 10; i++)
                    {
                        var a = burst.Spin + i * Math.PI / 5;
                        dc.DrawEllipse(i % 2 == 0 ? B(1, .85, .4, fade) : Patriot(i, fade), null,
                            Up(c, Math.Cos(a) * reach, Math.Sin(a) * reach - reach * .3 * k), r, r);
                    }
                    break;
                }
            }
        }
    }

    private static void DrawGhostling(DrawingContext dc, Point c, double s, double alpha)
    {
        Point L(double x, double y) => new(c.X + x, c.Y - y);
        var body = new StreamGeometry();
        using (var ctx = body.Open())
        {
            ctx.BeginFigure(L(-s * .5, -s * .55), true, true);
            ctx.LineTo(L(-s * .5, s * .05), true, true);
            ctx.ArcTo(L(s * .5, s * .05), new(s * .5, s * .5), 0, false, SweepDirection.Clockwise, true, true);
            ctx.LineTo(L(s * .5, -s * .55), true, true);
            for (var i = 0; i < 4; i++)
            {
                var x0 = s * .5 - i * s * .25;
                ctx.QuadraticBezierTo(L(x0 - s * .125, -s * (i % 2 == 0 ? .35 : .75)), L(x0 - s * .25, -s * .55), true, true);
            }
        }
        body.Freeze();
        dc.DrawGeometry(B(.95, .97, 1, alpha), null, body);
        var eye = B(.05, .02, .08, alpha); var e = s * .1;
        dc.DrawEllipse(eye, null, L(-s * .2, s * .05 + e * 1.3), e, e * 1.3);
        dc.DrawEllipse(eye, null, L(s * .2, s * .05 + e * 1.3), e, e * 1.3);
        dc.DrawEllipse(eye, null, L(0, -s * .25 + e * 1.2), e, e * 1.2);
    }

    // MARK: Ball costumes

    private void DrawHolidayBall(DrawingContext dc, Holiday holiday, Point p, double r)
    {
        var spin = Frame.Match.BallSpin; var rim = Math.Max(.6, r * .09);
        void Holes(Brush color, Geometry? clip = null, Brush? alternate = null)
        {
            if (clip is not null) dc.PushClip(clip);
            var hr = Math.Max(.6, r * .15);
            for (var i = 0; i < 11; i++)
            {
                var inner = i < 5;
                var a = (inner ? i / 5.0 * Math.PI * 2 : (i - 5) / 6.0 * Math.PI * 2 + Math.PI / 6) - spin;
                var d = r * (inner ? .40 : .72);
                dc.DrawEllipse(alternate is not null && i % 2 == 0 ? alternate : color, null, new(p.X + Math.Cos(a) * d, p.Y + Math.Sin(a) * d), hr, hr);
            }
            if (clip is not null) dc.Pop();
        }
        var outlinePen = new Pen(Palette.Brush(palette.BallOutline), rim); outlinePen.Freeze();

        switch (holiday)
        {
            case Holiday.Valentines:
            {
                // Hot-pink heart pickleball
                var heart = Heart(p, r * 1.18, Math.Sin(spin) * .35);
                dc.DrawGeometry(B(1, .3, .6, .18), null, Heart(p, r * 1.18 * 1.45, Math.Sin(spin) * .35));
                dc.DrawGeometry(B(1, .3, .6, .25), null, Heart(p, r * 1.18 * 1.2, Math.Sin(spin) * .35));
                dc.DrawGeometry(Palette.Brush(palette.Ball), outlinePen, heart);
                Holes(B(.70, .02, .22), heart);
                dc.DrawEllipse(Palette.Brush(palette.BallHighlight), null, Up(p, -r * .475, r * .39), r * .275, r * .19);
                break;
            }
            case Holiday.Halloween:
            {
                // Jack-o'-lantern: ribbed pumpkin with a glowing carved face
                Glow(dc, p, r + rim, r * 1.6, Palette.Rgb(1, .45, .05), .9);
                dc.DrawEllipse(Palette.Brush(palette.BallOutline), null, p, r + rim, r + rim);
                dc.DrawEllipse(Palette.Brush(palette.Ball), null, p, r, r);
                dc.PushClip(new EllipseGeometry(p, r, r));
                var rib = new Pen(B(.70, .25, .02, .55), Math.Max(.5, r * .08)); rib.Freeze();
                foreach (var wf in new[] { .35, .75 }) dc.DrawEllipse(null, rib, p, r * wf, r * 1.05);
                dc.Pop();
                // Face stays upright-ish, wobbling with the spin
                var tilt = Math.Sin(spin) * .25; var cos = Math.Cos(tilt); var sin = Math.Sin(tilt);
                Point F(double x, double y) => Up(p, (x * cos - y * sin) * r, (x * sin + y * cos) * r);
                var face = new StreamGeometry { FillRule = FillRule.Nonzero };
                using (var ctx = face.Open())
                {
                    foreach (var sx in new[] { -1.0, 1.0 })
                    {
                        ctx.BeginFigure(F(sx * .52, .02), true, true);
                        ctx.PolyLineTo(new[] { F(sx * .18, .02), F(sx * .36, .38) }, true, true);
                    }
                    ctx.BeginFigure(F(-.09, -.14), true, true);
                    ctx.PolyLineTo(new[] { F(.09, -.14), F(0, .02) }, true, true);
                    var mouth = new[] { (-.62, -.25), (-.4, -.36), (-.3, -.25), (-.15, -.38), (0, -.27), (.15, -.38),
                        (.3, -.25), (.4, -.36), (.62, -.25), (.35, -.62), (0, -.70), (-.35, -.62) }.Select(m => F(m.Item1, m.Item2)).ToArray();
                    ctx.BeginFigure(mouth[0], true, true); ctx.PolyLineTo(mouth.Skip(1).ToArray(), true, true);
                }
                face.Freeze();
                var flame = new Pen(B(1, .9, .2, .35), Math.Max(.6, r * .2)) { LineJoin = PenLineJoin.Round }; flame.Freeze();
                dc.DrawGeometry(B(1, .88, .25), flame, face);
                dc.DrawGeometry(B(1, .88, .25), null, face);
                // Stem
                dc.DrawRoundedRectangle(B(.25, .55, .12), null, new Rect(p.X - r * .1, p.Y - r * 1.2, r * .22, r * .38), r * .06, r * .06);
                break;
            }
            case Holiday.Christmas:
            {
                // Glass ornament: glossy red with gold holes and a gold cap
                dc.DrawRectangle(B(.85, .68, .22), null, new Rect(p.X - r * .26, p.Y - r * 1.12, r * .52, r * .30));
                var loop = new Pen(B(.95, .80, .35), Math.Max(.5, r * .07)); loop.Freeze();
                dc.DrawEllipse(null, loop, Up(p, 0, r * 1.2), r * .12, r * .12);
                Glow(dc, p, r + rim, r * .8, Palette.Rgb(1, .2, .2), .6);
                dc.DrawEllipse(Palette.Brush(palette.BallOutline), null, p, r + rim, r + rim);
                var gloss = new RadialGradientBrush(new GradientStopCollection
                    { new(Palette.Rgb(1, .45, .45), 0), new(palette.Ball, .45), new(Palette.Rgb(.35, .01, .04), 1) })
                {
                    MappingMode = BrushMappingMode.Absolute, Center = p, GradientOrigin = Up(p, -r * .35, r * .35),
                    RadiusX = r * 1.05, RadiusY = r * 1.05
                };
                gloss.Freeze(); dc.DrawEllipse(gloss, null, p, r, r);
                Holes(B(1, .82, .30));
                dc.DrawEllipse(B(1, 1, 1, .8), null, Up(p, -r * .39, r * .41), r * .16, r * .11);
                break;
            }
            case Holiday.FourthOfJuly:
                // White comet ball with red and blue holes
                Glow(dc, p, r + rim, r * 1.5, Palette.Rgb(1, .35, .2), .9);
                dc.DrawEllipse(Palette.Brush(palette.BallOutline), null, p, r + rim, r + rim);
                dc.DrawEllipse(Palette.Brush(palette.Ball), null, p, r, r);
                Holes(B(.15, .30, .85), alternate: B(.90, .12, .18));
                dc.DrawEllipse(Palette.Brush(palette.BallHighlight), null, Up(p, 0, r * .4), r * .38, r * .25);
                break;
        }
    }

    // MARK: Trails

    private void DrawHolidayTrail(DrawingContext dc, Holiday holiday, bool behind)
    {
        var trail = Frame.Match.Trail; var time = HolidayTime;
        for (var index = 0; index < trail.Length; index++)
        {
            var t = trail[index]; if (projection!.IsBehindNet(t) != behind) continue;
            var frac = (double)index / trail.Length; var radius = Radius(t); var r = radius * frac;
            if (r <= .2) continue;
            var c = P(t);
            switch (holiday)
            {
                case Holiday.Valentines:
                    if (index % 2 != 0) continue;
                    dc.DrawGeometry(B(1, .35, .6, .55 * frac), null, Heart(c, r * .9));
                    break;
                case Holiday.Halloween:
                {
                    var grow = radius * (1.5 - .7 * frac); var dx = Math.Sin(time * 3 + index * .6) * radius * .5;
                    dc.DrawEllipse(B(.5, 1, .4, .08 + .12 * frac), null, new(c.X + dx, c.Y), grow, grow);
                    break;
                }
                case Holiday.Christmas:
                {
                    var jx = (Hash(index, 81) - .5) * radius * 1.6; var jy = (Hash(index, 82) - .5) * radius * 1.6;
                    var twinkle = .5 + .5 * Math.Sin(time * 9 + index);
                    dc.DrawGeometry(index % 3 == 0 ? B(1, 1, 1, .8 * frac) : B(1, .85, .3, .8 * frac), null,
                        Star(Up(c, jx, jy), r * (.5 + .7 * twinkle), 4, .25));
                    break;
                }
                case Holiday.FourthOfJuly:
                {
                    dc.DrawEllipse(B(1, .2, .15, .22 * frac), null, c, r * 1.35, r * 1.35);
                    dc.DrawEllipse(B(1, 1, .95, .30 * frac), null, c, r * .9, r * .9);
                    dc.DrawEllipse(B(.3, .5, 1, .35 * frac), null, c, r * .45, r * .45);
                    if (index % 3 == 0)
                    {
                        var jx = (Hash(index, 91) - .5) * radius * 2.4; var jy = (Hash(index, 92) - .5) * radius * 2.4;
                        var s = Math.Max(.6, radius * .12);
                        dc.DrawEllipse(B(1, .85, .4, frac), null, Up(c, jx, jy), s, s);
                    }
                    break;
                }
            }
        }
    }
}
