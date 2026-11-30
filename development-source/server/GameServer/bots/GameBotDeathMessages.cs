using DOL.GS.Keeps;
using DOL.GS.PacketHandler;
using DOL.GS.ServerProperties;
using DOL.Language;

namespace DOL.GS
{
    public static class GameBotDeathMessages
    {
        public static eChatType? RvrChannel(eRealm victimRealm, eRealm killerRealm, bool rvrKiller)
        {
            if (!rvrKiller || victimRealm == eRealm.None || victimRealm == killerRealm)
                return null;

            return killerRealm switch
            {
                eRealm.Albion => eChatType.CT_KilledByAlb,
                eRealm.Midgard => eChatType.CT_KilledByMid,
                eRealm.Hibernia => eChatType.CT_KilledByHib,
                _ => null,
            };
        }

        public static bool IsAudience(eRealm viewer, eRealm victim, eRealm killer, bool playerLikeKiller,
            bool allRealms) => viewer == victim || playerLikeKiller && viewer == killer || allRealms;

        internal static bool TryAnnounce(GameBot victim, GameObject killer)
        {
            if (!Classic165Mode.IsOn || victim.CurrentRegion is not { } region || killer is not GameLiving living)
                return false;

            bool playerLikeKiller = PlayerRules165.IsPlayerLike(living);
            if (RvrChannel(victim.Realm, living.Realm, playerLikeKiller || living is GameKeepGuard) is not { } channel)
                return false;

            // Use the player death announcement audience. A guard's kill defaults to the victim's realm.
            foreach (GamePlayer viewer in ClientService.Instance.GetPlayersOfRegion(region))
            {
                if (!IsAudience(viewer.Realm, victim.Realm, living.Realm, playerLikeKiller, Properties.DEATH_MESSAGES_ALL_REALMS))
                    continue;

                string language = viewer.Client.Account.Language;
                string message = LanguageMgr.GetTranslation(language, "GamePlayer.Die.KilledBy",
                    AutonomousNameMask.NameFor(viewer, victim, 0, true, language),
                    AutonomousNameMask.NameFor(viewer, living, 1, false, language));
                viewer.Out.SendMessage(message, channel, eChatLoc.CL_SystemWindow);
            }

            return true;
        }
    }
}
