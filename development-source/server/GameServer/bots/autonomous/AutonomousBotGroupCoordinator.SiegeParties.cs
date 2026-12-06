using System;
using System.Collections.Generic;
using System.Linq;
using System.Numerics;

namespace DOL.GS;

public static partial class AutonomousBotGroupCoordinator
{
    // Siege armies move as full groups (owner 2026-10-07): the bots that answered a siege, a defense or a relic battle on
    // their own are merged into parties of eight with the nearby recruits of the same event and side. Smaller parties
    // (three or more) form only once the army is marching or fighting, so nobody is left walking alone. The party takes
    // over its members' reservations (same cap) and keeps the siege; a party forms where its members already stand, so
    // it assembles at once instead of walking to a far rendezvous.
    private const int SiegePartySize = 8;
    private const int SiegePartyMinimumWhileMarching = 3;
    private const int SiegePartyGatherRadius = 2_500;
    private static long _nextSiegePartyTick;

    private static void FormSiegeParties()
    {
        long now = GameLoop.GameLoopTime;
        if (now < _nextSiegePartyTick) return;
        _nextSiegePartyTick = now + 10_000;

        var byId = AutonomousBotRegistry.Snapshot().ToDictionary(bot => (long)bot.DatabaseID);
        int formed = 0;
        foreach (AutonomousRvrEventLayer.SoloSiegeRoster roster in AutonomousRvrEventLayer.SoloSiegeRosters(now))
        {
            var free = roster.MemberIds
                .Select(id => byId.GetValueOrDefault(id))
                .Where(bot => bot != null && bot.IsAlive && bot.Group == null && bot.Realm == roster.Realm &&
                              bot.CurrentRegion != null && !bot.InCombat && !bot.IsTemporaryGroupHelper &&
                              !bot.IsPlayerLedGroup && !bot.IsOnStableMasterRoute && !AutonomousRealmRaid.IsReserved(bot) &&
                              !GameRelic.IsPlayerCarryingRelic(bot))
                .ToList();
            int minimum = roster.Marching ? SiegePartyMinimumWhileMarching : SiegePartySize;
            while (free.Count >= minimum && formed < 12)
            {
                GameBot leader = free[0];
                GameBot[] mates = free.Skip(1)
                    .Where(bot => bot.CurrentRegionID == leader.CurrentRegionID && bot.IsWithinRadius(leader, SiegePartyGatherRadius))
                    .OrderBy(bot => bot.GetDistanceTo(leader))
                    .Take(SiegePartySize - 1)
                    .ToArray();
                free.Remove(leader);
                if (mates.Length + 1 < minimum) continue;
                GameBot[] members = new[] { leader }.Concat(mates).ToArray();
                if (TryFormSiegeParty(roster, members)) formed++;
                foreach (GameBot mate in mates) free.Remove(mate);
            }
        }
    }

    // Form a real party, as frontier sieges do, using only recruits already at the muster.
    internal static Group FormBattlegroundAssaultParty(GameBot[] recruits, Vector3 muster, ushort regionId,
        eRealm realm, int minimum, bool requireSupport)
    {
        lock (Sync)
        {
            var point = new Point3D((int)muster.X, (int)muster.Y, (int)muster.Z);
            var ready = recruits.Where(bot => bot.IsAlive && bot.Realm == realm && bot.CurrentRegionID == regionId &&
                !bot.IsPlayerLedGroup && !bot.IsTemporaryGroupHelper && AutonomousObjectiveAssignments.IsBattlegroundPvp(bot) &&
                AutonomousBattlegroundWave.CanMuster(bot) && bot.IsWithinRadius(point, AutonomousBattlegroundWave.RallyRadius)).ToHashSet();
            var units = new List<GameBot[]>();
            var examined = new HashSet<Group>();
            foreach (GameBot bot in ready.OrderBy(bot => bot.DatabaseID))
            {
                Group group = bot.Group;
                if (group == null)
                {
                    units.Add([bot]);
                    continue;
                }
                if (!examined.Add(group) || !Sessions.TryGetValue(group, out Session old) ||
                    old.ObjectiveKind != eAutonomousObjectiveKind.Battleground || old.Ending)
                    continue;
                var members = group.GetMembersInTheGroup();
                if (members.All(member => member is GameBot candidate && ready.Contains(candidate)))
                    units.Add(members.OfType<GameBot>().ToArray());
            }

            // Merge whole bot-only groups so nobody is pulled away from an existing party.
            string ramKit = BotSiegeRuntime.Kit(realm, BotSiegeKind.Ram);
            var ordered = units.OrderByDescending(unit => unit.Any(AutonomousBattlegroundWave.ReadyHealer))
                .ThenByDescending(unit => unit.Any(bot => BotSiegeRuntime.Item(bot, ramKit) != null))
                .ThenByDescending(unit => unit.Any(BotPartyRoles.IsTank)).ThenByDescending(unit => unit.Length);
            List<GameBot> chosen = regionId is 252 or 253
                ? ChooseBattlegroundMuster(ordered, minimum, requireSupport)
                : new List<GameBot>(SiegePartySize);
            if (regionId is not (252 or 253))
                foreach (GameBot[] unit in ordered)
                    if (chosen.Count + unit.Length <= SiegePartySize)
                        chosen.AddRange(unit);
            if (chosen.Count < minimum || requireSupport && !chosen.Any(AutonomousBattlegroundWave.ReadyHealer))
                return null;
            GameBot leader = chosen.FirstOrDefault(BotPartyRoles.IsTank) ?? chosen[0];
            Group[] oldGroups = chosen.Where(bot => bot.Group != null).Select(bot => bot.Group).Distinct().ToArray();
            if (oldGroups.Length == 1 && chosen.All(bot => bot.Group == oldGroups[0]) &&
                Sessions.TryGetValue(oldGroups[0], out Session existing) &&
                !IsAssemblyPhase(existing.Phase) && !existing.Recovery.IsRegrouping)
                return oldGroups[0];

            foreach (Group old in oldGroups)
                old.DisbandGroup();
            var party = new Group(leader);
            GroupMgr.AddGroup(party);
            if (!party.AddMember(leader))
            {
                GroupMgr.RemoveGroup(party);
                return null;
            }
            foreach (GameBot mate in chosen)
                if (mate != leader) party.AddMember(mate);

            GameBot[] joined = BotMembers(party);
            Session session = joined.Length >= minimum && (!requireSupport || joined.Any(AutonomousBattlegroundWave.ReadyHealer))
                ? NewSession(party, leader, joined.Length, eAutonomousObjectiveKind.Battleground) : null;
            if (session == null)
            {
                party.DisbandGroup();
                return null;
            }
            session.Phase = "Traveling";
            session.LeaderReadyForAssembly = true;
            Sessions[party] = session;
            StartTaskClock(session, joined);
            WriteSessionMetadata(session, joined);
            Log.Info($"BG_ASSAULT_PARTY_FORMED group={session.Id} region={regionId} leader={leader.Name} " +
                     $"size={joined.Length} members={string.Join(",", joined.Select(member => member.Name))}");
            return party;
        }
    }

    // Preserve the whole-group rule. Greedy packing can take three supported recruits and
    // strand a ready group of six, even when a valid party exists. There are only eight seats.
    private static List<GameBot> ChooseBattlegroundMuster(IEnumerable<GameBot[]> units, int minimum, bool requireSupport)
    {
        var best = new List<GameBot>[SiegePartySize + 1, 2];
        best[0, 0] = [];
        foreach (GameBot[] unit in units)
        {
            bool hasHealer = unit.Any(AutonomousBattlegroundWave.ReadyHealer);
            for (int seats = SiegePartySize - unit.Length; seats >= 0; seats--)
            {
                for (int supported = 0; supported <= 1; supported++)
                {
                    if (best[seats, supported] is not { } previous)
                        continue;
                    int nextSupport = hasHealer ? 1 : supported;
                    best[seats + unit.Length, nextSupport] ??= [.. previous, .. unit];
                }
            }
        }

        for (int supported = 1; supported >= (requireSupport ? 1 : 0); supported--)
            for (int seats = SiegePartySize; seats >= minimum; seats--)
                if (best[seats, supported] is { } party)
                    return party;
        return [];
    }

    private static bool TryFormSiegeParty(AutonomousRvrEventLayer.SoloSiegeRoster roster, GameBot[] members)
    {
        GameBot leader = members[0];
        lock (Sync)
        {
            var group = new Group(leader);
            GroupMgr.AddGroup(group);
            if (!group.AddMember(leader))
            {
                GroupMgr.RemoveGroup(group);
                return false;
            }
            foreach (GameBot member in members.Skip(1)) group.AddMember(member);
            GameBot[] joined = BotMembers(group);
            if (joined.Length < 2)
            {
                group.DisbandGroup();
                return false;
            }
            // Assemble where the leader stands (members are within a few thousand units), not at a far border keep.
            var here = new SharedCamp($"siege-party:{roster.EventId}", "siege party", leader.CurrentZone?.Description ?? "the field",
                leader.CurrentRegionID, leader.X, leader.Y, leader.Z, false, true);
            Session session = NewSession(group, leader, joined.Length, eAutonomousObjectiveKind.RvR, here);
            if (session == null ||
                !AutonomousRvrEventLayer.MergeSoloForces(roster.EventId, roster.Realm, joined.Select(b => (long)b.DatabaseID).ToArray(), session.Id))
            {
                group.DisbandGroup();
                return false;
            }
            Sessions[group] = session;
            foreach (GameBot member in joined)
                member.TempProperties.SetProperty("RvrEventForce", session.Id);
            WriteSessionMetadata(session, joined);
            Log.Info($"RVR_SIEGE_PARTY_FORMED event={roster.EventId} group={session.Id} realm={GlobalConstants.RealmToName(roster.Realm)} " +
                     $"size={joined.Length} marching={roster.Marching} members=\"{string.Join(",", joined.Select(b => b.Name))}\"");
            return true;
        }
    }
}
