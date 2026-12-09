-- Taking a vehicle out: the free bay, spawn tickets, paying to recall one left out, GPS.
local World = require("tests.lib.garage_world")
local F = require("tests.lib.fixtures")
local v3 = World.vector3

local function setup(opts)
	opts = opts or {}
	local w = F.world(opts)
	local alice = F.alice(w, { cash = opts.cash, bank = opts.bank })
	w:addVehicleRow({
		owner = alice.identifier,
		plate = "ABC 123",
		model = "adder",
		props = { bodyHealth = 750.0, engineHealth = 900.0, fuelLevel = 42.0 },
	})
	w:addVehicleRow({ owner = alice.identifier, plate = "DEF 456", model = "zentorno", stored = false })
	w:addVehicleRow({ owner = alice.identifier, plate = "POUND 1", model = "adder", pound = 1 })
	w:addVehicleRow({ owner = alice.identifier, plate = "BOAT 1", model = "dinghy", type = "boat" })
	w:addVehicleRow({ owner = "char1:bbb222", plate = "BOB 1", model = "adder" })
	return w, alice
end

local function takeOut(w, player, plate, pay)
	local veh = F.uiVehicle(w, player, plate)
	assert(veh, "the menu didn't list " .. plate)
	w:advance(1100) -- past the menu's cooldown
	local result = w:nui(player, "takeOut", { vehicle = veh, payForRetrieve = pay == true })
	w:settle()
	return result
end

-- The bays next to the menu, in the order the client tries them (Client/main.lua)
local function bay(index, menu, heading)
	local h = heading + 90
	local dir = World.vector2(math.cos(math.rad(h)), math.sin(math.rad(h)))
	local x = menu.x - dir.x * 4.0 - dir.x * 6.0 * index
	local y = menu.y - dir.y * 4.0 - dir.y * 6.0 * index
	return v3(x, y, menu.z)
end

describe("Taking a stored vehicle out", function()
	it("spawns it in the first free bay with the driver in it, keys and tracking", function()
		local w, alice = setup()
		local result = takeOut(w, alice, "ABC 123")
		w:assertNoErrors()
		expect(result.answered).to_be(true)

		local copies = w:vehiclesWithPlate("ABC 123")
		expect(#copies).to_be(1)
		local car = copies[1]
		expect(car.model).to_be(World.joaat("adder"))
		expect(World.dist(car.coords, bay(0, F.GARAGE_MENU, 160.0)) < 1.5).to_be(true)
		expect(car.seats[-1]).to_be(alice.ped)
		expect(car.plate).to_be("ABC 123 ") -- padded to 8 like GTA's

		expect(w:row("ABC 123").stored).to_be(false)
		expect(#w:keysGiven(alice, "ABC 123")).to_be(1)
		expect(w:keysGiven(alice, "ABC 123")[1].lifetime).to_be("permanent")
		local tracked = w.server.Security and alice.client.env.DoesVehicleExist("ABC 123")
		expect(tracked).to_be(true)
	end)

	it("restores the saved damage and fuel", function()
		local w, alice = setup()
		takeOut(w, alice, "ABC 123")
		local car = w:vehiclesWithPlate("ABC 123")[1]
		expect(car.body).to_be(750.0)
		expect(car.engine).to_be(900.0)
		expect(car.fuel).to_be(42.0)
	end)

	it("closes the menu as soon as the request is sent", function()
		local w, alice = setup()
		takeOut(w, alice, "ABC 123")
		expect(alice.focus).to_be(false)
	end)

	it("leaves the player outside when Config.TeleportToVehicleOnSpawn is off", function()
		local w, alice = setup({ config = { TeleportToVehicleOnSpawn = false } })
		takeOut(w, alice, "ABC 123")
		expect(w:vehiclesWithPlate("ABC 123")[1].seats[-1]).to_be(nil)
	end)

	it("uses the next bay when the first is taken", function()
		local w, alice = setup()
		w:addVehicle({ plate = "PARKED", coords = bay(0, F.GARAGE_MENU, 160.0) })
		takeOut(w, alice, "ABC 123")
		local car = w:vehiclesWithPlate("ABC 123")[1]
		expect(World.dist(car.coords, bay(1, F.GARAGE_MENU, 160.0)) < 1.5).to_be(true)
	end)

	it("puts the vehicle back in the garage when every bay is blocked", function()
		local w, alice = setup()
		for i = 0, 2 do -- the garage has NumSpawns = 3
			w:addVehicle({ plate = "PARKED" .. i, coords = bay(i, F.GARAGE_MENU, 160.0) })
		end
		takeOut(w, alice, "ABC 123")
		w:assertNoErrors()
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(0)
		expect(w:wasNotified(alice, w:text("spawn_point_occupied"))).to_be(true)
		expect(w:row("ABC 123").stored).to_be(true)
		expect(#w:keysGiven(alice)).to_be(0)

		-- and it can be taken out once a bay is free
		w:deleteEntity(w:vehiclesWithPlate("PARKED0")[1].id)
		takeOut(w, alice, "ABC 123")
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(1)
	end)

	it("spawns a boat at the dock's own spawn point", function()
		local w, alice = setup()
		w:moveTo(alice, F.DOCK_MENU)
		local list = F.openGarage(w, alice, F.DOCK_MENU_ZONE)
		w:advance(1100)
		w:nui(alice, "takeOut", { vehicle = list[1], payForRetrieve = false })
		w:settle()
		local boat = w:vehiclesWithPlate("BOAT 1")[1]
		expect(boat ~= nil).to_be(true)
		expect(World.dist(boat.coords, F.DOCK_SPAWN + v3(0, 0, 1)) < 0.01).to_be(true)
	end)
end)

describe("What the client refuses before asking", function()
	it("a vehicle that is already out: 'already out', nothing sent", function()
		local w, alice = setup()
		local before = #alice.serverEventsSent
		takeOut(w, alice, "DEF 456")
		expect(w:lastNotification(alice)).to_be(w:text("vehicle_already_out"))
		expect(F.sentCount(alice, "takeOut")).to_be(0)
		expect(#alice.serverEventsSent).to_be(before + 1) -- only the menu's list request
		expect(alice.focus).to_be(true) -- the menu stays open
	end)

	it("an impounded vehicle: 'in the pound'", function()
		local w, alice = setup()
		takeOut(w, alice, "POUND 1")
		expect(w:lastNotification(alice)).to_be(w:text("vehicle_in_pound"))
		expect(F.sentCount(alice, "takeOut")).to_be(0)
	end)

	it("a vehicle the player can see is out in the world: 'go find it'", function()
		local w, alice = setup()
		takeOut(w, alice, "ABC 123")
		w:row("ABC 123").stored = true -- the database says stored, the world says otherwise
		takeOut(w, alice, "ABC 123")
		expect(w:lastNotification(alice)).to_be(w:text("cannot_take_out"))
		expect(F.sentCount(alice, "takeOut")).to_be(1)
	end)

	-- The client's own check (IsPlayerDrivingVehicle) compares GTA's padded plate with the
	-- database's, so it never matches: the request goes and the server refuses it instead
	it("a vehicle another player is driving: 'go find it' (refused by the server)", function()
		local w, alice = setup()
		local bob = F.bob(w)
		local car = w:addVehicle({ plate = "ABC 123", coords = F.FAR_AWAY })
		w:seat(bob, car, -1)
		takeOut(w, alice, "ABC 123")
		expect(w:lastNotification(alice)).to_be(w:text("cannot_take_out"))
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(1)
		expect(w:row("ABC 123").stored).to_be(true)
	end)
end)

describe("What the server refuses", function()
	it("a vehicle that is out, unless paid for", function()
		local w, alice = setup()
		F.ask(w, alice, "takeOut", "DEF 456", F.GARAGE, false)
		w:settle()
		expect(w:lastNotification(alice)).to_be(w:text("vehicle_already_out"))
		expect(#w:vehiclesWithPlate("DEF 456")).to_be(0)
	end)

	it("an impounded vehicle, even if paid for", function()
		local w, alice = setup()
		F.ask(w, alice, "takeOut", "POUND 1", F.GARAGE, true)
		w:settle()
		expect(w:lastNotification(alice)).to_be(w:text("vehicle_in_pound"))
		expect(w.charges == nil).to_be(true)
	end)

	it("someone else's vehicle, silently", function()
		local w, alice = setup()
		F.ask(w, alice, "takeOut", "BOB 1", F.GARAGE, false)
		w:settle()
		expect(#w:vehiclesWithPlate("BOB 1")).to_be(0)
		expect(#alice.notifications).to_be(0)
		expect(w:row("BOB 1").stored).to_be(true)
	end)

	it("a request from away from the garage, flagged", function()
		local w, alice = setup()
		w:moveTo(alice, F.FAR_AWAY)
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		expect(w:flagged(alice, "away from garage " .. F.GARAGE)).to_be(true)
		expect(w:row("ABC 123").stored).to_be(true)
	end)

	it("a car from a dock (the garage must be of the vehicle's kind), flagged", function()
		local w, alice = setup()
		w:moveTo(alice, F.DOCK_MENU)
		F.ask(w, alice, "takeOut", "ABC 123", F.DOCK, false)
		w:settle()
		expect(w:flagged(alice, "unknown garage " .. F.DOCK)).to_be(true)
	end)

	it("a second take-out while the first hasn't appeared yet", function()
		local w, alice = setup()
		alice.client.connected = false -- the answer is lost: the spawn never happens
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		alice.client.connected = true
		w:row("ABC 123").stored = true -- e.g. a database edit
		w:advance(1100)
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		expect(w:lastNotification(alice)).to_be(w:text("cannot_take_out"))
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(0)
	end)
end)

describe("Spawn tickets", function()
	it("put the vehicle back in the garage when it never appears", function()
		local w, alice = setup()
		alice.client.connected = false -- the answer is lost
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		expect(w:row("ABC 123").stored).to_be(false)
		w:advance(60000) -- the ticket lasts 60 s ...
		expect(w:row("ABC 123").stored).to_be(false)
		w:advance(31000) -- ... and is checked every 30 s
		expect(w:row("ABC 123").stored).to_be(true)
	end)

	it("put the vehicle back straight away when the player leaves before it appears", function()
		local w, alice = setup()
		alice.client.connected = false
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		w:dropPlayer(alice)
		w:settle()
		expect(w:row("ABC 123").stored).to_be(true)
	end)

	it("leave a vehicle that did appear alone", function()
		local w, alice = setup()
		takeOut(w, alice, "ABC 123")
		w:advance(95000)
		expect(w:row("ABC 123").stored).to_be(false)
		expect(#w:vehiclesWithPlate("ABC 123")).to_be(1)
	end)

	it("can't be used to track a vehicle the server didn't hand out", function()
		local w, alice = setup()
		local car = w:addVehicle({ plate = "BOB 1", model = "adder", coords = F.GARAGE_MENU })
		F.ask(w, alice, "startTracking", "BOB 1", car.netId)
		w:settle()
		expect(#w:keysGiven(alice)).to_be(0)
		local bob = F.bob(w)
		w:settle()
		expect(bob.client.env.DoesVehicleExist("BOB 1")).to_be(false)
	end)

	it("refuse, flag and delete a spawn of a different model under the plate", function()
		local w, alice = setup()
		alice.client.connected = false
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		alice.client.connected = true
		local fake = w:addVehicle({ plate = "ABC 123", model = "zentorno", coords = F.GARAGE_MENU })
		F.ask(w, alice, "startTracking", "ABC 123", fake.netId)
		w:settle()
		expect(w:flagged(alice, "spawned a different model for plate ABC 123")).to_be(true)
		expect(fake.exists).to_be(false)
		expect(w:row("ABC 123").stored).to_be(true)
		expect(#w:keysGiven(alice)).to_be(0)
	end)

	it("are only claimed by the player they were issued to", function()
		local w, alice = setup()
		local bob = F.bob(w)
		alice.client.connected = false
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		local car = w:addVehicle({ plate = "ABC 123", model = "adder", coords = F.GARAGE_MENU })
		F.ask(w, bob, "startTracking", "ABC 123", car.netId)
		w:settle()
		expect(#w:keysGiven(bob)).to_be(0)
		expect(#w:keysGiven(alice)).to_be(0)
	end)

	it("a cancelled spawn from another player is ignored", function()
		local w, alice = setup()
		local bob = F.bob(w)
		alice.client.connected = false
		F.ask(w, alice, "takeOut", "ABC 123", F.GARAGE, false)
		w:settle()
		F.ask(w, bob, "spawnCancelled", "ABC 123")
		w:settle()
		expect(w:row("ABC 123").stored).to_be(false) -- still Alice's ticket
	end)
end)

describe("Paying to recall a vehicle left out", function()
	it("charges the fee, removes the old copy and spawns a new one", function()
		local w, alice = setup({ bank = 5000 })
		local old = w:addVehicle({ plate = "DEF 456", model = "zentorno", coords = F.FAR_AWAY })
		takeOut(w, alice, "DEF 456", true)
		w:assertNoErrors()
		expect(old.exists).to_be(false)
		local copies = w:vehiclesWithPlate("DEF 456")
		expect(#copies).to_be(1)
		expect(copies[1].seats[-1]).to_be(alice.ped)
		expect(alice.money.bank).to_be(5000 - 2500)
		expect(w:wasNotified(alice, w:text("retrieval_fee_paid"))).to_be(true)
	end)

	it("takes the fee from cash first when the cash covers it", function()
		local w, alice = setup({ cash = 3000, bank = 5000 })
		takeOut(w, alice, "DEF 456", true)
		expect(alice.money.cash).to_be(500)
		expect(alice.money.bank).to_be(5000)
	end)

	it("won't split the fee across cash and bank", function()
		local w, alice = setup({ cash = 2000, bank = 2000 })
		takeOut(w, alice, "DEF 456", true)
		expect(w:lastNotification(alice)).to_be(w:text("retrieve_not_enough"))
		expect(alice.money.cash).to_be(2000)
		expect(alice.money.bank).to_be(2000)
		expect(#w:vehiclesWithPlate("DEF 456")).to_be(0)
	end)

	it("charges exactly when the balance equals the fee", function()
		local w, alice = setup({ bank = 2500 })
		takeOut(w, alice, "DEF 456", true)
		expect(alice.money.bank).to_be(0)
		expect(#w:vehiclesWithPlate("DEF 456")).to_be(1)
	end)

	it("changes nothing without enough money", function()
		local w, alice = setup({ bank = 2499 })
		local old = w:addVehicle({ plate = "DEF 456", model = "zentorno", coords = F.FAR_AWAY })
		takeOut(w, alice, "DEF 456", true)
		expect(w:lastNotification(alice)).to_be(w:text("retrieve_not_enough"))
		expect(old.exists).to_be(true)
		expect(alice.money.bank).to_be(2499)
		expect(w:row("DEF 456").stored).to_be(false)
	end)

	it("charges once for a double click", function()
		local w, alice = setup({ bank = 10000 })
		local veh = F.uiVehicle(w, alice, "DEF 456")
		w:advance(1100)
		w:nui(alice, "takeOut", { vehicle = veh, payForRetrieve = true })
		w:nui(alice, "takeOut", { vehicle = veh, payForRetrieve = true })
		w:settle()
		w:advance(1100)
		w:nui(alice, "takeOut", { vehicle = veh, payForRetrieve = true }) -- after the cooldown
		w:settle()
		expect(alice.money.bank).to_be(10000 - 2500 * 2)
		expect(#w:vehiclesWithPlate("DEF 456")).to_be(1)
	end)

	it("also works for a car stored as out but not in the world (e.g. after a restart)", function()
		local w, alice = setup({ bank = 5000 })
		takeOut(w, alice, "DEF 456", true)
		expect(#w:vehiclesWithPlate("DEF 456")).to_be(1)
		expect(alice.money.bank).to_be(2500)
	end)
end)

describe("GPS to a vehicle left out", function()
	it("sets a waypoint at the tracked vehicle", function()
		local w, alice = setup()
		takeOut(w, alice, "ABC 123")
		local car = w:vehiclesWithPlate("ABC 123")[1]
		w:leave(alice)
		car.coords = v3(1000.0, 2000.0, 30.0)
		local result = w:nui(alice, "setGpsMarker", { vehicle = { plate = "ABC 123" } })
		w:settle()
		expect(result.answered).to_be(true)
		expect(#w.waypoints).to_be(1)
		expect(w.waypoints[1].x).to_be(1000.0)
		expect(w.waypoints[1].y).to_be(2000.0)
	end)

	it("says the vehicle can't be found when it isn't tracked", function()
		local w, alice = setup()
		local result = w:nui(alice, "setGpsMarker", { vehicle = { plate = "DEF 456" } })
		w:settle()
		expect(result.answered).to_be(true)
		expect(#w.waypoints).to_be(0)
		expect(w:lastNotification(alice)).to_be(w:text("someone_driving"))
	end)
end)
