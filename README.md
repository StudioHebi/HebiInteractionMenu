# interaction-spike

> **Status: SPIKE / throwaway.** This is not a shippable target script. It exists to
> prove or disprove **one** architectural bet. Everything is marked provisional. Do not
> build features on top of it — read the findings, then design the real thing.

## The bet under test

> Contextual interactions can be modeled as a **single registration API** where every
> option is a `canShow(ctx)` predicate over one well-defined context object — and that
> single primitive subsumes model-matching, specific-entity matching, coordinate
> proximity, and bone anchoring, with **no special-case subsystems** (no "zone system",
> no "prop system", no "entity system").

If that holds, then "a zone" is just `match.near(coords, r)`, "a prop type" is just
`match.model(hash)`, and "this exact entity" is just `match.entity(handle)` — all
combinable with `match.all` / `match.any`. There is nothing else to build.

---

## The `ctx` object — THE contract

Every predicate (`canShow`) and every handler (`onSelect`) receives exactly one table,
`ctx`. This schema **is** the public API. A predicate may read any field; it must not
mutate `ctx`. The resolver builds one `ctx` per raycast hit and reuses it for every
candidate option in that hit.

| field          | type                                   | meaning |
|----------------|----------------------------------------|---------|
| `ctx.entity`   | int (entity handle), `0` if none       | The entity the ray hit. `0` for a pure-coordinate/world hit (terrain, map geometry with no handle). Always check `ctx.entity ~= 0` before entity natives. |
| `ctx.model`    | int (model hash) or `nil`              | `GetEntityModel(ctx.entity)`. `nil` when `ctx.entity == 0`. |
| `ctx.type`     | string: `ped` \| `vehicle` \| `object` \| `player` \| `none` | Coarse class of the hit entity. `none` when there is no entity. `player` is a ped where `IsPedAPlayer` is true. |
| `ctx.coords`   | `vector3`                              | World coordinates of the hit point (ray/world intersection), **not** the entity origin. This is what proximity predicates test against. |
| `ctx.bone`     | int / string / `nil`                   | Bone hit, if known. **See friction note #1 — in practice this is almost always `nil`** because the shape-test does not return a bone. Anchoring does its own bone lookup separately. |
| `ctx.distance` | float                                  | Distance from `ctx.player` origin to `ctx.coords`. |
| `ctx.player`   | int (entity handle)                    | The local player ped (`PlayerPedId()`). |

### Why the hit point and the entity are separate fields

`ctx.coords` is the *ray intersection*, `ctx.entity` is *what owns the surface*. Keeping
both is what lets a single primitive disambiguate two identical map props: they share a
`model` but their hit `coords` differ, so `match.near` separates them (scenario B).

---

## The registration API

One entry point. A resource registers an **option**:

```lua
Interaction.register({
  label   = 'Rob register',                      -- string shown in the debug list
  canShow = match.model('p_cashregister01x'),    -- function(ctx) -> bool   (REQUIRED)
  onSelect= function(ctx) ... end,               -- function(ctx)           (REQUIRED)
  anchor  = { bone = 'tin_strongbox' }           -- optional, see "Anchor" below
})
```

There is deliberately **no** `addToModel`, `addToZone`, `addToEntity`. Those would be
special-case subsystems. Instead selection is *always* a predicate, and the `match.*`
constructors build predicates:

| constructor                       | returns a `canShow` that is true when… |
|-----------------------------------|----------------------------------------|
| `match.model(hashOrName)`         | `ctx.model` equals the given model (string is hashed for you) |
| `match.entity(handle)`            | `ctx.entity` equals this exact handle (and is non-zero) |
| `match.type(t)`                   | `ctx.type == t` |
| `match.near(coords, radius)`      | `#(ctx.coords - coords) <= radius` |
| `match.state(key[, value])`       | statebag `Entity(ctx.entity).state[key]` is set (or `== value`) |
| `match.all(p1, p2, ...)`          | every child predicate is true (logical AND) |
| `match.any(p1, p2, ...)`          | any child predicate is true (logical OR) |

Everything in the validation scenarios is a combination of these. No new vocabulary is
introduced per scenario — that is the whole point.

```lua
-- A. the one register you spawned:
canShow = match.entity(myHandle)

-- B. only the map register near a coord (identical model elsewhere = nothing):
canShow = match.all(match.model('p_cashregister01x'), match.near(vec, 1.5))

-- C. "any register in this town" — a zone is just a predicate:
canShow = match.all(match.model('p_cashregister01x'), match.near(townCenter, 60.0))

-- D. state-driven — calm a horse only when its bond flag is set:
canShow = match.all(match.type('ped'), match.state('bonded', true))
```

### Anchor — a SEPARATE concern

`anchor` decides **where the indicator floats**, never **whether the option applies**.
Selection is `canShow`; placement is `anchor`. They never touch.

```lua
anchor = { bone = 'tin_strongbox' }       -- attach to a skeleton bone if the model has one
anchor = { offset = vec3(0, 0, 0.4) }     -- model-origin + local offset (props w/o skeletons)
-- omitted                                -- fall back to ctx.coords (the raw hit point)
```

Resolution order: `bone` (if the entity has that bone) → `offset` → `ctx.coords`.

---

## Performance model (why this isn't O(entities × options) per frame)

Predicates are **never** run every frame, and **never** run across every nearby entity.
The pipeline is:

1. **Raycast on demand / throttled.** Only when the player holds the scan key, and even
   then at most once per `SCAN_INTERVAL_MS` (default 100 ms). The cached hit is *rendered*
   every frame; the *raycast + predicate eval* is throttled.
2. **Resolve the hit once.** One ray → one entity → one `ctx`.
3. **Bucket before evaluating.** Each registered option is filed at registration time into
   a cheap bucket keyed by `model hash` or `type` (derived from *hints* the `match.*`
   constructors attach — see below). At scan time we gather only:
   `bucketByModel[ctx.model]` ∪ `bucketByType[ctx.type]` ∪ `globalBucket`.
   Only that small candidate set has its `canShow` run.

So the expensive per-option `canShow` runs on a handful of plausibly-relevant options, not
the global registry, and only on a throttled raycast — not per frame, not per entity.

### How bucketing coexists with opaque predicates

`canShow` is just a function — the resolver can't introspect it. So the `match.*`
constructors attach a `.hints` table (`{ models = {...}, types = {...} }`) to the function
they return. `match.all` intersects child hints (AND ⇒ must satisfy every model-constraint),
`match.any` unions them (OR ⇒ but only if *every* branch is model-constrained, else the
option falls through to the global bucket). A hand-written `function(ctx) ... end` has no
hints and lands in the global bucket — correct, just not optimized. **Bucketing is a
performance hint layer that never changes selection semantics:** worst case an option is
over-included and its `canShow` returns false.

---

## Files

| file                  | role |
|-----------------------|------|
| `fxmanifest.lua`      | rdr3 resource manifest |
| `shared/match.lua`    | the `match.*` predicate constructors + hint algebra |
| `client/resolver.lua` | raycast, `ctx` assembly, bucketing, predicate eval, anchor, debug render |
| `examples.lua`        | the validation scenarios A–D |

## How to run

1. Drop the folder into your RedM server `resources/`, `ensure interaction-spike`.
2. In game: **hold Left-Alt** to enter scan mode (raycast from the camera centre). A 3-axis
   debug cross marks the hit point; a text list shows the hit's `model`/`type`/`distance`
   and every option whose `canShow(ctx)` passed.
3. **Press E** to fire the first available option's `onSelect`.
4. The example resource spawns scenario A's register in front of the default spawn and
   prints the coords you should stand the other scenarios up against (see `examples.lua`
   config block — edit the coords to your map location).

---

## What the spike proved / did not prove

> Fill the verdict in after running in-game. The structure below is the deliverable shape.

### Proved (by construction — holds at the code level)
- **One entry point, no subsystems.** `Interaction.register` is the only registration
  surface. Scenarios A–D are written purely as `match.*` combinations; nothing needed a
  bespoke "zone"/"prop"/"entity" code path.
- **Model + coordinate disambiguation of identical props (B & C).** Because `ctx.coords`
  (hit point) is independent of `ctx.model`, two registers of the same model are separated
  by `match.near`. A "zone" reduces to the same `match.near` with a bigger radius.
- **Anchor is orthogonal to selection.** `anchor` is read only by the renderer, never by
  the resolver's filter. Bone-anchored and offset-anchored options select identically.
- **Bucketing preserves semantics.** Hints only ever *widen or narrow which canShow runs*,
  never override its result.

### Friction found (the actual value of the spike — RedM reality vs. the clean model)

1. **`ctx.bone` from a raycast is unreliable.** RedM's shape-test (`StartShapeTestLosProbe`
   / `GetShapeTestResult`) returns the hit *entity* but not the hit *bone*. So `ctx.bone`
   is populated only opportunistically and is usually `nil`. **Consequence:** you cannot
   select *by* bone from a raw ray hit; bone is only usable for *anchoring* (where we do a
   separate `GetEntityBoneIndexByName` + `GetWorldPositionOfEntityBone` against a
   *named* bone the option supplies). This vindicates constraint #4 (anchor ≠ selection)
   for a non-obvious reason: the platform can't give us bone-as-selection cheaply anyway.

2. **Map-placed prop handles are not stable/shared.** Map registers (scenario B) often
   resolve to volatile handles (or `0` when the ray clips world geometry), and the same
   model appears many times. `match.entity` is therefore only viable for entities **you**
   spawned and hold the handle to (scenario A). For map props you *must* fall back to
   `model + near` (B/C). This is exactly why the contract exposes both `entity` and
   `coords` — neither alone covers both cases.

3. **Native verification.** Every native used is RDR3/RedM, listed in
   `client/resolver.lua` with its purpose. Provisional/uncertain ones are flagged `TODO`
   inline (notably the exact shape-test variant and the debug-draw natives — RedM lacks a
   convenient `DrawSphere`, so the marker is drawn from `DrawLine` axes).

4. **Model names are provisional.** `p_cashregister01x` is a placeholder RDR2 prop name —
   verify against your asset set and swap in `examples.lua`.

### Not proved here (out of scope / next spike)
- Real NUI/radial UI (only debug text + a line-cross marker; see the `TODO: NUI seam` in
  `client/resolver.lua`).
- Multi-hit / multiple options arbitration UX (we just list and fire the first).
- Performance at scale (bucketing is implemented and reasoned about, but not benchmarked
  with thousands of registered options).
- Networked/entity-ownership correctness for the statebag scenario beyond a local set.

## TODO seams (where the real script would grow)
- `TODO: NUI seam` in `resolver.lua` — replace `drawDebug` with an ACE3-style radial.
- `TODO: bone-from-ray` — if a future RedM native exposes the hit bone, populate
  `ctx.bone` and revisit whether bone-as-selection becomes viable.
- Server stub — none needed for A–D; statebag scenario D sets state locally.
