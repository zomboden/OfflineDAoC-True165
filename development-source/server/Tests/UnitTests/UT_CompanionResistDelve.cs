using System;
using System.Runtime.CompilerServices;
using DOL.Database;
using DOL.GS;
using DOL.GS.Spells;
using NUnit.Framework;

namespace DOL.UnitTests
{
    [TestFixture, NonParallelizable]
    public sealed class UT_CompanionResistDelve
    {
        [TestCase("Negate Hardiness", "BodyResistDebuff", "Body")]
        [TestCase("Negate Spirit", "SpiritResistDebuff", "Spirit")]
        [TestCase("Negate Dissipation", "EnergyResistDebuff", "Energy")]
        public void ResistDelveWorksForACompanionWithoutAClient(string name, string type, string resist)
        {
            using var server = new EpicTestServerScope();
            using var language = new PetTestLanguageScope();
            var bot = (GameBot)RuntimeHelpers.GetUninitializedObject(typeof(GameBot));
            var spell = new Spell(new DbSpell { Name = name, Type = type, Target = "Enemy",
                Range = 1500, Duration = 15, CastTime = 2, Value = 30 }, 40);
            var line = new SpellLine("Void", "Void", "Void", false);
            AbstractResistDebuff handler = type switch
            {
                "BodyResistDebuff" => new BodyResistDebuff(bot, spell, line),
                "SpiritResistDebuff" => new SpiritResistDebuff(bot, spell, line),
                _ => new EnergyResistDebuff(bot, spell, line),
            };
            Assert.That(string.Join("\n", handler.DelveInfo), Does.Contain(resist).IgnoreCase.And.Contain("30%"));
        }
    }
}
