-- client/resolver.lua
--
-- SPIKE resolver. Responsibilities, in order:
--   1. registration  -> Interaction.register(option)  (the ONE entry point)
--   2. bucketing      -> file each option by cheap hint key at registration time
--   3. raycast        -> throttled camera ray, resolve ONE hit entity
--   4. ctx assembly   -> build the single context table (the contract)
--   5. predicate eval -> run canShow ONLY on the bucketed candidate set
--   6. anchor         -> decide WHERE the indicator sits (separate from selection)
--   7. debug render   -> text list + DrawLine cross (TODO: NUI seam)
--
-- ---------------------------------------------------------------------------
-- RedM (RDR3) natives used, with purpose. These are NOT FiveM/GTA-V signatures.
-- Verified against the Cfx RedM native reference; uncertain ones flagged TODO.
--   PlayerPedId()                              -- local player ped handle
--   GetEntityCoords(ent)                       -- entity world coords
--   GetEntityModel(ent)                        -- model hash
--   GetEntityType(ent)                         -- 1=ped 2=vehicle 3=object 0=none
--   IsPedAPlayer(ped)                          -- distinguish player from npc ped
--   DoesEntityExist(ent)
--   GetGameplayCamCoord() / GetGameplayCamRot(2) -- camera ray origin + rotation
--   StartShapeTestLosProbe(x1,y1,z1,x2,y2,z2,flags,ent,p8) -- raycast  (TODO: confirm
--       variant on your build; StartShapeTestRay also exists. LosProbe is widely used in
--       RedM targeting resources.)
--   GetShapeTestResult(handle) -> retval, hit, endCoords, surfaceNormal, entityHit
--       NOTE: returns entity but NOT bone -> see README friction #1.
--   GetEntityBoneIndexByName(ent, name) / GetWorldPositionOfEntityBone(ent, idx) -- anchor
--   GetOffsetFromEntityInWorldCoords(ent, x,y,z) -- offset-anchor fallback
--   GetGameTimer()                             -- throttle clock
--   DrawLine(x1,y1,z1,x2,y2,z2,r,g,b,a)        -- debug marker (RedM has no easy DrawSphere)
--   SetTextScale/SetTextColor/SetTextFontForCurrentCommand/SetTextCentre/DisplayText +
--       CreateVarString(10,'LITERAL_STRING',s) -- RedM on-screen text idiom
--   RegisterCommand / RegisterKeyMapping       -- framework-agnostic keybinds
-- ---------------------------------------------------------------------------

-- `match` is a global set by shared/match.lua; manifest load order guarantees it exists.
-- (Cfx Lua has no `require`; shared_script + ordering is the load mechanism.)

-- ===========================================================================
-- 1 & 2. Registration + bucketing
-- ===========================================================================

Interaction = {}

local bucketByModel = {}  -- [modelHash] = { option, ... }
local bucketByType  = {}  -- [typeStr]   = { option, ... }
local globalBucket  = {}  -- options with no usable hint (run on every hit)
local allOptions    = {}  -- registry, for debugging/reset

local function fileInto(tbl, key, opt)
  tbl[key] = tbl[key] or {}
  tbl[key][#tbl[key] + 1] = opt
end

-- THE single registration entry point.
-- option = { label=string, canShow=fn(ctx)->bool, onSelect=fn(ctx), anchor=table? }
function Interaction.register(option)
  assert(type(option) == 'table', 'register expects a table')
  assert(type(option.canShow) == 'function', 'option.canShow must be a predicate function')
  assert(type(option.onSelect) == 'function', 'option.onSelect must be a function')

  allOptions[#allOptions + 1] = option

  -- Place into the most selective cheap bucket the predicate's hints allow.
  -- model hint > type hint > global. Over-inclusion is safe (canShow still decides).
  local hints = option.canShow.hints or {}
  if hints.models then
    for hash in pairs(hints.models) do fileInto(bucketByModel, hash, option) end
  elseif hints.types then
    for t in pairs(hints.types) do fileInto(bucketByType, t, option) end
  else
    globalBucket[#globalBucket + 1] = option
  end
  return option
end

-- expose to other resources as a single export (still one entry point)
exports('register', function(option) return Interaction.register(option) end)

-- ===========================================================================
-- 3. Raycast (throttled camera ray)
-- ===========================================================================

local RAY_DISTANCE   = 12.0  -- metres ahead of camera
local SCAN_INTERVAL_MS = 100 -- throttle: raycast at most this often while scanning

-- rotation (degrees) -> unit direction vector
local function rotToDir(rot)
  local rz = math.rad(rot.z)
  local rx = math.rad(rot.x)
  local cosx = math.abs(math.cos(rx))
  return vector3(-math.sin(rz) * cosx, math.cos(rz) * cosx, math.sin(rx))
end

local function castFromCamera()
  local origin = GetGameplayCamCoord()
  local dir    = rotToDir(GetGameplayCamRot(2))
  local dest   = origin + dir * RAY_DISTANCE
  -- flags -1 == intersect everything. entity arg = ignore player ped.
  local handle = StartShapeTestLosProbe(
    origin.x, origin.y, origin.z,
    dest.x, dest.y, dest.z,
    -1, PlayerPedId(), 0
  )
  -- LosProbe resolves immediately in practice; one GetShapeTestResult call suffices here.
  local _, hit, endCoords, _, entityHit = GetShapeTestResult(handle)
  if hit == 0 or hit == false then
    -- nothing solid hit; treat the ray end as a pure-coordinate hit point
    return { entity = 0, coords = dest }
  end
  return { entity = entityHit or 0, coords = endCoords }
end

-- ===========================================================================
-- 4. ctx assembly (THE contract — see README)
-- ===========================================================================

local function classify(entity)
  local t = GetEntityType(entity)
  if t == 1 then
    return IsPedAPlayer(entity) and 'player' or 'ped'
  elseif t == 2 then
    return 'vehicle'
  elseif t == 3 then
    return 'object'
  end
  return 'none'
end

local function buildCtx(hit)
  local player  = PlayerPedId()
  local pcoords = GetEntityCoords(player)
  local ctx = {
    player   = player,
    entity   = hit.entity or 0,
    coords   = hit.coords,
    model    = nil,
    type     = 'none',
    bone     = nil, -- TODO: bone-from-ray — shape-test does not return it (README friction #1)
    distance = #(pcoords - hit.coords),
  }
  if ctx.entity ~= 0 and DoesEntityExist(ctx.entity) then
    ctx.model = GetEntityModel(ctx.entity)
    ctx.type  = classify(ctx.entity)
  end
  return ctx
end

-- ===========================================================================
-- 5. Predicate eval over the bucketed candidate set
-- ===========================================================================
--
-- Candidate set for a hit = options bucketed under this model
--                         ∪ options bucketed under this type
--                         ∪ global options.
-- We run the (expensive, opaque) canShow ONLY on that set, never the full registry,
-- and only on a throttled raycast — never per frame, never per nearby entity.

local function gatherCandidates(ctx)
  local out, seen = {}, {}
  local function add(list)
    if not list then return end
    for _, o in ipairs(list) do
      if not seen[o] then seen[o] = true; out[#out + 1] = o end
    end
  end
  if ctx.model then add(bucketByModel[ctx.model]) end
  add(bucketByType[ctx.type])
  add(globalBucket)
  return out
end

local function resolve(ctx)
  local available = {}
  for _, opt in ipairs(gatherCandidates(ctx)) do
    local ok, result = pcall(opt.canShow, ctx)
    if ok and result then
      available[#available + 1] = opt
    elseif not ok then
      print(('[interaction-spike] canShow error on "%s": %s'):format(opt.label or '?', result))
    end
  end
  return available
end

-- ===========================================================================
-- 6. Anchor (WHERE the indicator sits — independent of selection)
-- ===========================================================================

local function resolveAnchor(ctx, anchor)
  if anchor and ctx.entity ~= 0 and DoesEntityExist(ctx.entity) then
    if anchor.bone then
      local idx = GetEntityBoneIndexByName(ctx.entity, anchor.bone)
      if idx and idx ~= -1 then
        return GetWorldPositionOfEntityBone(ctx.entity, idx)
      end
      -- bone not present on this skeleton -> fall through to offset/coords
    end
    if anchor.offset then
      local o = anchor.offset
      return GetOffsetFromEntityInWorldCoords(ctx.entity, o.x, o.y, o.z)
    end
  end
  return ctx.coords -- default: the raw hit point
end

-- ===========================================================================
-- 7. Debug render  (TODO: NUI seam — replace this whole block with an ACE3-style radial)
-- ===========================================================================

local function drawText(txt, x, y, scale)
  SetTextScale(scale, scale)
  SetTextColor(255, 255, 255, 220)
  SetTextFontForCurrentCommand(1)
  SetTextCentre(false)
  local s = CreateVarString(10, 'LITERAL_STRING', txt)
  DisplayText(s, x, y)
end

-- a 3-axis cross drawn from DrawLine (RedM lacks a convenient DrawSphere)
local function drawCross(c, size)
  local s = size or 0.12
  DrawLine(c.x - s, c.y, c.z, c.x + s, c.y, c.z, 255, 60, 60, 200)
  DrawLine(c.x, c.y - s, c.z, c.x, c.y + s, c.z, 60, 255, 60, 200)
  DrawLine(c.x, c.y, c.z - s, c.x, c.y, c.z + s, 60, 120, 255, 200)
end

local function drawDebug(ctx, available)
  drawCross(ctx.coords)
  -- anchor markers for each available option (proves anchor != selection)
  for _, opt in ipairs(available) do
    if opt.anchor then drawCross(resolveAnchor(ctx, opt.anchor), 0.06) end
  end

  local y = 0.30
  drawText(('hit: entity=%s type=%s model=%s dist=%.1f'):format(
    ctx.entity, ctx.type, ctx.model and tostring(ctx.model) or 'nil', ctx.distance), 0.35, y, 0.4)
  y = y + 0.025
  if #available == 0 then
    drawText('(no options)', 0.35, y, 0.35)
  else
    for i, opt in ipairs(available) do
      local mark = (i == 1) and '> ' or '  '
      drawText(('%s%s'):format(mark, opt.label or '?'), 0.35, y, 0.35)
      y = y + 0.022
    end
    drawText('[E] select', 0.35, y + 0.005, 0.3)
  end
end

local function drawSelfMenu(ctx, available, selection)
  -- Self-context menu (debug/test emotes on yourself)
  local y = 0.40
  drawText('--- Self Options ---', 0.35, y, 0.4)
  y = y + 0.03
  if #available == 0 then
    drawText('(no options)', 0.35, y, 0.35)
  else
    for i, opt in ipairs(available) do
      local mark = (i - 1 == selection) and '> ' or '  '
      local color = (i - 1 == selection) and '\x00\xFF\x00' or '\xFF\xFF\xFF' -- TODO: color escape
      drawText(('%s%s'):format(mark, opt.label or '?'), 0.35, y, 0.35)
      y = y + 0.022
    end
    drawText('[E] execute / [Ctrl] close', 0.35, y + 0.005, 0.3)
  end
end

-- ===========================================================================
-- Input + main loop
-- ===========================================================================

local scanning      = false
local selectPressed = false
local selfMenuOpen  = false
local selfMenuSelection = 0

RegisterCommand('+interactScan', function() scanning = true end, false)
RegisterCommand('-interactScan', function() scanning = false end, false)
RegisterKeyMapping('+interactScan', 'Hold to scan interactions', 'keyboard', 'LMENU') -- Left-Alt
RegisterCommand('interactSelect', function() selectPressed = true end, false)
RegisterKeyMapping('interactSelect', 'Select interaction', 'keyboard', 'E')

RegisterCommand('+selfMenu', function()
  if not selfMenuOpen then
    selfMenuOpen = true
    selfMenuSelection = 0
  end
end, false)
RegisterCommand('-selfMenu', function()
  selfMenuOpen = false
end, false)
RegisterKeyMapping('+selfMenu', 'Open self-context menu', 'keyboard', 'LCTRL')

CreateThread(function()
  local lastScan = 0
  local cachedCtx, cachedAvailable = nil, nil

  while true do
    local sleep = 300

    -- Self-context menu (Ctrl held)
    if selfMenuOpen then
      sleep = 0
      local player = PlayerPedId()
      local selfCtx = buildCtx({ entity = player, coords = GetEntityCoords(player) })
      local selfAvailable = resolve(selfCtx)
      drawSelfMenu(selfCtx, selfAvailable, selfMenuSelection)
      if selectPressed and selfAvailable and selfAvailable[1] then
        local opt = selfAvailable[selfMenuSelection + 1] or selfAvailable[1]
        local ok, err = pcall(opt.onSelect, selfCtx)
        if not ok then
          print(('[interaction-spike] onSelect error on "%s": %s'):format(opt.label or '?', err))
        end
        selfMenuOpen = false
      end
    -- Raycast scan (Left-Alt held)
    elseif scanning then
      sleep = 0
      local now = GetGameTimer()
      if now - lastScan >= SCAN_INTERVAL_MS then
        lastScan = now
        cachedCtx = buildCtx(castFromCamera())
        cachedAvailable = resolve(cachedCtx)
      end
      if cachedCtx then
        drawDebug(cachedCtx, cachedAvailable)
        if selectPressed and cachedAvailable and cachedAvailable[1] then
          local opt = cachedAvailable[1]
          local ok, err = pcall(opt.onSelect, cachedCtx)
          if not ok then
            print(('[interaction-spike] onSelect error on "%s": %s'):format(opt.label or '?', err))
          end
        end
      end
    else
      cachedCtx, cachedAvailable = nil, nil
    end
    selectPressed = false
    Wait(sleep)
  end
end)

-- expose anchor resolver for examples/debug if needed
Interaction.resolveAnchor = resolveAnchor
print('[interaction-spike] resolver loaded. Hold Left-Alt to scan world, hold Ctrl for self-menu, E to select.')
