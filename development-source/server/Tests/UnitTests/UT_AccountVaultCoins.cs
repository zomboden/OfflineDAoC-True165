using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using DOL.Database;
using DOL.Database.Handlers;
using DOL.GS;
using DOL.GS.PacketHandler;
using NUnit.Framework;

namespace DOL.UnitTests
{
    [TestFixture, NonParallelizable]
    public class UT_AccountVaultCoins
    {
        private static readonly Type CoinService = typeof(AccountVaultKeeper).Assembly.GetType("DOL.GS.AccountVaultCoins", true);
        private delegate string Calculate(long wallet, long stored, long amount, bool deposit, out long nextWallet, out long nextStored);
        private static readonly Calculate CalculateTransfer = CoinService.GetMethod("CalculateTransfer", BindingFlags.Static | BindingFlags.NonPublic)
            .CreateDelegate<Calculate>();
        private static readonly Func<eRealm, string> Key = CoinService.GetMethod("Key", BindingFlags.Static | BindingFlags.NonPublic)
            .CreateDelegate<Func<eRealm, string>>();
        private static readonly Func<GamePlayer, DbAccountXCustomParam, long, bool, SqlObjectDatabase, string> Transfer =
            typeof(GamePlayer).GetMethod("TransferVaultCoins", BindingFlags.Instance | BindingFlags.NonPublic)
                .CreateDelegate<Func<GamePlayer, DbAccountXCustomParam, long, bool, SqlObjectDatabase, string>>();
        private sealed class Server : GameServer
        {
            internal IObjectDatabase Store;
            protected override IObjectDatabase DataBaseImpl => Store;
        }

        private sealed class Player : GamePlayer
        {
            private Player() : base(null, null) { }
            public override IPacketLib Out => new BotDummyPacketLib();

            internal void LoadWallet(DbCoreCharacter record)
            {
                m_dbCharacter = record;
                Copper = record.Copper;
                Silver = record.Silver;
                Gold = record.Gold;
                Platinum = record.Platinum;
                Mithril = record.Mithril;
            }
        }

        [TestCase(-1, true)]
        [TestCase(0, true)]
        [TestCase(51, true)]
        [TestCase(26, false)]
        public void RejectsInvalidAmountsWithoutChangingEitherBalance(long amount, bool deposit)
        {
            Assert.That(CalculateTransfer(50, 25, amount, deposit, out long wallet, out long balance), Is.Not.Null);
            Assert.That((wallet, balance), Is.EqualTo((50L, 25L)));
        }

        [TestCase(true)]
        [TestCase(false)]
        public void RejectsOverflowAtWalletAndVaultLimits(bool deposit)
        {
            long limit = Money.GetMoney(999, 999, 999, 99, 99);
            long wallet = deposit ? 1 : limit;
            long balance = deposit ? limit : 1;
            Assert.That(CalculateTransfer(wallet, balance, 1, deposit, out long newWallet, out long newBalance),
                Is.Not.Null);
            Assert.That((newWallet, newBalance), Is.EqualTo((wallet, balance)));
        }

        [Test]
        public void DepositAndWithdrawalPersistTogetherAndRollbackOnMissingBalance()
        {
            string path = Path.Combine(Path.GetTempPath(), $"daoc-vault-{Guid.NewGuid():N}.sqlite3");
            var prior = GameServer.Instance;
            try
            {
                SqliteObjectDatabase database = Open(path);
                var server = (Server)RuntimeHelpers.GetUninitializedObject(typeof(Server));
                server.Store = DispatchProxy.Create<IObjectDatabase, UT_UnobservedConcentration.EmptyReads>();
                GameServer.LoadTestDouble(server);
                var alice = new DbCoreCharacter { ObjectId = "vault-alice", Name = "VaultAlice", AccountName = "vault-test", Copper = 80, Realm = 3 };
                var bob = new DbCoreCharacter { ObjectId = "vault-bob", Name = "VaultBob", AccountName = "vault-test", Copper = 40, Realm = 3 };
                var vault = new DbAccountXCustomParam("vault-test", Key(eRealm.Hibernia), "0") { ObjectId = "vault-hibernia" };
                var otherRealm = new DbAccountXCustomParam("vault-test", Key(eRealm.Albion), "25") { ObjectId = "vault-albion" };
                Assert.That(database.AddObject(alice), Is.True, "Seed first character");
                Assert.That(database.AddObject(bob), Is.True, "Seed second character");
                Assert.That(database.AddObject([vault, otherRealm]), Is.True, "Seed vault balances");

                Player depositor = Wallet(alice);
                Assert.That(Transfer(depositor, vault, 60, true, database), Is.Null);
                var reopened = Open(path);
                DbAccountXCustomParam stored = reopened.SelectAllObjects<DbAccountXCustomParam>()
                    .Single(row => row.KeyName == Key(eRealm.Hibernia));
                Assert.That(stored.Value, Is.EqualTo("60"));

                Player recipient = Wallet(bob);
                Assert.That(Transfer(recipient, stored, 30, false, reopened), Is.Null);
                Assert.That(recipient.GetCurrentMoney(), Is.EqualTo(70));
                Assert.That(stored.Value, Is.EqualTo("30"));
                var reader = Open(path);
                Assert.That(reader.SelectAllObjects<DbCoreCharacter>().OrderBy(row => row.Name).Select(row => row.Copper),
                    Is.EqualTo(new[] { 20, 70 }));
                var balances = reader.SelectAllObjects<DbAccountXCustomParam>().ToDictionary(row => row.KeyName, row => row.Value);
                Assert.That(balances[Key(eRealm.Albion)], Is.EqualTo("25"));
                Assert.That(balances[Key(eRealm.Hibernia)], Is.EqualTo("30"));

                // Simulate the second participating row disappearing before commit.
                Assert.That(reader.DeleteObject(reader.SelectAllObjects<DbAccountXCustomParam>()
                    .Single(row => row.KeyName == stored.KeyName)), Is.True);
                Assert.That(Transfer(recipient, stored, 5, false, reopened), Is.Not.Null);
                Assert.That(recipient.GetCurrentMoney(), Is.EqualTo(70));
                Assert.That(stored.Value, Is.EqualTo("30"));
                Assert.That(Open(path).SelectAllObjects<DbCoreCharacter>().Single(row => row.Name == bob.Name).Copper,
                    Is.EqualTo(70));
            }
            finally
            {
                GameServer.LoadTestDouble(prior);
                if (File.Exists(path))
                    File.Delete(path);
            }
        }

        private static Player Wallet(DbCoreCharacter record)
        {
            var player = (Player)RuntimeHelpers.GetUninitializedObject(typeof(Player));
            player.LoadWallet(record);
            return player;
        }

        private static SqliteObjectDatabase Open(string path)
        {
            var database = new SqliteObjectDatabase($"Data Source={path};Version=3;Pooling=False;");
            database.RegisterDataObject(typeof(DbCoreCharacterXCustomParam));
            database.RegisterDataObject(typeof(DbCoreCharacter));
            database.RegisterDataObject(typeof(DbAccountXCustomParam));
            return database;
        }
    }
}
