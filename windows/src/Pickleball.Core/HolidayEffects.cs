using System.Collections.Immutable;

namespace Pickleball.Core;

// Holiday appearances: Love Match, Haunted Court, Candy Cane Classic and
// Star-Spangled Smash share one effects layer (sky decor, court decals, net
// decorations, floor bursts at live impacts, and a costumed ball and trail).
// Like ArtEffects it only reads the engine's ordered frame events, and all of
// its randomness comes from its own seeded generator, so every holiday plays
// exactly the same rallies as Classic.

public enum Holiday { Valentines, Halloween, Christmas, FourthOfJuly }

public static class Appearances
{
    public const string HolidayAuto = "holiday-auto";

    /// <summary>The appearance actually drawn at <paramref name="wall"/>. Holiday Auto wears each
    /// holiday for its whole month and is Classic the rest of the year.</summary>
    public static string Resolve(string theme, DateTimeOffset wall) => theme != HolidayAuto ? theme : wall.Month switch
    {
        2 => "valentines",
        7 => "fourth-of-july",
        10 => "halloween",
        12 => "christmas",
        _ => "classic"
    };

    public static Holiday? HolidayOf(string appearance) => appearance switch
    {
        "valentines" => Holiday.Valentines,
        "halloween" => Holiday.Halloween,
        "christmas" => Holiday.Christmas,
        "fourth-of-july" => Holiday.FourthOfJuly,
        _ => null
    };
}

/// <summary>SplitMix64: deterministic decor randomness, independent of the rally RNG.</summary>
public struct HolidayRng(ulong seed)
{
    public ulong State { get; private set; } = seed;
    public ulong Next()
    {
        unchecked
        {
            State += 0x9E3779B97F4A7C15UL;
            var z = State;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
            return z ^ (z >> 31);
        }
    }
    public double Unit() => (Next() >> 11) / (double)(1UL << 53);
    public double Range(double lo, double hi) => lo + (hi - lo) * Unit();

    /// <summary>Stable value in [0, 1) per index, for decor that must hold still between frames.</summary>
    public static double Hash(int i, int salt)
    {
        var rng = new HolidayRng(unchecked((ulong)((long)i * 7919 + (long)salt * 104_729 + 17)));
        return rng.Unit();
    }
}

/// <param name="X">Fraction of the view width.</param>
/// <param name="Y">Fraction of the view height, measured upward from the bottom.</param>
/// <param name="Size">Fraction of the view height.</param>
public sealed record SkyParticle(double X, double Y, double Vx, double Vy, double Size, double Phase, int Tint);

public sealed record Firework(double X, double BurstY, double Fuse, double Radius, int Tint, int Sparks, double Age = 0)
{
    public const double Bloom = 1.8;
    public bool Finished => Age >= Fuse + Bloom;
}

public sealed record HolidayBurst(Vec3 Position, double Facing, bool Bounce, double Spin, double Age = 0);

public sealed record HolidaySnapshot(Holiday Holiday, double Time, ImmutableArray<SkyParticle> Sky,
    ImmutableArray<Firework> Fireworks, ImmutableArray<HolidayBurst> Bursts);

public sealed class HolidayEffects
{
    public const int MaxSky = 48, MaxFireworks = 8, MaxBursts = 24;
    public const double BurstDuration = 1.4;
    private const ulong Seed = 0x5011DA75;

    private readonly List<SkyParticle> sky = [];
    private readonly List<Firework> fireworks = [];
    private readonly List<HolidayBurst> bursts = [];
    private HolidayRng rng = new(Seed);
    private long? lastFrame;
    private bool? lastLive;
    private double fireworkTimer = .4;
    private Holiday? skyHoliday;
    public double Time { get; private set; }

    public HolidaySnapshot? Capture() => skyHoliday is { } holiday
        ? new(holiday, Time, [.. sky], [.. fireworks], [.. bursts]) : null;

    public void Reset()
    {
        sky.Clear(); fireworks.Clear(); bursts.Clear(); Time = 0; rng = new(Seed);
        lastFrame = null; lastLive = null; fireworkTimer = .4; skyHoliday = null;
    }

    /// <summary>Adapts one display step. <paramref name="animate"/> is false under reduced motion:
    /// the sky holds still, but impacts still mark the court.</summary>
    public void Update(Holiday holiday, ArtFrame frame, double dt, bool animate)
    {
        if (lastFrame == frame.Number) return;
        if (!double.IsFinite(dt) || dt < 0) throw new ArgumentOutOfRangeException(nameof(dt));
        lastFrame = frame.Number;
        if (skyHoliday != holiday)
        {
            skyHoliday = holiday; sky.Clear(); fireworks.Clear(); PrefillSky(holiday);
        }

        for (var i = 0; i < bursts.Count; i++) bursts[i] = bursts[i] with { Age = bursts[i].Age + dt };
        bursts.RemoveAll(b => b.Age >= BurstDuration);
        foreach (var e in frame.Events)
            AddBurst(e.Position, e.Contact?.Player.Facing ?? 0, e.Contact is null);
        // Every finished rally gets a finale shell. Under reduced motion it would never age,
        // so skip it rather than let frozen shells evict the static opening fireworks.
        if (animate && holiday == Holiday.FourthOfJuly && lastLive == true && !frame.Live) LaunchFirework(big: true);
        lastLive = frame.Live;

        if (!animate || dt <= 0) return;
        Time += dt;
        for (var i = 0; i < sky.Count; i++) sky[i] = sky[i] with { X = sky[i].X + sky[i].Vx * dt, Y = sky[i].Y + sky[i].Vy * dt };
        sky.RemoveAll(p => p.X < -.15 || p.X > 1.15 || p.Y < -.12 || p.Y > 1.12);
        while (sky.Count < Math.Min(MaxSky, TargetCount(holiday))) sky.Add(MakeParticle(holiday, entering: true));
        if (holiday == Holiday.FourthOfJuly)
        {
            for (var i = 0; i < fireworks.Count; i++) fireworks[i] = fireworks[i] with { Age = fireworks[i].Age + dt };
            fireworks.RemoveAll(f => f.Finished);
            fireworkTimer -= dt;
            if (fireworkTimer <= 0) { fireworkTimer = rng.Range(.6, 1.5); LaunchFirework(big: false); }
        }
    }

    private void AddBurst(Vec3 position, double facing, bool bounce)
    {
        bursts.Add(new(position, facing, bounce, rng.Range(0, Math.PI * 2)));
        if (bursts.Count > MaxBursts) bursts.RemoveAt(0);
    }

    public static int TargetCount(Holiday holiday) => holiday switch
    {
        Holiday.Valentines => 16,
        Holiday.Halloween => 5,
        Holiday.Christmas => 44,
        _ => 0
    };

    private void PrefillSky(Holiday holiday)
    {
        for (var i = 0; i < TargetCount(holiday); i++) sky.Add(MakeParticle(holiday, entering: false));
        if (holiday != Holiday.FourthOfJuly) return;
        // Open on a sky that is already celebrating
        LaunchFirework(big: false); fireworks[^1] = fireworks[^1] with { Age = fireworks[^1].Fuse + .35 };
        LaunchFirework(big: false); fireworks[^1] = fireworks[^1] with { Age = fireworks[^1].Fuse * .5 };
        LaunchFirework(big: false); fireworks[^1] = fireworks[^1] with { Age = fireworks[^1].Fuse + .9 };
    }

    private SkyParticle MakeParticle(Holiday holiday, bool entering)
    {
        switch (holiday)
        {
            case Holiday.Valentines:
            {
                var x = rng.Range(0, 1); var y = entering ? -.08 : rng.Range(0, 1);
                var vy = rng.Range(.025, .055); var size = rng.Range(.012, .032); var phase = rng.Range(0, Math.PI * 2);
                return new(x, y, 0, vy, size, phase, (int)(rng.Unit() * 3));
            }
            case Holiday.Halloween:
            {
                var leftward = rng.Unit() < .5; var speed = rng.Range(.04, .08);
                var x = entering ? (leftward ? 1.1 : -.1) : rng.Range(.3, 1);
                var y = rng.Range(.62, .95); var vy = rng.Range(-.006, .006);
                var size = rng.Range(.018, .034); var phase = rng.Range(0, Math.PI * 2);
                return new(x, y, leftward ? -speed : speed, vy, size, phase, 0);
            }
            case Holiday.Christmas:
            {
                var x = rng.Range(-.05, 1); var y = entering ? 1.08 : rng.Range(0, 1);
                var vx = rng.Range(.004, .016); var vy = -rng.Range(.03, .07);
                var size = rng.Range(.002, .006); var phase = rng.Range(0, Math.PI * 2);
                return new(x, y, vx, vy, size, phase, 0);
            }
            default: return new(0, 0, 0, 0, 0, 0, 0);
        }
    }

    private void LaunchFirework(bool big)
    {
        if (fireworks.Count >= MaxFireworks) fireworks.RemoveAt(0);
        var x = big ? rng.Range(.55, .80) : rng.Range(.34, .96);
        var burstY = big ? rng.Range(.72, .86) : rng.Range(.62, .92);
        var fuse = big ? .5 : rng.Range(.7, 1.1);
        var radius = big ? .24 : rng.Range(.11, .18);
        var tint = Math.Min(3, (int)(rng.Unit() * 4));
        fireworks.Add(new(x, burstY, fuse, radius, tint, big ? 40 : 28));
    }
}
