-- debug/spawn.lua
--
-- Test spawning command: /spawnTestScene
-- Spawns NPCs, props, and horses to validate all four scenarios in a controlled area.

RegisterCommand('spawnTestScene', function()
  local player = PlayerPedId()
  local playerPos = GetEntityCoords(player)
  local spawnBase = playerPos + vector3(5.0, 0.0, 0.0) -- spawn just ahead

  print('[debug/spawn] spawning test scene...')

  -- Helper: spawn and place a model
  local function spawnModel(modelName, pos, heading)
    local hash = GetHashKey(modelName)
    RequestModel(hash)
    local tries = 0
    while not HasModelLoaded(hash) and tries < 100 do tries = tries + 1; Wait(50) end
    local ent = CreateObject(hash, pos.x, pos.y, pos.z, true, true, false, false, false)
    if heading then SetEntityHeading(ent, heading) end
    PlaceObjectOnGroundProperly(ent)
    SetEntityAsMissionEntity(ent, true, true)
    return ent
  end

  -- Scenario A: you already spawn a register, so just print the location
  print(('[debug] Scenario A: look at the spawned register near %s'):format(tostring(spawnBase)))

  -- Scenario B: spawn a single map register to pin
  local b_pos = spawnBase + vector3(0.0, 2.5, 0.0)
  local registerB = spawnModel('p_cashregister01x', b_pos, 0.0)
  print(('[debug] Scenario B: register spawned at %.1f,%.1f,%.1f (pinned by proximity)'):format(
    b_pos.x, b_pos.y, b_pos.z))

  -- Scenario C: spawn multiple registers at different distances to test zone radius
  local c_zone = spawnBase + vector3(3.0, 5.0, 0.0)
  local registerC1 = spawnModel('p_cashregister01x', c_zone, 0.0)
  local registerC2 = spawnModel('p_cashregister01x', c_zone + vector3(2.0, 0.0, 0.0), 45.0)
  local registerC3 = spawnModel('p_cashregister01x', c_zone + vector3(4.0, 2.0, 0.0), 90.0)
  print(('[debug] Scenario C: 3 registers spawned in zone @ %.1f,%.1f,%.1f'):format(
    c_zone.x, c_zone.y, c_zone.z))

  -- Scenario D: spawn a horse for state-driven interaction (calm when bonded)
  local horse_pos = spawnBase + vector3(-3.0, 0.0, 0.0)
  local horseName = 'a_m_m_business_1' -- fallback ped; ideally use 'a_c_horse_*' if available
  local horseHash = GetHashKey(horseName)
  RequestModel(horseHash)
  local tries = 0
  while not HasModelLoaded(horseHash) and tries < 100 do tries = tries + 1; Wait(50) end
  local horse = CreatePed(4, horseHash, horse_pos.x, horse_pos.y, horse_pos.z, 0.0, true, false)
  TaskStartScenarioInPlace(horse, 'WORLD_HUMAN_STUPOR', 0, true)
  SetEntityAsMissionEntity(horse, true, true)
  print(('[debug] Scenario D: test ped spawned @ %.1f,%.1f,%.1f (run /spikeBond to bond)'):format(
    horse_pos.x, horse_pos.y, horse_pos.z))

  -- Spawn a small NPC to test "any ped" interactions
  local npc_pos = spawnBase + vector3(0.0, -2.5, 0.0)
  local npcHash = GetHashKey('a_m_m_business_1')
  RequestModel(npcHash)
  tries = 0
  while not HasModelLoaded(npcHash) and tries < 100 do tries = tries + 1; Wait(50) end
  local npc = CreatePed(4, npcHash, npc_pos.x, npc_pos.y, npc_pos.z, 0.0, true, false)
  TaskStartScenarioInPlace(npc, 'WORLD_HUMAN_MOBILE', 0, true)
  SetEntityAsMissionEntity(npc, true, true)
  print(('[debug] Scene ready. Hold Left-Alt to scan nearby, Ctrl to open self-menu on yourself.'):format())
end, false)

print('[debug/spawn] ready. Run /spawnTestScene to set up test entities.')
