"""Verify the period loot and epic quest fixes against the content shipped by the launcher."""

import json
import re
import shutil
import sqlite3
import tempfile
from pathlib import Path
from zipfile import ZipFile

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


def check_drops(drops):
    monsters = {name.casefold(): table for name, table in drops["monsters"].items()}
    problems = []
    for name, required in REQUIRED_LOOT.items():
        table = monsters.get(name, {})
        present = {item for item, chance in table.get("items", []) if chance > 0}
        missing = required - present
        if missing:
            problems.append(f"{name}: missing {', '.join(sorted(missing))}")
        elif table.get("drop_count", 0) < 1:
            problems.append(f"{name}: loot table has no available drops")
    if problems:
        raise ValueError("\n".join(problems))


def check_quests(rules):
    # Use the clean world schema and old quest values to exercise the upgrade path.
    # A world that already contains the fix would otherwise pass without the rules.
    with tempfile.TemporaryDirectory() as folder:
        database = Path(folder) / "opendaoc-165.sqlite3.db"
        with ZipFile(ROOT / "database" / "opendaoc-165.sqlite3.zip") as archive:
            with archive.open(database.name) as source, database.open("wb") as target:
                shutil.copyfileobj(source, target)
        connection = sqlite3.connect(database)
        try:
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
                if re.match(r"\s*UPDATE\s+DataQuest\b", sql, re.IGNORECASE):
                    connection.execute(sql)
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
    check_quests(load_mirrored("true165-rules.json"))
    print("Verified the Tepok's Mine loot, Academy handoff, and epic prerequisite level caps.")


if __name__ == "__main__":
    main()
