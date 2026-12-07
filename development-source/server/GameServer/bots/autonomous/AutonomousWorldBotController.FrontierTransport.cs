using System;
using System.Linq;
using System.Numerics;
using DOL.Database;
using DOL.GS.Scripts;

namespace DOL.GS;

public sealed partial class AutonomousWorldBotController
{
    private OFTeleporter _frontierPorter;
    private GameMerchant _medallionMerchant;
    private long _nextPorterSearch;
    private Vector3? _frontierWaitingPoint;
    private long _nextWaitingPointSearch;
    private (ushort Source, ushort Target) _requiredFrontierTrip;
    private long _frontierTripDeadline;
    private long _frontierUnavailableSince;
    private long _nextFrontierTripAttempt;
    private (ushort Source, ushort Target) _failedFrontierTrip;
    private long _frontierTripRetryAfter;

    private const long FrontierTripLimit = 12 * 60_000;
    private const long FrontierTripUnavailableLimit = 75_000;
    private const long FrontierTripCooldown = 3 * 60_000;

    private bool TryReturnFromForeignFrontier(GameBot bot)
    {
        // PvE/services cannot walk through another realm's border gates to get
        // home. Use the same real porter/ticket boarding used by outbound RvR.
        ushort home = bot.Realm switch { eRealm.Albion => 1, eRealm.Midgard => 100, eRealm.Hibernia => 200, _ => 0 };
        if (home == 0 || bot.CurrentRegionID == home || bot.CurrentRegionID is not (1 or 100 or 200) ||
            AutonomousObjectiveAssignments.Parse(bot.PersistentRecord?.ObjectiveKind) == eAutonomousObjectiveKind.RvR ||
            GameRelic.IsPlayerCarryingRelic(bot)) return false;
        var passage = AutonomousFrontierTransport.Destination(bot.Realm, home);
        return passage != null && TryFrontierTransport(bot, new("return-home", passage.Location.Name, "frontier",
            home, passage.Location.X, passage.Location.Y, passage.Location.Z, bot.Level, false, true));
    }

    /// <summary>Beyond this distance from the medallion merchant a bot enters the frontier on foot through its own border keep.</summary>
    public const int FrontierMedallionReach = 20_000;

    /// <summary>
    /// Whether a bot goes to its realm's frontier teleporter for a medallion. A roamer staged at the realm's second border
    /// keep (Snowdonia, Vindsaul, Druim Cain: no teleporter there) walks into its own frontier through that keep's gate.
    /// A bot committed to a siege in ANOTHER realm's frontier cannot walk there (no zone point joins two frontier regions),
    /// so it rides or walks to the first border keep's teleporter, as a player at Vindsaul did (keeps audit 2026-11-11,
    /// L1: 166 of Midgard's 350 and 34 of Hibernia's 80 RvR stagings were at the second keep; those bots counted as
    /// assigned but never reached the muster, so it could not reach its march threshold and marched with half an army).
    /// </summary>
    public static bool MayFetchFrontierMedallion(int distanceToMerchant, bool committedToSiegeAbroad,
        bool requiredPassage = false) =>
        requiredPassage || committedToSiegeAbroad || distanceToMerchant <= FrontierMedallionReach;

    public static bool RequiresRvrFrontierPort(ushort source, ushort target, bool carryingRelic) =>
        !carryingRelic && source != target && IsOutdoorFrontierRegion(source) && IsOutdoorFrontierRegion(target);

    public static bool CanUseRvrOverlandEdge(ushort destination, ushort source, ushort target) =>
        !IsOutdoorFrontierRegion(destination) || AutonomousDungeonPolicy.IsSharedFrontierDungeon(source) ||
        !AutonomousDungeonPolicy.IsSharedFrontierDungeon(target);

    private static bool IsOutdoorFrontierRegion(ushort region) => region is 1 or 100 or 200;

    public static bool FrontierTripExpired(long now, long deadline, long unavailableSince) =>
        now >= deadline || unavailableSince > 0 && now - unavailableSince >= FrontierTripUnavailableLimit;

    private bool FrontierTripCoolingDown(ushort source, ushort target, long now) =>
        _failedFrontierTrip == (source, target) && now < _frontierTripRetryAfter;

    private bool TryRvrFrontierTravel(GameBot bot, CampDestination destination)
    {
        ushort source = bot.CurrentRegionID;
        ushort target = destination.RegionId;
        bool carrying = GameRelic.IsPlayerCarryingRelic(bot);
        if (!RequiresRvrFrontierPort(source, target, carrying))
        {
            // A follower returning from an interior or Darkness Falls must
            // reach its own realm first. A bot inside a frontier dungeon can
            // still take a real exit, and battlegrounds retain their own exit.
            if (!carrying && IsOutdoorFrontierRegion(target) && !IsOutdoorFrontierRegion(source) &&
                !BattlegroundBrackets.IsBattlegroundRegion(source) &&
                !AutonomousDungeonPolicy.IsSharedFrontierDungeon(source) &&
                AutonomousRvrStaging.TryGetBorderKeep(bot.Realm, out var home) && target != home.RegionId)
            {
                CampDestination previous = _camp;
                _camp = new("rvr-porter-approach", home.Name, home.Name, home.RegionId,
                    (int)home.Position.X, (int)home.Position.Y, (int)home.Position.Z, bot.Level, false, false);
                try { return TravelAcrossRegions(bot); }
                finally { _camp = previous; }
            }

            return TryFrontierTransport(bot, destination);
        }

        long now = GameLoop.GameLoopTime;
        if (FrontierTripCoolingDown(source, target, now))
        {
            SetRvrStatus(bot, "Waiting to retry frontier travel", destination.MonsterName,
                "Porter passage is unavailable; retrying or choosing another objective");
            return true;
        }

        if (_requiredFrontierTrip != (source, target) || _frontierTripDeadline == 0)
        {
            _requiredFrontierTrip = (source, target);
            _frontierTripDeadline = now + FrontierTripLimit;
            _frontierUnavailableSince = 0;
            _nextFrontierTripAttempt = 0;
        }

        if (FrontierTripExpired(now, _frontierTripDeadline, _frontierUnavailableSince))
        {
            _failedFrontierTrip = _requiredFrontierTrip;
            _frontierTripRetryAfter = now + FrontierTripCooldown;
            _frontierTripDeadline = 0;
            bot.TempProperties.RemoveProperty(AutonomousFrontierTransport.RequestKey);
            bot.StopMovingOnPath();
            bot.StopMoving();
            if (!_rvrSharedEvent && _rvrDestination?.RegionId == target)
            {
                _rvrDestination = null;
                _rvrApproachDestination = null;
                _nextRvrPlanReview = 0;
                _rvrFrontierCommittedUntil = 0;
            }
            Log.Info($"RVR_FRONTIER_TRAVEL_DEFERRED bot={bot.Name} id={bot.DatabaseID} from={source} to={target} " +
                     $"reason={(_frontierUnavailableSince > 0 ? "passage-unavailable" : "travel-timeout")}");
            SetRvrStatus(bot, "Waiting to retry frontier travel", destination.MonsterName,
                "The porter trip did not complete");
            return true;
        }

        if (now < _nextFrontierTripAttempt)
            return true;
        if (TryFrontierTransport(bot, destination, required: true))
        {
            _frontierUnavailableSince = 0;
            return true;
        }

        bot.TempProperties.RemoveProperty(AutonomousFrontierTransport.RequestKey);
        bot.StopMovingOnPath();
        bot.StopMoving();
        if (_frontierUnavailableSince == 0)
            _frontierUnavailableSince = now;
        _nextFrontierTripAttempt = now + 15_000 + bot.ObjectID % 2_000;
        SetRvrStatus(bot, "Waiting for frontier passage", destination.MonsterName,
            "Retrying the porter route");
        return true;
    }

    private bool TryFrontierTransport(GameBot bot, CampDestination destination, bool required = false)
    {
        if (bot.CurrentRegionID == destination.RegionId || bot.CurrentRegionID is not (1 or 100 or 200) ||
            destination.RegionId is not (1 or 100 or 200)) return false;
        var passage = AutonomousFrontierTransport.Destination(bot.Realm,destination.RegionId);
        if (passage == null || required && !AutonomousFrontierTransport.PassageMatchesSiege(bot, passage)) return false;
        // A relic carrier takes only its own portal keep's port home (relic audit B4; the porter itself is checked at boarding).
        bool carrier = GameRelic.IsPlayerCarryingRelic(bot);
        if (carrier && !GameRelic.CarrierMayTakePortalKeepPort(bot.Realm, bot.Realm, bot.CurrentRegionID, passage.Region)) return false;
        bool returningToPve = passage.Medallion == "home_necklace" &&
            AutonomousObjectiveAssignments.Parse(bot.PersistentRecord?.ObjectiveKind) != eAutonomousObjectiveKind.RvR;
        var party=AutonomousFrontierTransport.BoardingParty(bot, passage);
        if(!carrier && party.Any(GameRelic.IsPlayerCarryingRelic))
        {
            foreach(var member in party) member.TempProperties.RemoveProperty(AutonomousFrontierTransport.RequestKey);
            return false;
        }
        // A full backpack must not cancel every member's approach before the
        // owner can reach the real merchant and sell ordinary vendor trash.
        if (_frontierPorter?.ObjectState != GameObject.eObjectState.Active || _frontierPorter.CurrentRegion != bot.CurrentRegion)
        {
            if (GameLoop.GameLoopTime < _nextPorterSearch) return false;
            _nextPorterSearch = GameLoop.GameLoopTime + 30_000;
            _frontierPorter = AutonomousFrontierTransport.NearestPorter(bot);
            _medallionMerchant = null;
            _frontierWaitingPoint = null;
            _nextWaitingPointSearch = 0;
        }
        if (_frontierPorter == null) return false;
        // Declare the transport intent before approaching its merchant. A
        // returning PvE bot may need its own portal-keep door to BUY the ticket.
        // Boarding still requires the real purchased medallion and all safety checks.
        long now = GameLoop.GameLoopTime;
        string forceId = bot.TempProperties.GetProperty<string>("RvrEventForce") ?? $"rvr-{bot.DatabaseID}";
        var request = bot.TempProperties.GetProperty<AutonomousFrontierTransport.Request>(AutonomousFrontierTransport.RequestKey);
        if (request?.Porter != _frontierPorter || request.Passage.Region != passage.Region ||
            request.ForceId != forceId || (request.ValidUntil != long.MaxValue) != required ||
            !request.IsFresh(now + AutonomousFrontierTransport.TravelRequestLifetime / 2))
        {
            request = new(_frontierPorter, passage, forceId,
                required ? now + AutonomousFrontierTransport.TravelRequestLifetime : long.MaxValue);
            bot.TempProperties.SetProperty(AutonomousFrontierTransport.RequestKey, request);
        }
        if (AutonomousFrontierTransport.Ticket(bot,passage) == null)
        {
            DbItemTemplate template = FindMedallionStock(_medallionMerchant, passage.Medallion);
            if (template == null)
            {
                _medallionMerchant = AutonomousFrontierTransport.MedallionMerchant(_frontierPorter, bot.Realm, passage.Medallion);
                template = FindMedallionStock(_medallionMerchant, passage.Medallion);
            }
            if (template == null) return false;
            // Each realm sells frontier medallions only at its first border keep (Druim Ligen, Castle Sauvage, Svasud
            // Faste). A bot staged at the other border keep walks into the frontier through that keep's gate, as players
            // do, instead of crossing the realm for a medallion (run 24: Hibernians at Druim Cain stood still for 15
            // minutes "collecting a frontier medallion" 110,000 units from Araisa).
            int merchantDistance = bot.GetDistanceTo(_medallionMerchant);
            if (merchantDistance > FrontierMedallionReach &&
                !MayFetchFrontierMedallion(merchantDistance, !required && AutonomousFrontierTransport.HasCommittedSiegePassage(bot, passage),
                    requiredPassage: required)) return false;
            // A ride (town teleporter or horse route) when clearly faster than walking to the merchant.
            if (TryBeginFasterStableRoute(bot, new(_medallionMerchant.X, _medallionMerchant.Y, _medallionMerchant.Z), _medallionMerchant.Name))
                return true;
            if (!ApproachSupplyMerchant(bot, _medallionMerchant))
            {
                SetRvrStatus(bot,"Collecting frontier medallion",destination.MonsterName,$"Walking to {_medallionMerchant.Name} for {passage.Medallion}");
                return true;
            }
            var slot = bot.Inventory.FindFirstEmptySlot(eInventorySlot.FirstBackpack,eInventorySlot.LastBackpack);
            if (slot == eInventorySlot.Invalid)
            {
                // A full backpack after RvR must not force a walk through enemy
                // gates. Sell one ordinary disposable item at this real merchant;
                // never delete an item or grant a free ticket/teleport.
                var trash = AutonomousBotEconomy.FindVendorTrashCandidate(bot);
                bool sold = trash != null && AutonomousBotEconomy.TrySellToVendor(bot, _medallionMerchant, trash, out _);
                if (required && !sold) return false;
                SetRvrStatus(bot, "Making room for frontier medallion", destination.MonsterName,
                    "At the real merchant; preserving equipped items and protected upgrades");
                return true;
            }
            if (template.Price < 0 || template.Price > 0 &&
                !AutonomousBotEconomy.TrySpend(bot.DatabaseID, template.Price, BotMoneyLedger165.Kind.Travel))
                return false;
            var ticket = GameInventoryItem.Create(template);
            if (ticket == null || !bot.Inventory.AddItem(slot,ticket))
            {
                if(template.Price>0) AutonomousBotEconomy.AddMoney(bot.DatabaseID,template.Price, BotMoneyLedger165.Kind.Travel);
                return false;
            }
            AutonomousBotEconomy.MarkInventoryChanged(bot);
            AutonomousBotStatusPersistence.Queue(bot,true);
        }
        // Ordinary warbands retain their shared departure. Committed siege
        // responders board independently; defenders receive a bounded priority slice.
        if (!_frontierWaitingPoint.HasValue && GameLoop.GameLoopTime >= _nextWaitingPointSearch)
        {
            _nextWaitingPointSearch = GameLoop.GameLoopTime + 10_000;
            if (AutonomousFrontierTransport.TryWaitingPoint(bot, _frontierPorter, out var waiting))
                _frontierWaitingPoint = waiting;
        }
        if (!_frontierWaitingPoint.HasValue)
        {
            SetRvrStatus(bot,"Finding teleporter waiting space",destination.MonsterName,"Waiting for a reachable spot clear of the teleporter");
            return true;
        }
        if (Vector3.Distance(new(bot.X,bot.Y,bot.Z),_frontierWaitingPoint.Value) > 40)
            IssuePath(bot,_frontierWaitingPoint.Value);
        else { bot.StopMovingOnPath(); bot.StopMoving(); }
        AutonomousFrontierTransport.WakeBoardingPorter(bot, request);
        SetRvrStatus(bot,"Boarding frontier teleporter",destination.MonsterName,
            AutonomousFrontierTransport.HasDefenderPriority(bot, passage)
                ? $"At {_frontierPorter.Name}; priority defense departure to {passage.Location.Name}"
                : AutonomousFrontierTransport.HasCommittedSiegePassage(bot, passage)
                    ? $"At {_frontierPorter.Name}; boarding independently for the siege at the next departure to {passage.Location.Name}"
                    : $"At {_frontierPorter.Name}; waiting for the warband and the native departure to {passage.Location.Name}");
        return true;
    }

    private static DbItemTemplate FindMedallionStock(GameMerchant merchant, string medallion) =>
        merchant?.ObjectState == GameObject.eObjectState.Active
            ? merchant.TradeItems?.GetAllItems().Values.OfType<DbItemTemplate>().FirstOrDefault(item => item.Id_nb == medallion)
            : null;
}
