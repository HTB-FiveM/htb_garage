-- Selling a vehicle to a nearby player, and the list of who is near.
local World = require("tests.lib.garage_world")
local F = require("tests.lib.fixtures")
local v3 = World.vector3
local json = World.json

local function setup()
	local w = F.world()
	local alice = F.alice(w)
	local bob = F.bob(w) -- 2 m away
	w:addVehicleRow({ owner = alice.identifier, plate = "ABC 123", model = "adder" })
	w:addVehicleRow({ owner = alice.identifier, plate = "OUT 1", model = "adder", stored = false })
	w:addVehicleRow({ owner = bob.identifier, plate = "BOB 1", model = "adder" })
	return w, alice, bob
end

local function nearby(w, player)
	local result = w:nui(player, "fetchNearbyPlayers", {})
	w:settle()
	return result.value and result.value.players, result
end

describe("Players near enough to sell to", function()
	it("lists the players within 15 m, nearest first, never the seller", function()
		local w, alice, bob = setup()
		local carl = w:addPlayer({ name = "Carl", coords = F.GARAGE_MENU + v3(10, 0, 0) })
		w:addPlayer({ name = "Dave", coords = F.GARAGE_MENU + v3(16, 0, 0) })
		local list, result = nearby(w, alice)
		expect(result.answered).to_be(true)
		expect(#list).to_be(2)
		expect(list[1].name).to_be("Bob")
		expect(list[1].serverId).to_be(bob.id)
		expect(list[2].name).to_be("Carl")
		expect(list[2].serverId).to_be(carl.id)
	end)

	it("sends only names and server ids, never identifiers", function()
		local w, alice = setup()
		local list = nearby(w, alice)
		for key in pairs(list[1]) do
			expect(key == "name" or key == "serverId").to_be(true)
		end
	end)

	it("lists at most Config.MaxPlayersInTransferList (5)", function()
		local w, alice = setup()
		for i = 1, 6 do
			w:addPlayer({ name = "P" .. i, coords = F.GARAGE_MENU + v3(0, i, 0) })
		end
		local list = nearby(w, alice)
		expect(#list).to_be(5)
		expect(list[1].name).to_be("P1")
		expect(list[5].name).to_be("P4") -- Bob (2 m) comes between P1 and P2
	end)

	it("is empty when nobody is near", function()
		local w = F.world()
		local alice = F.alice(w)
		local list = nearby(w, alice)
		expect(#list).to_be(0)
	end)

	it("answers a player once a second at most (too soon: an empty list)", function()
		local w, alice = setup()
		local first = w:nui(alice, "fetchNearbyPlayers", {})
		local second = w:nui(alice, "fetchNearbyPlayers", {})
		w:settle()
		expect(#first.value.players).to_be(1)
		expect(second.answered).to_be(true)
		expect(#second.value.players).to_be(0)
		expect(F.sentCount(alice, "nearbyPlayers")).to_be(2)
	end)
end)

describe("Selling a vehicle", function()
	local function sell(w, seller, plate, buyer)
		local result = w:nui(seller, "transferOwnership", { plate = plate, newOwner = { serverId = buyer.id, name = buyer.name } })
		w:settle()
		return result
	end

	it("gives the vehicle to the buyer and tells them both", function()
		local w, alice, bob = setup()
		local result = sell(w, alice, "ABC 123", bob)
		w:assertNoErrors()
		expect(result.answered).to_be(true)
		expect(w:row("ABC 123").owner).to_be(bob.identifier)
		expect(w:lastNotification(alice)).to_be("Sold vehicle ABC 123")
		expect(w:lastNotification(bob)).to_be("Purchased vehicle ABC 123")
		expect(result.value.sold).to_be(true) -- the UI drops it from the list
	end)

	it("moves the vehicle from the seller's garage to the buyer's", function()
		local w, alice, bob = setup()
		sell(w, alice, "ABC 123", bob)
		w:advance(1100)
		local alices = F.openGarage(w, alice)
		local bobs = F.openGarage(w, bob)
		local function has(list, plate)
			for _, v in ipairs(list) do
				if v.plate == plate then
					return true
				end
			end
			return false
		end
		expect(has(alices, "ABC 123")).to_be(false)
		expect(has(bobs, "ABC 123")).to_be(true)
	end)

	it("takes the seller's keys, and gives the buyer keys only if the vehicle is out", function()
		local w, alice, bob = setup()
		sell(w, alice, "ABC 123", bob)
		expect(#w:keysRemoved(alice, "ABC 123")).to_be(1)
		expect(#w:keysGiven(bob)).to_be(0)

		local car = w:addVehicle({ plate = "OUT 1", coords = F.GARAGE_MENU })
		w.serverExports.StartTrackingVehicle("OUT 1", car.netId)
		w:advance(2100)
		sell(w, alice, "OUT 1", bob)
		expect(#w:keysGiven(bob, "OUT 1")).to_be(1)
	end)

	it("refuses when the buyer has walked away", function()
		local w, alice, bob = setup()
		w:moveTo(bob, F.GARAGE_MENU + v3(16, 0, 0))
		sell(w, alice, "ABC 123", bob)
		expect(w:lastNotification(alice)).to_be(w:text("transfer_too_far"))
		expect(w:row("ABC 123").owner).to_be(alice.identifier)
	end)

	it("says it failed for a vehicle the seller doesn't own", function()
		local w, alice, bob = setup()
		local carl = w:addPlayer({ name = "Carl", coords = F.GARAGE_MENU + v3(0, 3, 0) })
		sell(w, alice, "BOB 1", carl)
		expect(w:lastNotification(alice)).to_be("Failed to sell vehicle BOB 1")
		expect(w:row("BOB 1").owner).to_be(bob.identifier)
	end)

	it("refuses, and flags, a buyer who isn't a player, or the seller", function()
		local w, alice = setup()
		F.ask(w, alice, "transfer", "ABC 123", { serverId = 9999, identifier = "license:fake" })
		w:settle()
		w:advance(2100)
		F.ask(w, alice, "transfer", "ABC 123", { serverId = alice.id })
		w:settle()
		w:advance(2100)
		F.ask(w, alice, "transfer", "ABC 123", { serverId = "abc" })
		w:settle()
		expect(w:flagged(alice, "invalid buyer 9999")).to_be(true)
		expect(w:flagged(alice, "invalid buyer " .. alice.id)).to_be(true)
		expect(w:flagged(alice, "invalid buyer abc")).to_be(true)
		expect(w:row("ABC 123").owner).to_be(alice.identifier)
	end)

	it("takes both identifiers from the server, never from the request", function()
		local w, alice, bob = setup()
		F.ask(w, alice, "transfer", "ABC 123", { serverId = bob.id, identifier = "license:someone_else" })
		w:settle()
		expect(w:row("ABC 123").owner).to_be(bob.identifier)
	end)

	it("refuses, and flags, a buyer that isn't a table", function()
		local w, alice = setup()
		F.ask(w, alice, "transfer", "ABC 123", 2)
		w:settle()
		expect(w:flagged(alice, "argument 2 should be table but was number")).to_be(true)
	end)

	it("sells once for a double click", function()
		local w, alice, bob = setup()
		local carl = w:addPlayer({ name = "Carl", coords = F.GARAGE_MENU + v3(0, 3, 0) })
		w:nui(alice, "transferOwnership", { plate = "ABC 123", newOwner = { serverId = bob.id } })
		w:nui(alice, "transferOwnership", { plate = "ABC 123", newOwner = { serverId = carl.id } })
		w:settle()
		expect(w:row("ABC 123").owner).to_be(bob.identifier)
		expect(#bob.notifications).to_be(1)
		expect(#carl.notifications).to_be(0)
	end)
end)
