-- examples.lua
--
-- SPIKE validation scenarios. Each is written PURELY as match.* combinations through the
-- single Interaction.register entry point. There is no zone code, no prop code, no entity
-- code — only predicates. That is the thing being proven.
--
-- Edit the CONFIG coords to match a spot on your map before testing B/C.

-- ---------------------------------------------------------------------------
-- CONFIG (provisional — verify model name + coords against your asset set / map)
-- ---------------------------------------------------------------------------
local REGISTER_MODEL = 'p_cashregister01x' -- TODO: confirm real RDR2 register prop name
local SPAWN_OFFSET   = vector3(0.0, 1.5, 0.0) -- where scenario A's register spawns (rel. player)

-- For B & C: stand a register up in the world (or point at a map one) and set these.
local MAP_REGISTER_COORD = vector3(-323.0, 803.0, 117.0) -- TODO: a specific map register
local TOWN_CENTER        = vector3(-323.0, 803.0, 117.0) -- TODO: town centre for the "zone"
local TOWN_RADIUS        = 60.0
local NEAR_RADIUS        = 1.5

-- ---------------------------------------------------------------------------
-- Scenario A: a register YOU spawn -> "Rob register" via SPECIFIC-ENTITY match.
-- Proves match.entity works for entities you own the handle to.
-- ---------------------------------------------------------------------------
CreateThread(function()
  local hash = GetHashKey(REGISTER_MODEL)
  RequestModel(hash)
  local tries = 0
  while not HasModelLoaded(hash) and tries < 100 do tries = tries + 1; Wait(50) end

  local player = PlayerPedId()
  local p = GetEntityCoords(player)
  -- crude: spawn slightly in front of the player at load time
  local spawnPos = p + SPAWN_OFFSET
  local obj = CreateObject(hash, spawnPos.x, spawnPos.y, spawnPos.z, true, true, false, false, false)
  PlaceObjectOnGroundProperly(obj)
  SetEntityAsMissionEntity(obj, true, true)

  print(('[examples] A: spawned register handle=%s at %.1f,%.1f,%.1f'):format(
    obj, spawnPos.x, spawnPos.y, spawnPos.z))

  Interaction.register({
    label   = 'Rob register (YOUR spawned one)',
    canShow = match.entity(obj),
    -- anchor demonstrates bone-attach with an offset fallback (this prop has no skeleton,
    -- so the bone lookup fails and it falls back to the offset — proving the fallback path).
    anchor  = { bone = 'tin_strongbox', offset = vector3(0.0, 0.0, 0.4) },
    onSelect = function(ctx)
      print(('[examples] A onSelect: robbing spawned register entity=%s'):format(ctx.entity))
    end,
  })
end)

-- ---------------------------------------------------------------------------
-- Scenario B: map-placed registers of the SAME model -> option only on the ONE within
-- radius R of a configured coord. Identical registers elsewhere show NOTHING.
-- Proves model + coordinate disambiguation when props lack stable shared handles.
-- ---------------------------------------------------------------------------
Interaction.register({
  label   = 'Rob register (this map one only)',
  canShow = match.all(
    match.model(REGISTER_MODEL),
    match.near(MAP_REGISTER_COORD, NEAR_RADIUS)
  ),
  anchor  = { offset = vector3(0.0, 0.0, 0.35) },
  onSelect = function(ctx)
    print(('[examples] B onSelect: robbing pinned map register at %.1f,%.1f,%.1f'):format(
      ctx.coords.x, ctx.coords.y, ctx.coords.z))
  end,
})

-- ---------------------------------------------------------------------------
-- Scenario C: "any register in this town" -> model + a BIG coordinate radius.
-- Proves a "zone" is nothing but match.near with a larger radius. No zone subsystem.
-- ---------------------------------------------------------------------------
Interaction.register({
  label   = 'Rob register (any in town)',
  canShow = match.all(
    match.model(REGISTER_MODEL),
    match.near(TOWN_CENTER, TOWN_RADIUS)
  ),
  onSelect = function(ctx)
    print('[examples] C onSelect: robbing a register somewhere in town')
  end,
})

-- ---------------------------------------------------------------------------
-- Scenario D (optional): state-driven predicate. "Calm horse" only shows when the targeted
-- ped has a `bonded` statebag flag set. Proves state predicates are not a special case.
--
-- Helper command sets the flag on whatever ped you're pointing at so you can test it:
--   /spikeBond   (point at a ped/horse and run it, then re-scan)
-- ---------------------------------------------------------------------------
Interaction.register({
  label   = 'Calm horse (bonded only)',
  canShow = match.all(
    match.type('ped'),
    match.state('bonded', true)
  ),
  anchor  = { bone = 'SKEL_Head' }, -- peds DO have skeletons; bone anchor should resolve
  onSelect = function(ctx)
    print(('[examples] D onSelect: calming bonded ped entity=%s'):format(ctx.entity))
  end,
})

RegisterCommand('spikeBond', function()
  -- Test helper for scenario D: set the `bonded` statebag on your current mount so the
  -- "Calm horse" option starts passing canShow. Mount a horse first, then run /spikeBond.
  local mount = GetMount(PlayerPedId())
  if mount and mount ~= 0 then
    Entity(mount).state:set('bonded', true, true)
    print(('[examples] D: set bonded=true on mount entity=%s — now scan it'):format(mount))
  else
    print('[examples] D: no mount found. Mount a horse, then /spikeBond.')
  end
end, false)

-- ---------------------------------------------------------------------------
-- Bonus: test emotes for self-context menu (Ctrl held)
-- These fire on the player ped itself, useful for validating the self-menu.
-- ---------------------------------------------------------------------------

Interaction.register({
  label   = 'Emote: Wave',
  canShow = match.type('player'),
  onSelect = function(ctx)
    print('[examples] wave emote')
    TaskStartScenarioInPlace(ctx.player, 'WORLD_HUMAN_WAVE', 0, true)
  end,
})

Interaction.register({
  label   = 'Emote: Think',
  canShow = match.type('player'),
  onSelect = function(ctx)
    print('[examples] think emote')
    TaskStartScenarioInPlace(ctx.player, 'WORLD_HUMAN_STUPOR', 0, true)
  end,
})

Interaction.register({
  label   = 'Emote: Lean',
  canShow = match.type('player'),
  onSelect = function(ctx)
    print('[examples] lean emote')
    TaskStartScenarioInPlace(ctx.player, 'WORLD_HUMAN_SMOKE', 0, true)
  end,
})

print('[examples] scenarios A-D + test emotes registered.')
