local function GetVehicleInFront(distance)
	local ped = PlayerPedId()
	local src = GetEntityCoords(ped)
	local aim = src + GetEntityForwardVector(ped) * (distance or 6.0)

	-- flag = 2 → vehicles only (no peds)
	local rayHandle = StartShapeTestRay(
		src.x,
		src.y,
		src.z,
		aim.x,
		aim.y,
		aim.z,
		eTraceFlags.IntersectVehicles,
		ped, -- ignore yourself
		eTraceOptionFlags.None
	)

	local _, hit, _, _, ent = GetShapeTestResult(rayHandle)
	if hit == 1 and DoesEntityExist(ent) and IsEntityAVehicle(ent) then
		return ent
	end

	return nil
end

local function GetVehicleInFrontCone(maxDist, fovDegrees)
	local ped = PlayerPedId()
	local pCoords = GetEntityCoords(ped)
	local forward = GetEntityForwardVector(ped)
	local cosThresh = math.cos(math.rad(fovDegrees * 0.5))
	local bestVeh, bestDist = nil, maxDist + 1

	-- grab *all* vehicles currently spawned
	for _, veh in ipairs(GetGamePool("CVehicle")) do
		-- don’t hit the one you’re in:
		if veh ~= GetVehiclePedIsIn(ped, false) then
			local vCoords = GetEntityCoords(veh)
			local offset = vCoords - pCoords
			local dist = #offset
			if dist <= maxDist then
				-- normalize and dot
				local dir = offset / dist
				if (forward.x * dir.x + forward.y * dir.y + forward.z * dir.z) >= cosThresh then
					-- vehicle is within your cone
					if dist < bestDist then
						bestDist = dist
						bestVeh = veh
					end
				end
			end
		end
	end

	return bestVeh
end

function OpenImpoundUI(plate, impounds)
	local messageData = {
		type = "setupImpoundStoreVehicle",
		vehiclePlate = plate,
		availableImpounds = impounds,
		timePeriods = Config.ImpoundTimePeriods,
		retrievePrice = Config.ImpoundDefaultRetrievePrice,
	}
	SendNUIMessage(messageData)

	ToggleGUI(true, "enableImpound", "/impound")
end

RegisterCommand("impound", function()
	local veh = GetVehicleInFrontCone(5.0, 90)

	if veh == nil or not NetworkGetEntityIsNetworked(veh) then
		Notify.send(_U("no_vehicles_nearby"))
		return
	end

	-- Send the network id so the server can check the real vehicle (plate, distance)
	local form = Callbacks.Await("htb_garage:inspectForImpound", NetworkGetNetworkIdFromEntity(veh))
	if type(form) ~= "table" then
		return -- refused: the server has said why
	end

	local impounds = {}
	for _, imp in ipairs(form.impounds) do -- keep the server's order (by name)
		table.insert(impounds, {
			id = imp.impoundId,
			displayName = imp.displayName,
		})
	end

	OpenImpoundUI(form.plate, impounds)
end, false)
TriggerEvent("chat:addSuggestion", "/impound", "Impound the vehicle in front of you (impound staff)")

-- The form's Send. The form stays open when the server refuses (it says why).
RegisterNUICallback("impoundStore", function(impoundData, cb)
	local message = Callbacks.Await("htb_garage:impound", impoundData)
	if message then
		-- The server has already removed the vehicle from the world
		ToggleGUI(false)
		Notify.send(message)
	end

	cb({ impounded = message ~= nil })
end)

-- At an impound lot: list the player's impounded vehicles. Call it from a thread.
function FetchImpoundedPlayerVehicles(impoundName)
	local impoundedPlayerVehicles = Callbacks.Await("htb_garage:getImpoundedVehicles", impoundName)
	if type(impoundedPlayerVehicles) ~= "table" then
		return -- refused (or no answer)
	end
	Zones.Log("server sent impounded vehicles")
	if #impoundedPlayerVehicles < 1 then
		Notify.send(_U("no_vehicles_impounded"))
		return
	end

	for _, veh in pairs(impoundedPlayerVehicles) do
		veh.spawnName = GetDisplayNameFromVehicleModel(veh.model)
	end

	OpenImpoundRetrieveUI(impoundedPlayerVehicles, "/retrieve")
end

function OpenImpoundRetrieveUI(impoundedPlayerVehicles, route)
	-- {
	-- 	type: string;
	-- 	plate: string;
	-- 	displayName: string;
	-- 	modelName: string;
	-- 	spawnName: string;
	-- 	import: boolean;
	-- 	price: number;
	-- 	timeLeft: number;
	-- 	impoundId: number;
	--   }
	local messageData = {
		type = "setupImpoundRetrieveVehicle",
		vehicles = impoundedPlayerVehicles,
	}
	SendNUIMessage(messageData)

	ToggleGUI(true, "enableImpound", route)
end

-- Pay for retrieve: the server checks and charges, then hands back the vehicle and the
-- (configured) spot to spawn it at. Answers whether it was retrieved.
RegisterNUICallback("impoundRetrieve", function(vehicle, cb)
	local lot = type(vehicle) == "table" and Config.Impounds[vehicle.impoundId]
	local spawnPoint = lot and DetermineImpoundRetrieveSpawnLocation(lot.SpawnPoints)
	if spawnPoint == nil then
		Notify.send(_U("spawn_point_occupied"))
		cb({ retrieved = false })
		return
	end

	local row, spawn = Callbacks.Await("htb_garage:impoundRetrieve", vehicle, spawnPoint)
	if row then
		DoTheSpawn(row.vehicle, spawn, false)
		Notify.send(_U("impound_vehicle_released"))
		ToggleGUI(false)
	end

	cb({ retrieved = row ~= nil })
end)

-- Staff return a vehicle to its owner without the fee (the server checks who may)
RegisterNUICallback("returnToOwner", function(data, cb)
	local message = nil
	if type(data) == "table" and type(data.vehicle) == "table" then
		message = Callbacks.Await("htb_garage:returnToOwner", data.vehicle)
	end
	if message then
		Notify.send(message)
		ToggleGUI(false)
	end

	cb({ returned = message ~= nil })
end)

----------------------------------------------------------------------------------------------------
-- /ImpoundRelease: staff (Config.AllowedImpoundReleaseJobs) search every held vehicle and
-- release it to a parking spot at the impound it's held at. The server checks the job.

RegisterCommand("ImpoundRelease", function()
	local vehicles = Callbacks.Await("htb_garage:getReleaseList")
	if type(vehicles) ~= "table" then
		return -- refused: the server has said why
	end
	if #vehicles < 1 then
		Notify.send(_U("impound_release_none"))
		return
	end

	for _, veh in ipairs(vehicles) do
		veh.spawnName = GetDisplayNameFromVehicleModel(veh.model)
		veh.modelName = GetLabelText(veh.spawnName)
	end

	SendNUIMessage({
		type = "setupImpoundReleaseVehicle",
		vehicles = vehicles,
	})
	ToggleGUI(true, "enableImpound", "/impoundRelease")
end, false)
TriggerEvent("chat:addSuggestion", "/ImpoundRelease", "Find and release an impounded vehicle (impound release staff)")

-- The kind of entity the server must create for a model
local function serverVehicleType(model)
	if IsThisModelABoat(model) or IsThisModelAJetski(model) then
		return "boat"
	elseif IsThisModelAHeli(model) then
		return "heli"
	elseif IsThisModelAPlane(model) then
		return "plane"
	elseif IsThisModelABike(model) or IsThisModelABicycle(model) then
		return "bike"
	elseif IsThisModelATrain(model) then
		return "train"
	elseif GetVehicleClassFromName(model) == 14 then
		return "boat" -- submersibles are class 14 too, close enough for spawning
	end
	return "automobile"
end

-- Answers released = true once the server has parked the vehicle; the list stays open so
-- several can be released, and the UI drops this one from it
RegisterNUICallback("impoundRelease", function(vehicle, cb)
	local plate = nil
	if type(vehicle) == "table" and type(vehicle.plate) == "string" and vehicle.model then
		plate = Callbacks.Await("htb_garage:release", vehicle.plate, serverVehicleType(vehicle.model))
	end
	cb({ released = plate ~= nil })
end)

-- A released vehicle is created by the server, which can't apply mods, colours or damage.
-- Whichever client owns it does that once, then clears the state.
AddStateBagChangeHandler("htb_garage:props", nil, function(bagName, _, props)
	if type(props) ~= "table" then
		return
	end
	local entity = GetEntityFromStateBagName(bagName)
	local waited = 0
	while entity == 0 and waited < 5000 do
		Wait(100)
		waited = waited + 100
		entity = GetEntityFromStateBagName(bagName)
	end
	-- The server hands it to a nearby player straight after it appears
	waited = 0
	while entity ~= 0 and not NetworkHasControlOfEntity(entity) and waited < 5000 do
		Wait(100)
		waited = waited + 100
	end
	if entity == 0 or not DoesEntityExist(entity) or not NetworkHasControlOfEntity(entity) then
		return -- not ours; the owner applies them
	end

	SetVehicleProperties(entity, props)
	SetVehicleDoorsLocked(entity, 2)
	Entity(entity).state:set("htb_garage:props", nil, true)
end)
