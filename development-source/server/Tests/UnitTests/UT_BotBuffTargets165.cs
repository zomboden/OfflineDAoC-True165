using DOL.AI.Brain;
using DOL.Database;
using DOL.GS.PlayerClass;
using NUnit.Framework;

namespace DOL.GS.Tests
{
    /// <summary>True 1.65 buff targets: tanks first, and no haste or power regeneration where it does nothing.</summary>
    [TestFixture]
    public sealed class UT_BotBuffTargets165
    {
        private static Spell Buff(string type) => new(new DbSpell { Type = type, Target = "Realm", Duration = 1200, Value = 10 }, 1);

        [Test]
        public void TanksFirstThenMeleeHealersCasters() => Assert.Multiple(() =>
        {
            Assert.That(BotBrain.BuffTargetRank(new ClassArmsman()), Is.EqualTo(0));
            Assert.That(BotBrain.BuffTargetRank(new ClassMercenary()), Is.EqualTo(1));
            Assert.That(BotBrain.BuffTargetRank(null), Is.EqualTo(1), "a pet fights in melee");
            Assert.That(BotBrain.BuffTargetRank(new ClassCleric()), Is.EqualTo(2));
            Assert.That(BotBrain.BuffTargetRank(new ClassWizard()), Is.EqualTo(3));
        });

        // Companions buff through the same path (FindRandomMissingRealmBuffTarget): the player is ranked by their class,
        // pets (the player's and the companions') as melee.
        [Test]
        public void ThePlayerIsRankedByClassLikeAnyMember() => Assert.Multiple(() =>
        {
            Assert.That(BotBrain.BuffTargetRank(new ClassHero()), Is.EqualTo(0), "a Hero player: tank");
            Assert.That(BotBrain.BuffTargetRank(new ClassFriar()), Is.EqualTo(1), "a Friar player: melee");
            Assert.That(BotBrain.BuffTargetRank(new ClassDruid()), Is.EqualTo(2), "a Druid player: healer");
            Assert.That(BotBrain.BuffTargetRank(new ClassTheurgist()), Is.EqualTo(3), "a Theurgist player: caster");
        });

        [Test]
        public void HasteSkipsCastersInTrue165() => Assert.Multiple(() =>
        {
            Spell haste = Buff("CombatSpeedBuff");
            Assert.That(BotBrain.BuffHelps(new ClassWizard(), haste, true), Is.False);
            Assert.That(BotBrain.BuffHelps(new ClassArmsman(), haste, true), Is.True);
            Assert.That(BotBrain.BuffHelps(new ClassWizard(), haste, false), Is.True, "normal mode unchanged");
        });

        [TestCase("StrengthBuff")]
        [TestCase("StrengthConstitutionBuff")]
        [TestCase("CombatSpeedBuff")]
        public void ValewalkerIsEligibleForMeleeBuffs(string type)
        {
            var valewalker = new ClassValewalker();
            Spell spell = Buff(type);

            Assert.That(BotBrain.BuffHelps(valewalker, spell, true), Is.True);
            Assert.That(BotBrain.VeteranBuffTargetRank(valewalker, spell.SpellType, 0),
                Is.EqualTo(BotBrain.VeteranBuffTargetRank(new ClassBlademaster(), spell.SpellType, 0)));
            Assert.That(BotBrain.VeteranBuffTargetRank(valewalker, eSpellType.DexterityBuff, 0),
                Is.EqualTo(BotBrain.VeteranBuffTargetRank(new ClassWizard(), eSpellType.DexterityBuff, 0)));
        }

        [TestCase(0)]
        [TestCase(1)]
        [TestCase(2)]
        public void CombinedStrengthConstitutionCoversCastersAfterMelee(int emphasis)
        {
            Spell spell = Buff("StrengthConstitutionBuff");
            var wizard = new ClassWizard();
            var valewalker = new ClassValewalker();

            Assert.That(BotBrain.BuffHelps(wizard, spell, true), Is.True);
            Assert.That(BotBrain.BuffHelps(wizard, spell, false), Is.False);
            Assert.That(BotBrain.BuffHelps(wizard, Buff("StrengthBuff"), true), Is.False);
            Assert.That(BotBrain.VeteranBuffTargetRank(wizard, spell.SpellType, emphasis),
                Is.GreaterThan(BotBrain.VeteranBuffTargetRank(valewalker, spell.SpellType, emphasis)));
        }

        // The Healer's Purity of Offense and the Druid's Hunter's line: a concentration haste kept up between fights
        // (it was never cast); Celerity (group, 20 s, no concentration) stays a fight buff.
        [Test]
        public void ConcentrationHasteIsMaintainedInTrue165() => Assert.Multiple(() =>
        {
            Spell purity = new(new DbSpell { Type = "CombatSpeedBuff", Target = "Realm", Duration = 0, Concentration = 11, Value = 15 }, 30);
            Spell bolstering = new(new DbSpell { Type = "CombatSpeedBuff", Target = "Realm", Duration = 1200, Value = 15 }, 30);
            Assert.That(BotBrain.IsMaintainableClassBuff(bolstering, true), Is.True);
            Assert.That(BotBrain.IsMaintainableClassBuff(bolstering, false), Is.False);
            Spell celerity = new(new DbSpell { Type = "CombatSpeedBuff", Target = "Group", Duration = 20, Value = 24 }, 18);
            Assert.That(BotBrain.IsMaintainableClassBuff(purity, true), Is.True);
            Assert.That(BotBrain.IsMaintainableClassBuff(celerity, true), Is.False, "Celerity is cast in the fight");
            Assert.That(BotBrain.IsMaintainableClassBuff(purity, false), Is.False, "normal mode unchanged");
            Assert.That(BotBrain.BuffHelps(new ClassWizard(), purity, true), Is.False, "never on a pure caster");
            Assert.That(BotBrain.BuffHelps(new ClassArmsman(), purity, true), Is.True);
        });

        [Test]
        public void PowerRegenerationOnlyForClassesThatUsePower() => Assert.Multiple(() =>
        {
            Spell regen = Buff("PowerRegenBuff");
            Assert.That(BotBrain.BuffHelps(new ClassMercenary(), regen, true), Is.False);
            Assert.That(BotBrain.BuffHelps(new ClassWizard(), regen, true), Is.True);
            Assert.That(BotBrain.BuffHelps(new ClassMercenary(), regen, false), Is.True, "normal mode unchanged");
        });

        // The server adds acuity only to a pure caster's mana stat (StatCalculator): a Shaman's acuity on a Healer or a
        // Thane was wasted concentration.
        [Test]
        public void AcuityOnlyForPureCastersInTrue165() => Assert.Multiple(() =>
        {
            Spell acuity = Buff("AcuityBuff");
            Assert.That(BotBrain.BuffHelps(new ClassHealer(), acuity, true), Is.False);
            Assert.That(BotBrain.BuffHelps(new ClassThane(), acuity, true), Is.False);
            Assert.That(BotBrain.BuffHelps(new ClassRunemaster(), acuity, true), Is.True);
            Assert.That(BotBrain.BuffHelps(new ClassHealer(), acuity, false), Is.True, "normal mode unchanged");
        });

        // A Shaman's upkeep ordered by spell Value across buff types, so endurance regeneration (value 1-5) always came
        // last, after the concentration had run out. True 1.65: a fixed order by type.
        [Test]
        public void UpkeepGoesSpecBuffsHasteEnduranceAcuityThenBaseBuffs()
        {
            string[] order = ["StrengthConstitutionBuff", "DexterityQuicknessBuff", "CombatSpeedBuff", "EnduranceRegenBuff",
                "AcuityBuff", "SpecArmorFactorBuff", "StrengthBuff"];
            for (int i = 1; i < order.Length; i++)
                Assert.That(BotBrain.UpkeepPriority165(Buff(order[i - 1])), Is.LessThan(BotBrain.UpkeepPriority165(Buff(order[i]))),
                    $"{order[i - 1]} before {order[i]}");
            Assert.Multiple(() =>
            {
                Assert.That(BotBrain.UpkeepPriority165(Buff("DexterityBuff")), Is.EqualTo(BotBrain.UpkeepPriority165(Buff("StrengthBuff"))));
                Assert.That(BotBrain.UpkeepPriority165(Buff("ConstitutionBuff")), Is.EqualTo(BotBrain.UpkeepPriority165(Buff("StrengthBuff"))));
                Assert.That(BotBrain.UpkeepPriority165(Buff("BaseArmorFactorBuff")), Is.EqualTo(BotBrain.UpkeepPriority165(Buff("StrengthBuff"))));
            });
        }

        [Test]
        public void CompanionAutomaticPrioritizesBuffsByRecipientAndPurpose()
        {
            var runemaster = new ClassRunemaster();
            var tank = new ClassArmsman();
            Assert.Multiple(() =>
            {
                Assert.That(BotBrain.VeteranBuffTargetRank(runemaster, eSpellType.DexterityBuff, 0),
                    Is.LessThan(BotBrain.VeteranBuffTargetRank(tank, eSpellType.DexterityBuff, 0)));
                Assert.That(BotBrain.VeteranBuffTargetRank(runemaster, eSpellType.DexterityBuff, 1),
                    Is.GreaterThan(BotBrain.VeteranBuffTargetRank(tank, eSpellType.DexterityBuff, 1)));
                Assert.That(BotBrain.VeteranBuffSpellRank(eSpellType.EnduranceRegenBuff),
                    Is.LessThan(BotBrain.VeteranBuffSpellRank(eSpellType.StrengthConstitutionBuff)));
                Assert.That(BotBrain.VeteranBuffSpellRank(eSpellType.ConstitutionBuff),
                    Is.LessThan(BotBrain.VeteranBuffSpellRank(eSpellType.BaseArmorFactorBuff)));
            });
        }

        [Test]
        public void GroupPulseIsDistinctFromOneShotBladeturn()
        {
            Spell Bubble(int pulse) => new(new DbSpell { Type = "Bladeturn", Target = "Group", Pulse = pulse }, 26);
            Assert.That(BotBrain.IsGroupBladeturnPulse(Bubble(1)), Is.True);
            Assert.That(BotBrain.IsGroupBladeturnPulse(Bubble(0)), Is.False);
        }

        // A Healer and a Shaman both spent concentration on the shared baseline Augmentation buffs: one keeps each.
        [Test]
        public void ABaseBuffBothBuffersKnowIsLeftToTheHealerElseTheLowerObjectId() => Assert.Multiple(() =>
        {
            Assert.That(BotBrain.LeavesBaseBuffToMate(selfHealer: false, 10, mateHealer: true, 20), Is.True, "the Shaman leaves it");
            Assert.That(BotBrain.LeavesBaseBuffToMate(selfHealer: true, 20, mateHealer: false, 10), Is.False, "the Healer keeps it");
            Assert.That(BotBrain.LeavesBaseBuffToMate(false, 20, false, 10), Is.True);
            Assert.That(BotBrain.LeavesBaseBuffToMate(false, 10, false, 20), Is.False);
            Assert.That(BotBrain.IsBaseStatBuff(Buff("StrengthBuff")), Is.True);
            Assert.That(BotBrain.IsBaseStatBuff(Buff("BaseArmorFactorBuff")), Is.True);
            Assert.That(BotBrain.IsBaseStatBuff(Buff("StrengthConstitutionBuff")), Is.False, "spec buffs are each buffer's own");
            Assert.That(BotBrain.IsBaseStatBuff(Buff("EnduranceRegenBuff")), Is.False);
        });
    }
}
