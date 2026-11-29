using System.Runtime.CompilerServices;
using DOL.GS;
using DOL.GS.PacketHandler.Client.v168;
using NUnit.Framework;

namespace DOL.UnitTests
{
    [TestFixture]
    public class UT_CharacterOverviewDuringWorldEntry
    {
        private sealed class OverviewHandler : CharacterOverviewRequestHandler
        {
            internal void Receive(GameClient client)
            {
                HandlePacketInternal(client, null);
            }
        }

        [TestCase(GameClient.eClientState.WorldEnter)]
        [TestCase(GameClient.eClientState.Playing)]
        public void LateOverviewLeavesActiveWorldSessionAlone(GameClient.eClientState state)
        {
            var player = (GamePlayer)RuntimeHelpers.GetUninitializedObject(typeof(GamePlayer));
            player.ObjectState = GameObject.eObjectState.Active;
            var client = (GameClient)RuntimeHelpers.GetUninitializedObject(typeof(GameClient));
            client.ClientState = state;
            client.Player = player;

            new OverviewHandler().Receive(client);

            Assert.That(client.ClientState, Is.EqualTo(state));
            Assert.That(client.Player, Is.SameAs(player));
        }
    }
}
