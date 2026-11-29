using System.Globalization;
using DOL.GS.PacketHandler;

namespace DOL.GS.Commands
{
    [Cmd("&accountvaultcoins", ePrivLevel.Player, "Move coins at an account vault keeper",
        "/accountvaultcoins <deposit|withdraw> <copper> <request>")]
    public sealed class AccountVaultCoinsCommand : AbstractCommandHandler, ICommandHandler
    {
        public void OnCommand(GameClient client, string[] args)
        {
            if (args.Length != 4 || args[1] is not ("deposit" or "withdraw") || args[3].Length != 32 ||
                !long.TryParse(args[2], NumberStyles.None, CultureInfo.InvariantCulture, out long copper))
                return;
            if (IsSpammingCommand(client.Player, "accountvaultcoins", 250))
                return;
            AccountVaultCoins.Transfer(client.Player, args[1] == "deposit", copper, args[3]);
        }
    }
}
