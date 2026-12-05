using System;
using System.Collections.Generic;
using System.Data.SQLite;
using System.IO;
using System.Numerics;
using System.Runtime.InteropServices;
using DOL.GS;
using NUnit.Framework;

namespace DOL.UnitTests;

// GitHub #48: bots stood on stable masters and other service NPCs.
[TestFixture]
public class UT_AutonomousServiceNpcClearance
{
    private sealed class Mesh : PathfindingMgrBase
    {
        public bool Connected = true;
        public float FloorShift;
        public int Projections;
        public override bool IsAvailable => true;
        public override bool HasNavmesh(Zone zone) => true;
        public override Vector3? GetClosestPoint(Zone zone, Vector3 position, float x, float y, float z, EDtPolyFlags[] filters)
        {
            Projections++;
            return position + new Vector3(FloorShift, 0, 0);
        }
        public override PathfindingResult GetPathStraight(Zone zone, Vector3 from, Vector3 to, EDtPolyFlags[] filters, Span<WrappedPathfindingNode> nodes)
        {
            nodes[0] = new(Connected ? to : from, EDtPolyFlags.Walk);
            return new(Connected ? PathfindingStatus.PathFound : PathfindingStatus.PartialPathFound, 1);
        }
    }
    private static Zone TestZone => new(null, 2, "Town", 0, 0, 65536, 65536, 2, false, 0, false, 0, 0, 0, 0, 0);

    [Test]
    public void LandingStepOffIsOwnSpotAwayFromTheStableMaster()
    {
        Vector3 end = new(10_000, 10_000, 0);
        Vector3 master = new(10_000, 9_700, 0);   // the master is south of the route end
        Vector2 away = Vector2.Normalize(new(end.X - master.X, end.Y - master.Y));
        for (long id = 1; id < 400; id++)
        {
            Vector3 spot = AutonomousServiceNpcClearance.LandingStepOff(end, master, id);
            Vector2 step = new(spot.X - end.X, spot.Y - end.Y);
            Assert.That(step.Length(), Is.InRange(AutonomousServiceNpcClearance.LandingStepMin - 0.01f,
                AutonomousServiceNpcClearance.LandingStepMax + 0.01f));
            Assert.That(Vector2.Dot(Vector2.Normalize(step), away), Is.GreaterThanOrEqualTo(MathF.Cos(75.5f * MathF.PI / 180f)),
                "never toward the master");
            Assert.That(spot, Is.EqualTo(AutonomousServiceNpcClearance.LandingStepOff(end, master, id)), "the same bot, the same spot");
        }
        Assert.That(AutonomousServiceNpcClearance.LandingStepOff(end, master, 7),
            Is.Not.EqualTo(AutonomousServiceNpcClearance.LandingStepOff(end, master, 8)), "riders of one route spread out");
        Vector3 noMaster = AutonomousServiceNpcClearance.LandingStepOff(end, null, 7);
        Assert.That(Vector2.Distance(new(noMaster.X, noMaster.Y), new(end.X, end.Y)),
            Is.InRange(AutonomousServiceNpcClearance.LandingStepMin - 0.01f, AutonomousServiceNpcClearance.LandingStepMax + 0.01f));
    }

    [Test]
    public void LandingStepOffNeedsAConnectedFloorNearTheSpot()
    {
        Vector3 end = new(10_000, 10_000, 0);
        var nav = new Mesh();
        Assert.That(AutonomousServiceNpcClearance.TryResolveLandingStepOff(nav, TestZone, end, null, 5, out Vector3 spot), Is.True);
        Assert.That(nav.Projections, Is.EqualTo(1), "one floor projection per arrival");
        Assert.That(Vector3.Distance(spot, end), Is.GreaterThanOrEqualTo(AutonomousServiceNpcClearance.LandingStepMin - 0.01f));
        Assert.That(AutonomousServiceNpcClearance.TryResolveLandingStepOff(new Mesh { Connected = false }, TestZone, end, null, 5, out _),
            Is.False, "an island or prop top keeps the rider where it landed");
        Assert.That(AutonomousServiceNpcClearance.TryResolveLandingStepOff(new Mesh { FloorShift = 90 }, TestZone, end, null, 5, out _),
            Is.False, "the floor found is far from the chosen spot");
    }

    [Test]
    public void ServiceStopSpotsAreOwnAndClearButInRange()
    {
        Vector3 npc = new(5_000, 5_000, 0);
        const int range = 256;
        var spots = new System.Collections.Generic.HashSet<(int, int)>();
        for (long id = 1; id <= 40; id++)
        {
            Vector3 spot = npc + AutonomousSupplyMerchantSpace.Offset(id, 0, range);
            Assert.That(AutonomousSupplyMerchantSpace.IsInteractionSpot(npc, spot, range - 8), Is.True,
                "100+ from the NPC and inside the interaction range");
            spots.Add(((int)spot.X, (int)spot.Y));
        }
        Assert.That(spots.Count, Is.GreaterThan(30), "bots coming in on one road no longer share one approach point");
        Vector3 own = npc + AutonomousSupplyMerchantSpace.Offset(9, 0, range);
        Assert.That(AutonomousSupplyMerchantSpace.IsAtOwnSpot(npc, own, own + new Vector3(20, 0, 0), range), Is.True);
        Assert.That(AutonomousSupplyMerchantSpace.IsAtOwnSpot(npc, own, own + new Vector3(60, 0, 0), range), Is.False);
        Assert.That(AutonomousSupplyMerchantSpace.IsAtOwnSpot(npc, npc + new Vector3(40, 0, 0), npc + new Vector3(40, 0, 0), range),
            Is.False, "a spot on the NPC is never a stop");
    }

    [TestCase(1, 463474, 647960, 1796, 463321, 648218)]
    [TestCase(100, 702139, 791577, 4677, 702738, 791376)]
    [TestCase(200, 315236, 635972, 4871, 315104, 635693)]
    public void InnBrokerNeedsClearanceAndItsTradingRoom(int region, int x, int y, int z, int doorX, int doorY)
    {
        Vector3 broker = new(x, y, z);
        Vector3 forward = Vector3.Normalize(new Vector3(doorX - x, doorY - y, 0));
        Vector3 sideways = new(-forward.Y, forward.X, 0);
        Vector3 spot = broker + forward * 170 + sideways * 60;
        Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot((ushort)region, broker, spot, 256), Is.True);
        Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot((ushort)region, broker, broker, 256), Is.False);
        Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot((ushort)region, broker, broker - forward * 170, 256), Is.False);
        Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot((ushort)region, broker, broker + forward * 245, 256), Is.False);
        Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot((ushort)region, broker, spot + new Vector3(0, 0, 25), 256), Is.False);
    }

    [Test, Explicit("Checks the installed Traveler's Inn navmeshes"), NonParallelizable]
    public void AllInnBrokersHaveMultipleReachableInteriorSpots()
    {
        string root = Environment.GetEnvironmentVariable("OFFLINE_DAOC_NAV_ROOT");
        Assert.That(root, Is.Not.Null.And.Not.Empty);
        string prior = Environment.CurrentDirectory;
        bool classic = DOL.GS.ServerProperties.Properties.CLASSIC165_MODE;
        var loaded = new List<Zone>();
        try
        {
            NativeLibrary.SetDllImportResolver(typeof(LocalPathfindingMgr).Assembly,
                (name, _, _) => name == "lib/Detour" ? NativeLibrary.Load(Path.Combine(root, "lib", "Detour.dll")) : IntPtr.Zero);
            Environment.CurrentDirectory = root;
            DOL.GS.ServerProperties.Properties.CLASSIC165_MODE = true;
            string database = Path.GetFullPath("../data/opendaoc-165.sqlite3.db");
            using var db = new SQLiteConnection($"Data Source={database};Read Only=True;Pooling=False;");
            db.Open();
            IPathfindingMgr nav = PathfindingProvider.LocalPathfindingMgr;

            (int Region, eRealm Realm, Vector3 Broker, Vector3 Outside)[] inns =
            [
                (1, eRealm.Albion, new(463474, 647960, 1796), new(463392, 648351, 1777)),
                (100, eRealm.Midgard, new(702139, 791577, 4677), new(702866, 791457, 4614)),
                (200, eRealm.Hibernia, new(315236, 635972, 4871), new(314953, 635689, 4848)),
            ];
            foreach (var inn in inns)
            {
                Region region = UT_AuditedDungeonInstalledMesh.BuildRegion(db, inn.Region, loaded);
                Zone zone = region.GetZone((int)inn.Broker.X, (int)inn.Broker.Y);
                var outside = nav.GetClosestPoint(zone, inn.Outside, 48, 48, 96, nav.DefaultFilters);
                Assert.That(outside.HasValue, Is.True, $"{inn.Realm} exterior floor");
                Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot(region.ID, inn.Broker, outside.Value, 256), Is.False);
                var spots = new HashSet<Vector3>();
                for (int id = 1; id <= 18; id++)
                {
                    Assert.That(AutonomousSupplyMerchantSpace.TryResolveExchange(nav, region, inn.Realm, outside.Value,
                        inn.Broker, id, 256, out Vector3 spot), Is.True, $"{inn.Realm} broker approach for bot {id}");
                    Assert.That(AutonomousSupplyMerchantSpace.IsExchangeSpot(region.ID, inn.Broker, spot, 256), Is.True);
                    Assert.That(AutonomousRvrRally.HasRoute(region, nav, inn.Realm, spot, outside.Value), Is.True,
                        $"{inn.Realm} exit from {spot}");
                    Assert.That(AutonomousSupplyMerchantSpace.TryResolveExchange(nav, region, inn.Realm, outside.Value,
                        inn.Broker, id + 9, 256, out Vector3 alternate, spot), Is.True, $"{inn.Realm} alternate interior spot");
                    Assert.That(Vector2.Distance(new(spot.X, spot.Y), new(alternate.X, alternate.Y)), Is.GreaterThanOrEqualTo(40));
                    spots.Add(spot);
                }
                Assert.That(spots.Count, Is.GreaterThanOrEqualTo(3), $"{inn.Realm} standing spots");
            }
        }
        finally
        {
            foreach (Zone zone in loaded)
                LocalPathfindingMgr.UnloadNavMesh(zone);
            DOL.GS.ServerProperties.Properties.CLASSIC165_MODE = classic;
            Environment.CurrentDirectory = prior;
        }
    }

    [Test]
    public void TownBreakSpotsKeepClearOfServiceNpcs()
    {
        Vector3[] services = [new(1_000, 1_000, 0), new(2_000, 1_000, 0)];
        float clear = AutonomousServiceNpcClearance.TownBreakClearRadius;
        Assert.That(AutonomousServiceNpcClearance.IsClearOf(new(1_090, 1_000, 0), services, clear), Is.False, "on the merchant");
        Assert.That(AutonomousServiceNpcClearance.IsClearOf(new(1_150, 1_100, 0), services, clear), Is.False, "inside 250");
        Assert.That(AutonomousServiceNpcClearance.IsClearOf(new(1_500, 1_000, 0), services, clear), Is.True, "between them, clear");
        Assert.That(AutonomousServiceNpcClearance.IsClearOf(new(1_500, 1_000, 0), [], clear), Is.True);
    }

    [Test]
    public void AServiceStopStartsOverOnTheNextVisit()
    {
        Assert.That(AutonomousSupplyMerchantSpace.IsNewVisit(now: 200_000, lastAsked: 100_000), Is.True, "came back later");
        Assert.That(AutonomousSupplyMerchantSpace.IsNewVisit(now: 101_500, lastAsked: 100_000), Is.False, "the same stop, next AI turn");
        Assert.That(AutonomousSupplyMerchantSpace.IsNewVisit(now: 100_000, lastAsked: 0), Is.True, "the first visit");
    }
}
