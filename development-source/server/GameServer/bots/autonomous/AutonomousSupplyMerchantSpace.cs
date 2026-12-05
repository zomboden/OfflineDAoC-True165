using System;
using System.Numerics;

namespace DOL.GS
{
    public static class AutonomousSupplyMerchantSpace
    {
        public const int ClearRadius = 100;

        /// <summary>
        /// Interaction spots are resolved only this close to the merchant; farther away the bot walks toward it.
        /// Issue #25 (2026-10-27): since a distant warband walks to its medallion merchant (7ef2d66), each bot
        /// 20,000-110,000 units out ran up to 18 multi-zone HasRoute probes every 15 seconds, all failing, and
        /// held NpcService ticks at 1-1.3 s. Up close the probes are single-zone corridor checks.
        /// </summary>
        public const int SpotSearchRange = 2_000;

        /// <summary>A failed search (all 18 candidates) waits this long before the next one.</summary>
        public const int RetryAfterFailureMs = 30_000;

        /// <summary>Whether to look for an interaction spot now. Pure.</summary>
        public static bool ShouldResolveSpot(float distanceToMerchant) => distanceToMerchant <= SpotSearchRange;

        public static bool IsInteractionSpot(Vector3 center, Vector3 position, int interactionRadius)
        {
            return float.IsFinite(position.X) && float.IsFinite(position.Y) && float.IsFinite(position.Z) &&
                Vector2.DistanceSquared(new(center.X, center.Y), new(position.X, position.Y)) >= ClearRadius * ClearRadius &&
                Vector3.DistanceSquared(center, position) <= interactionRadius * interactionRadius;
        }

        public static Vector3 Offset(long id, int attempt, int interactionRadius)
        {
            float radius = Math.Min(interactionRadius - 32, 160 + attempt % 3 * 24);
            float angle = ((unchecked((ulong)id * 2654435761UL) % 360) + attempt * 137.50776f) * MathF.PI / 180;
            return new(MathF.Cos(angle) * radius, MathF.Sin(angle) * radius, 0);
        }

        /// <summary>GitHub #48: a bot walking to its own spot beside an ordinary service gives up the walk after this
        /// long and uses the service where it stands (it is already inside the interaction range).</summary>
        public const int SpotWalkLimitMs = 20_000;

        /// <summary>Pure: the bot was last asked for its spot at this NPC long enough ago that this is another visit.</summary>
        public static bool IsNewVisit(long now, long lastAsked) => now - lastAsked > NewVisitGapMs;

        /// <summary>A service stop asks every AI turn while it lasts; a gap this long means the bot left and came back.</summary>
        public const int NewVisitGapMs = 60_000;

        /// <summary>How close to its own spot counts as there.</summary>
        public const int SpotArrivalRadius = 32;

        /// <summary>Pure: the bot stands at its resolved spot (across the ground) and the spot is a valid one.</summary>
        public static bool IsAtOwnSpot(Vector3 center, Vector3 spot, Vector3 position, int interactionRadius) =>
            Vector2.DistanceSquared(new(spot.X, spot.Y), new(position.X, position.Y)) <= SpotArrivalRadius * SpotArrivalRadius &&
            IsInteractionSpot(center, position, interactionRadius);

        // The doorway and broker positions come from the three Traveler's Inn layouts.
        // Keep the trading area on the room side of the threshold and at the broker's floor height.
        private static Vector2 ExchangeRoomDirection(ushort region, Vector3 broker)
        {
            Vector3 authoredBroker = region switch
            {
                1 => new(463474, 647960, 1796),     // Adalyn
                100 => new(702139, 791577, 4677),   // Brynhild
                200 => new(315236, 635972, 4871),   // Eilwen
                _ => default
            };
            if (authoredBroker == default || Vector3.DistanceSquared(authoredBroker, broker) > 24 * 24)
                return Vector2.Zero;

            Vector2 door = region switch
            {
                1 => new(463321, 648218),
                100 => new(702738, 791376),
                _ => new(315104, 635693)
            };
            return Vector2.Normalize(door - new Vector2(authoredBroker.X, authoredBroker.Y));
        }

        internal static bool IsAuditedInnService(ushort region, Vector3 actor, Vector3 service)
        {
            Vector2 center = region switch
            {
                1 => new(463390, 648150),
                200 => new(315030, 635770),
                _ => default
            };
            return center != default &&
                Vector2.DistanceSquared(center, new(actor.X, actor.Y)) <= 650 * 650 &&
                Vector2.DistanceSquared(center, new(service.X, service.Y)) <= 650 * 650;
        }

        public static bool IsExchangeSpot(ushort region, Vector3 broker, Vector3 position, int radius)
        {
            if (!IsInteractionSpot(broker, position, radius))
                return false;

            Vector2 front = ExchangeRoomDirection(region, broker);
            if (front == Vector2.Zero)
                return true;

            Vector2 delta = new(position.X - broker.X, position.Y - broker.Y);
            float depth = Vector2.Dot(delta, front);
            float sideways = MathF.Abs(Vector2.Dot(delta, new(-front.Y, front.X)));
            return depth is >= 105 and <= 225 && sideways <= 110 && MathF.Abs(position.Z - broker.Z) <= 18;
        }

        public static bool TryResolveExchange(IPathfindingMgr nav, Region region, eRealm realm,
            Vector3 actor, Vector3 broker, long botId, int radius, out Vector3 point, Vector3? failedSpot = null)
        {
            if (region == null)
            {
                point = default;
                return false;
            }
            ushort regionId = region.ID;
            Vector2 front = ExchangeRoomDirection(regionId, broker);
            if (front == Vector2.Zero)
                return TryResolve(nav, region, realm, actor, broker, botId, radius,
                    AutonomousZonePointApproach.ClearSightOf(nav, region.GetZone((int)broker.X, (int)broker.Y), broker),
                    out point);

            // Favor both sides of the room and keep the direct approach to the broker open for players.
            Vector2 side = new(-front.Y, front.X);
            return TryResolve(nav, region, realm, actor, broker, botId, radius,
                position => IsExchangeSpot(regionId, broker, position, radius) &&
                    (!failedSpot.HasValue || Vector2.DistanceSquared(new(position.X, position.Y),
                        new(failedSpot.Value.X, failedSpot.Value.Y)) >= 40 * 40), out point, attempt =>
                {
                    int slot = (int)((unchecked((ulong)botId) + (uint)attempt) % 18);
                    float lateral = slot % 3 == 2 ? 45 : 80;
                    if (slot % 2 == 0)
                        lateral = -lateral;
                    float depth = Math.Min(radius - 36, 145 + (slot / 6) * 25);
                    Vector2 offset = front * depth + side * lateral;
                    return new(offset, 0);
                });
        }

        public static bool TryResolve(IPathfindingMgr nav, Region region, eRealm realm, Vector3 actor,
            Vector3 center, long botId, int interactionRadius, out Vector3 point) =>
            TryResolve(nav, region, realm, actor, center, botId, interactionRadius, null, out point);

        /// <summary>As above; <paramref name="accept"/> can reject a spot (the realm exchange wants a clear view of
        /// its broker).</summary>
        public static bool TryResolve(IPathfindingMgr nav, Region region, eRealm realm, Vector3 actor,
            Vector3 center, long botId, int interactionRadius, Func<Vector3, bool> accept, out Vector3 point,
            Func<int, Vector3> offset = null)
        {
            point = default;
            Zone zone = region?.GetZone((int)center.X, (int)center.Y);
            if (zone == null || nav == null || !nav.IsAvailable || !nav.HasNavmesh(zone) || interactionRadius <= ClearRadius + 32) return false;
            for (int attempt = 0; attempt < 18; attempt++)
            {
                Vector3 desired = center + (offset?.Invoke(attempt) ?? Offset(botId, attempt, interactionRadius));
                Vector3? floor = nav.GetClosestPoint(zone, desired, 24, 24, 128, nav.DefaultFilters);
                if (!floor.HasValue || !IsInteractionSpot(center, floor.Value, interactionRadius - 8) ||
                    accept != null && !accept(floor.Value) ||
                    !AutonomousRendezvousNavigation.HasLocalExit(nav, zone, floor.Value) ||
                    !AutonomousRvrRally.HasRoute(region, nav, realm, actor, floor.Value)) continue;
                point = floor.Value;
                return true;
            }
            return false;
        }
    }

    public sealed partial class AutonomousWorldBotController
    {
        private long _nextInnServiceApproachCheck;

        private bool TryResolveAuditedInnService(GameBot bot, GameNPC npc, Vector3 center, int radius, out Vector3 point)
        {
            point = center;
            long now = GameLoop.GameLoopTime;
            Vector3 here = new(bot.X, bot.Y, bot.Z);
            if (npc is RealmExchangeBroker || now < _nextInnServiceApproachCheck ||
                !AutonomousSupplyMerchantSpace.IsAuditedInnService(bot.CurrentRegionID, here, center))
                return false;
            _nextInnServiceApproachCheck = now + AutonomousSupplyMerchantSpace.RetryAfterFailureMs;
            var nav = PathfindingProvider.Instance;
            return AutonomousSupplyMerchantSpace.TryResolve(nav, bot.CurrentRegion, bot.Realm, here, center,
                bot.DatabaseID, radius, AutonomousZonePointApproach.ClearSightOf(nav, npc.CurrentZone, center), out point);
        }

        private RealmExchangeBroker _exchangeSpotBroker;
        private Vector3? _exchangeSpot;
        private long _exchangeSpotDeadline;
        private bool _exchangeSpotRetried;

        private bool ApproachExchangeBroker(GameBot bot, RealmExchangeBroker broker, int radius)
        {
            Vector3 center = new(broker.X, broker.Y, broker.Z);
            Vector3 position = new(bot.X, bot.Y, bot.Z);
            if (_exchangeSpotBroker != broker)
            {
                _exchangeSpotBroker = broker;
                _exchangeSpot = null;
                _exchangeSpotRetried = false;
            }
            if (!_exchangeSpot.HasValue && AutonomousSupplyMerchantSpace.TryResolveExchange(
                PathfindingProvider.Instance, bot.CurrentRegion, bot.Realm, position, center, bot.DatabaseID, radius, out Vector3 spot))
            {
                _exchangeSpot = spot;
                _exchangeSpotDeadline = 0;
            }

            if (_exchangeSpot.HasValue)
            {
                if (AutonomousSupplyMerchantSpace.IsAtOwnSpot(center, _exchangeSpot.Value, position, radius) &&
                    AutonomousSupplyMerchantSpace.IsExchangeSpot(broker.CurrentRegionID, center, position, radius))
                {
                    _exchangeSpotDeadline = 0;
                    return true;
                }

                long now = GameLoop.GameLoopTime;
                if (_exchangeSpotDeadline == 0)
                    _exchangeSpotDeadline = now + AutonomousSupplyMerchantSpace.SpotWalkLimitMs;
                Vector3 ordered = _exchangeSpot.Value;
                if (now < _exchangeSpotDeadline &&
                    bot.movementComponent?.HasAutonomousPathFailureNear(ordered, 24) != true)
                {
                    IssuePath(bot, ordered, preciseArrival: true);
                    return false;
                }

                if (!_exchangeSpotRetried)
                {
                    _exchangeSpotRetried = true;
                    if (AutonomousSupplyMerchantSpace.TryResolveExchange(PathfindingProvider.Instance,
                        bot.CurrentRegion, bot.Realm, position, center, bot.DatabaseID + 9, radius, out Vector3 alternate, ordered))
                    {
                        _exchangeSpot = alternate;
                        _exchangeSpotDeadline = now + AutonomousSupplyMerchantSpace.SpotWalkLimitMs;
                        IssuePath(bot, alternate, preciseArrival: true);
                        return false;
                    }
                }
            }

            // Leave and retry on a later visit if this bot can't reach the interior.
            _exchangeSpot = null;
            _exchangeSpotRetried = false;
            _serviceNpc = null;
            _nextServiceSearchTick = 0;
            bot.StopMovingOnPath();
            bot.StopMoving();
            AutonomousServiceFallback.MarkExchangeUnreachable(bot.DatabaseID, GameLoop.GameLoopTime);
            AutonomousBotEconomy.MarkEconomyChanged(bot.DatabaseID);
            return false;
        }

        private GameNPC _supplySpaceMerchant;
        private Vector3 _supplySpaceCenter;
        private Vector3? _supplySpacePoint;
        private Zone _supplySpaceOriginZone;
        private long _nextSupplySpaceSearch;
        private long _supplySpaceWalkUntil;
        private bool _supplySpaceGaveUp;
        private long _supplySpaceLastAsked;

        // Returns true only when a real transaction is in range and the bot
        // is clear of the NPC. Cached per visit; no population scan per AI turn.
        private bool ApproachSupplyMerchant(GameBot bot, GameMerchant merchant) => ApproachServiceSpot(bot, merchant, strict: true);

        /// <summary>
        /// strict (frontier supply, medallion and siege merchants): the bot waits for a spot clear of the merchant.
        /// Otherwise (GitHub #48: ordinary merchants, stable masters and healers): the bot, already inside the interaction range, walks once to its own spot 100+
        /// units from the NPC (angle from its id) instead of standing on the shared approach point; with no spot
        /// found, or not reached within 20 s, it uses the service where it stands, as before. One spot search per
        /// visit.
        /// </summary>
        private bool ApproachServiceSpot(GameBot bot, GameNPC merchant, bool strict)
        {
            Vector3 center = new(merchant.X, merchant.Y, merchant.Z);
            int radius = ServerProperties.Properties.WORLD_PICKUP_DISTANCE;
            Vector3 position = new(bot.X, bot.Y, bot.Z);
            if (strict && AutonomousSupplyMerchantSpace.IsInteractionSpot(center, position, radius))
            {
                bot.StopMovingOnPath();
                bot.StopMoving();
                return true;
            }
            if (_supplySpaceMerchant != merchant || _supplySpaceCenter != center || _supplySpaceOriginZone != bot.CurrentZone)
            {
                _supplySpaceMerchant = merchant;
                _supplySpaceCenter = center;
                _supplySpaceOriginZone = bot.CurrentZone;
                _supplySpacePoint = null;
                _nextSupplySpaceSearch = 0;
                _supplySpaceWalkUntil = 0;
                _supplySpaceGaveUp = false;
            }
            if (!strict)
            {
                // A new visit to the same NPC starts over: the spot is kept, the walk limit and the "use it where I
                // stand" answer are not (they were per bot for good, so only a bot's first visit used its own spot).
                long asked = GameLoop.GameLoopTime;
                if (AutonomousSupplyMerchantSpace.IsNewVisit(asked, _supplySpaceLastAsked))
                {
                    _supplySpaceGaveUp = false;
                    _supplySpaceWalkUntil = asked + AutonomousSupplyMerchantSpace.SpotWalkLimitMs;
                }
                _supplySpaceLastAsked = asked;
                if (_supplySpaceGaveUp)
                    return true;
                if (!_supplySpacePoint.HasValue)
                {
                    if (!AutonomousSupplyMerchantSpace.TryResolve(PathfindingProvider.Instance, bot.CurrentRegion, bot.Realm,
                            position, center, bot.DatabaseID, radius, out Vector3 own))
                    {
                        _supplySpaceGaveUp = true;
                        return true;
                    }
                    _supplySpacePoint = own;
                    _supplySpaceWalkUntil = GameLoop.GameLoopTime + AutonomousSupplyMerchantSpace.SpotWalkLimitMs;
                }
                if (AutonomousSupplyMerchantSpace.IsAtOwnSpot(center, _supplySpacePoint.Value, position, radius))
                {
                    bot.StopMovingOnPath();
                    bot.StopMoving();
                    return true;
                }
                if (GameLoop.GameLoopTime >= _supplySpaceWalkUntil)
                {
                    _supplySpaceGaveUp = true;
                    return true;
                }
                IssuePath(bot, _supplySpacePoint.Value, preciseArrival: true);
                return false;
            }
            int distance = bot.GetDistanceTo(merchant);
            if (!_supplySpacePoint.HasValue && AutonomousSupplyMerchantSpace.ShouldResolveSpot(distance) &&
                GameLoop.GameLoopTime >= _nextSupplySpaceSearch)
            {
                if (AutonomousSupplyMerchantSpace.TryResolve(PathfindingProvider.Instance, bot.CurrentRegion, bot.Realm,
                    new(bot.X, bot.Y, bot.Z), center, bot.DatabaseID, radius, out var point)) _supplySpacePoint = point;
                else
                    _nextSupplySpaceSearch = GameLoop.GameLoopTime + AutonomousSupplyMerchantSpace.RetryAfterFailureMs;
            }
            if (_supplySpacePoint.HasValue)
                IssuePath(bot, _supplySpacePoint.Value, preciseArrival: true);
            else if (!AutonomousSupplyMerchantSpace.ShouldResolveSpot(distance))
                IssuePath(bot, center); // no interaction spot resolved from far away yet: head toward the merchant, never stand still
            else
            {
                bot.StopMovingOnPath();
                bot.StopMoving();
            }
            return false;
        }
    }
}
