using System;
using System.Globalization;
using DOL.Database;
using DOL.GS.PacketHandler;

namespace DOL.GS
{
    internal static class AccountVaultCoins
    {
        // GamePlayer's canonical wallet has three digits each for mithril, platinum and gold.
        internal const long Limit = 9_999_999_999_999;

        internal static bool CanUse(GamePlayer player, AccountVault vault)
        {
            return Classic165Mode.IsOn && player.IsAlive && !player.HCFlag &&
                ReferenceEquals(player.ActiveInventoryObject, vault) && vault.CanView(player) &&
                vault.Keeper is { ObjectState: GameObject.eObjectState.Active } keeper &&
                player.IsWithinRadius(keeper, WorldMgr.INTERACT_DISTANCE) &&
                (keeper.Realm == eRealm.None || keeper.Realm == player.Realm);
        }

        internal static string Key(eRealm realm) => $"offline165:vault-coins:{(int)realm}";

        internal static long Balance(DbAccountXCustomParam row)
        {
            return long.TryParse(row?.Value, NumberStyles.None, CultureInfo.InvariantCulture, out long balance) ? balance : 0;
        }

        private static DbAccountXCustomParam Find(GamePlayer player)
        {
            return DOLDB<DbAccountXCustomParam>.SelectObject(DB.Column("Name").IsEqualTo(player.Client.Account.Name)
                .And(DB.Column("KeyName").IsEqualTo(Key(player.Realm))));
        }

        internal static void SendState(GamePlayer player, AccountVault vault)
        {
            SendState(player, vault, Balance(Find(player)));
        }

        private static void SendState(GamePlayer player, AccountVault vault, long balance)
        {
            player.Out.SendRawMessage(FormattableString.Invariant($"[VAULT-COINS] {vault.CoinRequest} {balance}"),
                eChatType.CT_System, eChatLoc.CL_SystemWindow);
        }

        internal static string CalculateTransfer(long wallet, long stored, long amount, bool deposit,
            out long nextWallet, out long nextStored)
        {
            nextWallet = wallet;
            nextStored = stored;
            if (amount <= 0 || amount > Limit)
                return "Enter a valid amount.";
            if (wallet < 0 || wallet > Limit || stored < 0 || stored > Limit)
                return "The current balance is outside the supported range.";
            if (amount > (deposit ? wallet : stored))
                return deposit ? "You don't carry that much coin." : "The vault doesn't hold that much coin.";
            if (amount > Limit - (deposit ? stored : wallet))
                return deposit ? "The vault cannot hold that much coin." : "You cannot carry that much coin.";

            nextWallet = deposit ? wallet - amount : wallet + amount;
            nextStored = deposit ? stored + amount : stored - amount;
            return null;
        }

        internal static void Transfer(GamePlayer player, bool deposit, long amount, string request)
        {
            if (player.ActiveInventoryObject is not AccountVault vault || !CanUse(player, vault))
            {
                ChatUtil.SendErrorMessage(player, "Open your account vault at the keeper to move coins.");
                return;
            }

            // Exclude the exchange's separate wallet transactions, other vault transfers and bot DB batches.
            if (!RealmExchangeLocks.TryEnter(RealmExchangeLocks.PlayerWaitMilliseconds, false, out var scope))
            {
                ChatUtil.SendErrorMessage(player, "The vault is busy. Try again shortly.");
                return;
            }

            using (scope)
            {
                if (!CanUse(player, vault))
                {
                    ChatUtil.SendErrorMessage(player, "Open your account vault at the keeper to move coins.");
                    return;
                }
                DbAccountXCustomParam row = Find(player);
                if (!string.Equals(request, vault.CoinRequest, StringComparison.Ordinal))
                {
                    SendState(player, vault, Balance(row));
                    return;
                }
                // Consume before applying: a double click or replay of the same request cannot move coins twice.
                vault.CoinRequest = Guid.NewGuid().ToString("N");
                string error = CalculateTransfer(player.GetCurrentMoney(), Balance(row), amount, deposit, out _, out _);
                if (error == null)
                {
                    if (row == null)
                    {
                        row = new DbAccountXCustomParam(player.Client.Account.Name, Key(player.Realm), "0");
                        if (!GameServer.Database.AddObject(row))
                            error = "The vault could not open your coin balance.";
                    }
                    if (error == null)
                        error = GameServer.Database is SqlObjectDatabase database
                            ? player.TransferVaultCoins(row, amount, deposit, database)
                            : "This vault cannot save coins.";
                }
                SendState(player, vault, Balance(row));
                if (error != null)
                    ChatUtil.SendErrorMessage(player, error);
                else
                    player.Out.SendMessage(
                        deposit ? $"You deposit {Money.GetString(amount)}." : $"You withdraw {Money.GetString(amount)}.",
                        eChatType.CT_System, eChatLoc.CL_SystemWindow);
            }
        }
    }
}
