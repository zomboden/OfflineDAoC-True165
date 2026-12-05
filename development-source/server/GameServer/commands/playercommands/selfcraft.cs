namespace DOL.GS.Commands
{
    [CmdAttribute("&selfcraft", ePrivLevel.Player, "Apply a backpack tincture to crafted gear",
        "/selfcraft <gear slot> [tincture offer]")]
    public sealed class SelfCraftCommandHandler : AbstractCommandHandler, ICommandHandler
    {
        public void OnCommand(GameClient client, string[] args)
        {
            GamePlayer player = client?.Player;
            if (player == null)
                return;
            if (args.Length == 2 && CraftEnchant165.TryBackpackSlot(args[1], out int gearSlot))
                CraftEnchant165.SendInfo(player, gearSlot, manual: true);
            else if (args.Length == 3 && CraftEnchant165.TryBackpackSlot(args[1], out gearSlot) &&
                     uint.TryParse(args[2], out uint token) && token != 0)
                CraftEnchant165.StartOwnedAlchemy(player, gearSlot, token, manual: true);
            else
                DisplaySyntax(client);
        }
    }
}
