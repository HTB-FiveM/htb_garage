-- The request layer: every question a client asks goes through htb_callbacks and the Security
-- gate, every NUI callback answers the UI, and the commands are described for the chat.
local World = require("tests.lib.garage_world")
local F = require("tests.lib.fixtures")

local function setup()
	local w = F.world()
	local alice = F.alice(w)
	local bob = F.bob(w)
	w:addVehicleRow({ owner = alice.identifier, plate = "ABC 123", model = "adder" })
	return w, alice, bob
end

-- The request/response event pairs the callbacks replaced
local OLD_REQUESTS = {
	"htb_garage:playerLoaded",
	"htb_garage:SetVehicleName",
	"htb_garage:CheckVehicleOwnership",
	"htb_garage:GetPlayerVehicles",
	"htb_garage:GetVehicleForSpawn",
	"htb_garage:SaveAndStoreVehicle",
	"htb_garage:fetchNearbyPlayers",
	"htb_garage:transferOwnership",
	"htb_garage:server:SetupForImpoundVehicle",
	"htb_garage:ImpoundVehicle",
	"htb_garage:server:ImpoundRetrieveVehicle",
	"htb_garage:server:ReturnVehicleToOwner",
	"htb_garage:server:FetchImpoundedPlayerVehicles",
	"htb_garage:server:OpenImpoundRelease",
	"htb_garage:server:ImpoundReleaseVehicle",
	-- one-way events renamed to HTB Arena's convention
	"htb_garage:StartTrackingEntity",
	"htb_garage:SpawnCancelled",
	"htb_garage:StopTrackingEntity",
}
local OLD_RESPONSES = {
	"htb_garage:VehicleOwnershipResult",
	"htb_garage:GetPlayerVehiclesResults",
	"htb_garage:ResultsForVehicleSpawn",
	"htb_garage:VehicleSaveAndStored",
	"htb_garage:nearbyPlayersList",
	"htb_garage:TransferOwnershipResult",
	"htb_garage:client:SetupForImpoundVehicleResults",
	"htb_garage:ImpoundResult",
	"htb_garage:client:ReturnImpoundedPlayerVehicles",
	"htb_garage:client:VehicleImpoundRetrieved",
	"htb_garage:client:VehicleReturnedToOwner",
	"htb_garage:client:ImpoundReleaseList",
	"htb_garage:client:ImpoundReleaseComplete",
	-- pushes renamed to HTB Arena's convention ("htb_garage:client:<name>"), or removed
	"htb_garage:UpdateLocalVehicleInstances",
	"htb_garage:HandleWarpToDock",
	"htb_garage:ShowClientNotification",
	"htb_garage:VehiclePurchased",
	"htb_garage:DeleteVehicleAfterImpound",
	"timeSync:updateTime",
}

describe("Requests are callbacks", function()
	it("registers every question as a callback, and none of the old request events", function()
		local w = setup()
		for what, name in pairs(F.REQUESTS) do
			if F.EVENTS[what] then
				expect(w.serverNet[name]).to_be(true)
			else
				expect(w.server.Callbacks.IsRegistered(name)).to_be(true)
				expect(w.serverNet["htb_callbacks:req:" .. name]).to_be(true)
			end
		end
		for _, name in ipairs(OLD_REQUESTS) do
			expect(w.serverNet[name]).to_be(nil)
		end
	end)

	it("the client listens for none of the old response events", function()
		local _, alice = setup()
		for _, name in ipairs(OLD_RESPONSES) do
			expect(alice.client.net[name]).to_be(nil)
		end
		expect(alice.client.net["htb_callbacks:res:htb_garage"]).to_be(true)
	end)

	it("answers a request the gate refuses at once, with nothing, and flags bad arguments", function()
		local w, alice = setup()
		local request = F.ask(w, alice, "takeOut", 42, F.GARAGE, false)
		w:settle(50) -- well inside htb_callbacks' 10 s timeout
		local answer = F.answer(w, request)
		expect(answer.status).to_be("ok")
		expect(answer.values.n).to_be(0)
		expect(w:flagged(alice, "argument 1 should be string but was number")).to_be(true)
		expect(w.flags[1].event).to_be("htb_garage:takeOut")
	end)

	it("an answer to a request the client didn't make changes nothing on the client", function()
		local w, alice = setup()
		local request = F.ask(w, alice, "listVehicles", "car", F.GARAGE) -- a cheat calling the server
		w:settle()
		expect(type(F.answered(w, request))).to_be("table") -- the server answered...
		expect(#alice.nui).to_be(0) -- ...but no menu opened: the client was waiting on nothing
		expect(alice.focus).to_be(false)
	end)

	it("a request with no answer (the server stopped) gives the client nil after the timeout", function()
		local w, alice = setup()
		w.serverNet["htb_callbacks:req:htb_garage:getGarageVehicles"] = nil -- nobody answers
		w:pressZone(alice, F.GARAGE_MENU_ZONE)
		w:settle(11000)
		w:assertNoErrors()
		expect(#alice.nui).to_be(0)
	end)
end)

describe("Every NUI callback answers the UI", function()
	-- Each with a request the server refuses (or nothing to do): the UI must never be left
	-- waiting on a fetch
	local cases = {
		{ "close", {}, "ok" },
		{ "takeOut", { vehicle = { plate = "NOPE 1", garage = F.GARAGE, stored = true, pound = 0 } }, { ok = false } },
		{ "setGpsMarker", { vehicle = { plate = "NOPE 1" } }, "ok" },
		{ "setVehicleName", { plate = "NOPE 1", newName = "x" }, { saved = false } },
		{ "transferOwnership", { plate = "NOPE 1", newOwner = { serverId = 2, name = "Bob" } }, { sold = false } },
		{ "impoundStore", { vehiclePlate = "NOPE 1" }, { impounded = false } },
		{ "impoundRetrieve", { plate = "NOPE 1", impoundId = F.LOT }, { retrieved = false } },
		{ "returnToOwner", { vehicle = { plate = "NOPE 1" } }, { returned = false } },
		{ "impoundRelease", { plate = "NOPE 1", model = World.joaat("adder") }, { released = false } },
		{ "impoundRelease", {}, { released = false } },
		{ "returnToOwner", {}, { returned = false } },
	}
	for _, case in ipairs(cases) do
		local name, data, expected = case[1], case[2], case[3]
		it(("%s answers %s"):format(name, World.json.encode(expected)), function()
			local w, alice = setup()
			local result = w:nui(alice, name, data)
			w:settle(500)
			w:assertNoErrors()
			expect(result.answered).to_be(true)
			expect(result.value).to_equal(expected)
		end)
	end

	it("each callback answers what happened when it works", function()
		local w, alice, bob = setup()
		local list = F.openGarage(w, alice)
		local named = w:nui(alice, "setVehicleName", { plate = "ABC 123", newName = "Rocket" })
		local buyers = w:nui(alice, "fetchNearbyPlayers", {})
		w:settle()
		expect(named.value).to_equal({ saved = true })
		expect(#buyers.value.players).to_be(1)
		w:advance(2100)
		local taken = w:nui(alice, "takeOut", { vehicle = list[1], payForRetrieve = false })
		w:settle(1000)
		expect(taken.value).to_equal({ ok = true })
		w:advance(2100)
		local sold = w:nui(alice, "transferOwnership", { plate = "ABC 123", newOwner = { serverId = bob.id, name = "Bob" } })
		w:settle()
		expect(sold.value).to_equal({ sold = true })
	end)
end)

describe("Commands are described for the chat", function()
	it("the client's commands, on the client", function()
		local _, alice = setup()
		for _, command in ipairs({ "/impound", "/ImpoundRelease", "/coords_htb", "/garagezones" }) do
			local suggestion = alice.client.suggestions[command]
			expect(suggestion ~= nil).to_be(true)
			expect(#suggestion.help > 0).to_be(true)
		end
	end)

	it("the server's restricted commands, only to players allowed to run them, as they join", function()
		local w, alice = setup()
		local pat = F.pat(w)
		w.server.IsPlayerAceAllowed = function(playerId, ace)
			return playerId == pat.id and ace:match("^command%.") ~= nil
		end
		local function join(player)
			w.server.source = player.id
			for _, fn in ipairs(w.serverHandlers.playerJoining or {}) do
				fn()
			end
			w.server.source = nil
		end
		join(alice)
		join(pat)
		local offered = { [alice.id] = {}, [pat.id] = {} }
		for _, sent in ipairs(w.sent or {}) do
			if sent.name == "chat:addSuggestion" then
				offered[sent.target][sent.args[1]] = sent.args
			end
		end
		expect(next(offered[alice.id])).to_be(nil)
		for _, command in ipairs({ "/garageToggleDebug", "/dumpVehicleInstances" }) do
			expect(type(offered[pat.id][command][2])).to_be("string")
		end
	end)

	it("/settime is gone (a debug command that set every player's clock)", function()
		local w = setup()
		expect(w.serverCommands.settime).to_be(nil)
	end)
end)

-- HTB Arena's convention: "<resource>:<lowerCamel>" from client to server (callbacks and one-way
-- events), "<resource>:client:<lowerCamel>" from server to client
describe("Names follow HTB Arena's convention", function()
	local function ours(name)
		return name:find("htb_garage", 1, true) ~= nil
	end

	it("the server listens only for htb_garage:<lowerCamel>", function()
		local w = setup()
		local seen = 0
		for name in pairs(w.serverNet) do
			if ours(name) then
				seen = seen + 1
				local bare = name:gsub("^htb_callbacks:req:", "")
				if not bare:match("^htb_garage:%l%w*$") then
					error("server listens for " .. name)
				end
			end
		end
		expect(seen > 15).to_be(true)
	end)

	it("the client listens only for htb_garage:client:<lowerCamel> (and its callback answers)", function()
		local _, alice = setup()
		local seen = 0
		for name in pairs(alice.client.net) do
			if ours(name) and name ~= "htb_callbacks:res:htb_garage" then
				seen = seen + 1
				if not name:match("^htb_garage:client:%l%w*$") then
					error("client listens for " .. name)
				end
			end
		end
		expect(seen).to_be(4) -- trackedVehicles, warpToDock, notify, vehiclePurchased
	end)

	it("everything the server sends a client is one of those, or a callback answer", function()
		local w, alice, bob = setup()
		local list = F.openGarage(w, alice)
		w:advance(2100)
		w:nui(alice, "takeOut", { vehicle = list[1], payForRetrieve = false })
		w:settle(1000)
		w:advance(2100)
		w:nui(alice, "transferOwnership", { plate = "ABC 123", newOwner = { serverId = bob.id, name = "Bob" } })
		w:settle()
		F.ask(w, alice, "takeOut", 42, F.GARAGE, false) -- refused: a notification
		w:settle()
		local kinds = {}
		for _, sent in ipairs(w.sent) do
			if ours(sent.name) and sent.name ~= "htb_callbacks:res:htb_garage" then
				if not sent.name:match("^htb_garage:client:%l%w*$") then
					error("server sent " .. sent.name)
				end
				kinds[sent.name] = true
			end
		end
		expect(kinds["htb_garage:client:trackedVehicles"]).to_be(true)
		expect(kinds["htb_garage:client:vehiclePurchased"]).to_be(true)
	end)
end)
