using System.Windows.Media;

namespace Pickleball.Windows;

public sealed record Palette(Color Surface, Color Service, Color Line, Color Mesh, Color Strand, Color Tape, Color Post,
    Color Ball, Color BallOutline, Color Trail, Color Background, Color Glass, Color Text, Color Accent, Color TeamA, Color TeamB,
    bool Wallpaper, bool Glow)
{
    public Color Team(double facing) => facing > 0 ? TeamA : TeamB;
    public Color BallHighlight { get; init; } = Rgb(1, 1, 1, .3);
    public static Color Rgb(double r, double g, double b, double a = 1) =>
        Color.FromArgb((byte)Math.Round(a * 255), (byte)Math.Round(r * 255), (byte)Math.Round(g * 255), (byte)Math.Round(b * 255));
    public static Palette Named(string preset)
    {
        var classic = new Palette(Rgb(.30, .53, .40), Rgb(.13, .32, .62), Rgb(1, 1, 1, .95), Rgb(.09, .10, .11, .5),
            Rgb(.16, .17, .18, .65), Rgb(1, 1, 1, .95), Rgb(.08, .09, .10), Rgb(.96, .82, .05), Rgb(.05, .05, .05),
            Rgb(1, .85, .1), Rgb(.05, .09, .10), Rgb(0, 0, 0, .75), Colors.White, Rgb(.96, .82, .05), Rgb(.25, .80, 1), Rgb(1, .48, .32), true, false);
        return preset switch
        {
            "blacklight" => classic with
            {
                Surface = Rgb(.02, .06, .04),
                Service = Rgb(.02, .03, .09),
                Line = Rgb(.25, 1, .4, .95),
                Mesh = Rgb(.01, .01, .02, .55),
                Strand = Rgb(.85, .25, .75, .3),
                Tape = Rgb(1, .3, .78, .95),
                Post = Rgb(.05, .05, .07),
                Ball = Rgb(.78, 1, .15),
                BallOutline = Rgb(.02, .02, .02),
                Trail = Rgb(1, .3, .78),
                Background = Colors.Black,
                Glass = Rgb(0, 0, 0, .82),
                Accent = Rgb(1, .55, .10),
                TeamA = Rgb(.15, .9, 1),
                TeamB = Rgb(1, .3, .78),
                Wallpaper = false,
                Glow = true
            },
            "ink-and-paper" => classic with
            {
                Surface = Rgb(.9, .87, .78),
                Service = Rgb(.69, .78, .79, .62),
                Line = Rgb(.22, .23, .22, .85),
                Mesh = Rgb(.29, .28, .25, .18),
                Strand = Rgb(.23, .24, .23, .38),
                Tape = Rgb(.27, .28, .26, .9),
                Post = Rgb(.22, .24, .23),
                Ball = Rgb(.75, .54, .16),
                BallOutline = Rgb(.20, .23, .21),
                Trail = Rgb(.24, .30, .28),
                Background = Rgb(.96, .94, .88),
                Glass = Rgb(.99, .98, .94, .94),
                Text = Rgb(.15, .19, .18),
                Accent = Rgb(.44, .30, .09),
                TeamA = Rgb(.06, .4, .49),
                TeamB = Rgb(.65, .25, .17),
                Wallpaper = false
            },
            "rally-painting" => classic with
            {
                Surface = Rgb(.09, .13, .15),
                Service = Rgb(.08, .11, .14),
                Line = Rgb(.66, .74, .76, .7),
                Background = Rgb(.025, .035, .05),
                Wallpaper = false
            },
            "sun-faded-rec-league" => classic with
            {
                Surface = Rgb(.55, .53, .32),
                Service = Rgb(.34, .50, .52),
                Line = Rgb(.96, .88, .69, .94),
                Mesh = Rgb(.15, .15, .12, .34),
                Strand = Rgb(.20, .20, .17, .55),
                Tape = Rgb(.93, .83, .61, .92),
                Post = Rgb(.20, .19, .15),
                Ball = Rgb(.95, .70, .20),
                BallOutline = Rgb(.20, .18, .11),
                Trail = Rgb(.87, .48, .19),
                Background = Rgb(.22, .17, .12),
                Glass = Rgb(.94, .87, .70, .94),
                Text = Rgb(.20, .23, .18),
                Accent = Rgb(.73, .34, .14),
                TeamA = Rgb(.08, .39, .43),
                TeamB = Rgb(.72, .28, .16),
                Wallpaper = false
            },
            "saturday-broadcast" => classic with
            {
                Surface = Rgb(.10, .39, .45),
                Service = Rgb(.16, .28, .39),
                Line = Rgb(.98, .88, .64, .96),
                Mesh = Rgb(.02, .08, .12, .48),
                Strand = Rgb(.80, .84, .78, .38),
                Tape = Rgb(.96, .56, .21, .96),
                Post = Rgb(.04, .09, .13),
                Ball = Rgb(1, .72, .12),
                BallOutline = Rgb(.05, .08, .10),
                Trail = Rgb(1, .45, .16),
                Background = Rgb(.06, .12, .18),
                Glass = Rgb(.03, .09, .14, .92),
                Text = Rgb(.97, .91, .75),
                Accent = Rgb(1, .57, .22),
                TeamA = Rgb(.23, .83, .84),
                TeamB = Rgb(.98, .38, .30),
                Wallpaper = false
            },
            "valentines" => classic with
            {
                // Love Match: rose court, hot-pink heart ball, hearts on the breeze.
                Surface = Rgb(.86, .42, .55),
                Service = Rgb(.62, .11, .36),
                Line = Rgb(1, .94, .96, .96),
                Mesh = Rgb(.24, .02, .10, .45),
                Strand = Rgb(.42, .06, .18, .60),
                Tape = Rgb(.93, .10, .25, .98),
                Post = Rgb(.30, .03, .12),
                Ball = Rgb(1, .16, .58),
                BallOutline = Rgb(.45, .02, .18),
                BallHighlight = Rgb(1, .80, .90, .60),
                Trail = Rgb(1, .30, .55),
                Background = Rgb(.20, .03, .09),
                Glass = Rgb(.26, .02, .10, .82),
                Accent = Rgb(1, .42, .62),
                TeamA = Rgb(.95, .08, .20),
                TeamB = Rgb(1, .55, .80),
                Wallpaper = false
            },
            "halloween" => classic with
            {
                // Haunted Court: moonlit slate, glowing orange lines, a jack-o'-lantern ball.
                Surface = Rgb(.10, .13, .13),
                Service = Rgb(.17, .10, .22),
                Line = Rgb(1, .52, .08, .95),
                Mesh = Rgb(.01, .01, .02, .55),
                Strand = Rgb(.82, .84, .88, .32),
                Tape = Rgb(.60, 1, .25, .95),
                Post = Rgb(.05, .04, .07),
                Ball = Rgb(1, .48, .04),
                BallOutline = Rgb(.30, .10, .01),
                BallHighlight = Rgb(1, .78, .45, .45),
                Trail = Rgb(.55, 1, .35),
                Background = Rgb(.04, .02, .07),
                Glass = Rgb(.05, .02, .08, .86),
                Accent = Rgb(1, .55, .08),
                TeamA = Rgb(1, .50, .05),
                TeamB = Rgb(.55, 1, .25),
                Wallpaper = false,
                Glow = true
            },
            "christmas" => classic with
            {
                // Candy Cane Classic: evergreen and crimson, tinsel net, ornament ball, snow.
                Surface = Rgb(.08, .38, .22),
                Service = Rgb(.62, .07, .12),
                Line = Rgb(1, 1, 1, .97),
                Mesh = Rgb(.03, .10, .06, .50),
                Strand = Rgb(.08, .20, .12, .65),
                Tape = Rgb(1, .80, .22, .98),
                Post = Rgb(.30, .18, .06),
                Ball = Rgb(.86, .06, .12),
                BallOutline = Rgb(.32, .02, .04),
                BallHighlight = Rgb(1, .88, .88, .65),
                Trail = Rgb(1, .86, .35),
                Background = Rgb(.02, .07, .10),
                Glass = Rgb(.02, .10, .07, .84),
                Accent = Rgb(1, .82, .25),
                TeamA = Rgb(1, .18, .22),
                TeamB = Rgb(.25, .90, .40),
                Wallpaper = false
            },
            "fourth-of-july" => classic with
            {
                // Star-Spangled Smash: striped kitchen, starry boxes, comet ball, fireworks.
                Surface = Rgb(.80, .10, .16),
                Service = Rgb(.07, .15, .42),
                Line = Rgb(1, 1, 1, .97),
                Mesh = Rgb(.02, .04, .12, .55),
                Strand = Rgb(.75, .80, .95, .35),
                Tape = Rgb(1, 1, 1, .98),
                Post = Rgb(.05, .07, .18),
                Ball = Rgb(.98, .98, 1),
                BallOutline = Rgb(.05, .08, .25),
                BallHighlight = Rgb(1, 1, 1, .70),
                Trail = Rgb(1, .30, .20),
                Background = Rgb(.01, .02, .08),
                Glass = Rgb(.01, .03, .12, .86),
                Accent = Rgb(1, .30, .25),
                TeamA = Rgb(1, .22, .25),
                TeamB = Rgb(.35, .60, 1),
                Wallpaper = false
            },
            _ => classic
        };
    }
    public static SolidColorBrush Brush(Color color, double alpha = 1)
    {
        var brush = new SolidColorBrush(color) { Opacity = alpha }; brush.Freeze(); return brush;
    }
}
