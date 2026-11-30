using DOL.GS;
using DOL.GS.PacketHandler;
using NUnit.Framework;

namespace DOL.UnitTests
{
    public class UT_GameBotDeathMessages
    {
        [TestCase(eRealm.Hibernia, eRealm.Albion, true, eChatType.CT_KilledByAlb)]
        [TestCase(eRealm.Albion, eRealm.Midgard, true, eChatType.CT_KilledByMid)]
        [TestCase(eRealm.Midgard, eRealm.Hibernia, true, eChatType.CT_KilledByHib)]
        [TestCase(eRealm.Hibernia, eRealm.Hibernia, true, null)]
        [TestCase(eRealm.Hibernia, eRealm.None, true, null)]
        [TestCase(eRealm.None, eRealm.Hibernia, true, null)]
        [TestCase(eRealm.Hibernia, eRealm.Albion, false, null)]
        public void UsesRealmDeathChannelsOnlyForEnemyRealmKills(eRealm victim, eRealm killer,
            bool rvrKiller, eChatType? expected) =>
            Assert.That(GameBotDeathMessages.RvrChannel(victim, killer, rvrKiller), Is.EqualTo(expected));

        [TestCase(eRealm.Hibernia, true, false, true)]
        [TestCase(eRealm.Albion, true, false, true)]
        [TestCase(eRealm.Midgard, true, false, false)]
        [TestCase(eRealm.Midgard, true, true, true)]
        [TestCase(eRealm.Hibernia, false, false, true)]
        [TestCase(eRealm.Albion, false, false, false)]
        public void SendsToTheInvolvedRealmsOrUsesTheAllRealmsSetting(eRealm viewer, bool playerLikeKiller,
            bool allRealms, bool expected) =>
            Assert.That(GameBotDeathMessages.IsAudience(viewer, eRealm.Hibernia, eRealm.Albion, playerLikeKiller,
                allRealms), Is.EqualTo(expected));
    }
}
