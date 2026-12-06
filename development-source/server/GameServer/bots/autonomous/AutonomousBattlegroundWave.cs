using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Numerics;
using DOL.GS.Keeps;
using DOL.Logging;

namespace DOL.GS;

/// <summary>
/// A realm's battleground assault goes in as one wave. Run 5 (2026-10-14): in all four battlegrounds about half of the
/// bots fought the other realms in the open field (median 3,700-5,600 units from the central keep) and at most a
/// handful of any realm stood at the keep, so the gates were broken and rebuilt for hours and no lord was ever
/// touched. Now the realm's bots gather at a staging point on their side of the keep and assault together once most
/// of them are there (or after four minutes with at least eight); when the wave is spent they gather again.
/// </summary>
public static class AutonomousBattlegroundWave
{
    private static readonly Logger Log = LoggerManager.Create(typeof(AutonomousBattlegroundWave));

    public const float StagingDistance = 2_500f;
    public const int MinimumWave = 8;
    public const long GatherPatienceMilliseconds = 4 * 60_000;
    public const long WaveSpentCheckMilliseconds = 3 * 60_000;
    public const int WaveSpentNearKeep = 4;

    internal const int RallyRadius = 900;
    private const float SafeStagingDistance = 4_300f;
    private static readonly int[] MusterAngles = [0, -35, 35, -70, 70, -105, 105, 145, -145, 180];
    public const int RallyReady = 6;
    public const long RallyWaitMilliseconds = 50_000;
    public const long RegroupMilliseconds = 35_000;
    private const long PartyRegroupMilliseconds = 45_000;
    private const long InnerGateProgressGrace = 90_000;

    internal static bool CoordinatesGuardFight(ushort region) => region is 251 or 252 or 253;

    public enum RallyDecision { Hold, Push, Regroup }

    /// <summary>A supported force can push early. Give a short-handed force a bounded chance to form.</summary>
    public static RallyDecision DecideRally(int rallied, bool hasReadyHealer, long elapsed)
    {
        if (rallied >= RallyReady && hasReadyHealer)
            return RallyDecision.Push;
        if (elapsed < RallyWaitMilliseconds)
            return RallyDecision.Hold;
        return rallied >= WaveSpentNearKeep ? RallyDecision.Push : RallyDecision.Regroup;
    }

    public static bool CanRegroup(int inside, long now, long regroupUntil) =>
        inside >= WaveSpentNearKeep && now < regroupUntil;

    private sealed class Wave
    {
        public Vector3? Staging;
        public readonly List<GameBot> Mustered = new();
        public Group Party;
        public long NextPartyAttempt, NextRamPurchase, RamRunnerUntil;
        public long RamRunnerId;
        public int PartyAlive, PartyRallied;
        public int BestInnerGateHealth = 100;
        public long InnerGateProgressUntil, NextInnerGateSample;
        public long PartyRegroupUntil, NextMusterReport;
        public bool PartyRegroupUsed;
        public bool FormingParty;
        public long RegroupUntil, NextStagingSearch;
        public long GatherSince, GoingSince, NextCount, NextTotalCount;
        public bool Going;
        public eRealm KeepHolder;
        public int Total, Gathered, NearKeep;
    }

    private static readonly ConcurrentDictionary<(ushort Region, eRealm Realm), Wave> Waves = new();

    /// <summary>
    /// Too few of the realm's bots in the battleground for any wave (fewer than <see cref="MinimumWave"/>): they roam the
    /// field instead of the keep. The owner's 2026-10-17 session: Thidranki held 1-2 bots per realm (the roster has 47
    /// bots of levels 20-24); they waited at the staging point for a wave of eight that never came, and single bots
    /// that strayed into the keep's guards announced sieges that went nowhere.
    /// </summary>
    public static bool TooFewForAssault(eRealm realm, BattlegroundBrackets.Bracket bracket)
    {
        if (bracket == null) return false;
        long now = GameLoop.GameLoopTime;
        Wave wave = Waves.GetOrAdd((bracket.RegionId, realm), _ => new Wave { GatherSince = now });
        lock (wave)
        {
            if (now >= wave.NextTotalCount)
            {
                wave.NextTotalCount = now + 5_000;
                // PvP-focus bots only (battlegrounds fix 2026-11-12): bots of the bracket also grind the battleground's
                // monsters now, and they are no siege army.
                wave.Total = AutonomousBotRegistry.Snapshot().Count(other => other.IsAlive && other.Realm == realm &&
                    other.CurrentRegionID == bracket.RegionId && AutonomousObjectiveAssignments.IsBattlegroundPvp(other));
            }
            return IsTooFew(wave.Total);
        }
    }

    public static bool IsTooFew(int realmBotsInside) => realmBotsInside < MinimumWave;

    /// <summary>The launch quorum is only for starting a wave. Let survivors who are still working
    /// the keep finish their current assault, and give the rest time to reach it after a casualty.</summary>
    public static bool AllowsAssault(int inside, bool launched, int nearKeep, long elapsed)
    {
        return !IsTooFew(inside) ||
               launched && inside >= WaveSpentNearKeep &&
               (elapsed < WaveSpentCheckMilliseconds || nearKeep >= WaveSpentNearKeep);
    }

    public static bool CanAssault(GameBot bot, BattlegroundBrackets.Bracket bracket, AbstractGameKeep central)
    {
        long now = GameLoop.GameLoopTime;
        Wave wave = Waves.GetOrAdd((bracket.RegionId, bot.Realm), _ => new Wave { GatherSince = now });
        lock (wave)
        {
            if (wave.KeepHolder != central.Realm)
            {
                wave.KeepHolder = central.Realm;
                wave.GatherSince = now;
                wave.Going = false;
                wave.Party = null;
                wave.RegroupUntil = 0;
                wave.PartyRegroupUntil = 0;
                wave.PartyRegroupUsed = false;
                wave.NextCount = 0;
            }

            RefreshAttendance(wave, bot.Realm, bracket, central, now);
            if (wave.Party != null)
            {
                TrackThidrankiInnerGate(wave, bracket, central, bot.Realm, now);
                bool finishingBreach = CanFinishFreshBreach(bracket.RegionId, wave.PartyAlive, wave.NearKeep,
                    now, wave.InnerGateProgressUntil, KeepRaidDoors.Sealed(central));
                // If the outer gate closes again after a breach, keep the surviving party
                // on the assault briefly. Normal gate selection still makes it clear that gate.
                finishingBreach |= CanResumeAfterGateRepair(bracket.RegionId, wave.PartyAlive, wave.NearKeep,
                    now, wave.InnerGateProgressUntil, wave.BestInnerGateHealth == 0 && KeepRaidDoors.Sealed(central));
                if (wave.PartyAlive < WaveSpentNearKeep && !finishingBreach)
                    EndWave(wave, bot.Realm, bracket, now, regroup: true, reason: "party-depleted");
                else if (wave.PartyRegroupUntil != 0)
                {
                    if (!KeepRaidDoors.Sealed(central) || wave.PartyRallied >= WaveSpentNearKeep)
                    {
                        wave.PartyRegroupUntil = 0;
                        wave.GoingSince = now;
                        Log.Info($"BG_PARTY_REGROUP_COMPLETE battleground={bracket.Name} realm={GlobalConstants.RealmToName(bot.Realm)} rallied={wave.PartyRallied}");
                    }
                    else if (now >= wave.PartyRegroupUntil)
                        EndWave(wave, bot.Realm, bracket, now, regroup: true, reason: "regroup-expired");
                }
                else if (now - wave.GoingSince >= WaveSpentCheckMilliseconds && wave.NearKeep < WaveSpentNearKeep &&
                         !finishingBreach && !HoldThidrankiGateProgress(bracket.RegionId, wave.PartyAlive, wave.NearKeep, now, wave.InnerGateProgressUntil))
                {
                    if (CoordinatesGuardFight(bracket.RegionId) && !wave.PartyRegroupUsed &&
                        wave.Staging.HasValue && KeepRaidDoors.Sealed(central))
                    {
                        wave.PartyRegroupUsed = true;
                        wave.PartyRegroupUntil = now + PartyRegroupMilliseconds;
                        wave.NextCount = 0;
                        Log.Info($"BG_PARTY_REGROUP battleground={bracket.Name} realm={GlobalConstants.RealmToName(bot.Realm)} alive={wave.PartyAlive} nearKeep={wave.NearKeep}");
                    }
                    else
                        EndWave(wave, bot.Realm, bracket, now, regroup: true, reason: "party-dispersed");
                }
            }
            bool canAssault = wave.Party != null || !IsTooFew(wave.Total) || CanRegroup(wave.Total, now, wave.RegroupUntil);
            if (!canAssault)
                ReportMuster(wave, bot.Realm, bracket, now);
            return canAssault;
        }
    }

    /// <summary>A wave goes in at this many gathered: 60% of the realm's bots inside, at least <see cref="MinimumWave"/>.</summary>
    public static int WaveSize(int realmBotsInside) => Math.Max(MinimumWave, realmBotsInside * 6 / 10);

    /// <summary>
    /// True while this bot should gather at <paramref name="staging"/> instead of assaulting; false when its realm's
    /// wave is going in (or no staging point could be found), so the ordinary assault runs.
    /// </summary>
    public static bool ShouldGather(GameBot bot, BattlegroundBrackets.Bracket bracket, AbstractGameKeep central, out Vector3 staging,
        out string progress, out bool partyRegroup)
    {
        staging = default; progress = string.Empty; partyRegroup = false;
        long now = GameLoop.GameLoopTime;
        Wave wave = Waves.GetOrAdd((bracket.RegionId, bot.Realm), _ => new Wave { GatherSince = now });
        lock (wave)
        {
            if (!wave.Staging.HasValue)
            {
                if (now < wave.NextStagingSearch)
                    return HoldWithoutStaging(bot, out staging, out progress);
                wave.NextStagingSearch = now + 30_000;
                wave.Staging = StagingPoint(bot, bracket, central);
                if (wave.Staging.HasValue)
                    wave.NextCount = 0; // Include the newly selected staging point in the attendance sample.
            }
            if (!wave.Staging.HasValue)
            {
                ReportMuster(wave, bot.Realm, bracket, now);
                return HoldWithoutStaging(bot, out staging, out progress);
            }
            staging = wave.Staging.Value;
            RefreshAttendance(wave, bot.Realm, bracket, central, now);
            bool classic = Classic165Mode.IsOn;
            ReportMuster(wave, bot.Realm, bracket, now);
            if (classic && wave.PartyRegroupUntil > now)
            {
                partyRegroup = IsCommitted(wave.Party, bot.Group);
                progress = "Regrouping at the rally before another gate push";
                return true;
            }
            if (classic && CanRegroup(wave.Total, now, wave.RegroupUntil))
            {
                progress = "Regrouping after the last push";
                return true;
            }
            if (wave.Going)
            {
                if (classic)
                    return false; // The classic force has its own committed party and attendance.
                if (now - wave.GoingSince >= WaveSpentCheckMilliseconds && wave.NearKeep < WaveSpentNearKeep)
                {
                    EndWave(wave, bot.Realm, bracket, now, regroup: false);
                }
                else return false;
            }
            int needed = WaveSize(wave.Total);
            bool patient = now - wave.GatherSince >= GatherPatienceMilliseconds && wave.Gathered >= MinimumWave;
            if (wave.Gathered >= needed || patient)
            {
                wave.Going = true;
                wave.GoingSince = now;
                wave.NextPartyAttempt = 0;
                Log.Info($"BG_WAVE_ASSAULT battleground={bracket.Name} realm={GlobalConstants.RealmToName(bot.Realm)} keep=\"{central.Name}\" " +
                         $"gathered={wave.Gathered} needed={needed} inside={wave.Total} minutes={(now - wave.GatherSince) / 60_000.0:0.0}");
                return false;
            }
            progress = $"{wave.Gathered}/{needed} gathered";
            return true;
        }
    }

    private static void ReportMuster(Wave wave, eRealm realm, BattlegroundBrackets.Bracket bracket, long now)
    {
        if (bracket.RegionId is not (252 or 253) || !Classic165Mode.IsOn || wave.Party != null || now < wave.NextMusterReport)
            return;

        wave.NextMusterReport = now + 60_000;
        string stage = wave.Staging is { } point ? $"{(int)point.X},{(int)point.Y},{(int)point.Z}" : "unavailable";
        Log.Info($"BG_MUSTER_STATUS battleground={bracket.Name} realm={GlobalConstants.RealmToName(realm)} " +
                 $"stage={stage} eligible={wave.Total} gathered={wave.Gathered} ready={wave.Mustered.Count} " +
                 $"healer={wave.Mustered.Exists(ReadyHealer)} needed={WaveSize(wave.Total)}");
    }

    private static bool HoldWithoutStaging(GameBot bot, out Vector3 point, out string progress)
    {
        point = new(bot.X, bot.Y, bot.Z);
        progress = "Waiting for a reachable muster point";
        return Classic165Mode.IsOn;
    }

    public static bool IsCommitted(Group party, Group membership) => party != null && party == membership;

    internal static bool IsCommittedToKeep(GameBot bot, AbstractGameKeep keep)
    {
        if (bot.Group == null || keep == null || keep.Realm == bot.Realm ||
            !Waves.TryGetValue((bot.CurrentRegionID, bot.Realm), out Wave wave))
            return false;

        lock (wave)
            return wave.Going && wave.KeepHolder == keep.Realm && IsCommitted(wave.Party, bot.Group);
    }

    public static bool HasColumnSupport(int present, int nearby, bool healerPresent, bool healerNearby) =>
        nearby >= Math.Min(present, WaveSpentNearKeep) && (!healerPresent || healerNearby);

    /// <summary>Release the actual party that assembled, including when the gate is already open.</summary>
    public static bool TryHoldForPush(GameBot bot, BattlegroundBrackets.Bracket bracket, AbstractGameKeep keep,
        out Vector3 point, out string progress)
    {
        point = default;
        progress = string.Empty;
        if (!Waves.TryGetValue((bracket.RegionId, bot.Realm), out Wave wave))
            return false;

        long now = GameLoop.GameLoopTime;
        GameBot[] recruits;
        long generation;
        lock (wave)
        {
            if (!wave.Staging.HasValue)
                return false;
            point = wave.Staging.Value;
            if (IsCommitted(wave.Party, bot.Group))
                return false;

            progress = wave.Party == null ? "Forming a supported assault party" : "Waiting for the next assault party";
            if (!wave.Going || wave.Party != null || wave.FormingParty || now < wave.NextPartyAttempt)
                return true;

            RefreshAttendance(wave, bot.Realm, bracket, keep, now);
            bool hasHealer = wave.Mustered.Exists(ReadyHealer);
            RallyDecision decision = DecideRally(wave.Mustered.Count, hasHealer, now - wave.GoingSince);
            if (decision == RallyDecision.Hold)
                return true;
            long formationLimit = bracket.RegionId == 253 ? 3 * RallyWaitMilliseconds : 2 * RallyWaitMilliseconds;
            // Even on the expiry turn, try an already supported party. A bad roster still
            // ends after a bounded interval so the rally cannot hold the realm indefinitely.
            bool expired = now - wave.GoingSince >= formationLimit &&
                (bracket.RegionId != 253 || wave.Mustered.Count < RallyReady || !hasHealer ||
                 now - wave.GoingSince >= formationLimit + 15_000);
            if (decision == RallyDecision.Regroup || expired)
            {
                EndWave(wave, bot.Realm, bracket, now, regroup: true, reason:
                    decision == RallyDecision.Regroup ? "rally-short" : "party-formation-expired");
                return true;
            }
            wave.FormingParty = true;
            wave.NextPartyAttempt = now + 5_000;
            generation = wave.GoingSince;
            recruits = wave.Mustered.ToArray();
        }

        // Group operations acquire the coordinator's lock. Never nest it inside the wave lock.
        Group party = null;
        bool committed = false;
        try
        {
            party = AutonomousBotGroupCoordinator.FormBattlegroundAssaultParty(recruits, point, bracket.RegionId, bot.Realm,
                now - generation < RallyWaitMilliseconds ? RallyReady : WaveSpentNearKeep,
                requireSupport: now - generation < RallyWaitMilliseconds);
        }
        finally
        {
            lock (wave)
            {
                wave.FormingParty = false;
                if (party != null && wave.Going && wave.GoingSince == generation && keep.Realm == wave.KeepHolder)
                {
                    wave.Party = party;
                    committed = IsCommitted(party, bot.Group);
                    wave.PartyAlive = party.MemberCount;
                    wave.BestInnerGateHealth = 100;
                    wave.InnerGateProgressUntil = wave.NextInnerGateSample = 0;
                    wave.PartyRallied = 0;
                    wave.PartyRegroupUntil = 0;
                    wave.PartyRegroupUsed = false;
                    wave.GoingSince = now;
                    Log.Info($"BG_WAVE_PUSH battleground={bracket.Name} realm={GlobalConstants.RealmToName(bot.Realm)} " +
                             $"ready={party.MemberCount} healer={recruits.Any(member => member.Group == party && ReadyHealer(member))} " +
                             $"muster={(int)point.X},{(int)point.Y},{(int)point.Z}");
                }
            }
        }
        return !committed;
    }

    internal static bool ClaimRamPurchase(GameBot bot, long now, bool inRange)
    {
        if (!Waves.TryGetValue((bot.CurrentRegionID, bot.Realm), out Wave wave))
            return false;
        lock (wave)
        {
            if (now < wave.RamRunnerUntil)
                return wave.RamRunnerId == bot.DatabaseID && !IsCommitted(wave.Party, bot.Group);
            if (wave.Party != null || wave.Total < MinimumWave + (inRange ? 0 : 2) || now < wave.NextRamPurchase)
                return false;
            wave.RamRunnerId = bot.DatabaseID;
            wave.RamRunnerUntil = now + 90_000;
            wave.NextRamPurchase = now + 120_000;
            return true;
        }
    }

    internal static void FinishRamPurchase(GameBot bot)
    {
        if (!Waves.TryGetValue((bot.CurrentRegionID, bot.Realm), out Wave wave))
            return;
        lock (wave)
            if (wave.RamRunnerId == bot.DatabaseID)
                wave.RamRunnerUntil = 0;
    }

    internal static bool HealingRole(GameBot bot) => bot.CharacterClass != null &&
        BotPartyRoles.IsHealingClass((eCharacterClass)bot.CharacterClass.ID);

    internal static bool ReadyHealer(GameBot bot) => bot.ManaPercent >= 40 && HealingRole(bot);

    private static void RefreshAttendance(Wave wave, eRealm realm, BattlegroundBrackets.Bracket bracket,
        AbstractGameKeep central, long now)
    {
        if (now < wave.NextCount) return;
        wave.NextCount = wave.NextTotalCount = now + 5_000;
        var keepPoint = new Point3D(central.X, central.Y, central.Z);
        var stage = wave.Staging;
        var stagePoint = stage.HasValue ? new Point3D((int)stage.Value.X, (int)stage.Value.Y, (int)stage.Value.Z) : null;

        wave.Total = wave.Gathered = wave.NearKeep = wave.PartyAlive = wave.PartyRallied = 0;
        wave.Mustered.Clear();
        foreach (GameBot other in AutonomousBotRegistry.Snapshot())
        {
            if (!other.IsAlive || other.Realm != realm || other.CurrentRegionID != bracket.RegionId ||
                other.IsPlayerLedGroup || other.IsTemporaryGroupHelper || !AutonomousObjectiveAssignments.IsBattlegroundPvp(other))
                continue;

            wave.Total++;
            if (stagePoint != null && other.IsWithinRadius(stagePoint, RallyRadius))
            {
                wave.Gathered++;
                if (wave.Party == null && CanMuster(other) && (now >= wave.RamRunnerUntil || other.DatabaseID != wave.RamRunnerId))
                    wave.Mustered.Add(other);
            }
            if (IsCommitted(wave.Party, other.Group))
            {
                wave.PartyAlive++;
                if (wave.PartyRegroupUntil != 0 && stagePoint != null && other.IsWithinRadius(stagePoint, RallyRadius) && CanMuster(other))
                    wave.PartyRallied++;
            }
            if ((wave.Party == null || other.Group == wave.Party) && other.IsWithinRadius(keepPoint, 2_500))
                wave.NearKeep++;
        }
    }

    internal static bool CanMuster(GameBot bot) => !bot.InCombat && !bot.IsAttacking &&
        !bot.IsCrowdControlled && !bot.IsReturningAfterRelease && !bot.IsOnStableMasterRoute && bot.HealthPercent >= 60 &&
        (bot.Brain as DOL.AI.Brain.BotBrain)?.HasAggro != true;

    public static bool HoldThidrankiGateProgress(ushort region, int alive, int nearby, long now, long until) =>
        region == 252 && alive >= WaveSpentNearKeep && nearby >= 2 && now < until;

    public static bool CanFinishFreshBreach(ushort region, int alive, int near, long now, long until, bool sealedKeep) =>
        region == 252 && !sealedKeep && alive >= 2 && near >= 2 && now < until;

    public static bool CanResumeAfterGateRepair(ushort region, int alive, int near, long now, long until, bool innerBreachedAndSealed) =>
        region == 252 && innerBreachedAndSealed && alive >= 2 && near >= 2 && now < until;

    private static void TrackThidrankiInnerGate(Wave wave, BattlegroundBrackets.Bracket bracket, AbstractGameKeep keep,
        eRealm realm, long now)
    {
        if (bracket.RegionId != 252 || wave.NearKeep < 2 || now < wave.NextInnerGateSample)
            return;
        wave.NextInnerGateSample = now + 5_000;
        if (keep.Doors.Values.FirstOrDefault(door => door.DoorId == 252000301) is not { } outer ||
            KeepRaidDoors.IsShutRaidGate(keep, outer) ||
            keep.Doors.Values.FirstOrDefault(door => door.DoorId == 252000302) is not { } inner)
            return;

        int health = inner.HealthPercent;
        if (health >= wave.BestInnerGateHealth)
            return;
        wave.BestInnerGateHealth = health;
        wave.InnerGateProgressUntil = now + InnerGateProgressGrace;
        Log.Info($"BG_INNER_GATE_PROGRESS battleground={bracket.Name} realm={GlobalConstants.RealmToName(realm)} " +
                 $"door={inner.DoorId} hp={health} alive={wave.PartyAlive} nearKeep={wave.NearKeep}");
    }

    private static void EndWave(Wave wave, eRealm realm, BattlegroundBrackets.Bracket bracket, long now, bool regroup,
        string reason = "party-dispersed")
    {
        wave.Going = false;
        wave.Party = null;
        wave.PartyRegroupUntil = 0;
        wave.RegroupUntil = regroup ? now + RegroupMilliseconds : 0;
        wave.GatherSince = now;
        Log.Info($"BG_WAVE_SPENT battleground={bracket.Name} realm={GlobalConstants.RealmToName(realm)} " +
                 $"nearKeep={wave.NearKeep} inside={wave.Total} partyAlive={wave.PartyAlive}" +
                 (bracket.RegionId is 252 or 253 ? $" reason={reason} rallied={wave.PartyRallied}" : string.Empty));
    }

    /// <summary>On the realm's side of the keep: from the keep toward the realm's field arrival, on the navmesh.</summary>
    private static Vector3? StagingPoint(GameBot bot, BattlegroundBrackets.Bracket bracket, AbstractGameKeep central)
    {
        GameLocation arrival = BattlegroundBrackets.BotArrival(bracket, bot.Realm);
        if (arrival == null) return null;
        GameKeepDoor outer = central.Doors.Values.Where(door => KeepRaidDoors.IsRaidGate(central, door))
            .OrderBy(KeepRaidDoors.Number).FirstOrDefault();
        Vector3? approach = outer == null ? null : KeepRaidDoors.StandOff(central, outer, 700);
        var nav = PathfindingProvider.Instance;
        if (Classic165Mode.IsOn && bracket.RegionId is 251 or 253 && outer != null &&
            central.Doors.Values.FirstOrDefault(door => KeepRaidDoors.IsRaidGate(central, door) &&
                KeepRaidDoors.Number(door) == 2) is { } inner)
        {
            Vector3? projected = FindAbermenaiGateApproach(nav, outer.CurrentZone,
                new(outer.X, outer.Y, outer.Z), new(inner.X, inner.Y, inner.Z));
            if (projected.HasValue)
                approach = projected;
        }

        Vector3? staging = FindStagingPoint(nav, bot.CurrentRegion, bot.Realm,
            new(arrival.X, arrival.Y, arrival.Z), new(central.X, central.Y, central.Z), Classic165Mode.IsOn, approach);
        if (Classic165Mode.IsOn && bracket.RegionId == 253)
            Log.Info($"BG_MUSTER_ROUTE battleground={bracket.Name} realm={GlobalConstants.RealmToName(bot.Realm)} " +
                     $"outer={outer?.DoorId} approach={approach} staging={staging?.ToString() ?? "unavailable"}");
        return staging;
    }

    public static Vector3? FindAbermenaiGateApproach(IPathfindingMgr nav, Zone zone, Vector3 outer, Vector3 inner)
    {
        Vector3 outward = new(outer.X - inner.X, outer.Y - inner.Y, 0);
        if (zone == null || nav is not { IsAvailable: true } || !nav.HasNavmesh(zone) || outward.LengthSquared() < 1)
            return null;

        Vector3 axis = Vector3.Normalize(outward);
        // The outer gate's Z is on the raised threshold. Project the exterior approach onto the field.
        Vector3? floor = nav.GetClosestPoint(zone, outer + axis * 700, 200, 200, 400, nav.BlockingDoorAvoidanceFilters);
        return floor.HasValue && Vector3.Dot(floor.Value - outer, axis) > 0 ? floor : null;
    }

    public static Vector3? FindStagingPoint(IPathfindingMgr nav, Region region, eRealm realm,
        Vector3 arrival, Vector3 keep, bool classic, Vector3? approach)
    {
        Vector3 toward = arrival - keep;
        float length = toward.Length();
        if (length < 1) return null;
        if (!nav.IsAvailable) return null;
        float distance = Math.Min(classic ? SafeStagingDistance : StagingDistance, length * 0.8f);
        var routes = classic ? AutonomousKeepApproachNavigation.ForRealm(nav, region, realm) : nav;
        for (int attempt = 0; attempt < (classic ? MusterAngles.Length : 1); attempt++)
        {
            float angle = MusterAngles[attempt] * MathF.PI / 180;
            float sin = MathF.Sin(angle), cos = MathF.Cos(angle);
            Vector3 rotated = new(toward.X * cos - toward.Y * sin, toward.X * sin + toward.Y * cos, toward.Z);
            Vector3 raw = keep + rotated / length * distance;
            Zone zone = region?.GetZone((int)raw.X, (int)raw.Y);
            if (zone == null || !nav.HasNavmesh(zone) ||
                nav.GetClosestPoint(zone, raw, 600, 600, 2_000, nav.DefaultFilters) is not { } floor)
                continue;
            if (!classic || AutonomousZoneItinerary.HasCompleteCorridor(routes, zone, arrival, floor, roads: true) &&
                (!approach.HasValue || AutonomousZoneItinerary.HasCompleteCorridor(routes, zone, floor, approach.Value)))
                return floor;
        }
        return null;
    }
}
