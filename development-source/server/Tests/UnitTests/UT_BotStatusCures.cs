using System;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.CompilerServices;
using DOL.AI.Brain;
using DOL.Database;
using DOL.GS;
using NUnit.Framework;

namespace DOL.UnitTests
{
    [TestFixture, NonParallelizable]
    public sealed class UT_BotStatusCures
    {
        private const BindingFlags Hidden = BindingFlags.Instance | BindingFlags.NonPublic;
        private readonly List<GameLiving> _actors = [];
        private EpicTestServerScope _server;
        private PetTestLanguageScope _language;
        private long _previousTime;

        private sealed class Bot : GameBot
        {
            private Bot() : base((OfflineWorldBotRecord)null) { }

            public Spell LastSpell { get; private set; }
            public GameObject LastPatient { get; private set; }

            public override byte Level { get; set; }
            public override int MaxHealth => 100;
            public override int Health { get; set; }
            public override int MaxMana => 100;
            public override int Mana { get; set; }
            public override bool IsAlive => Health > 0;
            public bool Poisoned;
            public override bool IsPoisoned => Poisoned;
            public override int GetModified(eProperty property) => 100;
            public override GameObject TargetObject { get; set; }
            public override bool IsAttacking => false;

            public void Learn(Spell spell)
            {
                switch (spell.SpellType)
                {
                    case eSpellType.CureMezz: CureMezz = spell; break;
                    case eSpellType.CureDisease: CureDisease = spell; break;
                    case eSpellType.CurePoison: CurePoison = spell; break;
                    case eSpellType.Heal:
                        HealBig = spell;
                        HealEfficient = spell;
                        HealSpells = [spell];
                        break;
                }
            }

            public override bool CastSpell(Spell spell, SpellLine line, bool checkLos)
            {
                LastSpell = spell;
                LastPatient = TargetObject;
                return true;
            }
        }

        private sealed class Patient : GameNPC
        {
            public bool Poisoned;
            public bool Diseased;
            public override bool IsPoisoned => Poisoned;
            public override bool IsDiseased => Diseased;
            public override int MaxHealth => 100;
            public override int Health { get; set; }
            public override bool IsAlive => Health > 0;
        }

        [SetUp]
        public void SetUp()
        {
            _server = new EpicTestServerScope();
            _language = new PetTestLanguageScope();
            _previousTime = GameLoop.GameLoopTime;
            typeof(GameLoop).GetProperty(nameof(GameLoop.GameLoopTime)).SetValue(null, 10_000L);
        }

        [TearDown]
        public void TearDown()
        {
            foreach (GameLiving actor in _actors)
            {
                ServiceObjectStore.Remove(actor.effectListComponent);
                ServiceObjectStore.Remove(actor.castingComponent);
            }
            _actors.Clear();
            typeof(GameLoop).GetProperty(nameof(GameLoop.GameLoopTime)).SetValue(null, _previousTime);
            _language.Dispose();
            _server.Dispose();
        }

        [TestCase(false)]
        [TestCase(true)]
        public void CureOnlyCasterRemovesMezFromAFullHealthPartyMember(bool autonomous)
        {
            Bot caster = MakeBot();
            SetField(typeof(GameBot), caster, "<IsAutonomousWorldBot>k__BackingField", autonomous);
            Spell cure = MakeSpell(eSpellType.CureMezz);
            caster.Learn(cure);
            Patient dead = MakePatient(0), mezzed = MakePatient(), wounded = MakePatient(50);
            dead.IsMezzed = mezzed.IsMezzed = true;
            Party(caster, dead, wounded, mezzed);

            Assert.That(caster.CanCastHealSpells, Is.False);
            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.True);
            Assert.That(caster.LastSpell, Is.SameAs(cure));
            Assert.That(caster.LastPatient, Is.SameAs(mezzed));
        }

        [TestCase(eSpellType.CurePoison)]
        [TestCase(eSpellType.CureDisease)]
        public void PendingHealthHealDoesNotStealAStatusCure(eSpellType type)
        {
            Bot healer = MakeBot(), caster = MakeBot();
            Spell heal = MakeSpell(eSpellType.Heal), cure = MakeSpell(type);
            caster.Learn(heal);
            caster.Learn(cure);
            Patient affected = MakePatient(), wounded = MakePatient(60);
            affected.Poisoned = type == eSpellType.CurePoison;
            affected.Diseased = type == eSpellType.CureDisease;
            Party(healer, caster, affected, wounded);
            Assert.That(BotGroupSupport.ReserveHeal(healer, heal, affected), Is.SameAs(affected));

            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.True);
            Assert.That(caster.LastSpell, Is.SameAs(cure));
            Assert.That(caster.LastPatient, Is.SameAs(affected));
        }

        [TestCase(eSpellType.CureMezz)]
        [TestCase(eSpellType.CureDisease)]
        [TestCase(eSpellType.CurePoison)]
        public void CompanionRaidKeepsCureOnHealthyAffectedAlly(eSpellType type)
        {
            Bot caster = MakeBot();
            Spell cure = MakeSpell(type);
            caster.Learn(cure);
            Patient affected = MakePatient(), wounded = MakePatient(60);
            affected.IsMezzed = type == eSpellType.CureMezz;
            affected.Poisoned = type == eSpellType.CurePoison;
            affected.Diseased = type == eSpellType.CureDisease;
            Group group = Party(caster, affected, wounded);
            var owner = (GamePlayer)RuntimeHelpers.GetUninitializedObject(typeof(GamePlayer));
            typeof(Group).GetProperty(nameof(Group.CompanionRaidOwner)).SetValue(group, owner);
            SetField(typeof(GameBot), caster, "<Owner>k__BackingField", owner);
            SetField(typeof(GameBot), caster, "<IsTemporaryGroupHelper>k__BackingField", true);
            Assert.That(CompanionRaid.IsMember(caster), Is.True);

            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.True);
            Assert.That(caster.LastSpell, Is.SameAs(cure));
            Assert.That(caster.LastPatient, Is.SameAs(affected));
        }

        [Test]
        public void EmergencyHealthHealStillOutranksCure()
        {
            Bot caster = MakeBot();
            Spell heal = MakeSpell(eSpellType.Heal);
            caster.Learn(heal);
            caster.Learn(MakeSpell(eSpellType.CureMezz));
            Patient critical = MakePatient(18), mezzed = MakePatient();
            mezzed.IsMezzed = true;
            Party(caster, critical, mezzed);

            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.True);
            Assert.That(caster.LastSpell, Is.SameAs(heal));
            Assert.That(caster.LastPatient, Is.SameAs(critical));
        }

        [TestCase(false)]
        [TestCase(true)]
        public void CureRequiresAnAffectedAllyAndEnoughPower(bool affected)
        {
            Bot caster = MakeBot();
            caster.Learn(MakeSpell(eSpellType.CureMezz));
            caster.Mana = affected ? 0 : 100;
            Patient patient = MakePatient();
            patient.IsMezzed = affected;
            Party(caster, patient);

            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.False);
            Assert.That(caster.LastSpell, Is.Null);
        }

        [TestCase(false)]
        [TestCase(true)]
        public void AControlledOrInterruptedCasterCannotStartDeMez(bool interrupted)
        {
            Bot caster = MakeBot();
            caster.Learn(MakeSpell(eSpellType.CureMezz));
            Patient patient = MakePatient();
            patient.IsMezzed = true;
            Party(caster, patient);
            if (interrupted)
                typeof(GameLiving).GetProperty(nameof(GameLiving.InterruptTime)).SetValue(caster, GameLoop.GameLoopTime + 1500);
            else
                caster.IsMezzed = true;

            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.False);
            Assert.That(caster.LastSpell, Is.Null);
        }

        [Test]
        public void SoloBotCuresItsOwnPoison()
        {
            Bot caster = MakeBot();
            Spell cure = MakeSpell(eSpellType.CurePoison);
            caster.Learn(cure);
            caster.Poisoned = true;

            Assert.That(new BotBrain { Body = caster }.CheckHeals(), Is.True);
            Assert.That(caster.LastSpell, Is.SameAs(cure));
            Assert.That(caster.LastPatient, Is.SameAs(caster));
        }

        private Bot MakeBot()
        {
            Bot caster = Actor<Bot>();
            caster.Level = 50;
            caster.Health = caster.Mana = 100;
            return caster;
        }

        private Patient MakePatient(int health = 100)
        {
            Patient patient = Actor<Patient>();
            patient.Health = health;
            return patient;
        }

        private T Actor<T>() where T : GameLiving
        {
            var actor = (T)RuntimeHelpers.GetUninitializedObject(typeof(T));
            actor.ObjectState = GameObject.eObjectState.Active;
            SetField(typeof(GameLiving), actor, "<TempProperties>k__BackingField", new PropertyCollection());
            actor.effectListComponent = EffectListComponent.Create(actor);
            actor.castingComponent = CastingComponent.Create(actor);
            if (actor is GameNPC npc)
            {
                npc.castingComponent = (NpcCastingComponent)actor.castingComponent;
                npc.movementComponent = new NpcMovementComponent(npc);
            }
            _actors.Add(actor);
            return actor;
        }

        private static Group Party(GameLiving leader, params GameLiving[] allies)
        {
            var group = new Group(leader);
            var members = (List<GameLiving>)typeof(Group).GetField("_groupMembers", Hidden).GetValue(group);
            members.Add(leader);
            members.AddRange(allies);
            foreach (GameLiving member in members)
                member.Group = group;
            return group;
        }

        private static Spell MakeSpell(eSpellType type) =>
            new(new DbSpell { SpellID = (int)type, Name = type.ToString(), Type = type.ToString(), Target = "Realm",
                CastTime = 3, Range = 1500, Power = 6, Value = 50 }, 24);

        private static void SetField(Type type, object target, string name, object value) =>
            type.GetField(name, Hidden).SetValue(target, value);
    }
}
