-- Headless Path of Building 2 (PoE 2) Build Analyzer
-- Usage (run from PathOfBuilding-PoE2/src with LuaJIT 2.1.1784580905+):
--   LUA_PATH="../runtime/lua/?.lua;../runtime/lua/?/init.lua;./?.lua" \
--   LUA_CPATH="/usr/local/lib/lua/5.1/?.so;;" \
--   luajit /path/to/pob2_audit.lua <xml_path> <mode> [options...]
--
-- Modes:
--   summary        : Full character stats, all skills & statSets, config audit, unparsed mod audit
--   spent          : Audit every allocated notable/keystone (exact branch cost, DPS/Bleed/EHP/MaxHit per pt)
--   next [maxDist] : Audit every unallocated notable/keystone within maxDist (default 7) including path smalls
--   supports [grp] [statSet] : Rank all valid PoE 2 support gems for a skill group & statSet
--   swap           : Custom what-if node add/remove test (e.g. +nodeName -nodeName)
--   weapons        : Compare synthetic weapon base types with identical crafted physical rolls
--
-- Common options (pass anywhere after mode):
--   --preset=imported|boss|mapping   (default: imported)
--   --statsets=5:1,5:3,9:2           (explicit group:statSet pairs to evaluate & combine)
--   --config=key=val,key2=val2       (override any build.configTab.input key)
--   --weaponset=1|2|3                (active weapon set override for calc)

io.stdout:setvbuf("no")

local xmlPath = arg[1]
local mode = arg[2] or "summary"
if not xmlPath then
	io.stderr:write("Usage: luajit pob2_audit.lua <xml_path> <mode> [args...]\n")
	os.exit(1)
end

-- Parse CLI options
local opts = {
	preset = "imported",
	statsets = nil,
	configs = {},
	positional = {},
	weaponSet = nil,
}
for i = 3, #arg do
	local a = arg[i]
	local k, v = a:match("^%-%-([%w_%-]+)=(.*)$")
	if k == "preset" then
		opts.preset = v
	elseif k == "statsets" then
		opts.statsets = v
	elseif k == "weaponset" then
		opts.weaponSet = tonumber(v)
	elseif k == "config" then
		for pair in v:gmatch("[^,]+") do
			local ck, cv = pair:match("^([^=]+)=(.*)$")
			if ck then
				if cv == "true" then opts.configs[ck] = true
				elseif cv == "false" then opts.configs[ck] = false
				elseif tonumber(cv) then opts.configs[ck] = tonumber(cv)
				else opts.configs[ck] = cv end
			end
		end
	else
		opts.positional[#opts.positional + 1] = a
	end
end

-- Load PoB2 HeadlessWrapper
dofile("HeadlessWrapper.lua")
if not loadBuildFromXML then
	io.stderr:write("ERROR: HeadlessWrapper.lua failed to initialize loadBuildFromXML.\n")
	os.exit(1)
end

local f = assert(io.open(xmlPath, "r"))
local xmlText = f:read("*a")
f:close()
loadBuildFromXML(xmlText, "AuditBuild")

-- Helper: check unparsed mod lines on a passive node
local function getUnparsedLines(node)
	local unparsed = {}
	if not node or not node.sd then return unparsed end
	for _, line in ipairs(node.sd) do
		local ml, extra = modLib.parseMod(line)
		if not ml or (extra and extra ~= "") then
			unparsed[#unparsed + 1] = line
		end
	end
	return unparsed
end

-- Helper: apply combat preset cleanly
local function applyConfigPreset(presetName)
	local inp = build.configTab.input
	if presetName == "boss" or presetName == "mapping" then
		-- Clear common false-positive template flags unless build actually uses them
		inp.useEnduranceCharges = false
		inp.usePowerCharges = false
		inp.conditionEnemyChilled = false
		inp.conditionEnemyIgnited = false
		inp.conditionCritRecently = false
		-- Realistic melee bleed Cyclone combat flags
		inp.conditionMoving = true
		inp.conditionEnemyBleeding = true
		inp.conditionBleedAggravated = true
		inp.conditionReadied = true
		inp.conditionUsedSkillFromReadyStanceRecently = true
		inp.conditionLeeching = true
		inp.conditionLeechingLife = true
		inp.conditionHitRecently = true
		inp.conditionHitRecentlyWithWeapon = true
		inp.conditionBeenHitRecently = true
		inp.conditionEnemyIntimidated = true
		inp.momentumDamage = true
		inp.conditionChannelling = true
		inp.multiplierChannelling = 4
		inp.enemyDistance = 10
		inp.multiplierRage = 30
		inp.useFrenzyCharges = true
		if presetName == "boss" then
			inp.conditionKilledRecently = false
			inp.multiplierKilledRecently = 0
			inp.conditionEnemyArmourBroken = true
			inp.scavengedPlatingStacks = 5
		else
			inp.conditionKilledRecently = true
			inp.multiplierKilledRecently = 10
			inp.conditionEnemyArmourBroken = false
			inp.scavengedPlatingStacks = 10
		end
	end
	for ck, cv in pairs(opts.configs) do
		inp[ck] = cv
	end
	build.configTab:BuildModList()
	build.buildFlag = true
	runCallback("OnFrame")
end

applyConfigPreset(opts.preset)

-- Helper: set active group and statSet cleanly using grantedEffect.id
local function setSkillTarget(groupIdx, statSetIdx)
	local sg = build.skillsTab.socketGroupList[groupIdx]
	if not sg or not sg.gemList or not sg.gemList[1] then return nil end
	local gem = sg.gemList[1]
	build.mainSocketGroup = groupIdx
	local ge = sg.displaySkillList and sg.displaySkillList[1] and sg.displaySkillList[1].activeEffect and sg.displaySkillList[1].activeEffect.grantedEffect
	local geId = ge and ge.id
	if not gem.statSet then gem.statSet = {} end
	if not gem.statSetCalcs then gem.statSetCalcs = {} end
	gem.statSet.index = statSetIdx
	gem.statSetCalcs.index = statSetIdx
	if geId then
		gem.statSet[geId] = statSetIdx
		gem.statSetCalcs[geId] = statSetIdx
	end
	if sg.displaySkillList and sg.displaySkillList[1] and sg.displaySkillList[1].activeEffect then
		local ae = sg.displaySkillList[1].activeEffect
		if ae.statSet then ae.statSet.index = statSetIdx end
		if ae.statSetCalcs then ae.statSetCalcs.index = statSetIdx end
	end
	return sg
end

-- Parse requested statSet targets, or default to active mainSocketGroup statSet 1
local function getTargets()
	local targets = {}
	if opts.statsets then
		for pair in opts.statsets:gmatch("[^,]+") do
			local g, s = pair:match("^(%d+):(%d+)$")
			if g and s then
				local gi, si = tonumber(g), tonumber(s)
				local sg = build.skillsTab.socketGroupList[gi]
				local ge = sg and sg.displaySkillList and sg.displaySkillList[1] and sg.displaySkillList[1].activeEffect.grantedEffect
				local sLabel = ge and ge.statSets and ge.statSets[si] and ge.statSets[si].label or ("Set" .. si)
				targets[#targets + 1] = { group = gi, statSet = si, name = (ge and ge.name or ("Grp" .. gi)) .. " [" .. sLabel .. "]" }
			end
		end
	end
	if #targets == 0 then
		local gi = build.mainSocketGroup
		local sg = build.skillsTab.socketGroupList[gi]
		local ge = sg and sg.displaySkillList and sg.displaySkillList[1] and sg.displaySkillList[1].activeEffect.grantedEffect
		local si = (sg and sg.gemList[1] and sg.gemList[1].statSet and ge and sg.gemList[1].statSet[ge.id]) or 1
		local sLabel = ge and ge.statSets and ge.statSets[si] and ge.statSets[si].label or ("Set" .. si)
		targets[1] = { group = gi, statSet = si, name = (ge and ge.name or ("Grp" .. gi)) .. " [" .. sLabel .. "]" }
	end
	return targets
end

-- Create one fast calculator per target statSet so we can evaluate any node override in milliseconds
local function buildTargetCalculators(targets)
	local calcsList = {}
	for _, t in ipairs(targets) do
		setSkillTarget(t.group, t.statSet)
		build.buildFlag = true
		runCallback("OnFrame")
		local calcFunc, baseOut = build.calcsTab:GetMiscCalculator()
		calcsList[#calcsList + 1] = {
			target = t,
			calcFunc = calcFunc,
			base = baseOut,
		}
	end
	return calcsList
end

-- Evaluate a node override across all target calculators and compute combined metrics:
-- CombinedDPS = sum(HitDPS of targets in mainGroup) + max(BleedDPS across all targets)
local function evalMetrics(calcsList, override)
	local res = {
		perTarget = {},
		spinHit = 0,
		waveHit = 0,
		maxBleed = 0,
		combinedDPS = 0,
		life = 0,
		armour = 0,
		ehp = 0,
		physMH = 0,
		eleMH = 0,
		fireMH = 0,
		coldMH = 0,
		lightMH = 0,
		chaosMH = 0,
		speed = 0,
		manaCost = 0,
	}
	local mainGroup = calcsList[1].target.group
	for i, c in ipairs(calcsList) do
		local o
		if override then
			setSkillTarget(c.target.group, c.target.statSet)
			local ov = { mainSocketGroup = c.target.group }
			for k, v in pairs(override) do ov[k] = v end
			if opts.weaponSet then ov.weaponSet = opts.weaponSet end
			o = c.calcFunc(ov, false)
		else
			o = c.base
		end
		local hit = o.TotalDPS or 0
		local bleed = o.BleedDPS or 0
		res.perTarget[i] = {
			name = c.target.name,
			hit = hit,
			bleed = bleed,
			bleedChance = o.BleedChance or 0,
			bleedDur = o.BleedDuration or 0,
			avgHit = o.AverageDamage or 0,
			speed = o.Speed or 0,
			hitChance = o.HitChance or 0,
			manaCost = o.ManaCost or 0,
		}
		if i == 1 then
			res.spinHit = hit
			res.speed = o.Speed or 0
			res.manaCost = o.ManaCost or 0
			res.life = o.Life or 0
			res.armour = o.Armour or 0
			res.ehp = o.TotalEHP or 0
			res.physMH = o.PhysicalMaximumHitTaken or 0
			res.fireMH = o.FireMaximumHitTaken or 0
			res.coldMH = o.ColdMaximumHitTaken or 0
			res.lightMH = o.LightningMaximumHitTaken or 0
			res.chaosMH = o.ChaosMaximumHitTaken or 0
			res.eleMH = (res.fireMH + res.coldMH + res.lightMH) / 3
		elseif c.target.group == mainGroup then
			res.waveHit = res.waveHit + hit
		end
		if bleed > res.maxBleed then
			res.maxBleed = bleed
		end
	end
	res.combinedDPS = res.spinHit + res.waveHit + res.maxBleed
	return res
end

local function pct(newVal, baseVal)
	if not baseVal or baseVal == 0 then return 0 end
	return ((newVal - baseVal) / baseVal) * 100
end

-- Build adjacency graph over passive tree (non-ascendancy)
local function getWeaponSetCounts()
	local counts = { [0] = 0, [1] = 0, [2] = 0, [3] = 0 }
	for nid, node in pairs(build.spec.allocNodes) do
		if not node.ascendancyName and node.type ~= "ClassStart" then
			local m = node.allocMode or 0
			counts[m] = (counts[m] or 0) + 1
		end
	end
	return counts
end

-- Find start node in spec
local function getStartNodeId()
	for nid, node in pairs(build.spec.allocNodes) do
		if node.type == "ClassStart" then return nid end
	end
	return build.spec.curClass and build.spec.curClass.startNodeId
end

-- Check connectivity of allocated set (excluding ascendancy) if `removedSet` is removed
-- Note: For WS-aware removal:
--   - Global nodes (allocMode==0) can be removed if all remaining Global + WS nodes remain connected to start
--     where each WS branch only traverses Global + its own WS.
--   - WS k nodes can be removed if all remaining WS k nodes remain connected to Global via WS k.
local function isTreeValidWithout(removedSet)
	local startId = getStartNodeId()
	if not startId or removedSet[startId] then return false end

	-- 1) Check all remaining Global nodes are reachable from startId using ONLY remaining Global nodes
	local remGlobal = {}
	local remGlobalCount = 0
	for nid, node in pairs(build.spec.allocNodes) do
		if not node.ascendancyName and not removedSet[nid] and (node.allocMode or 0) == 0 then
			remGlobal[nid] = true
			remGlobalCount = remGlobalCount + 1
		end
	end
	local seenG = { [startId] = true }
	local q = { startId }
	local head = 1
	while head <= #q do
		local u = q[head]; head = head + 1
		local unode = build.spec.nodes[u]
		if unode and unode.linked then
			for _, nb in ipairs(unode.linked) do
				local v = nb.id
				if remGlobal[v] and not seenG[v] then
					seenG[v] = true
					q[#q + 1] = v
				end
			end
		end
	end
	local seenGCount = 0
	for _ in pairs(seenG) do seenGCount = seenGCount + 1 end
	if seenGCount ~= remGlobalCount then return false end

	-- 2) For each weapon set k in 1..3, check all remaining WS k nodes reach remGlobal via (remGlobal | remWS_k)
	for ws = 1, 3 do
		local remWS = {}
		local remWSCount = 0
		for nid, node in pairs(build.spec.allocNodes) do
			if not node.ascendancyName and not removedSet[nid] and node.allocMode == ws then
				remWS[nid] = true
				remWSCount = remWSCount + 1
			end
		end
		if remWSCount > 0 then
			local seenW = {}
			local qw = {}
			for gid in pairs(remGlobal) do
				seenW[gid] = true
				qw[#qw + 1] = gid
			end
			local hw = 1
			local reachedWS = 0
			while hw <= #qw do
				local u = qw[hw]; hw = hw + 1
				local unode = build.spec.nodes[u]
				if unode and unode.linked then
					for _, nb in ipairs(unode.linked) do
						local v = nb.id
						if remWS[v] and not seenW[v] then
							seenW[v] = true
							reachedWS = reachedWS + 1
							qw[#qw + 1] = v
						end
					end
				end
			end
			if reachedWS ~= remWSCount then return false end
		end
	end
	return true
end

-- Find the full removable dead-end branch rooted at notable `nid` (same allocMode, only peeling small/attribute nodes)
local function findRemovableBranch(nid)
	local node = build.spec.allocNodes[nid]
	if not node then return nil, false end
	local modeVal = node.allocMode or 0
	local branch = { [nid] = true }
	if not isTreeValidWithout(branch) then
		return branch, false -- bridge/backbone node
	end
	local changed = true
	while changed do
		changed = false
		for bId in pairs(branch) do
			local bNode = build.spec.nodes[bId]
			if bNode and bNode.linked then
				for _, nb in ipairs(bNode.linked) do
					local nbId = nb.id
					local nbAlloc = build.spec.allocNodes[nbId]
					if nbAlloc and not branch[nbId] and not nbAlloc.ascendancyName
						and (nbAlloc.allocMode or 0) == modeVal
						and nbAlloc.type ~= "Notable" and nbAlloc.type ~= "Keystone"
						and nbAlloc.type ~= "Jewel" and nbAlloc.type ~= "ClassStart" then
						-- Check if nbId has at most 1 remaining allocated neighbor outside branch
						local extCount = 0
						for _, nb2 in ipairs(nbAlloc.linked or {}) do
							if build.spec.allocNodes[nb2.id] and not branch[nb2.id] and not build.spec.allocNodes[nb2.id].ascendancyName then
								extCount = extCount + 1
							end
						end
						if extCount <= 1 then
							branch[nbId] = true
							if isTreeValidWithout(branch) then
								changed = true
							else
								branch[nbId] = nil
							end
						end
					end
				end
			end
		end
	end
	return branch, true
end

-- =========================================================================
-- MODE: SUMMARY
-- =========================================================================
if mode == "summary" then
	local out = build.calcsTab.mainOutput
	local wsCounts = getWeaponSetCounts()
	print(string.format("=== BUILD SUMMARY [%s preset] ===", opts.preset))
	print(string.format("Character: Lv %d %s (%s)", build.characterLevel, build.spec.curClassName, build.spec.curAscendClassName))
	print(string.format("Passive Points: Global=%d | WS1=%d | WS2=%d | WS3=%d", wsCounts[0], wsCounts[1], wsCounts[2], wsCounts[3]))
	print(string.format("Attributes: STR=%.0f | DEX=%.0f | INT=%.0f | Spirit=%.0f (Used=%.0f)",
		out.Str or 0, out.Dex or 0, out.Int or 0, out.Spirit or 0, out.SpiritReserved or 0))
	print(string.format("Defences: Life=%.0f | ES=%.0f | Armour=%.0f | Evasion=%.0f | Block=%.0f%% | EHP=%.0f",
		out.Life or 0, out.EnergyShield or 0, out.Armour or 0, out.Evasion or 0, out.BlockChance or 0, out.TotalEHP or 0))
	print(string.format("Resists: Fire=%.0f%% | Cold=%.0f%% | Light=%.0f%% | Chaos=%.0f%%",
		out.FireResist or 0, out.ColdResist or 0, out.LightningResist or 0, out.ChaosResist or 0))
	print(string.format("Max Hit Taken: Phys=%.0f | Fire=%.0f | Cold=%.0f | Light=%.0f | Chaos=%.0f",
		out.PhysicalMaximumHitTaken or 0, out.FireMaximumHitTaken or 0, out.ColdMaximumHitTaken or 0,
		out.LightningMaximumHitTaken or 0, out.ChaosMaximumHitTaken or 0))
	print(string.format("Armour to Ele: Fire=%.0f%% | Cold=%.0f%% | Light=%.0f%% | Chaos=%.0f%%",
		out.ArmourAppliesToFire or 0, out.ArmourAppliesToCold or 0, out.ArmourAppliesToLightning or 0, out.ArmourAppliesToChaos or 0))

	print("\n=== ALL ENABLED SKILLS & STAT SETS ===")
	for gi, sg in ipairs(build.skillsTab.socketGroupList) do
		if sg.enabled and sg.displaySkillList and #sg.displaySkillList > 0 and sg.gemList and sg.gemList[1] then
			local ge = sg.displaySkillList[1].activeEffect.grantedEffect
			if ge and ge.statSets then
				for si, ss in ipairs(ge.statSets) do
					setSkillTarget(gi, si)
					build.buildFlag = true
					runCallback("OnFrame")
					local o = build.calcsTab.mainOutput
					if (o.TotalDPS or 0) > 0 or (o.BleedDPS or 0) > 0 or (o.AverageDamage or 0) > 0 then
						print(string.format("  Grp %2d:%d %-30s | HitDPS=%7.1f | BleedDPS=%7.1f (Ch=%3.0f%%, Dur=%.2fs) | AvgHit=%6.1f | Spd=%.2f | Acc=%3.0f%% | Mana=%.1f",
							gi, si, (ge.name or "?") .. " [" .. (ss.label or "?") .. "]",
							o.TotalDPS or 0, o.BleedDPS or 0, o.BleedChance or 0, o.BleedDuration or 0,
							o.AverageDamage or 0, o.Speed or 0, o.HitChance or 0, o.ManaCost or 0))
					end
				end
			end
		end
	end

	print("\n=== ACTIVE CONFIG FLAGS ===")
	local keys = {}
	for k, v in pairs(build.configTab.input) do
		if v ~= false and v ~= nil and not k:match("^quest") then
			keys[#keys + 1] = k
		end
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		print(string.format("  %-44s = %s", k, tostring(build.configTab.input[k])))
	end

	print("\n=== UNPARSED / PARTIALLY PARSED ALLOCATED NOTABLES ===")
	local list = {}
	for nid, node in pairs(build.spec.allocNodes) do
		if node.type == "Notable" or node.type == "Keystone" then
			local unp = getUnparsedLines(node)
			if #unp > 0 then
				list[#list + 1] = { name = node.dn, ws = node.allocMode or 0, asc = node.ascendancyName, unp = unp }
			end
		end
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	for _, item in ipairs(list) do
		local tag = item.asc and ("ASC:" .. item.asc) or (item.ws == 0 and "Global" or ("WS" .. item.ws))
		print(string.format("  %-28s [%-10s] -> %s", item.name, tag, table.concat(item.unp, " ; ")))
	end

-- =========================================================================
-- MODE: SPENT (Audit every allocated Notable/Keystone)
-- =========================================================================
elseif mode == "spent" then
	local targets = getTargets()
	local calcsList = buildTargetCalculators(targets)
	local base = evalMetrics(calcsList, nil)

	print(string.format("=== SPENT POINTS AUDIT [%s preset] ===", opts.preset))
	print(string.format("Baseline: SpinHit=%.1f | WaveHit=%.1f | MaxBleed=%.1f | CombinedDPS=%.1f | Life=%.0f | Armour=%.0f | EHP=%.0f | PhysMH=%.0f | EleMH=%.0f",
		base.spinHit, base.waveHit, base.maxBleed, base.combinedDPS, base.life, base.armour, base.ehp, base.physMH, base.eleMH))
	for _, pt in ipairs(base.perTarget) do
		print(string.format("  Target %-32s : HitDPS=%7.1f | BleedDPS=%7.1f (Ch=%3.0f%%, Dur=%.2fs) | AvgHit=%6.1f | Spd=%.2f",
			pt.name, pt.hit, pt.bleed, pt.bleedChance, pt.bleedDur, pt.avgHit, pt.speed))
	end

	local rows = {}
	for nid, node in pairs(build.spec.allocNodes) do
		if not node.ascendancyName and (node.type == "Notable" or node.type == "Keystone") then
			local branch, isLeaf = findRemovableBranch(nid)
			local pts = 0
			local removeMap = {}
			for bId in pairs(branch) do
				pts = pts + 1
				removeMap[build.spec.nodes[bId]] = true
			end
			local after = evalMetrics(calcsList, { removeNodes = removeMap })
			-- Value PROVIDED by the branch = (base - after) / base (positive = good to have!)
			local dComb = -pct(after.combinedDPS, base.combinedDPS)
			local dSpin = -pct(after.spinHit, base.spinHit)
			local dWave = -pct(after.waveHit, base.waveHit)
			local dBleed = -pct(after.maxBleed, base.maxBleed)
			local dLife = base.life - after.life
			local dArm = base.armour - after.armour
			local dEHP = -pct(after.ehp, base.ehp)
			local dPhysMH = -pct(after.physMH, base.physMH)
			local dEleMH = -pct(after.eleMH, base.eleMH)
			local unp = getUnparsedLines(node)

			rows[#rows + 1] = {
				name = node.dn,
				ws = node.allocMode or 0,
				pts = pts,
				isLeaf = isLeaf,
				dComb = dComb,
				dCombPerPt = dComb / pts,
				dSpin = dSpin,
				dWave = dWave,
				dBleed = dBleed,
				dLife = dLife,
				dArm = dArm,
				dEHP = dEHP,
				dEHPPerPt = dEHP / pts,
				dPhysMH = dPhysMH,
				dEleMH = dEleMH,
				unparsedCount = #unp,
				unparsed = unp,
			}
		end
	end

	table.sort(rows, function(a, b) return a.dCombPerPt > b.dCombPerPt end)
	print("\n--- RANKED BY COMBINED DPS % PER POINT (removing whole branch if leaf, or 1-pt notable if bridge) ---")
	print(string.format("%-24s %-6s %4s %6s | %7s %7s | %7s %7s | %5s %6s %7s %7s %7s | %s",
		"Notable", "Set", "Pts", "Type", "Comb%", "Comb/pt", "Spin%", "Bleed%", "Life", "Armour", "EHP%", "PhysMH%", "EleMH%", "Notes"))
	for _, r in ipairs(rows) do
		local wsTag = r.ws == 0 and "Global" or ("WS" .. r.ws)
		local kindTag = r.isLeaf and "leaf" or "bridge"
		local note = r.unparsedCount > 0 and ("UNPARSED:" .. r.unparsedCount) or ""
		print(string.format("%-24s %-6s %4d %6s | %+6.2f%% %+6.2f%% | %+6.2f%% %+6.2f%% | %+5.0f %+6.0f %+6.2f%% %+6.2f%% %+6.2f%% | %s",
			r.name, wsTag, r.pts, kindTag,
			r.dComb, r.dCombPerPt, r.dSpin, r.dBleed,
			r.dLife, r.dArm, r.dEHP, r.dPhysMH, r.dEleMH, note))
	end

-- =========================================================================
-- MODE: NEXT (BFS up to maxDist and rank best next multi-point pickups)
-- =========================================================================
elseif mode == "next" then
	local maxDist = tonumber(opts.positional[1]) or 7
	local targets = getTargets()
	local calcsList = buildTargetCalculators(targets)
	local base = evalMetrics(calcsList, nil)

	-- Multi-source BFS from all allocated non-ascendancy nodes (Global + WS1 if WS1 active, or Global+WS)
	local dist = {}
	local parent = {}
	local q = {}
	local activeWS = opts.weaponSet or 1
	for nid, node in pairs(build.spec.allocNodes) do
		if not node.ascendancyName and ((node.allocMode or 0) == 0 or node.allocMode == activeWS) then
			dist[nid] = 0
			q[#q + 1] = nid
		end
	end
	local head = 1
	while head <= #q do
		local u = q[head]; head = head + 1
		if dist[u] < maxDist then
			local unode = build.spec.nodes[u]
			if unode and unode.linked then
				for _, nb in ipairs(unode.linked) do
					local v = nb.id
					local vnode = build.spec.nodes[v]
					if vnode and not vnode.ascendancyName and vnode.type ~= "ClassStart" and dist[v] == nil then
						-- Don't path through another weapon set's allocated nodes
						local allocV = build.spec.allocNodes[v]
						if not allocV or (allocV.allocMode or 0) == 0 or allocV.allocMode == activeWS then
							dist[v] = dist[u] + 1
							parent[v] = u
							q[#q + 1] = v
						end
					end
				end
			end
		end
	end

	print(string.format("=== NEXT UPGRADES AUDIT (<= %d pts, %s preset) ===", maxDist, opts.preset))
	print(string.format("Baseline: SpinHit=%.1f | WaveHit=%.1f | MaxBleed=%.1f | CombinedDPS=%.1f | Life=%.0f | Armour=%.0f | EHP=%.0f | PhysMH=%.0f | EleMH=%.0f",
		base.spinHit, base.waveHit, base.maxBleed, base.combinedDPS, base.life, base.armour, base.ehp, base.physMH, base.eleMH))

	local rows = {}
	for nid, d in pairs(dist) do
		local node = build.spec.nodes[nid]
		if d > 0 and node and (node.type == "Notable" or node.type == "Keystone") then
			local addMap = {}
			local smallStats = {}
			local cur = nid
			while cur and dist[cur] > 0 do
				local cn = build.spec.nodes[cur]
				addMap[cn] = true
				if cur ~= nid and cn.sd and #cn.sd > 0 then
					smallStats[#smallStats + 1] = cn.sd[1]
				elseif cur ~= nid then
					smallStats[#smallStats + 1] = "+5 Attr"
				end
				cur = parent[cur]
			end
			local after = evalMetrics(calcsList, { addNodes = addMap })
			local dComb = pct(after.combinedDPS, base.combinedDPS)
			local dSpin = pct(after.spinHit, base.spinHit)
			local dBleed = pct(after.maxBleed, base.maxBleed)
			local dLife = after.life - base.life
			local dArm = after.armour - base.armour
			local dEHP = pct(after.ehp, base.ehp)
			local dPhysMH = pct(after.physMH, base.physMH)
			local dEleMH = pct(after.eleMH, base.eleMH)
			local unp = getUnparsedLines(node)

			rows[#rows + 1] = {
				name = node.dn,
				kind = node.type,
				pts = d,
				dComb = dComb,
				dCombPerPt = dComb / d,
				dSpin = dSpin,
				dBleed = dBleed,
				dLife = dLife,
				dArm = dArm,
				dEHP = dEHP,
				dEHPPerPt = dEHP / d,
				dPhysMH = dPhysMH,
				dEleMH = dEleMH,
				smalls = smallStats,
				unparsedCount = #unp,
				sd = node.sd or {},
			}
		end
	end

	-- Top 25 by Combined DPS / pt
	table.sort(rows, function(a, b) return a.dCombPerPt > b.dCombPerPt end)
	print("\n--- TOP 25 OFFENSIVE PICKUPS (by Combined DPS % per point) ---")
	print(string.format("%-24s %3s | %7s %7s | %7s %7s | %5s %6s %7s %7s | %s",
		"Target", "Pts", "Comb%", "Comb/pt", "Spin%", "Bleed%", "Life", "Armour", "EHP%", "EleMH%", "Notes"))
	for i = 1, math.min(25, #rows) do
		local r = rows[i]
		local note = r.unparsedCount > 0 and ("UNPARSED:" .. r.unparsedCount .. " | ") or ""
		note = note .. table.concat(r.sd, "; ")
		if #note > 90 then note = note:sub(1, 87) .. "..." end
		print(string.format("%-24s %3d | %+6.2f%% %+6.2f%% | %+6.2f%% %+6.2f%% | %+5.0f %+6.0f %+6.2f%% %+6.2f%% | %s",
			r.name, r.pts, r.dComb, r.dCombPerPt, r.dSpin, r.dBleed, r.dLife, r.dArm, r.dEHP, r.dEleMH, note))
	end

	-- Top 20 by EHP / pt
	table.sort(rows, function(a, b) return a.dEHPPerPt > b.dEHPPerPt end)
	print("\n--- TOP 20 DEFENSIVE PICKUPS (by EHP % per point) ---")
	print(string.format("%-24s %3s | %7s %7s | %7s %7s | %5s %6s %7s %7s | %s",
		"Target", "Pts", "EHP%", "EHP/pt", "PhysMH%", "EleMH%", "Life", "Armour", "Comb%", "Bleed%", "Notes"))
	for i = 1, math.min(20, #rows) do
		local r = rows[i]
		local note = table.concat(r.sd, "; ")
		if #note > 90 then note = note:sub(1, 87) .. "..." end
		print(string.format("%-24s %3d | %+6.2f%% %+6.2f%% | %+6.2f%% %+6.2f%% | %+5.0f %+6.0f %+6.2f%% %+6.2f%% | %s",
			r.name, r.pts, r.dEHP, r.dEHPPerPt, r.dPhysMH, r.dEleMH, r.dLife, r.dArm, r.dComb, r.dBleed, note))
	end

-- =========================================================================
-- MODE: SUPPORTS (Rank all valid PoE 2 support gems for a skill group)
-- =========================================================================
elseif mode == "supports" then
	local groupIdx = tonumber(opts.positional[1]) or build.mainSocketGroup
	local targets = getTargets()
	local sg = build.skillsTab.socketGroupList[groupIdx]
	assert(sg and sg.gemList and sg.gemList[1], "Invalid socket group " .. tostring(groupIdx))

	local function fastEvalTargets()
		local res = { spinHit = 0, waveHit = 0, maxBleed = 0, combinedDPS = 0, manaCost = 0 }
		local mainGroup = targets[1].group
		local calcsMod = build.calcsTab.calcs
		for i, t in ipairs(targets) do
			setSkillTarget(t.group, t.statSet)
			local env = calcsMod.initEnv(build, "CALCULATOR", { mainSocketGroup = t.group })
			calcsMod.perform(env, true)
			local o = env.player.output
			local hit = o.TotalDPS or 0
			local bleed = o.BleedDPS or 0
			if i == 1 then
				res.spinHit = hit
				res.manaCost = o.ManaCost or 0
			elseif t.group == mainGroup then
				res.waveHit = res.waveHit + hit
			end
			if bleed > res.maxBleed then res.maxBleed = bleed end
		end
		res.combinedDPS = res.spinHit + res.waveHit + res.maxBleed
		return res
	end

	local base = fastEvalTargets()
	print(string.format("=== SUPPORT GEM AUDIT for Group %d (%s) [%s preset] ===", groupIdx, sg.displayLabel or "?", opts.preset))
	print(string.format("Baseline: SpinHit=%.1f | WaveHit=%.1f | MaxBleed=%.1f | CombinedDPS=%.1f | Mana=%.1f",
		base.spinHit, base.waveHit, base.maxBleed, base.combinedDPS, base.manaCost))

	print("\n--- CURRENT SOCKETED SUPPORTS (value of each) ---")
	local curNames = {}
	local curFamilies = {}
	for i = 2, #sg.gemList do
		local g = sg.gemList[i]
		if g.enabled and g.gemData then
			curNames[g.gemData.name] = true
			if g.gemData.grantedEffect and g.gemData.grantedEffect.gemFamily then
				for _, fam in ipairs(g.gemData.grantedEffect.gemFamily) do curFamilies[fam] = true end
			end
			g.enabled = false
			build.skillsTab:ProcessSocketGroup(sg)
			local after = fastEvalTargets()
			g.enabled = true
			build.skillsTab:ProcessSocketGroup(sg)
			local dComb = -pct(after.combinedDPS, base.combinedDPS)
			local dSpin = -pct(after.spinHit, base.spinHit)
			local dWave = -pct(after.waveHit, base.waveHit)
			local dBleed = -pct(after.maxBleed, base.maxBleed)
			print(string.format("  [%d] %-24s | Comb=%+6.2f%% | Spin=%+6.2f%% | Wave=%+6.2f%% | Bleed=%+6.2f%% | dMana=%+.1f",
				i, g.gemData.name, dComb, dSpin, dWave, dBleed, base.manaCost - after.manaCost))
		end
	end

	print("\n--- TOP 25 SUPPORT GEM ADDITIONS (tested as extra socket) ---")
	local activeSkill = sg.displaySkillList[1]
	local testGem = {
		gemId = nil,
		nameSpec = "",
		level = 1,
		quality = 0,
		enabled = true,
		enableGlobal1 = true,
		enableGlobal2 = true,
		statSet = { index = 1 },
		statSetCalcs = { index = 1 },
	}
	sg.gemList[#sg.gemList + 1] = testGem
	local results = {}
	for gemId, gemData in pairs(build.data.gems) do
		local ge = gemData.grantedEffect
		if ge and ge.support and not ge.hidden and not curNames[gemData.name] and not gemData.name:find("%[DNT%]") then
			if calcLib.canGrantedEffectSupportActiveSkill(ge, activeSkill) then
				testGem.gemId = gemId
				testGem.gemData = gemData
				testGem.nameSpec = gemData.name
				testGem.level = gemData.naturalMaxLevel or 1
				build.skillsTab:ProcessSocketGroup(sg)
				local ok, after = pcall(fastEvalTargets)
				if ok and after then
					local dComb = pct(after.combinedDPS, base.combinedDPS)
					local dSpin = pct(after.spinHit, base.spinHit)
					local dWave = pct(after.waveHit, base.waveHit)
					local dBleed = pct(after.maxBleed, base.maxBleed)
					if dComb > 0.5 or dBleed > 0.5 or dSpin > 0.5 then
						local famConflict = false
						if ge.gemFamily then
							for _, fam in ipairs(ge.gemFamily) do
								if curFamilies[fam] then famConflict = true end
							end
						end
						results[#results + 1] = {
							name = gemData.name,
							dComb = dComb,
							dSpin = dSpin,
							dWave = dWave,
							dBleed = dBleed,
							dMana = after.manaCost - base.manaCost,
							famConflict = famConflict,
							lineage = gemData.tags and gemData.tags.lineage,
						}
					end
				end
			end
		end
	end
	sg.gemList[#sg.gemList] = nil
	build.skillsTab:ProcessSocketGroup(sg)

	table.sort(results, function(a, b) return a.dComb > b.dComb end)
	print(string.format("  %-26s | %7s | %7s | %7s | %7s | %7s | %s",
		"Support Gem", "Comb%", "Spin%", "Wave%", "Bleed%", "dMana", "Notes"))
	for i = 1, math.min(25, #results) do
		local r = results[i]
		local notes = {}
		if r.famConflict then notes[#notes + 1] = "SAME-FAMILY" end
		if r.lineage then notes[#notes + 1] = "LINEAGE" end
		print(string.format("  %-26s | %+6.2f%% | %+6.2f%% | %+6.2f%% | %+6.2f%% | %+6.1f | %s",
			r.name, r.dComb, r.dSpin, r.dWave, r.dBleed, r.dMana, table.concat(notes, ", ")))
	end

-- =========================================================================
-- MODE: WEAPONS (Compare synthetic 2H sword bases with identical rolls)
-- =========================================================================
elseif mode == "weapons" then
	local targets = getTargets()
	local calcsList = buildTargetCalculators(targets)
	local base = evalMetrics(calcsList, nil)
	print(string.format("=== 2H SWORD BASE COMPARISON [%s preset] ===", opts.preset))
	print(string.format("Current Weapon: SpinHit=%.1f | WaveHit=%.1f | MaxBleed=%.1f | CombinedDPS=%.1f",
		base.spinHit, base.waveHit, base.maxBleed, base.combinedDPS))

	local bases = {
		{ name = "Claymore", label = "Claymore (Lv51, current base)" },
		{ name = "Montante", label = "Montante (Lv56)" },
		{ name = "Hungering Longsword", label = "Hungering Longsword (Lv67)" },
		{ name = "Flamberge", label = "Flamberge (Lv71)" },
		{ name = "Greatsword", label = "Greatsword (Lv73)" },
		{ name = "Ornate Longsword", label = "Ornate Longsword (Lv74)" },
		{ name = "Holy Longsword", label = "Holy Longsword (Lv75)" },
		{ name = "Khanda", label = "Khanda (Lv77)" },
		{ name = "Tyrant Blade", label = "Tyrant Blade (Lv78)" },
		{ name = "Balanced Longsword", label = "Balanced Longsword (Lv79)" },
	}
	print("\nSimulated Identical SSF Craft (20% qual, 2x Greater Iron Rune, 150% Phys, Adds 25-42 Phys, 18% AS, +3 Melee):")
	print(string.format("  %-30s | %7s | %7s | %7s | %7s | %7s | %s",
		"Base Type", "SpinHit", "WaveHit", "Bleed", "CombDPS", "vs Cur", "Spd"))
	for _, bInfo in ipairs(bases) do
		local rawItem = table.concat({
			"Rarity: RARE",
			"Sim Craft",
			bInfo.name,
			"Quality: 20",
			"Sockets: S S",
			"Rune: Greater Iron Rune",
			"Rune: Greater Iron Rune",
			"150% increased Physical Damage",
			"Adds 25 to 42 Physical Damage",
			"18% increased Attack Speed",
			"+3 to Level of all Melee Skills",
		}, "\n")
		local item = new("Item"):Item(rawItem)
		if item and item.base then
			local after = evalMetrics(calcsList, { repSlotName = "Weapon 1", repItem = item })
			print(string.format("  %-30s | %7.1f | %7.1f | %7.1f | %7.1f | %+6.1f%% | %.2f",
				bInfo.label, after.spinHit, after.waveHit, after.maxBleed, after.combinedDPS,
				pct(after.combinedDPS, base.combinedDPS), after.speed))
		else
			print("  [SKIP] Base not found in PoB2:", bInfo.name)
		end
	end

-- =========================================================================
-- MODE: SWAP (Custom multi-node add/remove what-if, e.g. "+Crimson Assault" "-Aggravation")
-- =========================================================================
elseif mode == "swap" then
	local targets = getTargets()
	local calcsList = buildTargetCalculators(targets)
	local base = evalMetrics(calcsList, nil)
	local addMap = {}
	local removeMap = {}
	local addedNames, removedNames = {}, {}

	-- Build BFS from allocated tree to auto-include shortest path for +targets
	local dist, parent, q = {}, {}, {}
	local activeWS = opts.weaponSet or 1
	for nid, node in pairs(build.spec.allocNodes) do
		if not node.ascendancyName and ((node.allocMode or 0) == 0 or node.allocMode == activeWS) then
			dist[nid] = 0; q[#q + 1] = nid
		end
	end
	local head = 1
	while head <= #q do
		local u = q[head]; head = head + 1
		if dist[u] < 12 then
			for _, nb in ipairs(build.spec.nodes[u].linked or {}) do
				local v = nb.id
				local vn = build.spec.nodes[v]
				if vn and not vn.ascendancyName and vn.type ~= "ClassStart" and dist[v] == nil then
					local av = build.spec.allocNodes[v]
					if not av or (av.allocMode or 0) == 0 or av.allocMode == activeWS then
						dist[v] = dist[u] + 1; parent[v] = u; q[#q + 1] = v
					end
				end
			end
		end
	end

	local ptsAdded, ptsRemoved = 0, 0
	for _, tok in ipairs(opts.positional) do
		local op, name = tok:match("^([%+%-])(.+)$")
		if op == "+" then
			local bestId, bestD = nil, 999
			for nid, d in pairs(dist) do
				local n = build.spec.nodes[nid]
				if d > 0 and n and n.dn and n.dn:lower() == name:lower() and d < bestD then
					bestId, bestD = nid, d
				end
			end
			if bestId then
				local cur = bestId
				while cur and dist[cur] > 0 do
					local cn = build.spec.nodes[cur]
					if not addMap[cn] then addMap[cn] = true; ptsAdded = ptsAdded + 1 end
					cur = parent[cur]
				end
				addedNames[#addedNames + 1] = name .. "(" .. bestD .. "pt)"
			end
		elseif op == "-" then
			for nid, node in pairs(build.spec.allocNodes) do
				if not node.ascendancyName and node.dn and node.dn:lower() == name:lower() then
					local branch = findRemovableBranch(nid)
					local cnt = 0
					for bId in pairs(branch) do
						local bn = build.spec.nodes[bId]
						if not removeMap[bn] then removeMap[bn] = true; ptsRemoved = ptsRemoved + 1; cnt = cnt + 1 end
					end
					removedNames[#removedNames + 1] = name .. "(" .. cnt .. "pt)"
				end
			end
		end
	end

	local after = evalMetrics(calcsList, { addNodes = addMap, removeNodes = removeMap })
	print(string.format("=== SWAP SIMULATION [%s preset] ===", opts.preset))
	print(string.format("Added (+%d pts): %s", ptsAdded, table.concat(addedNames, ", ")))
	print(string.format("Removed (-%d pts): %s  | Net point delta: %+d", ptsRemoved, table.concat(removedNames, ", "), ptsAdded - ptsRemoved))
	print(string.format("  SpinHit : %7.1f -> %7.1f (%+6.2f%%)", base.spinHit, after.spinHit, pct(after.spinHit, base.spinHit)))
	print(string.format("  WaveHit : %7.1f -> %7.1f (%+6.2f%%)", base.waveHit, after.waveHit, pct(after.waveHit, base.waveHit)))
	print(string.format("  MaxBleed: %7.1f -> %7.1f (%+6.2f%%)", base.maxBleed, after.maxBleed, pct(after.maxBleed, base.maxBleed)))
	print(string.format("  Combined: %7.1f -> %7.1f (%+6.2f%%)", base.combinedDPS, after.combinedDPS, pct(after.combinedDPS, base.combinedDPS)))
	print(string.format("  Life    : %7.0f -> %7.0f (%+.0f)", base.life, after.life, after.life - base.life))
	print(string.format("  Armour  : %7.0f -> %7.0f (%+.0f)", base.armour, after.armour, after.armour - base.armour))
	print(string.format("  EHP     : %7.0f -> %7.0f (%+6.2f%%)", base.ehp, after.ehp, pct(after.ehp, base.ehp)))
	print(string.format("  PhysMH  : %7.0f -> %7.0f (%+6.2f%%)", base.physMH, after.physMH, pct(after.physMH, base.physMH)))
	print(string.format("  EleMH   : %7.0f -> %7.0f (%+6.2f%%)", base.eleMH, after.eleMH, pct(after.eleMH, base.eleMH)))
end
