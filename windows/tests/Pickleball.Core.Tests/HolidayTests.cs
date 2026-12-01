using System.Text.Json;
using Pickleball.Core;

namespace Pickleball.Core.Tests;

public sealed class HolidayTests
{
    private static RallyEvent Hit(Vec3 p, double facing = 1) => RallyEvent.Hit(new(1, ShotType.Dink, 0, new() { Facing = facing }, p, 1, new(), new(), null, 0));

    [Theory]
    [InlineData(1, "classic")] [InlineData(2, "valentines")] [InlineData(3, "classic")] [InlineData(4, "classic")]
    [InlineData(5, "classic")] [InlineData(6, "classic")] [InlineData(7, "fourth-of-july")] [InlineData(8, "classic")]
    [InlineData(9, "classic")] [InlineData(10, "halloween")] [InlineData(11, "classic")] [InlineData(12, "christmas")]
    public void HolidayAutoWearsEachHolidayForItsWholeMonth(int month, string expected)
    {
        Assert.Equal(expected, Appearances.Resolve("holiday-auto", new(2026, month, 1, 0, 0, 0, TimeSpan.Zero)));
        Assert.Equal(expected, Appearances.Resolve("holiday-auto", new DateTimeOffset(2026, month, 1, 0, 0, 0, TimeSpan.Zero).AddMonths(1).AddTicks(-1)));
        Assert.Equal("ink-and-paper", Appearances.Resolve("ink-and-paper", new(2026, month, 1, 0, 0, 0, TimeSpan.Zero)));
    }

    [Fact]
    public void HolidayLookupCoversOnlyTheFourHolidays()
    {
        Assert.Equal(Holiday.Valentines, Appearances.HolidayOf("valentines"));
        Assert.Equal(Holiday.Halloween, Appearances.HolidayOf("halloween"));
        Assert.Equal(Holiday.Christmas, Appearances.HolidayOf("christmas"));
        Assert.Equal(Holiday.FourthOfJuly, Appearances.HolidayOf("fourth-of-july"));
        Assert.Null(Appearances.HolidayOf("holiday-auto")); Assert.Null(Appearances.HolidayOf("classic"));
    }

    [Fact]
    public void SplitMixMatchesReferenceAndHashIsStable()
    {
        // SplitMix64 reference outputs for seed 0
        var rng = new HolidayRng(0);
        Assert.Equal(0xE220A8397B1DCDAFUL, rng.Next());
        Assert.Equal(0x6E789E6AA1B965F4UL, rng.Next());
        Assert.Equal(HolidayRng.Hash(7, 3), HolidayRng.Hash(7, 3));
        Assert.InRange(HolidayRng.Hash(-5, 71), 0, 1);
    }

    [Theory]
    [InlineData(Holiday.Valentines)] [InlineData(Holiday.Halloween)] [InlineData(Holiday.Christmas)] [InlineData(Holiday.FourthOfJuly)]
    public void EffectsAreDeterministicBoundedAndFollowEvents(Holiday holiday)
    {
        static string Run(Holiday h)
        {
            var fx = new HolidayEffects();
            for (var i = 0; i < 2000; i++)
                fx.Update(h, new(i, i % 3 == 0 ? [Hit(new(.1, .3, .4), i % 2 == 0 ? 1 : -1), RallyEvent.Bounce(new(.2, 0, .6))] : [],
                    new(), i % 400 < 300, 0), 1.0 / 60, true);
            var s = fx.Capture()!;
            Assert.InRange(s.Bursts.Length, 1, HolidayEffects.MaxBursts);
            Assert.InRange(s.Sky.Length, 0, HolidayEffects.MaxSky);
            Assert.InRange(s.Fireworks.Length, 0, HolidayEffects.MaxFireworks);
            Assert.All(s.Bursts, b => Assert.InRange(b.Age, 0, HolidayEffects.BurstDuration));
            return JsonSerializer.Serialize(s);
        }
        Assert.Equal(Run(holiday), Run(holiday));
    }

    [Fact]
    public void BurstsRecordContactsAndBouncesAndDuplicateFramesAreIgnored()
    {
        var fx = new HolidayEffects(); var frame = new ArtFrame(1, [Hit(new(.1, .3, .4), -1), RallyEvent.Bounce(new(.2, 0, .6))], new(), true, 0);
        fx.Update(Holiday.Christmas, frame, .1, true); var before = JsonSerializer.Serialize(fx.Capture());
        fx.Update(Holiday.Christmas, frame, 1, true);
        Assert.Equal(before, JsonSerializer.Serialize(fx.Capture()));
        var bursts = fx.Capture()!.Bursts;
        Assert.False(bursts[0].Bounce); Assert.Equal(-1, bursts[0].Facing); Assert.Equal(.3, bursts[0].Position.Y);
        Assert.True(bursts[1].Bounce);
        fx.Update(Holiday.Christmas, new(2, [], new(), true, 0), HolidayEffects.BurstDuration, true);
        Assert.Empty(fx.Capture()!.Bursts);
    }

    [Fact]
    public void FinishedRallyLaunchesAFinaleFirework()
    {
        var fx = new HolidayEffects();
        fx.Update(Holiday.FourthOfJuly, new(1, [], new(), true, 0), 0, true);
        var opening = fx.Capture()!.Fireworks.Length; Assert.Equal(3, opening);
        fx.Update(Holiday.FourthOfJuly, new(2, [], new(), false, 0), 0, true);
        var finale = fx.Capture()!.Fireworks[^1];
        Assert.Equal(opening + 1, fx.Capture()!.Fireworks.Length); Assert.Equal(40, finale.Sparks); Assert.Equal(.5, finale.Fuse);
    }

    [Fact]
    public void ReducedMotionKeepsTheOpeningFireworksThroughFinishedRallies()
    {
        var fx = new HolidayEffects();
        fx.Update(Holiday.FourthOfJuly, new(1, [], new(), true, 0), 0, false);
        var opening = fx.Capture()!.Fireworks.ToArray();
        for (var i = 2; i < 40; i++) fx.Update(Holiday.FourthOfJuly, new(i, [], new(), i % 2 == 0, 0), 1.0 / 60, false);
        Assert.Equal(opening, fx.Capture()!.Fireworks.ToArray());
    }

    [Fact]
    public void ReducedMotionHoldsTheSkyButStillMarksImpacts()
    {
        var fx = new HolidayEffects();
        fx.Update(Holiday.Valentines, new(1, [], new(), true, 0), 0, false); var sky = fx.Capture()!.Sky;
        for (var i = 2; i < 200; i++) fx.Update(Holiday.Valentines, new(i, i == 199 ? [RallyEvent.Bounce(new())] : [], new(), true, 0), 1.0 / 60, false);
        Assert.Equal(sky.ToArray(), fx.Capture()!.Sky.ToArray()); Assert.Equal(0, fx.Capture()!.Time); Assert.Single(fx.Capture()!.Bursts);
    }

    [Fact]
    public void HolidayAutoRollsOverAtTheMonthBoundaryWithoutTouchingTheGame()
    {
        var epoch = new DateTimeOffset(2026, 11, 30, 23, 59, 50, TimeSpan.Zero);
        var clock = new ReplayClock(epoch);
        var auto = new RenderTimeline(clock, clock, 42, new() { Theme = "holiday-auto" }); var reference = new RenderTimeline(clock, clock, 42);
        Assert.Equal("classic", auto.Current.Appearance); Assert.Null(auto.Current.Holiday);
        var generation = auto.Current.ArtGeneration;
        for (var i = 0; i < 1200; i++)
        {
            clock.Advance(TimeSpan.FromSeconds(1.0 / 60));
            Assert.Equal(JsonSerializer.Serialize(reference.Advance().Match), JsonSerializer.Serialize(auto.Advance().Match));
        }
        Assert.Equal("christmas", auto.Current.Appearance); Assert.Equal(Holiday.Christmas, auto.Current.Holiday?.Holiday);
        Assert.Equal(generation + 1, auto.Current.ArtGeneration); Assert.Equal("holiday-auto", auto.Current.Settings.Theme);
    }

    [Fact]
    public void AppearanceChangeResetsHolidayDecor()
    {
        var clock = new ReplayClock(new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero));
        var timeline = new RenderTimeline(clock, clock, 42, new() { Theme = "halloween" });
        for (var i = 0; i < 600; i++) { clock.Advance(TimeSpan.FromSeconds(1.0 / 60)); timeline.Advance(); }
        Assert.True(timeline.Current.Holiday!.Time > 9);
        Assert.True(timeline.ApplyAppearance("christmas")); Assert.Null(timeline.Current.Holiday);
        clock.Advance(TimeSpan.FromSeconds(1.0 / 60)); timeline.Advance();
        Assert.Equal(Holiday.Christmas, timeline.Current.Holiday!.Holiday); Assert.True(timeline.Current.Holiday.Time < .1);
    }
}
