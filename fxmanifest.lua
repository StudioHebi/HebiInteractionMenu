fx_version 'cerulean'
game 'rdr3'

-- Required acknowledgement for RedM resources (prerelease RedM).
rdr3_warning 'I acknowledge that this is a prerelease build of RedM, and I am aware my resources *will* become incompatible once RedM ships.'

author 'interaction-spike'
description 'SPIKE: predicate-only contextual interaction registration (one API, no subsystems). Throwaway.'
version '0.0.1-spike'

-- Load order matters: match.lua defines the global `match` used by resolver + examples.
shared_scripts {
  'shared/match.lua',
}

client_scripts {
  'client/resolver.lua', -- defines Interaction.register, runs the scan loop, self-menu
  'examples.lua',        -- registers scenarios A-D + test emotes via single API
  'debug/spawn.lua',     -- /spawnTestScene command for validation
}
