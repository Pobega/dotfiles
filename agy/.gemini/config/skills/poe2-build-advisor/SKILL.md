---
name: poe2-build-advisor
description: Analyze Path of Exile 2 builds from PoB2 import codes using both PoE 2 tree data and a real Headless Path of Building 2 (LuaJIT) calculation engine to audit spent passive points, rank upgrades, simulate respecs, compare supports/weapon bases, verify live gem/unique mechanics on PoE2DB, and maintain SSF progression checklists. Use when the user asks for PoE 2 build help, shares a PoB2 string, asks which passive points or supports are most impactful, or asks about PoE 2 uniques, passive tree routing, or SSF progression.
---
# Path of Exile 2 Build Advisor

## 1. Character Inspection (PoB2-First)
* **Do not scrape `poe.ninja`** via browser (it is Cloudflare-gated). Ask the user for a **Path of Building 2 (PoB2)** import string instead.
* Decode PoB2 strings locally in Python:
  ```python
  raw = zlib.decompress(base64.urlsafe_b64decode(code + "===")).decode("utf-8")
  ```
* Parse `<Build>`, `<Items>`, `<Skills>`, and `<Tree><Spec>`—including **`<WeaponSet1>`**, **`<WeaponSet2>`**, and **`<WeaponSet3>`** node lists separately from global nodes.
* When auditing Weapon Sets:
  * Check whether Weapon Set point counts are balanced (flag unused/unpaired WS points).
  * Flag single-set notables still allocated globally (e.g., Parry/Block vs. 2H/Channelling) as free passive point refunds.
  * Warn if `+Attribute` notables are moved off global onto a single Weapon Set (risk of disabling gear/gems on swap).

## 2. Passive Tree Routing (Exact Distances & Path Quality)
* Use the official `PathOfBuildingCommunity/PathOfBuilding-PoE2` `tree.lua` (e.g. `src/TreeData/1_0/tree.lua`, **not** `tree.json`).
* Parse the top-level `\n\tnodes={` table (not nested `groups` `nodes` tables).
* **Mandatory Switchable Node Check:** Whenever a node has `isSwitchable=true`, resolve its `name` and `stats` from `options.<UserClass>` (e.g., `options.Duelist`), never the default/other class name.
* Run multi-source BFS from the user's allocated non-ascendancy nodes and report:
  1. **Exact point distance** (including the target notable).
  2. **Expected impact** for the user's specific skills/ascendancy (using Headless PoB2 in Section 5 whenever numerical impact is requested).
  3. **Small passives along the shortest path**, explicitly noting whether they are impactful or pure travel.

## 3. Live Mechanics, Gems & Multi-Mechanic Unique Verification
* **Verify on PoE2DB (`https://poe2db.tw/us/<Name>`)** before recommending gems, supports, or uniques—do not rely on PoE 1 or pre-1.0 PoE 2 memory.
* **Support Gem Obtainability Guardrail:** Confirm a support gem has an explicit **`Tier:`** (or verified live drop source) on PoE2DB and actually supports the target skill's tags/mechanics. Entries without a `Tier:` may be datamined/unobtainable in live patches (this also applies to results from Headless PoB2's `supports` scan!).
* **Check Downsides & Dead Mods:** Always inspect full item text for build-breaking downsides (e.g., `% reduced maximum Life`, `Cannot Recover Life other than from Leech`) and anti-synergies (e.g., `Brutality` zeroing out elemental/chaos mods on weapons/uniques).
* **Multi-Mechanic Unique Sweeps:** Never search only the primary damage tag. Sweep PoE2DB across *every* active mechanic in the build:
  * Primary damage / ailment / DoT
  * Charge generation & CC (Pin, Freeze, Electrocute, Frenzy/Power/Endurance)
  * Secondary Weapon Set mechanics (e.g., Buckler/Parry)
  * Defensive conversions (e.g., `Iron Reflexes` makes Evasion uniques act as Armour)
  * Leech, recovery, and Spirit reservation
* **SSF Realism:** Distinguish reliable SSF targets (global low-level drops, Chance Orbs, league-wide shared SSF stash/gold for low-level alt gambling) from lottery-tier chase drops (e.g., `Aldur's Legacy`, `Mageblood`, `Headhunter`).

## 4. Living Build Guide Artifacts
* When the user asks for a reference guide, create/update a single markdown artifact containing:
  1. A **granular Progression Checklist** at the top (one concrete action per `- [ ]` checkbox, grouped by campaign / early maps / endgame).
  2. Current character snapshot, ascendancy roadmap, Weapon Set strategy, distance-verified passive tree routing table, crafting/gambling mod priorities, and mechanic-organized unique watchlist.
* Refresh the snapshot and check off completed `- [x]` items whenever the user provides an updated PoB2 code.

## 5. Headless Path of Building 2 (PoB2) Calculation Engine
When the user asks for **real DPS / Bleed / EHP / Max Hit numbers**, wants to know **which spent points are weak or dead**, wants to **rank next passive clusters or support gems**, or wants to **simulate respecs or weapon upgrades**, run the real PoB2 Lua engine headlessly instead of estimating by hand.

### Bundled Scripts
Fetch these bundled resource files with `get_skill_resources` (or run them from the skill directory if already staged):
* `scripts/setup_pob2_headless.sh` — Idempotent one-time environment setup: installs `luautf8` (`luarocks --lua-version=5.1`), compiles the exact LuaJIT 2.1 revision (`2460b3ff93a1c955de3d62cfc825de7d68dc272e`) required for PoB2's `+=`, `-=`, `..=`, and `?.` syntax into `~/.local/bin/luajit`, and shallow-clones `PathOfBuildingCommunity/PathOfBuilding-PoE2` into `~/PathOfBuilding-PoE2`.
* `scripts/pob2_cli.py` — Wrapper that accepts a PoB2 XML file path, a raw PoB2 base64+zlib import code, or `-` (stdin), runs `scripts/pob2_audit.lua` inside `PathOfBuilding-PoE2/src` with `stdin=DEVNULL`, and filters startup noise.
* `scripts/pob2_audit.lua` — General-purpose headless PoB2 calculator built directly on `HeadlessWrapper.lua` and `build.calcsTab:GetMiscCalculator()`.

### Workflow & Commands
1. **Initialize once per VM (fast no-op if already installed):**
   ```bash
   bash scripts/setup_pob2_headless.sh
   ```
2. **Always run `summary` first** to inspect every socket group, multi-`statSet` skill, active config flags, and unparsed passive/item mods:
   ```bash
   python3 scripts/pob2_cli.py /tmp/build.xml summary --preset=imported
   python3 scripts/pob2_cli.py /tmp/build.xml summary --preset=boss
   ```
3. **Run targeted audits (passing `--statsets=G:S,...` for multi-part skills, e.g., `5:1,5:3` for Cyclone Spin + Blood-Enhanced Waves):**
   * **Audit all spent notables/keystones (branch-removal cost + % DPS/pt & EHP/pt):**
     ```bash
     python3 scripts/pob2_cli.py /tmp/build.xml spent --preset=boss --statsets=5:1,5:3
     ```
   * **Rank all unallocated notables/keystones within `maxDist` points (default 7, includes path smalls):**
     ```bash
     python3 scripts/pob2_cli.py /tmp/build.xml next 7 --preset=boss --statsets=5:1,5:3
     ```
   * **Rank all valid PoE 2 support gems for a socket group:**
     ```bash
     python3 scripts/pob2_cli.py /tmp/build.xml supports 5 --preset=boss --statsets=5:1,5:3
     ```
   * **Simulate custom multi-node respecs (`+NodeName` adds shortest path; `-NodeName` removes node + leaf branch):**
     ```bash
     python3 scripts/pob2_cli.py /tmp/build.xml swap --preset=boss --statsets=5:1,5:3 "-Heavy Blade" "+Deadly Flourish"
     ```
   * **Compare synthetic weapon bases with identical crafted rolls:**
     ```bash
     python3 scripts/pob2_cli.py /tmp/build.xml weapons --preset=boss --statsets=5:1,5:3
     ```
   * **Override individual PoB2 config inputs:**
     ```bash
     python3 scripts/pob2_cli.py /tmp/build.xml summary --preset=boss --config=conditionReadied=false,enemyDistance=20
     ```

### Mandatory Headless PoB2 Guardrails
1. **Never rely on `statSet 1` alone for multi-part skills:** Many PoE 2 skills split damage across multiple `statSets` (e.g., `Cyclone` has `1: Cyclone` spin and `3: Blood-Enhanced` waves where Bleed lives; `Bloodied Blade` has `2: Explosion`). Always inspect `summary` and pass `--statsets=G:S,...`.
2. **Audit Config Flags & Test Condition Sensitivity:** Imported PoB2 configs often leave false-positive buffs enabled (`usePowerCharges`, `useEnduranceCharges`, `conditionEnemyChilled`, `conditionEnemyIgnited`, `conditionCritRecently`) while leaving real build mechanics unchecked (`conditionReadied`, `conditionLeeching`, `conditionBleedAggravated`, `conditionEnemyIntimidated`, `enemyDistance`, `multiplierChannelling`, `multiplierRage`). When a conditional flag (like `conditionReadied` or `conditionBleedAggravated`) strongly affects a node's ranking, run a second check with that flag toggled `false` and explain both cases to the user.
3. **Never Misread Unparsed Mods as "0% Impact":** PoB2 1.0 does not parse every new passive/ascendancy line (e.g., `Aggravation`, `Spirit of Daresso`, `Grandstanding`, `Perpetual Motion` mana efficiency, `Determination`). Always surface the unparsed-mod report from `summary`/`spent` alongside numerical deltas.
4. **Verify Tree Connectivity Before Recommending Cuts:** A node showing `0%` DPS/EHP (e.g., `Coagulation`) may still be a structural **bridge node** keeping an entire branch connected. Verify whether unallocating it orphans nodes or requires a bypass before telling the user to refund it.
5. **Verify Surprising Math in PoB2 Source (`src/Modules/` & `src/Data/`):** Whenever a PoB2 result looks counterintuitive, inspect the source code directly (`src/Modules/CalcOffence.lua`, `src/Modules/CalcDefence.lua`, `src/Data/Skills/`) so you can explain *why* in real PoE 2 mechanics (for example: PoE 2's order-statistics Bleed fishing over `StackPotential` means cutting Bleed duration to `1s` via `Crimson Assault` can actually *lower* sustained boss Bleed DPS despite `50% more Bleed Magnitude`, while fixed-interval skills with `castTimeOverridesAttackTime` heavily favor slow high-damage bases like `Greatsword`).
6. **Always Cross-Check `supports` Recommendations on PoE2DB:** Confirm live obtainability (`Tier:`) and real combat downsides before recommending any top-ranked support gem from PoB2's database.
7. **LuaJIT / Headless Invocation Notes:** Stock OS `luajit` lacks PoB2's 2026 `+=`/`?.` syntax—always use `~/.local/bin/luajit` built by `setup_pob2_headless.sh`, always pass `stdin=DEVNULL` (`< /dev/null`) so `HeadlessWrapper.lua` never hangs on `io.read("*l")`, and always run with `Cwd` set to `PathOfBuilding-PoE2/src`.
