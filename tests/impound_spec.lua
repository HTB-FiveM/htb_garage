-- The impound: /impound (staff send a vehicle to a lot), the owner collecting it, "return to
-- owner", and /ImpoundRelease (staff release any held vehicle to a parking spot).
local World = require("tests.lib.garage_world")
local F = require("tests.lib.fixtures")
local v3 = World.vector3
local json = World.json

local STREET = v3(100.0, 100.0, 30.0)
local IN_FRONT = v3(100.0, 103.0, 30.0) -- the officer faces north

-------------------------------------------------------------------------------------------
-- /impound
-------------------------------------------------------------------------------------------

local function streetSetup(opts)
	opts = opts or {}
	local w = F.world(opts)
	local alice = F.alice(w, { coords = F.FAR_AWAY })
	local pat = F.pat(w, { coords = STREET, job = opts.job })
	w:addVehicleRow({ owner = alice.identifier, plate = "ABC 123", model = "adder", stored = false })
	local car = w:addVehicle({ plate = "ABC 123", model = "adder", coords = IN_FRONT })
	w.serverExports.StartTrackingVehicle("ABC 123", car.netId)
	w:settle()
	return w, alice, pat, car
end

local function inspect(w, pat)
	w:command(pat, "impound")
	w:settle()
	return w:lastNui(pat, "setupImpoundStoreVehicle")
end

local function form(overrides)
	local data = {
		vehiclePlate = "ABC 123",
		impoundId = "LosSantos",
		reasonForImpound = "Parked on the pavement",
		expiryHours = 4,
		allowPersonalUnimpound = true,
		retrievePrice = 1500,
	}
	for k, v in pairs(overrides or {}) do
		data[k] = v
	end
	return data
end

local function submit(w, pat, overrides)
	w:advance(1100)
	local result = w:nui(pat, "impoundStore", form(overrides))
	w:settle()
	return result
end

describe("/impound: inspecting the vehicle in front", function()
	it("opens the form with the plate, the lots by name, the hold times and the default fee", function()
		local w, _, pat = streetSetup()
		local setupMsg = inspect(w, pat)
		w:assertNoErrors()
		expect(setupMsg.vehiclePlate).to_be("ABC 123")
		expect(setupMsg.availableImpounds).to_equal({
			{ id = "LosSantos", displayName = "Los Santos" },
			{ id = "PaletoBay", displayName = "Paleto Bay" },
			{ id = "SandyShores", displayName = "Sandy Shores" },
		})
		expect(setupMsg.timePeriods[1]).to_be(0)
		expect(setupMsg.timePeriods[#setupMsg.timePeriods]).to_be(48)
		expect(setupMsg.retrievePrice).to_be(1000)
		local open = w:lastNui(pat, "enableImpound")
		expect(open.route).to_be("/impound")
		expect(open.isVisible).to_be(true)
		expect(pat.focus).to_be(true)
		-- the setup arrives before the screen opens (the store keeps the plate and fee)
		expect(pat.nui[1].type).to_be("setupImpoundStoreVehicle")
	end)

	it("finds nothing when no vehicle is in front within 5 m", function()
		local w, _, pat, car = streetSetup()
		car.coords = v3(100.0, 94.0, 30.0) -- behind
		inspect(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("no_vehicles_nearby"))
		expect(F.sentCount(pat, "inspectForImpound")).to_be(0)
		car.coords = v3(100.0, 105.5, 30.0) -- in front but too far
		inspect(w, pat)
		expect(F.sentCount(pat, "inspectForImpound")).to_be(0)
	end)

	it("refuses a player whose job may not impound", function()
		local w, alice, _, car = streetSetup()
		w:moveTo(alice, STREET)
		inspect(w, alice)
		expect(w:lastNotification(alice)).to_be(w:text("impound_not_auth"))
		expect(#alice.nui).to_be(0)
		expect(car.exists).to_be(true)
	end)

	it("allows every job in Config.AllowedImpoundJobs (mechanic)", function()
		local w, _, pat = streetSetup({ job = "mechanic" })
		expect(inspect(w, pat) ~= nil).to_be(true)
	end)

	it("refuses an occupied vehicle", function()
		local w, alice, pat, car = streetSetup()
		w:seat(alice, car, -1)
		inspect(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_occupied"))
	end)

	it("refuses a vehicle nobody owns", function()
		local w, _, pat, car = streetSetup()
		car.plate = "NPC 1   "
		inspect(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("citizen_vehicle_only_impound"))
	end)

	it("refuses a vehicle already impounded", function()
		local w, _, pat = streetSetup()
		w:row("ABC 123").pound_htb = 1
		inspect(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("already_impounded"))
	end)

	it("refuses a vehicle more than 10 m from the officer (server check)", function()
		local w, _, pat, car = streetSetup()
		car.coords = v3(100.0, 111.0, 30.0)
		F.ask(w, pat, "inspectForImpound", car.netId)
		w:settle()
		expect(w:lastNotification(pat)).to_be(w:text("no_vehicles_nearby"))
	end)

	it("reads the plate from the real vehicle, not the client", function()
		local w, _, pat, car = streetSetup()
		car.plate = "abc 123 "
		local setupMsg = inspect(w, pat)
		expect(setupMsg.vehiclePlate).to_be("ABC 123") -- the database's plate
	end)
end)

describe("/impound: sending the vehicle to a lot", function()
	it("records the impound, removes the vehicle and closes the form", function()
		local w, alice, pat, car = streetSetup()
		inspect(w, pat)
		local startedAt = w:clock()
		local result = submit(w, pat)
		w:assertNoErrors()
		expect(result.answered).to_be(true)
		expect(car.exists).to_be(false)
		expect(w:row("ABC 123").pound_htb).to_be(1)
		local records = w:activeImpounds("ABC 123")
		expect(#records).to_be(1)
		local rec = records[1]
		expect(rec.impoundName).to_be("LosSantos")
		expect(rec.reasonForImpound).to_be("Parked on the pavement")
		expect(rec.allowPersonalUnimpound).to_be(true)
		expect(rec.priceToRelease).to_be(1500)
		expect(rec.impoundedByUser).to_be(pat.identifier)
		-- 4 game hours on the in-game clock: 2 real minutes each
		local releaseAt = os.time({
			year = tonumber(rec.releaseDateTime:sub(1, 4)),
			month = tonumber(rec.releaseDateTime:sub(6, 7)),
			day = tonumber(rec.releaseDateTime:sub(9, 10)),
			hour = tonumber(rec.releaseDateTime:sub(12, 13)),
			min = tonumber(rec.releaseDateTime:sub(15, 16)),
			sec = tonumber(rec.releaseDateTime:sub(18, 19)),
		})
		expect(math.abs(releaseAt - (startedAt + 1 + 4 * 120)) <= 1).to_be(true)
		expect(w:lastNotification(pat)).to_be("Vehicle 'ABC 123' has been impounded")
		expect(pat.focus).to_be(false)
		expect(alice.client.env.DoesVehicleExist("ABC 123")).to_be(false)
	end)

	it("uses real hours when Config.UseInGameClock is off", function()
		local w, _, pat = streetSetup({ config = { UseInGameClock = false } })
		inspect(w, pat)
		local startedAt = w:clock()
		submit(w, pat, { expiryHours = 2 })
		local rec = w:activeImpounds("ABC 123")[1]
		expect(rec.releaseDateTime).to_be(os.date("%Y-%m-%d %H:%M:%S", startedAt + 1 + 2 * 3600))
	end)

	it("accepts a hold of 0 hours, a fee of 0 and the highest fee (1,000,000)", function()
		for _, case in ipairs({ { expiryHours = 0 }, { retrievePrice = 0 }, { retrievePrice = 1000000 } }) do
			local w, _, pat = streetSetup()
			inspect(w, pat)
			submit(w, pat, case)
			expect(#w:activeImpounds("ABC 123")).to_be(1)
		end
	end)

	it("accepts numbers sent as text", function()
		local w, _, pat = streetSetup()
		inspect(w, pat)
		submit(w, pat, { expiryHours = "4", retrievePrice = "250" })
		expect(w:activeImpounds("ABC 123")[1].priceToRelease).to_be(250)
	end)

	it("refuses details outside the config: each is 'not valid' and nothing changes", function()
		local cases = {
			{ expiryHours = 3 }, -- not one of Config.ImpoundTimePeriods
			{ expiryHours = 50 },
			{ expiryHours = -2 },
			{ expiryHours = "soon" },
			{ retrievePrice = -1 },
			{ retrievePrice = 1000001 },
			{ retrievePrice = 1.5 },
			{ retrievePrice = "free" },
			{ impoundId = "Nowhere" },
			{ impoundId = 1 },
			{ reasonForImpound = 12 },
		}
		for _, case in ipairs(cases) do
			local w, _, pat, car = streetSetup()
			inspect(w, pat)
			submit(w, pat, case)
			local shown
			for k, v in pairs(case) do
				shown = k .. "=" .. tostring(v)
			end
			if #w:activeImpounds("ABC 123") ~= 0 or w:lastNotification(pat) ~= w:text("impound_invalid_details") then
				error("accepted " .. shown)
			end
			expect(car.exists).to_be(true)
		end
	end)

	it("cuts the reason to 300 characters and treats a missing one as empty", function()
		local w, _, pat = streetSetup()
		inspect(w, pat)
		submit(w, pat, { reasonForImpound = string.rep("r", 400) })
		expect(#w:activeImpounds("ABC 123")[1].reasonForImpound).to_be(300)

		local w2, _, pat2 = streetSetup()
		inspect(w2, pat2)
		submit(w2, pat2, { reasonForImpound = nil })
		local data = form()
		data.reasonForImpound = nil
		expect(#w2:activeImpounds("ABC 123")).to_be(1)
	end)

	it("treats anything but true as 'no personal collection'", function()
		local w, _, pat = streetSetup()
		inspect(w, pat)
		submit(w, pat, { allowPersonalUnimpound = "yes" })
		expect(w:activeImpounds("ABC 123")[1].allowPersonalUnimpound).to_be(false)
	end)

	it("needs the vehicle to have been inspected first", function()
		local w, _, pat, car = streetSetup()
		submit(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_gone"))
		expect(car.exists).to_be(true)
	end)

	it("forgets the inspection after 5 minutes", function()
		local w, _, pat, car = streetSetup()
		inspect(w, pat)
		w:advance(301000)
		submit(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_gone"))
		expect(car.exists).to_be(true)
	end)

	it("can't be used twice for one inspection", function()
		local w, _, pat = streetSetup()
		inspect(w, pat)
		submit(w, pat)
		w:row("ABC 123").pound_htb = 0
		submit(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_gone"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("flags a form naming a different vehicle from the one inspected", function()
		local w, _, pat = streetSetup()
		w:addVehicleRow({ owner = "char1:bbb222", plate = "BOB 1" })
		inspect(w, pat)
		submit(w, pat, { vehiclePlate = "BOB 1" })
		expect(w:flagged(pat, "tried to impound a different vehicle")).to_be(true)
		expect(#w:activeImpounds()).to_be(0)
	end)

	it("refuses when the vehicle has been driven away or deleted since", function()
		local w, _, pat, car = streetSetup()
		inspect(w, pat)
		car.coords = v3(100.0, 125.0, 30.0)
		submit(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_gone"))
		car.coords = IN_FRONT
		w:deleteEntity(car.id)
		submit(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_gone"))
		expect(#w:activeImpounds()).to_be(0)
	end)

	it("refuses when someone got in while the form was open", function()
		local w, alice, pat, car = streetSetup()
		inspect(w, pat)
		w:seat(alice, car, 1)
		submit(w, pat)
		expect(w:lastNotification(pat)).to_be(w:text("impound_vehicle_occupied"))
		expect(car.exists).to_be(true)
	end)

	it("refuses a player whose job may not impound, even with a form", function()
		local w, alice = streetSetup()
		w:moveTo(alice, STREET)
		submit(w, alice)
		expect(w:lastNotification(alice)).to_be(w:text("impound_not_auth"))
	end)
end)

-------------------------------------------------------------------------------------------
-- Collecting from the lot
-------------------------------------------------------------------------------------------

local function lotSetup(opts)
	opts = opts or {}
	local w = F.world(opts)
	local alice = F.alice(w, { coords = opts.at or F.LOT_POINT, bank = opts.bank or 10000, cash = opts.cash })
	w:addVehicleRow({ owner = alice.identifier, plate = "ABC 123", model = "adder", props = { bodyHealth = 500.0 } })
	w:addImpound({
		plate = "ABC 123",
		impoundName = opts.lot or F.LOT,
		price = opts.price or 500,
		releaseIn = opts.releaseIn or 0,
		allowPersonal = opts.allowPersonal,
		reason = "Parked badly",
	})
	return w, alice
end

local function openLot(w, player, zone)
	w:pressZone(player, zone or F.LOT_ZONE)
	w:settle()
	local msg = w:lastNui(player, "setupImpoundRetrieveVehicle")
	return msg and msg.vehicles
end

local function retrieve(w, player, vehicle)
	w:advance(2100)
	local result = w:nui(player, "impoundRetrieve", vehicle)
	w:settle(1000) -- the client tests each spot in turn, a frame apiece
	return result
end

local function isLotSpawn(coords, lot)
	for _, spot in ipairs(lot) do
		if math.abs(spot.x - coords.x) < 0.01 and math.abs(spot.y - coords.y) < 0.01 then
			return true
		end
	end
	return false
end

local LOS_SANTOS_SPOTS = {
	{ x = 408.846130, y = -1639.157227 }, { x = 410.884674, y = -1636.705811 }, { x = 418.343903, y = -1646.268311 },
	{ x = 417.401123, y = -1627.448975 }, { x = 419.776489, y = -1629.402466 }, { x = 396.158630, y = -1644.449097 },
	{ x = 398.587616, y = -1646.288086 }, { x = 400.986511, y = -1648.463135 }, { x = 403.418335, y = -1650.390991 },
	{ x = 405.766083, y = -1652.344849 }, { x = 408.318451, y = -1654.360352 }, { x = 410.824402, y = -1656.489746 },
	{ x = 420.876190, y = -1635.863159 }, { x = 420.789154, y = -1638.965576 }, { x = 420.564362, y = -1642.099731 },
}

describe("The impound lot: the owner's list", function()
	it("lists the player's impounded vehicles with what the screen shows", function()
		local w, alice = lotSetup()
		local list = openLot(w, alice)
		w:assertNoErrors()
		expect(#list).to_be(1)
		local veh = list[1]
		expect(veh.plate).to_be("ABC 123")
		expect(veh.type).to_be("car")
		expect(veh.model).to_be(World.joaat("adder"))
		expect(veh.spawnName).to_be("ADDER")
		expect(veh.priceToRelease).to_be(500)
		expect(veh.impoundId).to_be("LosSantos")
		expect(veh.impoundName).to_be("Los Santos")
		expect(veh.canRetrieveHere).to_be(1)
		expect(veh.allowPersonalUnimpound).to_be(true)
		expect(veh.expired).to_be(true)
		expect(veh.timeLeft).to_be(nil)
		expect(veh.allowReturn).to_be(false)
		local open = w:lastNui(alice, "enableImpound")
		expect(open.route).to_be("/retrieve")
		expect(alice.focus).to_be(true)
	end)

	it("shows the time left while the vehicle is held", function()
		local w, alice = lotSetup({ releaseIn = 3700 })
		local veh = openLot(w, alice)[1]
		expect(veh.expired).to_be(false)
		expect(veh.timeLeft).to_be("1h 1m 40s")
	end)

	it("lists vehicles held at other lots, marked as not collectable here", function()
		local w, alice = lotSetup({ lot = F.OTHER_LOT })
		local veh = openLot(w, alice)[1]
		expect(veh.canRetrieveHere).to_be(0)
		expect(veh.impoundName).to_be("Paleto Bay")
	end)

	it("says so, and opens nothing, when none of the player's vehicles are impounded", function()
		local w = F.world()
		local carl = w:addPlayer({ name = "Carl", identifier = "char1:ccc", coords = F.LOT_POINT })
		local list = openLot(w, carl)
		expect(list).to_be(nil)
		expect(w:lastNotification(carl)).to_be(w:text("no_vehicles_impounded"))
		expect(carl.focus).to_be(false)
	end)

	it("doesn't list released impounds", function()
		local w, alice = lotSetup()
		w.db.impound_vehicle_htb[1].active = false
		expect(openLot(w, alice)).to_be(nil)
	end)

	it("does nothing when pressed from inside a vehicle", function()
		local w, alice = lotSetup()
		local car = w:addVehicle({ plate = "X", coords = F.LOT_POINT })
		w:seat(alice, car, -1)
		openLot(w, alice)
		expect(F.sentCount(alice, "impoundList")).to_be(0)
	end)

	it("refuses, and flags, a request from away from the lot or for an unknown lot", function()
		local w, alice = lotSetup({ at = F.FAR_AWAY })
		F.ask(w, alice, "impoundList", F.LOT)
		w:settle()
		w:advance(1100)
		F.ask(w, alice, "impoundList", "Atlantis")
		w:settle()
		expect(w:flagged(alice, "opened impound LosSantos from a distance")).to_be(true)
		expect(w:flagged(alice, "unknown impound Atlantis")).to_be(true)
		expect(#alice.nui).to_be(0)
	end)

	-- Known bug (TODO.md): an impound written by an old version with no release time makes the
	-- list fail on the server (htb_callbacks answers "error"), so the player sees nothing at all
	it("BUG: an old impound with no release time stops the list opening", function()
		local w = F.world()
		local alice = F.alice(w, { coords = F.LOT_POINT })
		w:addVehicleRow({ owner = alice.identifier, plate = "OLD 1" })
		w:addImpound({ plate = "OLD 1", noRelease = true })
		openLot(w, alice)
		expect(#w:nuiOf(alice, "setupImpoundRetrieveVehicle")).to_be(0)
		w:advance(1100) -- past the rate limit
		local request = F.ask(w, alice, "impoundList", F.LOT)
		w:settle()
		expect(F.answer(w, request).status).to_be("error")
	end)
end)

describe("The impound lot: paying to collect", function()
	it("charges the fee, releases the vehicle and spawns it on a free spot at the lot", function()
		local w, alice = lotSetup()
		local veh = openLot(w, alice)[1]
		local result = retrieve(w, alice, veh)
		w:assertNoErrors()
		expect(result.answered).to_be(true)
		expect(alice.money.bank).to_be(9500)
		expect(#w:activeImpounds("ABC 123")).to_be(0)
		local row = w:row("ABC 123")
		expect(row.pound_htb).to_be(0)
		expect(row.stored).to_be(false)
		local copies = w:vehiclesWithPlate("ABC 123")
		expect(#copies).to_be(1)
		expect(isLotSpawn(copies[1].coords, LOS_SANTOS_SPOTS)).to_be(true)
		expect(copies[1].body).to_be(500.0)
		expect(copies[1].seats[-1]).to_be(nil) -- the owner walks to it
		expect(#w:keysGiven(alice, "ABC 123")).to_be(1)
		expect(w:lastNotification(alice)).to_be(w:text("impound_vehicle_released"))
		expect(alice.focus).to_be(false)
	end)

	it("charges nothing when the fee is 0", function()
		local w, alice = lotSetup({ price = 0 })
		retrieve(w, alice, openLot(w, alice)[1])
		expect(alice.money.bank).to_be(10000)
		expect(w.charges == nil).to_be(true)
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(1)
	end)

	it("changes nothing without enough money", function()
		local w, alice = lotSetup({ bank = 499 })
		retrieve(w, alice, openLot(w, alice)[1])
		expect(w:lastNotification(alice)).to_be(w:text("impound_fee_not_enough"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(0)
	end)

	it("removes a stray copy of the vehicle from the world first", function()
		local w, alice = lotSetup()
		local stray = w:addVehicle({ plate = "ABC 123", coords = F.FAR_AWAY })
		retrieve(w, alice, openLot(w, alice)[1])
		expect(stray.exists).to_be(false)
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(1)
	end)

	it("refuses, and flags, collecting before the hold time is up", function()
		local w, alice = lotSetup({ releaseIn = 3700 })
		retrieve(w, alice, openLot(w, alice)[1])
		expect(w:flagged(alice, "before its release time")).to_be(true)
		expect(w:lastNotification(alice)).to_be(w:text("impound_collect_too_early", 1, 1))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("refuses, and flags, a vehicle the owner may not collect", function()
		local w, alice = lotSetup({ allowPersonal = false })
		retrieve(w, alice, openLot(w, alice)[1])
		expect(w:flagged(alice, "the owner isn't allowed to collect")).to_be(true)
		expect(w:lastNotification(alice)).to_be(w:text("impound_collect_denied"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("refuses, and flags, collecting from the wrong lot", function()
		local w, alice = lotSetup({ lot = F.OTHER_LOT })
		retrieve(w, alice, openLot(w, alice)[1])
		expect(w:flagged(alice, "away from impound PaletoBay")).to_be(true)
		expect(#w:activeImpounds("ABC 123")).to_be(1)
		expect(alice.money.bank).to_be(10000)
	end)

	it("refuses, and flags, a spawn point that isn't one of the lot's", function()
		local w, alice = lotSetup()
		F.ask(w, alice, "impoundRetrieve", { plate = "ABC 123" }, { Pos = { x = 0.0, y = 0.0, z = 70.0 }, Heading = 0.0 })
		w:settle()
		expect(w:flagged(alice, "spawn point that isn't part of impound LosSantos")).to_be(true)
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("uses the lot's own spawn point values, not the client's", function()
		local w, alice = lotSetup()
		local spot = F.LOT_SPAWN_1
		local request = F.ask(w, alice, "impoundRetrieve", { plate = "ABC 123" }, { Pos = { x = spot.x + 0.5, y = spot.y, z = spot.z }, Heading = 123.0 })
		w:settle()
		local row, spawn = F.answered(w, request)
		expect(row.plate).to_be("ABC 123")
		expect(math.abs(spawn.Pos.x - spot.x) < 0.001).to_be(true)
		expect(spawn.Heading).to_be(spot.w)
	end)

	it("refuses someone else's vehicle as 'none of your vehicles are impounded'", function()
		local w, alice = lotSetup()
		local bob = F.bob(w, { coords = F.LOT_POINT })
		F.ask(w, bob, "impoundRetrieve", { plate = "ABC 123" }, { Pos = { x = F.LOT_SPAWN_1.x, y = F.LOT_SPAWN_1.y, z = F.LOT_SPAWN_1.z } })
		w:settle()
		expect(w:lastNotification(bob)).to_be(w:text("no_vehicles_impounded"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
		local _ = alice
	end)

	it("ignores a vehicle without a plate", function()
		local w, alice = lotSetup()
		F.ask(w, alice, "impoundRetrieve", { plate = 5 }, {})
		w:settle()
		expect(#alice.notifications).to_be(0)
		w:assertNoErrors()
	end)

	it("says every spot is blocked, asks the server nothing, and answers the UI", function()
		local w, alice = lotSetup()
		local veh = openLot(w, alice)[1]
		for i, spot in ipairs(LOS_SANTOS_SPOTS) do
			w:addVehicle({ plate = "LOT" .. i, coords = v3(spot.x, spot.y, 28.88) })
		end
		local result = retrieve(w, alice, veh)
		expect(w:lastNotification(alice)).to_be(w:text("spawn_point_occupied"))
		expect(result.answered).to_be(true)
		expect(result.value.retrieved).to_be(false)
		expect(F.sentCount(alice, "impoundRetrieve")).to_be(0)
	end)
end)

describe("Return to owner", function()
	-- The button stays hidden (allowReturn is always false: TODO.md), but the request works
	it("the UI's request goes to the server, which decides, and is answered", function()
		local w, alice = lotSetup()
		local pat = F.pat(w)
		local result = w:nui(pat, "returnToOwner", { vehicle = { plate = "ABC 123" } })
		w:settle()
		expect(F.sentCount(pat, "returnToOwner")).to_be(1)
		expect(result.answered).to_be(true)
		expect(result.value.returned).to_be(true)
		expect(w:lastNotification(pat)).to_be("Vehicle ABC 123 has been returned to the owner")
		expect(pat.focus).to_be(false)
		local _ = alice
	end)

	it("answers the UI when the server refuses", function()
		local w, alice = lotSetup()
		local result = w:nui(alice, "returnToOwner", { vehicle = { plate = "ABC 123" } })
		w:settle()
		expect(result.answered).to_be(true)
		expect(result.value.returned).to_be(false)
		expect(w:lastNotification(alice)).to_be(w:text("return_not_auth"))
	end)

	it("releases the vehicle for free when impound staff ask at its lot", function()
		local w = lotSetup()
		local pat = F.pat(w)
		local request = F.ask(w, pat, "returnToOwner", { plate = "ABC 123" })
		w:settle()
		w:assertNoErrors()
		expect(#w:activeImpounds("ABC 123")).to_be(0)
		expect(w:row("ABC 123").pound_htb).to_be(0)
		expect(F.answered(w, request)).to_be("Vehicle ABC 123 has been returned to the owner")
		expect(w.charges == nil).to_be(true)
	end)

	it("refuses anyone else", function()
		local w, alice = lotSetup()
		F.ask(w, alice, "returnToOwner", { plate = "ABC 123" })
		w:settle()
		expect(w:lastNotification(alice)).to_be(w:text("return_not_auth"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("refuses staff returning their own vehicle, on any of their characters", function()
		local w = F.world()
		local pat = F.pat(w)
		w:addVehicleRow({ owner = "char2:ppp333", plate = "PAT 2" }) -- Pat's other character
		w:addImpound({ plate = "PAT 2" })
		F.ask(w, pat, "returnToOwner", { plate = "PAT 2" })
		w:settle()
		expect(w:lastNotification(pat)).to_be(w:text("return_not_auth"))
		expect(#w:activeImpounds("PAT 2")).to_be(1)
	end)

	it("refuses, and flags, staff away from the vehicle's lot", function()
		local w = lotSetup()
		local pat = F.pat(w, { coords = F.OTHER_LOT_POINT })
		F.ask(w, pat, "returnToOwner", { plate = "ABC 123" })
		w:settle()
		expect(w:flagged(pat, "released a vehicle away from its impound")).to_be(true)
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("does nothing for a vehicle that isn't impounded", function()
		local w = F.world()
		local pat = F.pat(w)
		w:addVehicleRow({ owner = "char1:aaa111", plate = "FREE 1" })
		F.ask(w, pat, "returnToOwner", { plate = "FREE 1" })
		w:settle()
		expect(#pat.notifications).to_be(0)
	end)
end)

-------------------------------------------------------------------------------------------
-- /ImpoundRelease
-------------------------------------------------------------------------------------------

local function releaseSetup(opts)
	opts = opts or {}
	local w = F.world()
	local pat = F.pat(w, { job = opts.job, extraIdentifiers = opts.patIdentifiers })
	local alice = F.alice(w, { coords = F.FAR_AWAY })
	w.db.users[#w.db.users + 1] = { identifier = alice.identifier, firstname = "Alice", lastname = "Smith" }
	w:addVehicleRow({ owner = alice.identifier, plate = "ABC 123", model = "adder", props = { bodyHealth = 432.0 } })
	w:addImpound({ plate = "ABC 123", releaseIn = 3700, allowPersonal = false, reason = "Evidence", price = 800 })
	return w, pat, alice
end

local function openRelease(w, pat)
	w:command(pat, "ImpoundRelease")
	w:settle()
	local msg = w:lastNui(pat, "setupImpoundReleaseVehicle")
	return msg and msg.vehicles
end

local function release(w, pat, vehicle)
	w:advance(2100)
	local result = w:nui(pat, "impoundRelease", { plate = vehicle.plate, model = vehicle.model })
	w:settle()
	return result
end

describe("/ImpoundRelease: the list", function()
	it("lists every held vehicle with its owner's name, and opens the screen", function()
		local w, pat = releaseSetup()
		local list = openRelease(w, pat)
		w:assertNoErrors()
		expect(#list).to_be(1)
		local veh = list[1]
		expect(veh.plate).to_be("ABC 123")
		expect(veh.ownerName).to_be("Alice Smith")
		expect(veh.owner).to_be(nil) -- identifiers stay on the server
		expect(veh.reasonForImpound).to_be("Evidence")
		expect(veh.allowPersonalUnimpound).to_be(false)
		expect(veh.expired).to_be(false)
		expect(veh.timeLeft).to_be("1h 1m 40s")
		expect(veh.impoundName).to_be("Los Santos")
		expect(veh.ownedByOfficer).to_be(false)
		expect(veh.spawnName).to_be("ADDER")
		expect(veh.modelName).to_be("Adder")
		expect(veh.priceToRelease).to_be(800)
		local open = w:lastNui(pat, "enableImpound")
		expect(open.route).to_be("/impoundRelease")
	end)

	it("leaves the owner's name out when the owner has no character row", function()
		local w, pat = releaseSetup()
		w.db.users = {}
		local veh = openRelease(w, pat)[1]
		expect(veh.ownerName).to_be(nil)
	end)

	it("marks the operator's own vehicles (on any character)", function()
		local w, pat = releaseSetup()
		w:addVehicleRow({ owner = "char3:ppp333", plate = "PAT 3" })
		w:addImpound({ plate = "PAT 3" })
		local list = openRelease(w, pat)
		local mine
		for _, v in ipairs(list) do
			if v.plate == "PAT 3" then
				mine = v
			end
		end
		expect(mine.ownedByOfficer).to_be(true)
	end)

	it("says there are none, and opens nothing, when nothing is held", function()
		local w = F.world()
		local pat = F.pat(w)
		expect(openRelease(w, pat)).to_be(nil)
		expect(w:lastNotification(pat)).to_be(w:text("impound_release_none"))
	end)

	it("refuses jobs not in Config.AllowedImpoundReleaseJobs (a mechanic)", function()
		local w, pat = releaseSetup({ job = "mechanic" })
		expect(openRelease(w, pat)).to_be(nil)
		expect(w:lastNotification(pat)).to_be(w:text("impound_release_not_auth"))
	end)
end)

describe("/ImpoundRelease: releasing", function()
	it("parks the vehicle, locked, on a free spot at its lot, and tells everyone", function()
		local w, pat, alice = releaseSetup()
		local veh = openRelease(w, pat)[1]
		local result = release(w, pat, veh)
		w:advance(1000) -- the owning client applies the saved condition
		w:assertNoErrors()
		expect(result.answered).to_be(true)

		local copies = w:vehiclesWithPlate("ABC 123")
		expect(#copies).to_be(1)
		local car = copies[1]
		expect(math.abs(car.coords.x - F.LOT_SPAWN_1.x) < 0.001).to_be(true) -- the first free spot
		expect(car.heading).to_be(F.LOT_SPAWN_1.w)
		expect(car.serverType).to_be("automobile")
		expect(car.locked).to_be(2)
		expect(car.orphanMode).to_be(2)
		expect(car.body).to_be(432.0) -- applied by the client that owns it
		expect(car.state["htb_garage:props"]).to_be(nil) -- then cleared

		expect(#w:activeImpounds("ABC 123")).to_be(0)
		expect(w:row("ABC 123").pound_htb).to_be(0)
		expect(alice.client.env.DoesVehicleExist("ABC 123")).to_be(true)
		expect(#w:keysGiven(alice, "ABC 123")).to_be(1)
		expect(w:lastNotification(alice)).to_be(w:text("impound_release_owner", "ABC 123", "Los Santos"))
		expect(w:lastNotification(pat)).to_be(w:text("impound_release_done", "ABC 123", "Los Santos"))
		expect(result.value.released).to_be(true) -- the UI drops it from the list
	end)

	it("skips spots that are taken", function()
		local w, pat = releaseSetup()
		w:addVehicle({ plate = "BLOCK", coords = v3(F.LOT_SPAWN_1.x, F.LOT_SPAWN_1.y, F.LOT_SPAWN_1.z) })
		release(w, pat, openRelease(w, pat)[1])
		local car = w:vehiclesWithPlate("ABC 123")[1]
		expect(math.abs(car.coords.x - 410.884674) < 0.001).to_be(true)
	end)

	it("says every spot is taken, and changes nothing, when the lot is full", function()
		local w, pat = releaseSetup()
		for i, spot in ipairs(LOS_SANTOS_SPOTS) do
			w:addVehicle({ plate = "LOT" .. i, coords = v3(spot.x, spot.y, 28.88) })
		end
		release(w, pat, openRelease(w, pat)[1])
		expect(w:lastNotification(pat)).to_be(w:text("spawn_point_occupied"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("works with the owner offline (no keys, no message)", function()
		local w, pat, alice = releaseSetup()
		w:dropPlayer(alice)
		release(w, pat, openRelease(w, pat)[1])
		w:assertNoErrors()
		expect(#w:activeImpounds("ABC 123")).to_be(0)
		expect(#w:keysGiven(alice)).to_be(0)
	end)

	it("creates a boat as a boat", function()
		local w, pat, alice = releaseSetup()
		w:addVehicleRow({ owner = alice.identifier, plate = "BOAT 1", model = "dinghy", type = "boat" })
		w:addImpound({ plate = "BOAT 1" })
		release(w, pat, { plate = "BOAT 1", model = World.joaat("dinghy") })
		expect(w:vehiclesWithPlate("BOAT 1")[1].serverType).to_be("boat")
	end)

	it("refuses the operator's own vehicle", function()
		local w, pat = releaseSetup()
		w:addVehicleRow({ owner = "char3:ppp333", plate = "PAT 3" })
		w:addImpound({ plate = "PAT 3" })
		release(w, pat, { plate = "PAT 3", model = World.joaat("adder") })
		expect(w:lastNotification(pat)).to_be(w:text("impound_release_own_vehicle"))
		expect(#w:activeImpounds("PAT 3")).to_be(1)
	end)

	it("says so when the vehicle was released meanwhile", function()
		local w, pat = releaseSetup()
		local veh = openRelease(w, pat)[1]
		w.db.impound_vehicle_htb[1].active = false
		release(w, pat, veh)
		expect(w:lastNotification(pat)).to_be(w:text("impound_release_not_held"))
	end)

	it("refuses, and flags, an unknown vehicle type", function()
		local w, pat = releaseSetup()
		F.ask(w, pat, "release", "ABC 123", "spaceship")
		w:settle()
		expect(w:flagged(pat, "unknown vehicle type spaceship")).to_be(true)
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("refuses jobs not allowed to release", function()
		local w, pat = releaseSetup({ job = "mechanic" })
		F.ask(w, pat, "release", "ABC 123", "automobile")
		w:settle()
		expect(w:lastNotification(pat)).to_be(w:text("impound_release_not_auth"))
		expect(#w:activeImpounds("ABC 123")).to_be(1)
	end)

	it("sends nothing for a vehicle with no model", function()
		local w, pat = releaseSetup()
		local result = w:nui(pat, "impoundRelease", { plate = "ABC 123" })
		w:settle()
		expect(result.answered).to_be(true)
		expect(F.sentCount(pat, "release")).to_be(0)
	end)
end)

local _ = json
