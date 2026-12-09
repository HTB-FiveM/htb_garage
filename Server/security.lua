-------------------------------------------------------------------------------------------
-- Server side guards for every request this resource takes from clients.
--
-- Clients can never be trusted: cheat menus run inside the resource's own client Lua
-- and can call TriggerServerEvent with any arguments. A shared secret sent by the client
-- doesn't help, because anything the client knows a cheater can read. So every request is:
--   * registered through Security.RegisterCallback (a question the client waits on, carried
--     by htb_callbacks) or Security.RegisterNetEvent (a one-way message), which both reject
--     non-player sources, rate limit each player and type check the arguments, and
--   * validated inside its handler against server owned state (database, config, and
--     the real entities via OneSync).
--
-- Anything that looks like tampering is reported through Security.Flag, which fires the
-- server-only event "htb_garage:server:suspiciousActivity" so server owners can connect
-- their own anticheat, ban system or Discord logging:
--
--   AddEventHandler("htb_garage:server:suspiciousActivity", function(playerId, eventName, reason)
--       -- ban / log / notify staff
--   end)
--
-- Never RegisterNetEvent that event name, or clients will be able to fake reports.
-------------------------------------------------------------------------------------------

Security = {}

local settings = Config.Security or {}
local lastCallTimes = {} -- [playerId][eventName] = GetGameTimer()

local function isValidPlayer(playerId)
	playerId = tonumber(playerId)
	return playerId ~= nil and playerId > 0 and GetPlayerName(playerId) ~= nil
end

Security.IsValidPlayer = isValidPlayer

--- Report a request that could only come from a modified client.
function Security.Flag(playerId, eventName, reason)
	local name = GetPlayerName(playerId) or "unknown"
	print(
		("^3[htb_garage] Suspicious call to '%s' from %s (id %s): %s^0"):format(
			eventName,
			name,
			tostring(playerId),
			reason
		)
	)

	TriggerEvent(Ev("server:suspiciousActivity"), playerId, eventName, reason)

	if settings.KickOnSuspicious and isValidPlayer(playerId) then
		DropPlayer(playerId, settings.KickMessage or "Kicked for suspicious activity")
	end
end

--- Type check a value against a spec such as "string", "number", "table" or "string?" (optional).
local function matchesType(value, spec)
	local optional = spec:sub(-1) == "?"
	local expected = optional and spec:sub(1, -2) or spec

	if value == nil then
		return optional
	end

	return type(value) == expected
end

--- The checks every client request passes before its handler runs: a real player, not too
-- often (per player, per request), arguments of the declared types. Returns false to drop it.
local function admit(playerId, requestName, argSpecs, cooldownMs, args)
	-- Requests must come from a connected player. Anything else (e.g. source 0 from a
	-- server TriggerEvent) is refused: server code should use the exports.
	if not isValidPlayer(playerId) then
		return false
	end

	-- Rate limit before anything else so spam (valid or not) is dropped cheaply.
	-- Legitimate clients never call this fast.
	local now = GetGameTimer()
	local calls = lastCallTimes[playerId]
	if not calls then
		calls = {}
		lastCallTimes[playerId] = calls
	end
	if calls[requestName] and (now - calls[requestName]) < cooldownMs then
		return false
	end
	calls[requestName] = now

	for i, spec in ipairs(argSpecs) do
		if not matchesType(args[i], spec) then
			Security.Flag(playerId, requestName, ("argument %d should be %s but was %s"):format(i, spec, type(args[i])))
			return false
		end
	end
	return true
end

local function options(opts)
	opts = opts or {}
	return opts.args or {}, opts.cooldownMs or settings.DefaultCooldownMs or 250
end

--- Register a one-way network event (the client tells the server something and expects no
-- answer) that only real players can call.
-- @param name string  without the resource: "startTracking" registers "htb_garage:startTracking"
-- @param opts table|nil  { args = { "string", "number?" }, cooldownMs = 500 }
-- @param handler function(playerId, ...)  receives the validated caller as its first argument
function Security.RegisterNetEvent(name, opts, handler)
	local argSpecs, cooldownMs = options(opts)
	local eventName = Ev(name)

	RegisterNetEvent(eventName, function(...)
		-- Capture source straight away: it is reset after the handler yields
		local playerId = tonumber(source)
		local args = table.pack(...)
		if admit(playerId, eventName, argSpecs, cooldownMs, args) then
			handler(playerId, table.unpack(args, 1, args.n))
		end
	end)
end

--- Register a callback (htb_callbacks): the client asks and waits for what the handler
-- returns. A request that fails the checks gets no values back (nil on the client), straight
-- away, so the client never waits for an answer that isn't coming.
-- @param name string  without the resource: "takeOut" registers "htb_garage:takeOut", which the
--   client asks with Callbacks.Await(Ev("takeOut"), ...)
-- @param opts table|nil  { args = { "string", "number?" }, cooldownMs = 500 }
-- @param handler function(playerId, ...) -> the answer
function Security.RegisterCallback(name, opts, handler)
	local argSpecs, cooldownMs = options(opts)
	local requestName = Ev(name)

	Callbacks.Register(requestName, function(playerId, ...)
		local args = table.pack(...)
		if not admit(playerId, requestName, argSpecs, cooldownMs, args) then
			return
		end
		return handler(playerId, table.unpack(args, 1, args.n))
	end)
end

--- Describe a server command for the chat's suggestions (help text and arguments), for every
-- player who may run it: the standard chat resource shows these as the player types.
-- @param name string  without the slash
-- @param help string
-- @param params table|nil  { { name = "hour", help = "0-23" }, ... }
local described = {}

local function suggestTo(playerId, entry)
	if not entry.restricted or IsPlayerAceAllowed(playerId, "command." .. entry.name) then
		TriggerClientEvent("chat:addSuggestion", playerId, "/" .. entry.name, entry.help, entry.params)
	end
end

function Security.DescribeCommand(name, help, params, restricted)
	local entry = { name = name, help = help, params = params or {}, restricted = restricted == true }
	described[#described + 1] = entry
	for _, id in ipairs(GetPlayers()) do
		suggestTo(tonumber(id), entry)
	end
end

AddEventHandler("playerJoining", function()
	local playerId = tonumber(source)
	for _, entry in ipairs(described) do
		suggestTo(playerId, entry)
	end
end)

AddEventHandler("playerDropped", function()
	lastCallTimes[tonumber(source)] = nil
end)

-------------------------------------------------------------------------------------------
-- Validation helpers
-------------------------------------------------------------------------------------------

--- Trim and length limit a string. Returns nil if it isn't a string.
function Security.CleanString(value, maxLength)
	if type(value) ~= "string" then
		return nil
	end
	value = trim(value)
	if maxLength and #value > maxLength then
		value = value:sub(1, maxLength)
	end
	return value
end

--- Normalise a plate for comparisons (plates are padded with spaces in game).
function Security.NormalisePlate(plate)
	if type(plate) ~= "string" then
		return nil
	end
	return trim(plate):upper()
end

--- Model hashes can come back signed or unsigned depending on where they were read.
function Security.NormaliseHash(hash)
	hash = tonumber(hash)
	if not hash then
		return nil
	end
	return math.floor(hash) % 4294967296
end

local function toVector3(pos)
	if type(pos) == "vector3" or type(pos) == "vector4" then
		return vector3(pos.x, pos.y, pos.z)
	end
	return vector3(pos.x + 0.0, pos.y + 0.0, pos.z + 0.0)
end

--- Distance from a player's ped to a position (server side, needs OneSync).
function Security.DistanceToPlayer(playerId, pos)
	local ped = GetPlayerPed(playerId)
	if not ped or ped == 0 then
		return math.huge
	end
	return #(GetEntityCoords(ped) - toVector3(pos))
end

function Security.IsPlayerNear(playerId, pos, maxDistance)
	local distance = Security.DistanceToPlayer(playerId, pos)
	if distance <= maxDistance then
		return true
	end

	-- Say why, so a server problem is easy to tell from a cheater
	local ped = GetPlayerPed(playerId)
	if not ped or ped == 0 then
		print(("^3[htb_garage] The server can't see player %s's character. Is OneSync on?^0"):format(playerId))
	else
		local at = GetEntityCoords(ped)
		local target = toVector3(pos)
		print(
			(
				"^3[htb_garage] Player %s is %.1fm from (%.1f, %.1f, %.1f), limit %.1fm. Server sees them at (%.1f, %.1f, %.1f)."
				.. " If they're really there, their position isn't reaching the server (e.g. after noclip): reconnecting fixes it.^0"
			):format(playerId, distance, target.x, target.y, target.z, maxDistance, at.x, at.y, at.z)
		)
	end
	return false
end

--- Resolve a network id sent by a client to a vehicle entity that really exists.
-- Waits briefly because a freshly created entity can arrive just after the event.
function Security.GetVehicleFromNetId(networkId, waitMs)
	networkId = tonumber(networkId)
	if not networkId then
		return nil
	end

	local waited = 0
	local timeout = waitMs or 0
	while true do
		local entity = NetworkGetEntityFromNetworkId(networkId)
		if entity and entity ~= 0 and DoesEntityExist(entity) then
			if GetEntityType(entity) == 2 then
				return entity
			end
			return nil
		end

		if waited >= timeout then
			return nil
		end
		Citizen.Wait(100)
		waited = waited + 100
	end
end

--- Find a vehicle in the world with the given plate (server side scan, needs OneSync).
function Security.FindVehicleByPlate(plate)
	local wanted = Security.NormalisePlate(plate)
	if not wanted then
		return nil
	end

	for _, vehicle in ipairs(GetAllVehicles()) do
		if DoesEntityExist(vehicle) and Security.NormalisePlate(GetVehicleNumberPlateText(vehicle)) == wanted then
			return vehicle
		end
	end
	return nil
end

--- The player id driving a ped, or nil.
function Security.GetPlayerFromPed(ped)
	if not ped or ped == 0 then
		return nil
	end
	for _, id in ipairs(GetPlayers()) do
		if GetPlayerPed(id) == ped then
			return tonumber(id)
		end
	end
	return nil
end

--- All player ids sitting in a vehicle.
function Security.GetPlayersInVehicle(vehicle)
	local players = {}
	for seat = -1, 15 do
		local playerId = Security.GetPlayerFromPed(GetPedInVehicleSeat(vehicle, seat))
		if playerId then
			table.insert(players, playerId)
		end
	end
	return players
end

-------------------------------------------------------------------------------------------
-- Simple per key locks so two requests can't act on the same vehicle at the same time
-------------------------------------------------------------------------------------------
local locks = {}

--- Run fn while holding a lock for key, and return what fn returns. Returns nothing when the
-- key is already locked (another request is acting on the same vehicle) or fn fails.
function Security.WithLock(key, fn)
	if locks[key] then
		return
	end
	locks[key] = true
	local results = table.pack(pcall(fn))
	locks[key] = nil
	if not results[1] then
		print(("^1[htb_garage] Error while handling %s: %s^0"):format(tostring(key), tostring(results[2])))
		return
	end
	return table.unpack(results, 2, results.n)
end
