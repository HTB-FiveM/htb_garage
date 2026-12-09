-- The garage menu: opening it, what it lists, and naming a vehicle.
local World = require("tests.lib.garage_world")
local F = require("tests.lib.fixtures")
local json = World.json

local function setup(opts)
	local w = F.world(opts)
	local alice = F.alice(w)
	w:addVehicleRow({ owner = alice.identifier, plate = "ABC 123", model = "adder", props = { bodyHealth = 750.0, engineHealth = 900.0, fuelLevel = 42.7 } })
	w:addVehicleRow({ owner = alice.identifier, plate = "DEF 456", model = "zentorno", stored = false, name = "Daily" })
	w:addVehicleRow({ owner = alice.identifier, plate = "BOAT 1", model = "dinghy", type = "boat" })
	w:addVehicleRow({ owner = alice.identifier, plate = "COP 1", model = "adder", job = "police" })
	w:addVehicleRow({ owner = "char1:bbb222", plate = "BOB 1", model = "adder" })
	return w, alice
end

local function plates(list)
	local out = {}
	for _, v in ipairs(list) do
		out[#out + 1] = v.plate
	end
	table.sort(out)
	return out
end

describe("Opening the garage menu", function()
	it("lists only the player's own cars, not boats, job vehicles or anyone else's", function()
		local w, alice = setup()
		local vehicles = F.openGarage(w, alice)
		w:assertNoErrors()
		expect(plates(vehicles)).to_equal({ "ABC 123", "DEF 456" })
	end)

	it("sends each vehicle with everything the menu shows", function()
		local w, alice = setup()
		local vehicles = F.openGarage(w, alice)
		local adder, zentorno
		for _, v in ipairs(vehicles) do
			if v.plate == "ABC 123" then
				adder = v
			else
				zentorno = v
			end
		end
		expect(adder.garage).to_be(F.GARAGE)
		expect(adder.model).to_be(World.joaat("adder"))
		expect(adder.spawnName).to_be("ADDER")
		expect(adder.modelName).to_be("Adder")
		expect(adder.body).to_be(750)
		expect(adder.engine).to_be(900)
		expect(adder.fuel).to_be(42) -- CAST AS SIGNED drops the fraction
		expect(adder.stored).to_be(true)
		expect(adder.pound).to_be(0)
		expect(adder.displayName).to_be(nil)
		expect(adder.htmlId).to_be("ABC123")
		expect(adder.href).to_be("#ABC123")
		expect(adder.tempNickName).to_be("")
		expect(adder.selectedNewOwner).to_be("")
		expect(adder.transferOwnership).to_be(false)
		expect(adder.showSetName).to_be(false)
		expect(zentorno.stored).to_be(false)
		expect(zentorno.displayName).to_be("Daily")
	end)

	it("sends the stat settings, then the vehicles, then opens the menu with focus", function()
		local w, alice = setup()
		F.openGarage(w, alice)
		local types = {}
		for _, m in ipairs(alice.nui) do
			types[#types + 1] = m.type
		end
		expect(types).to_equal({ "initVehicleStats", "setVehicles", "enableGarage" })
		local stats = alice.nui[1]
		expect(stats.showFuel).to_be(true)
		expect(stats.showEngine).to_be(true)
		expect(stats.showBody).to_be(true)
		local open = alice.nui[3]
		expect(open.route).to_be("/vehicleMenu")
		expect(open.isVisible).to_be(true)
		expect(alice.focus).to_be(true)
	end)

	it("follows Config.DisplayFuel / DisplayEngine / DisplayBody", function()
		local w, alice = setup({ config = { DisplayFuel = false, DisplayEngine = true, DisplayBody = false } })
		F.openGarage(w, alice)
		local stats = w:lastNui(alice, "initVehicleStats")
		expect(stats.showFuel).to_be(false)
		expect(stats.showEngine).to_be(true)
		expect(stats.showBody).to_be(false)
	end)

	it("still opens, with an empty list, for a player with no vehicles here", function()
		local w = F.world()
		local carl = w:addPlayer({ name = "Carl", identifier = "char1:ccc", coords = F.GARAGE_MENU })
		local vehicles = F.openGarage(w, carl)
		expect(#vehicles).to_be(0)
		expect(w:lastNui(carl, "enableGarage") ~= nil).to_be(true)
	end)

	it("lists boats, and only boats, at a dock", function()
		local w, alice = setup()
		w:moveTo(alice, F.DOCK_MENU)
		local vehicles = F.openGarage(w, alice, F.DOCK_MENU_ZONE)
		expect(plates(vehicles)).to_equal({ "BOAT 1" })
		expect(vehicles[1].garage).to_be(F.DOCK)
	end)

	it("does nothing when pressed from inside a vehicle", function()
		local w, alice = setup()
		local car = w:addVehicle({ plate = "XYZ", coords = F.GARAGE_MENU })
		w:seat(alice, car, -1)
		w:pressZone(alice, F.GARAGE_MENU_ZONE)
		w:settle()
		expect(F.sentCount(alice, "listVehicles")).to_be(0)
		expect(#alice.nui).to_be(0)
	end)

	it("refuses, and flags, a request from away from the garage", function()
		local w, alice = setup()
		w:moveTo(alice, F.FAR_AWAY)
		F.ask(w, alice, "listVehicles", "car", F.GARAGE)
		w:settle()
		expect(#alice.nui).to_be(0)
		expect(w:flagged(alice, "from a distance")).to_be(true)
	end)

	it("allows a player standing just inside the interaction distance (10 m)", function()
		local w, alice = setup()
		w:moveTo(alice, F.GARAGE_MENU + World.vector3(9.9, 0, 0))
		local request = F.ask(w, alice, "listVehicles", "car", F.GARAGE)
		w:settle()
		expect(type(F.answered(w, request))).to_be("table")
		expect(#w.flags).to_be(0)
	end)

	it("refuses, and flags, an unknown garage or a garage of the wrong kind", function()
		local w, alice = setup()
		F.ask(w, alice, "listVehicles", "car", "NoSuchGarage")
		w:settle()
		w:advance(1100)
		F.ask(w, alice, "listVehicles", "boat", F.GARAGE) -- a car garage asked for boats
		w:settle()
		expect(#alice.nui).to_be(0)
		expect(w:flagged(alice, "unknown garage NoSuchGarage")).to_be(true)
		expect(w:flagged(alice, "unknown garage " .. F.GARAGE)).to_be(true)
	end)

	it("refuses, and flags, arguments of the wrong type", function()
		local w, alice = setup()
		F.ask(w, alice, "listVehicles", 5, F.GARAGE)
		w:settle()
		expect(#alice.nui).to_be(0)
		expect(w:flagged(alice, "argument 1 should be string but was number")).to_be(true)
	end)

	it("answers a player once a second at most (too soon gets an empty answer straight away)", function()
		local w, alice = setup()
		local first = F.ask(w, alice, "listVehicles", "car", F.GARAGE)
		local second = F.ask(w, alice, "listVehicles", "car", F.GARAGE)
		w:settle()
		expect(type(F.answered(w, first))).to_be("table")
		expect(F.answered(w, second)).to_be(nil)
		w:advance(1100)
		local third = F.ask(w, alice, "listVehicles", "car", F.GARAGE)
		w:settle()
		expect(type(F.answered(w, third))).to_be("table")
	end)

	it("closes, dropping focus, when the UI asks", function()
		local w, alice = setup()
		F.openGarage(w, alice)
		local result = w:nui(alice, "close")
		w:settle()
		expect(result.answered).to_be(true)
		expect(alice.focus).to_be(false)
		local last = alice.nui[#alice.nui]
		expect(last.type).to_be("toggleVisibility")
		expect(last.isVisible).to_be(false)
	end)
end)

describe("Naming a vehicle", function()
	it("saves the name and answers the UI", function()
		local w, alice = setup()
		local result = w:nui(alice, "setVehicleName", { plate = "ABC 123", newName = "Rocket" })
		w:settle()
		expect(result.answered).to_be(true)
		expect(w:row("ABC 123").vehiclename).to_be("Rocket")
	end)

	it("trims the name and cuts it to 50 characters", function()
		local w, alice = setup()
		w:nui(alice, "setVehicleName", { plate = "ABC 123", newName = "  " .. string.rep("x", 60) .. "  " })
		w:settle()
		expect(w:row("ABC 123").vehiclename).to_be(string.rep("x", 50))
	end)

	it("clears the name when none is given", function()
		local w, alice = setup()
		w:nui(alice, "setVehicleName", { plate = "DEF 456" })
		w:settle()
		expect(w:row("DEF 456").vehiclename).to_be(nil)
	end)

	it("never renames someone else's vehicle", function()
		local w, alice = setup()
		w:nui(alice, "setVehicleName", { plate = "BOB 1", newName = "Mine now" })
		w:settle()
		expect(w:row("BOB 1").vehiclename).to_be(nil)
	end)

	it("refuses, and flags, a name that isn't text", function()
		local w, alice = setup()
		F.ask(w, alice, "setVehicleName", "ABC 123", { "not", "text" })
		w:settle()
		expect(w:row("ABC 123").vehiclename).to_be(nil)
		expect(w:flagged(alice, "argument 2 should be string? but was table")).to_be(true)
	end)

	it("works from anywhere (no distance check)", function()
		local w, alice = setup()
		w:moveTo(alice, F.FAR_AWAY)
		w:nui(alice, "setVehicleName", { plate = "ABC 123", newName = "Remote" })
		w:settle()
		expect(w:row("ABC 123").vehiclename).to_be("Remote")
	end)
end)

-- Silence the unused warning for json in some linters
local _ = json
