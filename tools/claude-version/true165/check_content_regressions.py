"""Verify the period loot and epic quest fixes against the content shipped by the launcher."""

import json
import re
import shutil
import sqlite3
import tempfile
from pathlib import Path
from zipfile import ZipFile

from content165 import apply_additions, apply_drops

ROOT = Path(__file__).resolve().parents[3]
CONTENT = ROOT / "runtime" / "true165"
MIRROR = ROOT / "tools" / "claude-version" / "true165"

REQUIRED_LOOT = {
    "goblin imperator": {
        "Fire-forged_Pike",
        "Hob_Hunter_Ring",
        "Woebegone_Miner_Boots",
        "Woebegone_Miner_Gauntlets",
        "Woebegone_Miner_Helm",
        "Woebegone_Miner_Leggings",
        "Woebegone_Miner_Sleeves",
        "Woebegone_Miner_Vest",
    },
    "overseer tepok": {"Robe_of_the_Overseer"},
}
GLACIER_MODELS = {
    "2_Ice_Shadow_Jerkin": (761, "23"),
    "2_Ice_Shadow_Gloves": (764, "23"),
    "2_Ice_Shadow_Boots": (765, "23"),
    "2_Tuscarian_Discordant_Sleeves": (773, "24"),
    "2_tuscarian_discordant_boots": (775, "24"),
    "Brittle_bone_gloves": (1191, "30"),
}
ACADEMY_QUESTS = (20416, 20417, 20418)
OLD_EPIC_CAPS = {
    20228: 14, 20229: 14, 20230: 14, 20231: 14,
    20251: 15, 20252: 15, 20253: 15, 20254: 15,
    21021: 20, 21022: 20,
}


def load_mirrored(filename):
    content = json.loads((CONTENT / filename).read_bytes())
    mirror = json.loads((MIRROR / filename).read_bytes())
    if content != mirror:
        raise ValueError(f"{filename}: runtime and generator copies differ")
    return content


def required_loot():
    required = {name: items.copy() for name, items in REQUIRED_LOOT.items()}
    for name, items in json.loads((MIRROR / "required-period-loot.json").read_bytes()).items():
        required.setdefault(name.casefold(), set()).update(items)
    return required


def check_drops(drops):
    monsters = {name.casefold(): table for name, table in drops["monsters"].items()}
    problems = []
    for name, required in required_loot().items():
        table = monsters.get(name, {})
        present = {item for item, chance in table.get("items", []) if chance > 0}
        missing = required - present
        if missing:
            problems.append(f"{name}: missing {', '.join(sorted(missing))}")
        elif table.get("drop_count", 0) < 1:
            problems.append(f"{name}: loot table has no available drops")
    if problems:
        raise ValueError("\n".join(problems))


def check_applied_loot(connection):
    # Include the mob-to-table link and item row so a manifest-only entry cannot pass.
    found = {(name.casefold(), item) for name, item in connection.execute(
        "SELECT M.MobName, L.ItemTemplateID FROM MobXLootTemplate M "
        "JOIN LootTemplate L ON L.TemplateName = M.LootTemplateName COLLATE NOCASE "
        "JOIN ItemTemplate I ON I.Id_nb = L.ItemTemplateID COLLATE NOCASE "
        "WHERE M.DropCount > 0 AND L.Chance > 0 AND L.Count > 0"
    )}
    missing = [(name, item) for name, items in required_loot().items()
               for item in sorted(items) if (name, item) not in found]
    if missing:
        raise ValueError("Missing loot after refresh:\n" + "\n".join(f"{name}: {item}" for name, item in missing))


def check_glacier_armor(connection):
    for item, expected in GLACIER_MODELS.items():
        actual = connection.execute(
            "SELECT Model, AllowedClasses FROM ItemTemplate WHERE Id_nb=?", (item,)
        ).fetchone()
        if actual != expected:
            raise ValueError(f"{item}: expected Glacier armor model and class {expected}, got {actual}")


def check_devwy():
    quest_file = ROOT / "runtime" / "server" / "classic-quests.json"
    quest = json.loads(quest_file.read_bytes())["Quests"]["20694"]
    drops = quest["Steps"][1]["Custom"]["Drops"]
    expected = {(name, "cq_billious_goo_piece", 15) for name in ("bilious goo", "billious goo")}
    if {(drop["Mob"], drop["Item"], drop["Chance"]) for drop in drops} != expected or len(drops) != len(expected):
        raise ValueError("Devwy's quest must roll once at 15% for either goo spelling")


def check_clean_world(rules):
    # Use the clean world schema and old quest values to exercise the upgrade path.
    # A world that already contains the fix would otherwise pass without the rules.
    with tempfile.TemporaryDirectory() as folder:
        database = Path(folder) / "opendaoc-165.sqlite3.db"
        with ZipFile(ROOT / "database" / "opendaoc-165.sqlite3.zip") as archive:
            with archive.open(database.name) as source, database.open("wb") as target:
                shutil.copyfileobj(source, target)
        connection = sqlite3.connect(database)
        try:
            apply_additions(connection, str(CONTENT))
            apply_drops(connection, CONTENT / "drops165.json")
            check_applied_loot(connection)
            for quest_id, level in OLD_EPIC_CAPS.items():
                connection.execute("UPDATE DataQuest SET MaxLevel=? WHERE ID=?", (level, quest_id))
            for quest_id in ACADEMY_QUESTS:
                connection.execute(
                    "UPDATE DataQuest SET TargetName=replace(TargetName, '|Master Ferowl;1|', "
                    "'|Master Gerol;1|') WHERE ID=?",
                    (quest_id,),
                )
            for rule in rules["updates"]:
                sql = rule["sql"]
                if (re.match(r"\s*UPDATE\s+DataQuest\b", sql, re.IGNORECASE)
                        or rule["reason"].startswith("Tuscaran Glacier class armor:")):
                    connection.execute(sql)
            check_glacier_armor(connection)
            for quest_id in ACADEMY_QUESTS:
                row = connection.execute("SELECT TargetName FROM DataQuest WHERE ID=?", (quest_id,)).fetchone()
                if row is None or row[0].split("|")[4:5] != ["Master Ferowl;1"]:
                    raise ValueError(f"Quest {quest_id}: La Morti Parla step 5 should lead to Master Ferowl")
            for quest_id in OLD_EPIC_CAPS:
                row = connection.execute("SELECT MaxLevel FROM DataQuest WHERE ID=?", (quest_id,)).fetchone()
                if row != (50,):
                    raise ValueError(f"Quest {quest_id}: epic prerequisite should be available through level 50")
        finally:
            connection.close()


def main():
    check_drops(load_mirrored("drops165.json"))
    check_clean_world(load_mirrored("true165-rules.json"))
    check_devwy()
    count = sum(map(len, required_loot().values()))
    print(f"Verified {count} protected loot pairs, Devwy's quest, the Academy handoff, epic quest caps and Glacier armor.")


if __name__ == "__main__":
    main()
