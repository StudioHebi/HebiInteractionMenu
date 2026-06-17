-- shared/match.lua
--
-- SPIKE: the entire selection vocabulary. Every entry is a CONSTRUCTOR that returns a
-- `canShow(ctx) -> bool` function. There are intentionally no imperative addToX variants;
-- "broad by model", "exact by entity" and "pinned by location" are all just predicates,
-- combined with all()/any().
--
-- Each returned predicate carries a `.hints` table so the resolver can bucket it cheaply
-- (see client/resolver.lua "performance model"). Hints NEVER change what canShow returns —
-- they only narrow which canShow functions get run. Worst case is over-inclusion.
--
--   hints = {
--     models = { [hash]=true, ... } | nil,   -- nil == "could match any model"
--     types  = { [typeStr]=true, ... } | nil, -- nil == "could match any type"
--   }

match = {}

-- attach hints to a predicate fn (provisional helper)
local function pred(fn, hints)
  fn.hints = hints or {}
  return fn
end

-- ---------------------------------------------------------------------------
-- leaf constructors
-- ---------------------------------------------------------------------------

-- ctx.model == hash. Accepts a model name string (hashed for you) or a raw hash int.
function match.model(modelOrName)
  local hash = modelOrName
  if type(modelOrName) == 'string' then
    hash = GetHashKey(modelOrName) -- RedM native, returns Jenkins hash
  end
  return pred(function(ctx)
    return ctx.model ~= nil and ctx.model == hash
  end, { models = { [hash] = true } })
end

-- ctx.entity == this exact handle. Only meaningful for entities YOU spawned and hold.
-- No model/type hint: a bare handle tells us nothing cheap to bucket on -> global bucket.
-- (TODO: callers who also know the model could AND with match.model to get bucketing.)
function match.entity(handle)
  return pred(function(ctx)
    return ctx.entity ~= 0 and ctx.entity == handle
  end, {})
end

-- ctx.type == t  ('ped' | 'vehicle' | 'object' | 'player' | 'none')
function match.type(t)
  return pred(function(ctx)
    return ctx.type == t
  end, { types = { [t] = true } })
end

-- proximity of the HIT POINT (ctx.coords) to a world coordinate. This is the whole
-- "zones are just predicates" claim: a zone is match.near with a big radius.
function match.near(coords, radius)
  local r = radius or 2.0
  return pred(function(ctx)
    return #(ctx.coords - coords) <= r
  end, {})
end

-- statebag-driven selection. Entity(handle).state[key] must be set, or == value if given.
-- Proves state-driven predicates (scenario D) are not a special case either.
function match.state(key, value)
  return pred(function(ctx)
    if ctx.entity == 0 then return false end
    local st = Entity(ctx.entity).state
    if st == nil then return false end
    local v = st[key]
    if value == nil then
      return v ~= nil and v ~= false
    end
    return v == value
  end, {})
end

-- escape hatch: wrap a raw predicate so callers can still hand-write one with explicit
-- hints if they want bucketing. Pure functions without this just go to the global bucket.
function match.custom(fn, hints)
  return pred(fn, hints)
end

-- ---------------------------------------------------------------------------
-- combinators + hint algebra
-- ---------------------------------------------------------------------------
--
-- AND (all): the option can only pass where EVERY model-constraining child passes, so the
--   relevant models are the INTERSECTION of the children that constrain models. If no child
--   constrains models, the AND is model-agnostic (nil). Same for types.
--
-- OR (any): the option can pass via ANY child. We may restrict the bucket to a model set
--   ONLY if EVERY child constrains models (then it's the UNION). If even one child is
--   model-agnostic, the OR could fire on any model -> nil (global bucket). Same for types.

local function combineHints(kind, preds, field)
  if kind == 'all' then
    local result = nil
    for _, p in ipairs(preds) do
      local s = p.hints and p.hints[field]
      if s then
        if result == nil then
          result = {}
          for k in pairs(s) do result[k] = true end
        else
          for k in pairs(result) do
            if not s[k] then result[k] = nil end
          end
        end
      end
    end
    return result
  else -- 'any'
    local union = {}
    for _, p in ipairs(preds) do
      local s = p.hints and p.hints[field]
      if not s then return nil end -- one agnostic branch poisons the whole union
      for k in pairs(s) do union[k] = true end
    end
    return next(union) and union or nil
  end
end

function match.all(...)
  local preds = { ... }
  local fn = function(ctx)
    for _, p in ipairs(preds) do
      if not p(ctx) then return false end
    end
    return true
  end
  return pred(fn, {
    models = combineHints('all', preds, 'models'),
    types  = combineHints('all', preds, 'types'),
  })
end

function match.any(...)
  local preds = { ... }
  local fn = function(ctx)
    for _, p in ipairs(preds) do
      if p(ctx) then return true end
    end
    return false
  end
  return pred(fn, {
    models = combineHints('any', preds, 'models'),
    types  = combineHints('any', preds, 'types'),
  })
end

return match
