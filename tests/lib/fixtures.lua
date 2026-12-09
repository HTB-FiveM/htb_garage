-------------------------------------------------------------------------------------------
-- Places, people and vehicles the specs share, and the one place that knows how a client
-- reaches the server (Fixtures.ask): the specs say what a player does and what should happen,
-- not which event or callback carries it, so they stay the same when the transport changes.
-------------------------------------------------------------------------------------------

local World = require("tests.lib.garage_world")
local v3 = World.vector3

local F = {}

-- From Configs/*.lua
F.GARAGE = "Garage_Postcode_584"
F.GARAGE_MENU = v3(288.15, -343.09, 44.92)
F.GARAGE_STORE = v3(272.62, -337.21, 44.92)
F.GARAGE_MENU_ZONE = "htb_garage_Garage_Postcode_584_GarageMenuLocation_cars"
F.GARAGE_STORE_ZONE = "htb_garage_Garage_Postcode_584_DeletePoint_cars"
F.OTHER_GARAGE = "Garage_postcode_381"
F.OTHER_GARAGE_MENU = v3(-324.71, -682.81, 32.95)

F.DOCK = "BoatGarage_Centre"
F.DOCK_MENU = v3(-733.58, -1338.62, 1.5)
F.DOCK_SPAWN = v3(-726.69, -1346.37, 1.0)
F.DOCK_STORE = v3(-740.91, -1361.66, 0.6)
F.DOCK_DRY = { x = -748.96, y = -1360.99, z = 0.7, w = 48.85 }
F.DOCK_MENU_ZONE = "htb_garage_BoatGarage_Centre_GarageMenuLocation_cars"
F.DOCK_STORE_ZONE = "htb_garage_BoatGarage_Centre_DeletePoint_cars"

F.LOT = "LosSantos"
F.LOT_NAME = "Los Santos"
F.LOT_POINT = v3(409.706604, -1623.830322, 29.291950)
F.LOT_SPAWN_1 = { x = 408.846130, y = -1639.157227, z = 28.880903, w = 50.65 }
F.LOT_ZONE = "htb_garage_impound_LosSantos"
F.OTHER_LOT = "PaletoBay"
F.OTHER_LOT_POINT = v3(-214.206589, 6217.846191, 31.487183)
F.OTHER_LOT_ZONE = "htb_garage_impound_PaletoBay"

F.FAR_AWAY = v3(1500.0, 1500.0, 30.0)

-------------------------------------------------------------------------------------------
-- How a client asks the server for something. Every client -> server request goes through
-- here, by what it does; a spec that plays a cheat (calling the server directly with its own
-- arguments) uses F.ask too.
-------------------------------------------------------------------------------------------

-- [what] = the htb_callbacks callback that carries it (the client asks and waits), or for the
-- one-way messages (the client tells the server what it did) the net event
F.REQUESTS = {
	playerLoaded = "htb_garage:getTrackedVehicles",
	setVehicleName = "htb_garage:setVehicleName",
	checkOwnership = "htb_garage:checkOwnership",
	listVehicles = "htb_garage:getGarageVehicles",
	takeOut = "htb_garage:takeOut",
	spawnCancelled = "htb_garage:spawnCancelled",
	startTracking = "htb_garage:startTracking",
	stopTracking = "htb_garage:stopTracking",
	store = "htb_garage:store",
	nearbyPlayers = "htb_garage:getNearbyPlayers",
	transfer = "htb_garage:transfer",
	inspectForImpound = "htb_garage:inspectForImpound",
	impound = "htb_garage:impound",
	impoundRetrieve = "htb_garage:impoundRetrieve",
	returnToOwner = "htb_garage:returnToOwner",
	impoundList = "htb_garage:getImpoundedVehicles",
	releaseList = "htb_garage:getReleaseList",
	release = "htb_garage:release",
}

-- The ones that are one-way net events; everything else is a callback
F.EVENTS = { spawnCancelled = true, startTracking = true, stopTracking = true }

-- htb_callbacks' wire: "htb_callbacks:req:<name>" (requestId, replyResource, n, ...)
local CALLBACK_PREFIX = "htb_callbacks:req:"
local cheatRequestId = 100000

--- A request straight to the server, with whatever arguments (a modified client). For a
-- callback the answer goes back to the player's client like any other (and is ignored there,
-- since its own code didn't ask).
function F.ask(w, player, what, ...)
	local name = assert(F.REQUESTS[what], "no request called " .. tostring(what))
	if F.EVENTS[what] then
		w:clientSends(player, name, ...)
		return
	end
	cheatRequestId = cheatRequestId + 1
	w:clientSends(player, CALLBACK_PREFIX .. name, cheatRequestId, "htb_garage", select("#", ...), ...)
	return { id = cheatRequestId, player = player }
end

--- The server's answer to an F.ask callback request, once settled: nil while there's none, else
-- { status = "ok" | "busy" | "error", values = { n = count, ... } }.
function F.answer(w, request)
	for _, sent in ipairs(w.sent or {}) do
		if sent.name == "htb_callbacks:res:htb_garage" and sent.target == request.player.id and sent.args[1] == request.id then
			local n = sent.args[3] or 0
			local values = { n = n }
			for i = 1, n do
				values[i] = sent.args[3 + i]
			end
			return { status = sent.args[2], values = values }
		end
	end
	return nil
end

--- The first value the server answered an F.ask callback request with (nil: refused).
function F.answered(w, request)
	local a = F.answer(w, request)
	assert(a, "the server never answered")
	assert(a.status == "ok", "the callback failed: " .. tostring(a.status))
	return a.values[1], a.values[2]
end

--- Names of every request the client sent, in order (what the client did, not how).
function F.requestsSent(player)
	local byName = {}
	for what, name in pairs(F.REQUESTS) do
		byName[name] = what
	end
	local list = {}
	for _, sent in ipairs(player.serverEventsSent) do
		local name = sent.name
		if name:sub(1, #CALLBACK_PREFIX) == CALLBACK_PREFIX then
			name = name:sub(#CALLBACK_PREFIX + 1)
		end
		list[#list + 1] = byName[name] or sent.name
	end
	return list
end

function F.sentCount(player, what)
	local n = 0
	for _, name in ipairs(F.requestsSent(player)) do
		if name == what then
			n = n + 1
		end
	end
	return n
end

-------------------------------------------------------------------------------------------
-- A world with the server running
-------------------------------------------------------------------------------------------

function F.world(opts)
	opts = opts or {}
	local w = World.new({ config = opts.config, resources = opts.resources, exports = opts.exports })
	w.modelNames = { [World.joaat("adder")] = "ADDER", [World.joaat("zentorno")] = "ZENTORNO", [World.joaat("dinghy")] = "DINGHY" }
	w.labels = { ADDER = "Adder", ZENTORNO = "Zentorno", DINGHY = "Dinghy" }
	w.modelKinds = { [World.joaat("dinghy")] = "boat" }
	-- Both sides load htb_callbacks first, as the manifests' shared_scripts do
	w.clientFiles = opts.clientFiles or { "@htb_callbacks/import.lua" }
	-- adapter files beside the tests' own (another framework's or store's), picked by opts.config
	w.clientAdapters = opts.clientAdapters
	w:startServer({ files = opts.serverFiles or { "@htb_callbacks/import.lua" }, adapters = opts.serverAdapters })
	return w
end

--- Alice: owns cars, stands at the garage menu, has money.
function F.alice(w, opts)
	opts = opts or {}
	return w:addPlayer({
		name = "Alice",
		identifier = "char1:aaa111",
		coords = opts.coords or F.GARAGE_MENU,
		cash = opts.cash or 0,
		bank = opts.bank or 10000,
		job = opts.job,
	})
end

function F.bob(w, opts)
	opts = opts or {}
	return w:addPlayer({
		name = "Bob",
		identifier = "char1:bbb222",
		coords = opts.coords or F.GARAGE_MENU + v3(2.0, 0.0, 0.0),
		cash = opts.cash or 0,
		bank = opts.bank or 10000,
		job = opts.job,
	})
end

--- Pat the police officer (impound staff and /ImpoundRelease staff).
function F.pat(w, opts)
	opts = opts or {}
	return w:addPlayer({
		name = "Pat",
		identifier = "char1:ppp333",
		coords = opts.coords or F.LOT_POINT,
		job = opts.job or "police",
		bank = opts.bank or 10000,
		extraIdentifiers = opts.extraIdentifiers,
	})
end

--- Open Alice's garage menu and return the vehicles the UI got.
function F.openGarage(w, player, zone)
	w:pressZone(player, zone or F.GARAGE_MENU_ZONE)
	w:settle()
	local msg = w:lastNui(player, "setVehicles")
	return msg and World.json.decode(msg.vehicles) or nil
end

--- The vehicle as the UI holds it (what it posts back to takeOut).
function F.uiVehicle(w, player, plate)
	for _, veh in ipairs(F.openGarage(w, player) or {}) do
		if World.samePlate(veh.plate, plate) then
			return veh
		end
	end
	return nil
end

return F
