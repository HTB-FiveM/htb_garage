-- Load the server-side adapters chosen in Config.lua

local frameworkName
Framework, frameworkName = LoadAdapter("framework", Config.RolePlayFramework or "auto")

-- Where vehicles and impounds are kept: by default the framework's own database tables
-- (Bridge/data/sql.lua with the framework's Bridge/queries)
Data = LoadAdapter("data", Config.Data or frameworkName)

local wantedKeys = Config.VehicleKeys or "auto"

if wantedKeys == "auto" then
	-- A keys resource may be started after this one, so look for it the first time keys
	-- are actually needed rather than now. Falls back to "none" if none is running.
	local resolved
	Keys = setmetatable({}, {
		__index = function(_, fn)
			resolved = resolved or LoadAdapter("keys", "auto", "none")
			return resolved[fn]
		end,
	})
else
	-- A name set explicitly is checked now, so a typo is reported at startup
	Keys = LoadAdapter("keys", wantedKeys)
end
