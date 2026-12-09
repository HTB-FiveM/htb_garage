-------------------------------------------------------------------------------------------
-- A small fake of FiveM for htb_garage's tests: one server and any number of game clients,
-- each running the real resource files in its own environment, joined by a fake network.
--
--   local World = require("tests.lib.garage_world")
--   local w = World.new()
--   local alice = w:addPlayer({ name = "Alice", identifier = "char1:aaa", coords = ... })
--   w:addVehicleRow({ owner = "char1:aaa", plate = "ABC 123", model = "adder" })
--   w:pressZone(alice, "htb_garage_Garage_Postcode_584_GarageMenuLocation_cars")
--   w:settle()
--   alice.nui          -- every SendNUIMessage, in order
--
-- What it models, because the code depends on it:
--   * Threads are coroutines with a fake clock: Wait(ms) yields, w:advance(ms) runs what's due.
--     Wait(0) is one 16 ms frame. promise / Citizen.Await work (htb_callbacks needs them).
--   * Every net event and NUI callback runs in its own thread, as in FiveM.
--   * The wire behaves like msgpack: arguments are copied, trailing nils are dropped.
--   * One entity space for everyone (OneSync): peds, vehicles with plates padded to 8
--     characters (as GTA does), seats, owners, network ids and state bags.
--   * oxmysql: the queries are found by name from the Bridge's Queries table and run against
--     in-memory tables. Plates compare like MySQL's default collation (case and trailing
--     spaces ignored); `stored` comes back as a boolean (tinyint(1)), `pound` as a number.
--   * Unknown natives are no-ops returning nil, and are counted in w.unknown so a test can
--     see what ran without a fake.
-------------------------------------------------------------------------------------------

local Json = require("tests.lib.json")

local World = {}
World.__index = World

local RESOURCE = "htb_garage"
local FRAME_MS = 16
local EPOCH = 1795514400 -- 2026-11-24 10:00:00 UTC, the fake wall clock's start

-------------------------------------------------------------------------------------------
-- Vectors (enough of FiveM's: arithmetic, length, x/y/z/w, type() names)
-------------------------------------------------------------------------------------------

local VEC_TYPE = setmetatable({}, { __mode = "k" }) -- [vector] = "vector3" | "vector2" | "vector4"
local vecMeta = {}

local function makeVec(kind, x, y, z, w)
	local v = setmetatable({ x = x or 0.0, y = y or 0.0, z = z, w = w }, vecMeta)
	VEC_TYPE[v] = kind
	return v
end

local function vector2(x, y)
	return makeVec("vector2", x, y)
end
local function vector3(x, y, z)
	return makeVec("vector3", x, y, z or 0.0)
end
local function vector4(x, y, z, w)
	return makeVec("vector4", x, y, z or 0.0, w or 0.0)
end

vecMeta.__add = function(a, b)
	return makeVec(VEC_TYPE[a], a.x + b.x, a.y + b.y, a.z and (a.z + (b.z or 0)), a.w)
end
vecMeta.__sub = function(a, b)
	return makeVec(VEC_TYPE[a], a.x - b.x, a.y - b.y, a.z and (a.z - (b.z or 0)), a.w)
end
vecMeta.__mul = function(a, b)
	if type(a) == "number" then
		a, b = b, a
	end
	return makeVec(VEC_TYPE[a], a.x * b, a.y * b, a.z and a.z * b, a.w)
end
vecMeta.__div = function(a, b)
	return makeVec(VEC_TYPE[a], a.x / b, a.y / b, a.z and a.z / b, a.w)
end
vecMeta.__len = function(v)
	return math.sqrt(v.x * v.x + v.y * v.y + (v.z or 0) * (v.z or 0))
end
vecMeta.__index = function(v, k)
	if k == "xyz" then
		return vector3(v.x, v.y, v.z)
	elseif k == "xy" then
		return vector2(v.x, v.y)
	end
	return nil
end
vecMeta.__tostring = function(v)
	return ("vector3(%.2f, %.2f, %.2f)"):format(v.x, v.y, v.z or 0)
end

local function vtype(value)
	return VEC_TYPE[value] or type(value)
end

local function dist(a, b)
	local dx, dy, dz = a.x - b.x, a.y - b.y, (a.z or 0) - (b.z or 0)
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-------------------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------------------

--- GTA's joaat, as a signed 32-bit number like GetHashKey returns.
local function joaat(text)
	text = tostring(text):lower()
	local hash = 0
	for i = 1, #text do
		hash = (hash + text:byte(i)) & 0xFFFFFFFF
		hash = (hash + (hash << 10)) & 0xFFFFFFFF
		hash = (hash ~ (hash >> 6)) & 0xFFFFFFFF
	end
	hash = (hash + (hash << 3)) & 0xFFFFFFFF
	hash = (hash ~ (hash >> 11)) & 0xFFFFFFFF
	hash = (hash + (hash << 15)) & 0xFFFFFFFF
	if hash >= 0x80000000 then
		hash = hash - 0x100000000
	end
	return hash
end
World.joaat = joaat

--- What msgpack does to a value on the wire: a copy (vectors stay vectors).
local function copy(value, seen)
	if type(value) ~= "table" then
		return value
	end
	seen = seen or {}
	if seen[value] then
		return seen[value]
	end
	if VEC_TYPE[value] then
		return makeVec(VEC_TYPE[value], value.x, value.y, value.z, value.w)
	end
	local out = {}
	seen[value] = out
	for k, v in pairs(value) do
		out[copy(k, seen)] = copy(v, seen)
	end
	return out
end
World.copy = copy

--- An argument list as it arrives: copied, trailing nils dropped.
local function wire(...)
	local args = table.pack(...)
	local n = args.n
	while n > 0 and args[n] == nil do
		n = n - 1
	end
	local out = { n = n }
	for i = 1, n do
		out[i] = copy(args[i])
	end
	return out
end

--- Plates compare as MySQL's default collation does: case and trailing spaces ignored.
local function samePlate(a, b)
	if type(a) ~= "string" or type(b) ~= "string" then
		return false
	end
	return a:gsub("%s+$", ""):lower() == b:gsub("%s+$", ""):lower()
end
World.samePlate = samePlate

local function padPlate(plate)
	return ("%-8s"):format(plate)
end

-------------------------------------------------------------------------------------------
-- The world
-------------------------------------------------------------------------------------------

function World.new(opts)
	opts = opts or {}
	local w = setmetatable({
		now = 0,
		seq = 0,
		tasks = {},
		errors = {},
		prints = {},
		unknown = {}, -- [native name] = calls, natives with no fake
		entities = {},
		nextEntity = 100,
		nextNetId = 1,
		players = {}, -- [serverId] = player
		clients = {}, -- list of client records
		db = { owned_vehicles = {}, impound_vehicle_htb = {}, users = {}, nextImpoundId = 1, log = {} },
		flags = {}, -- suspiciousActivity hook calls
		keys = {}, -- Keys.give / Keys.remove calls
		money = {}, -- [identifier] = { cash = n, bank = n }
		jobs = {}, -- [identifier] = job name
		dropped = {},
		waypoints = {},
		resources = opts.resources or {},
		config = opts.config or {}, -- applied over Config.lua after it loads
		fakeExports = opts.exports or {}, -- other resources' exports: [resource] = { fn = function(self, ...) }
	}, World)
	return w
end

-------------------------------------------------------------------------------------------
-- Scheduler
-------------------------------------------------------------------------------------------

function World:_schedule(task, at)
	self.seq = self.seq + 1
	task.wakeAt = at
	task.seq = self.seq
	self.tasks[#self.tasks + 1] = task
end

function World:_resume(task, ...)
	local ok, request = coroutine.resume(task.co, ...)
	if not ok then
		local trace = debug.traceback(task.co, tostring(request))
		self.errors[#self.errors + 1] = { err = tostring(request), trace = trace }
		return
	end
	if coroutine.status(task.co) == "dead" then
		if task.onDone then
			task.onDone()
		end
		return
	end
	if type(request) == "table" and request.await then
		local p = request.await
		if p.done then
			self:_schedule(task, self.now)
		else
			p.waiters[#p.waiters + 1] = task
		end
	else
		local ms = type(request) == "table" and request.wait or 0
		self:_schedule(task, self.now + ms)
	end
end

--- Start fn as a thread now (it runs until its first Wait). Returns the task.
function World:spawn(fn, ...)
	local task = { co = coroutine.create(fn) }
	self:_resume(task, ...)
	return task
end

--- Move the clock on by ms, running everything that falls due, in order.
function World:advance(ms)
	local target = self.now + (ms or 0)
	local steps = 0
	while true do
		local best
		for i, task in ipairs(self.tasks) do
			if task.wakeAt <= target then
				local b = best and self.tasks[best]
				if not b or task.wakeAt < b.wakeAt or (task.wakeAt == b.wakeAt and task.seq < b.seq) then
					best = i
				end
			end
		end
		if not best then
			break
		end
		local task = table.remove(self.tasks, best)
		if task.wakeAt > self.now then
			self.now = task.wakeAt
		end
		if task.fn then
			local ok, err = pcall(task.fn)
			if not ok then
				self.errors[#self.errors + 1] = { err = tostring(err), trace = tostring(err) }
			end
		else
			self:_resume(task)
		end
		steps = steps + 1
		if steps > 200000 then
			error("the fake scheduler ran 200000 steps without reaching the target time", 2)
		end
	end
	self.now = target
end

--- Let everything that is in flight finish (network round trips, short Waits).
function World:settle(ms)
	self:advance(ms or 200)
end

--- Fail if any thread raised an error.
function World:assertNoErrors()
	if #self.errors > 0 then
		error("errors inside threads:\n" .. self.errors[1].trace, 2)
	end
end

local function newPromise(w)
	local p = { done = false, waiters = {} }
	local function settle(value, rejected)
		if p.done then
			return
		end
		p.done, p.value, p.rejected = true, value, rejected
		for _, task in ipairs(p.waiters) do
			w:_schedule(task, w.now)
		end
		p.waiters = {}
	end
	function p:resolve(value)
		settle(value, false)
	end
	function p:reject(value)
		settle(value, true)
	end
	return p
end

-------------------------------------------------------------------------------------------
-- Entities
-------------------------------------------------------------------------------------------

function World:_newEntity(e)
	self.nextEntity = self.nextEntity + 1
	e.id = self.nextEntity
	e.state = e.state or {}
	e.exists = true
	self.entities[e.id] = e
	return e
end

--- A vehicle in the world. opts: plate, model (name or hash), coords, heading, owner (player
-- server id controlling it), networked (default true), body, engine, fuel.
function World:addVehicle(opts)
	local model = type(opts.model) == "string" and joaat(opts.model) or opts.model or joaat("adder")
	local v = self:_newEntity({
		kind = "vehicle",
		model = model,
		plate = padPlate(opts.plate or "XXXX"),
		coords = opts.coords or vector3(0, 0, 0),
		heading = opts.heading or 0.0,
		seats = {},
		owner = opts.owner,
		body = opts.body or 1000.0,
		engine = opts.engine or 1000.0,
		fuel = opts.fuel or 65.0,
		locked = 1,
	})
	if opts.networked ~= false then
		v.netId = self.nextNetId
		self.nextNetId = self.nextNetId + 1
	end
	return v
end

function World:vehiclesWithPlate(plate)
	local list = {}
	for _, e in pairs(self.entities) do
		if e.exists and e.kind == "vehicle" and samePlate(e.plate:gsub("^%s+", ""), plate) then
			list[#list + 1] = e
		end
	end
	return list
end

function World:entityByNetId(netId)
	for _, e in pairs(self.entities) do
		if e.exists and e.netId == netId then
			return e
		end
	end
	return nil
end

function World:deleteEntity(id)
	local e = self.entities[id]
	if not e then
		return
	end
	e.exists = false
	for seat, pedId in pairs(e.seats or {}) do
		local ped = self.entities[pedId]
		if ped then
			ped.vehicle = nil
			ped.lastVehicle = e.id
		end
		e.seats[seat] = nil
	end
end

--- Put a player's ped in a vehicle seat (-1 = driver).
function World:seat(player, vehicle, seat)
	local ped = self.entities[player.ped]
	if ped.vehicle then
		self:leave(player)
	end
	vehicle.seats[seat or -1] = ped.id
	ped.vehicle = vehicle.id
	ped.seat = seat or -1
	ped.coords = vehicle.coords
end

function World:leave(player)
	local ped = self.entities[player.ped]
	local vehicle = ped.vehicle and self.entities[ped.vehicle]
	if vehicle then
		vehicle.seats[ped.seat] = nil
		ped.lastVehicle = vehicle.id
	end
	ped.vehicle, ped.seat = nil, nil
end

--- Move a player (and the vehicle they drive).
function World:moveTo(player, coords)
	local ped = self.entities[player.ped]
	ped.coords = coords
	local vehicle = ped.vehicle and self.entities[ped.vehicle]
	if vehicle and ped.seat == -1 then
		vehicle.coords = coords
	end
end

-------------------------------------------------------------------------------------------
-- Database rows
-------------------------------------------------------------------------------------------

--- An owned vehicle row. opts: owner, plate, model, type ("car"), stored (true),
-- pound (0), name, props (extra vehicle json fields), job.
function World:addVehicleRow(opts)
	local model = type(opts.model) == "string" and joaat(opts.model) or opts.model or joaat("adder")
	local props = { model = model, plate = opts.plate, bodyHealth = 1000.0, engineHealth = 1000.0, fuelLevel = 65.0 }
	for k, v in pairs(opts.props or {}) do
		props[k] = v
	end
	local row = {
		owner = opts.owner,
		plate = opts.plate,
		vehicle = opts.vehicleJson or Json.encode(props),
		type = opts.type or "car",
		job = opts.job,
		stored = opts.stored ~= false,
		pound_htb = opts.pound or 0,
		vehiclename = opts.name,
	}
	table.insert(self.db.owned_vehicles, row)
	return row
end

function World:row(plate)
	for _, row in ipairs(self.db.owned_vehicles) do
		if samePlate(row.plate, plate) then
			return row
		end
	end
	return nil
end

--- An impound record. opts: plate, impoundName ("LosSantos"), releaseIn (seconds from now,
-- default 0 = already released), releaseDateTime (raw string), allowPersonal (true),
-- price (0), reason, by, active (1). Also sets the vehicle's pound flag.
function World:addImpound(opts)
	local release = opts.releaseDateTime
	if release == nil and not opts.noRelease then
		release = os.date("%Y-%m-%d %H:%M:%S", self:clock() + (opts.releaseIn or 0))
	end
	local rec = {
		id = self.db.nextImpoundId,
		vehiclePlate = opts.plate,
		impoundName = opts.impoundName or "LosSantos",
		reasonForImpound = opts.reason,
		releaseDateTime = release,
		allowPersonalUnimpound = opts.allowPersonal ~= false,
		priceToRelease = opts.price or 0,
		impoundedByUser = opts.by or "char1:police",
		active = opts.active == false and false or true,
	}
	self.db.nextImpoundId = self.db.nextImpoundId + 1
	table.insert(self.db.impound_vehicle_htb, rec)
	local row = self:row(opts.plate)
	if row and rec.active then
		row.pound_htb = 1
	end
	return rec
end

function World:activeImpounds(plate)
	local list = {}
	for _, rec in ipairs(self.db.impound_vehicle_htb) do
		if rec.active and (plate == nil or samePlate(rec.vehiclePlate, plate)) then
			list[#list + 1] = rec
		end
	end
	return list
end

--- The fake wall clock in seconds (os.time() inside the resource).
function World:clock()
	return EPOCH + math.floor(self.now / 1000)
end

-------------------------------------------------------------------------------------------
-- oxmysql
-------------------------------------------------------------------------------------------

local function toInt(n)
	n = tonumber(n)
	if not n then
		return nil
	end
	return math.tointeger(math.floor(n)) or math.floor(n)
end

local QUERIES = {}

QUERIES.SqlGetAllVehicles = function(db, p)
	local out = {}
	for _, r in ipairs(db.owned_vehicles) do
		if r.owner == p["@identifier"] and r.type == p["@type"] and r.job == nil then
			local props = Json.decode(r.vehicle) or {}
			out[#out + 1] = {
				model = toInt(props.model),
				body = toInt(props.bodyHealth),
				engine = toInt(props.engineHealth),
				fuel = toInt(props.fuelLevel),
				stored = r.stored,
				pound = r.pound_htb,
				vehiclename = r.vehiclename,
				plate = r.plate,
			}
		end
	end
	return out
end

QUERIES.SqlGetVehicle = function(db, p)
	for _, r in ipairs(db.owned_vehicles) do
		if r.owner == p["@identifier"] and samePlate(r.plate, p["@plate"]) then
			return { { vehicle = r.vehicle, stored = r.stored, pound = r.pound_htb, vehiclename = r.vehiclename, plate = r.plate, type = r.type } }
		end
	end
	return {}
end

QUERIES.SqlGetVehicleByPlate = function(db, p)
	for _, r in ipairs(db.owned_vehicles) do
		if samePlate(r.plate, p["@plate"]) then
			return { { owner = r.owner, vehicle = r.vehicle, stored = r.stored, pound = r.pound_htb, plate = r.plate, type = r.type } }
		end
	end
	return {}
end

QUERIES.SqlSetVehicleStored = function(db, p)
	local n = 0
	for _, r in ipairs(db.owned_vehicles) do
		if r.owner == p["@identifier"] and samePlate(r.plate, p["@plate"]) then
			r.stored = p["@stored"] == 1 or p["@stored"] == true
			n = n + 1
		end
	end
	return n
end

QUERIES.SqlSaveAndStoreVehicle = function(db, p)
	local n = 0
	for _, r in ipairs(db.owned_vehicles) do
		if samePlate(r.plate, p["@plate"]) then
			r.vehicle = p["@vehicle"]
			r.stored = p["@stored"] == 1 or p["@stored"] == true
			n = n + 1
		end
	end
	return n
end

QUERIES.SqlSetVehicleName = function(db, p)
	local n = 0
	for _, r in ipairs(db.owned_vehicles) do
		if r.owner == p["@identifier"] and samePlate(r.plate, p["@plate"]) then
			r.vehiclename = p["@newName"]
			n = n + 1
		end
	end
	return n
end

QUERIES.SqlTransferOwnership = function(db, p)
	local n = 0
	for _, r in ipairs(db.owned_vehicles) do
		if r.owner == p["@currentOwner"] and samePlate(r.plate, p["@plate"]) then
			r.owner = p["@newOwner"]
			n = n + 1
		end
	end
	return n
end

QUERIES.SqlImpoundVehicle = function(db, p)
	local n = 0
	for _, r in ipairs(db.owned_vehicles) do
		if samePlate(r.plate, p["@plate"]) then
			r.pound_htb = p["@pound"]
			n = n + 1
		end
	end
	return n
end

QUERIES.SqlAddImpoundEntry = function(db, p)
	local rec = {
		id = db.nextImpoundId,
		vehiclePlate = p["@vehiclePlate"],
		impoundName = p["@impoundName"],
		reasonForImpound = p["@reasonForImpound"],
		releaseDateTime = p["@releaseDateTime"],
		allowPersonalUnimpound = p["@allowPersonalUnimpound"] == true or p["@allowPersonalUnimpound"] == 1,
		priceToRelease = p["@priceToRelease"],
		impoundedByUser = p["@impoundedByUser"],
		active = true,
	}
	db.nextImpoundId = db.nextImpoundId + 1
	table.insert(db.impound_vehicle_htb, rec)
	return rec.id
end

local function joinImpounds(db, where)
	local out = {}
	for _, iv in ipairs(db.impound_vehicle_htb) do
		for _, ov in ipairs(db.owned_vehicles) do
			if samePlate(ov.plate, iv.vehiclePlate) and where(ov, iv) then
				out[#out + 1] = { ov = ov, iv = iv }
			end
		end
	end
	return out
end

QUERIES.SqlGetImpoundedPlayerVehicles = function(db, p)
	local out = {}
	for _, j in ipairs(joinImpounds(db, function(ov, iv)
		return ov.pound_htb == 1 and ov.owner == p["@license"] and iv.active
	end)) do
		local props = Json.decode(j.ov.vehicle) or {}
		out[#out + 1] = {
			type = j.ov.type,
			plate = j.ov.plate,
			displayName = j.ov.vehiclename,
			model = toInt(props.model),
			priceToRelease = j.iv.priceToRelease,
			impoundId = j.iv.impoundName,
			impoundVehicleId = j.iv.id,
			releaseDateTime = j.iv.releaseDateTime,
			allowPersonalUnimpound = j.iv.allowPersonalUnimpound,
			canRetrieveHere = j.iv.impoundName == p["@impoundName"] and 1 or 0,
		}
	end
	return out
end

QUERIES.SqlGetActiveImpoundByPlate = function(db, p)
	local best
	for _, j in ipairs(joinImpounds(db, function(ov, iv)
		return samePlate(ov.plate, p["@plate"]) and ov.pound_htb == 1 and iv.active
	end)) do
		if not best or j.iv.id > best.iv.id then
			best = j
		end
	end
	if not best then
		return {}
	end
	return {
		{
			owner = best.ov.owner,
			priceToRelease = best.iv.priceToRelease,
			impoundName = best.iv.impoundName,
			allowPersonalUnimpound = best.iv.allowPersonalUnimpound,
			releaseDateTime = best.iv.releaseDateTime,
		},
	}
end

QUERIES.SqlGetAllActiveImpounds = function(db)
	local out = {}
	for _, j in ipairs(joinImpounds(db, function(ov, iv)
		return ov.pound_htb == 1 and iv.active
	end)) do
		local props = Json.decode(j.ov.vehicle) or {}
		local user
		for _, u in ipairs(db.users) do
			if u.identifier == j.ov.owner then
				user = u
			end
		end
		local parts = {}
		if user and user.firstname then
			parts[#parts + 1] = user.firstname
		end
		if user and user.lastname then
			parts[#parts + 1] = user.lastname
		end
		out[#out + 1] = {
			type = j.ov.type,
			plate = j.ov.plate,
			displayName = j.ov.vehiclename,
			model = toInt(props.model),
			owner = j.ov.owner,
			ownerName = table.concat(parts, " "),
			priceToRelease = j.iv.priceToRelease,
			impoundId = j.iv.impoundName,
			reasonForImpound = j.iv.reasonForImpound,
			releaseDateTime = j.iv.releaseDateTime,
			allowPersonalUnimpound = j.iv.allowPersonalUnimpound,
		}
	end
	return out
end

QUERIES.SqlReleaseImpoundVehicle = function(db, p)
	local n = 0
	for _, j in ipairs(joinImpounds(db, function(ov)
		return samePlate(ov.plate, p["@plate"])
	end)) do
		j.iv.active = false
		j.ov.pound_htb = 0
		j.ov.stored = false
		n = n + 1
	end
	return n
end

function World:_mysql(env)
	local w = self
	local function queryName(handle)
		for name, entry in pairs(env.Queries or {}) do
			if entry.query == handle then
				return name
			end
		end
		error("unknown query handle: " .. tostring(handle), 3)
	end
	local function run(handle, params)
		local name = queryName(handle)
		local fn = QUERIES[name]
		assert(fn, "the fake database has no query " .. name)
		w.db.log[#w.db.log + 1] = { name = name, params = copy(params or {}) }
		if w.dbDown then
			error("database unavailable", 0)
		end
		return fn(w.db, params or {})
	end
	-- oxmysql's await functions yield the calling thread, like a real round trip
	local function roundTrip()
		if coroutine.isyieldable() then
			coroutine.yield({ wait = 1 })
		end
	end
	return {
		ready = function(cb)
			w:spawn(cb)
		end,
		Async = {
			store = function(query, cb)
				cb(query)
			end,
		},
		single = {
			await = function(handle, params)
				roundTrip()
				local rows = run(handle, params)
				return rows[1]
			end,
		},
		query = {
			await = function(handle, params)
				roundTrip()
				return run(handle, params)
			end,
		},
		update = {
			await = function(handle, params)
				roundTrip()
				return run(handle, params)
			end,
		},
		insert = {
			await = function(handle, params)
				roundTrip()
				return run(handle, params)
			end,
		},
	}
end

-------------------------------------------------------------------------------------------
-- Environments
-------------------------------------------------------------------------------------------

-- Capitalised globals that are the resource's own tables (read with `X = X or {}`), not natives
local NOT_NATIVES = {
	Callbacks = true, Config = true, Zones = true, Framework = true, Keys = true, Notify = true,
	Queries = true, Security = true, Locales = true, HTB = true, HtbGarageUtil = true,
}

local LUA_GLOBALS = {
	"assert", "error", "ipairs", "next", "pairs", "pcall", "xpcall", "print", "rawequal", "rawget",
	"rawlen", "rawset", "select", "setmetatable", "getmetatable", "tonumber", "tostring", "type",
	"string", "table", "math", "coroutine", "utf8", "load", "loadfile", "require", "package", "debug",
}

--- A fresh global environment for one side. Unknown capitalised names are recorded no-op natives.
function World:_env(side, label)
	local w = self
	local base = {}
	for _, name in ipairs(LUA_GLOBALS) do
		base[name] = _G[name]
	end
	base.os = {
		time = function(t)
			if t then
				return os.time(t)
			end
			return w:clock()
		end,
		date = function(fmt, t)
			return os.date(fmt, t or w:clock())
		end,
		clock = os.clock,
		getenv = os.getenv,
	}
	base.type = vtype
	base.vector2, base.vector3, base.vector4, base.vec = vector2, vector3, vector4, vector3
	base.json = { encode = Json.encode, decode = Json.decode }
	base._G = nil

	local env = {}
	setmetatable(env, {
		__index = function(_, key)
			local value = base[key]
			if value ~= nil then
				return value
			end
			if type(key) == "string" and key:match("^%u%l") and not NOT_NATIVES[key] then
				-- A native nobody faked: a no-op returning nil, counted
				local fn = function()
					w.unknown[key] = (w.unknown[key] or 0) + 1
					return nil
				end
				rawset(env, key, fn)
				return fn
			end
			return nil
		end,
	})
	env._G = env
	env.print = function(...)
		local parts = table.pack(...)
		for i = 1, parts.n do
			parts[i] = tostring(parts[i])
		end
		w.prints[#w.prints + 1] = ("[%s] %s"):format(label, table.concat(parts, "\t"))
	end

	-- Threads
	env.Wait = function(ms)
		ms = tonumber(ms) or 0
		coroutine.yield({ wait = ms <= 0 and FRAME_MS or ms })
	end
	env.CreateThread = function(fn)
		w:spawn(fn)
	end
	env.SetTimeout = function(ms, fn)
		local task = { fn = fn }
		w:_schedule(task, w.now + ms)
	end
	env.promise = {
		new = function()
			return newPromise(w)
		end,
	}
	env.Citizen = {
		CreateThread = env.CreateThread,
		CreateThreadNow = env.CreateThread,
		Wait = env.Wait,
		SetTimeout = env.SetTimeout,
		Await = function(p)
			if not p.done then
				coroutine.yield({ await = p })
			end
			if p.rejected then
				error(p.value, 2)
			end
			return p.value
		end,
		Trace = function(text)
			w.prints[#w.prints + 1] = ("[%s] %s"):format(label, tostring(text))
		end,
	}

	env.GetCurrentResourceName = function()
		return RESOURCE
	end
	env.GetResourceState = function(name)
		return w.resources[name] or "missing"
	end
	env.GetGameTimer = function()
		return w.now
	end
	env.IsDuplicityVersion = function()
		return side == "server"
	end
	env.GetHashKey = joaat
	env.Cos = function(deg)
		return math.cos(math.rad(deg))
	end
	env.Sin = function(deg)
		return math.sin(math.rad(deg))
	end

	-- Entities (one space for both sides)
	local function ent(id)
		local e = w.entities[id]
		return e and e.exists and e or nil
	end
	env.DoesEntityExist = function(id)
		return ent(id) ~= nil
	end
	env.GetEntityCoords = function(id)
		local e = ent(id)
		return e and vector3(e.coords.x, e.coords.y, e.coords.z) or vector3(0, 0, 0)
	end
	env.GetEntityHeading = function(id)
		local e = ent(id)
		return e and e.heading or 0.0
	end
	env.GetEntityModel = function(id)
		local e = ent(id)
		return e and e.model or 0
	end
	env.GetEntityType = function(id)
		local e = ent(id)
		if not e then
			return 0
		end
		return e.kind == "ped" and 1 or e.kind == "vehicle" and 2 or 3
	end
	env.IsEntityAVehicle = function(id)
		local e = ent(id)
		return e ~= nil and e.kind == "vehicle"
	end
	env.GetVehicleNumberPlateText = function(id)
		local e = ent(id)
		return e and e.plate or ""
	end
	env.SetVehicleNumberPlateText = function(id, text)
		local e = ent(id)
		if e then
			e.plate = padPlate(text)
		end
	end
	env.GetPedInVehicleSeat = function(id, seat)
		local e = ent(id)
		return e and e.seats[seat] or 0
	end
	env.NetworkGetEntityFromNetworkId = function(netId)
		local e = w:entityByNetId(netId)
		return e and e.id or 0
	end
	env.NetworkGetNetworkIdFromEntity = function(id)
		local e = ent(id)
		return e and e.netId or 0
	end
	env.DeleteEntity = function(id)
		w:deleteEntity(id)
	end
	env.SetVehicleDoorsLocked = function(id, status)
		local e = ent(id)
		if e then
			e.locked = status
		end
	end
	env.Entity = function(id)
		local e = w.entities[id]
		return {
			state = setmetatable({
				set = function(_, key, value)
					e.state[key] = copy(value)
					w:_stateChanged(e, key, value)
				end,
			}, {
				__index = function(_, key)
					return e.state[key]
				end,
			}),
		}
	end

	return env
end

function World:_stateChanged(entity, key, value)
	for _, client in ipairs(self.clients) do
		for _, h in ipairs(client.stateHandlers) do
			if h.key == nil or h.key == key then
				self:spawn(h.fn, "entity:" .. tostring(entity.netId), key, copy(value))
			end
		end
	end
end

local function loadInto(env, path)
	local file = path:sub(1, 1) == "@" and ("/deps/" .. path:sub(2)) or (ROOT .. "/" .. path)
	local chunk, err = loadfile(file, "t", env)
	if not chunk then
		error("could not load " .. path .. ": " .. tostring(err), 3)
	end
	chunk()
end

local function applyConfig(env, overrides)
	for key, value in pairs(overrides) do
		if type(value) == "table" and type(env.Config[key]) == "table" and not value[1] then
			for k, v in pairs(value) do
				env.Config[key][k] = v
			end
		else
			env.Config[key] = value
		end
	end
end

-------------------------------------------------------------------------------------------
-- The server
-------------------------------------------------------------------------------------------

--- Load the server side. opts.files: extra files to load first (e.g. "@htb_callbacks/import.lua").
function World:startServer(opts)
	opts = opts or {}
	local w = self
	local env = self:_env("server", "server")
	self.server = env
	local handlers, netEvents, commands, exports = {}, {}, {}, {}
	self.serverHandlers, self.serverNet, self.serverCommands, self.serverExports = handlers, netEvents, commands, exports

	env.AddEventHandler = function(name, fn)
		handlers[name] = handlers[name] or {}
		table.insert(handlers[name], fn)
	end
	env.RegisterNetEvent = function(name, fn)
		netEvents[name] = true
		if fn then
			env.AddEventHandler(name, fn)
		end
	end
	env.TriggerEvent = function(name, ...)
		if name == "htb_garage:server:suspiciousActivity" then
			w.flags[#w.flags + 1] = { player = (...), event = select(2, ...), reason = select(3, ...) }
		end
		for _, fn in ipairs(handlers[name] or {}) do
			fn(...)
		end
	end
	env.TriggerClientEvent = function(name, target, ...)
		local args = wire(...)
		w.sent = w.sent or {}
		w.sent[#w.sent + 1] = { name = name, target = target, args = args }
		-- Delivered after the network's latency, to whoever is connected by then
		w:_later(function()
			for _, client in ipairs(w.clients) do
				if (target == -1 or tonumber(target) == client.id) and client.net[name] and client.connected then
					for _, fn in ipairs(client.handlers[name] or {}) do
						w:spawn(fn, table.unpack(copy(args), 1, args.n))
					end
				end
			end
		end)
	end
	env.RegisterCommand = function(name, fn, restricted)
		commands[name] = { fn = fn, restricted = restricted }
	end
	env.exports = setmetatable({}, {
		__call = function(_, name, fn)
			exports[name] = fn
		end,
		__index = function(_, resource)
			-- another resource's exports, faked by a spec (World.new({ exports = { [resource] = { ... } } }))
			local fake = w.fakeExports[resource]
			if fake then
				return fake
			end
			error("the server called an export of " .. tostring(resource) .. ", which the tests don't fake", 2)
		end,
	})

	-- Players
	env.GetPlayers = function()
		local list = {}
		for id, p in pairs(w.players) do
			if p.connected then
				list[#list + 1] = tostring(id)
			end
		end
		table.sort(list, function(a, b)
			return tonumber(a) < tonumber(b)
		end)
		return list
	end
	env.GetPlayerName = function(id)
		local p = w.players[tonumber(id)]
		return p and p.connected and p.name or nil
	end
	env.GetPlayerPed = function(id)
		local p = w.players[tonumber(id)]
		return p and p.connected and p.ped or 0
	end
	env.GetPlayerIdentifiers = function(id)
		local p = w.players[tonumber(id)]
		return p and copy(p.identifiers) or {}
	end
	env.DropPlayer = function(id, reason)
		w.dropped[#w.dropped + 1] = { id = tonumber(id), reason = reason }
	end
	env.GetAllVehicles = function()
		local list = {}
		for id, e in pairs(w.entities) do
			if e.exists and e.kind == "vehicle" and e.netId then
				list[#list + 1] = id
			end
		end
		table.sort(list)
		return list
	end
	env.CreateVehicleServerSetter = function(model, vtypeName, x, y, z, heading)
		local v = w:addVehicle({ model = model, coords = vector3(x, y, z), heading = heading, plate = "SRV" })
		v.serverType = vtypeName
		-- the server hands it to the nearest player (the one releasing it, in the tests)
		v.owner = w.nearestPlayerTo and w:nearestPlayerTo(v.coords) or nil
		return v.id
	end
	env.SetEntityOrphanMode = function(id, mode)
		local e = w.entities[id]
		if e then
			e.orphanMode = mode
		end
	end

	env.MySQL = self:_mysql(env)

	-- The real files, in manifest order, with test adapters in place of ESX and a keys
	-- resource (Bridge/framework/server/*.lua and Bridge/keys/*.lua aren't loaded)
	for _, path in ipairs(opts.files or {}) do
		loadInto(env, path)
	end
	loadInto(env, "locales/locale.lua")
	loadInto(env, "locales/en.lua")
	loadInto(env, "common.lua")
	loadInto(env, "constants.lua")
	loadInto(env, "Config.lua")
	applyConfig(env, self.config)
	for _, path in ipairs({ "Configs/Aircraft.lua", "Configs/Docks.lua", "Configs/Garages.lua", "Configs/Impounds.lua" }) do
		loadInto(env, path)
	end
	loadInto(env, "Server/utils.lua")
	loadInto(env, "Server/security.lua")
	loadInto(env, "Bridge/registry.lua")
	env.RegisterAdapter("framework", "esx", {
		getIdentifier = function(playerId)
			local p = w.players[tonumber(playerId)]
			return p and p.connected and p.identifier or nil
		end,
		getPlayerNames = function()
			local names = {}
			for id, p in pairs(w.players) do
				if p.connected then
					names[id] = p.name
				end
			end
			return names
		end,
		getJob = function(playerId)
			local p = w.players[tonumber(playerId)]
			return p and p.job and { name = p.job, grade = "boss" } or nil
		end,
		getBalance = function(playerId, account)
			local p = w.players[tonumber(playerId)]
			return p and p.money[account] or 0
		end,
		removeMoney = function(playerId, account, amount)
			local p = w.players[tonumber(playerId)]
			if not p then
				return false
			end
			p.money[account] = (p.money[account] or 0) - amount
			w.charges = w.charges or {}
			w.charges[#w.charges + 1] = { player = tonumber(playerId), account = account, amount = amount }
			return true
		end,
	})
	loadInto(env, "Bridge/queries/esx.lua")
	-- The ESX tables through oxmysql (faked above): the SQL data adapter with ESX's queries
	loadInto(env, "Bridge/data/sql.lua")
	env.Config.Data = env.Config.Data or "esx"
	-- More adapters a spec wants (another framework's, another store's), picked by its config
	for _, path in ipairs(opts.adapters or {}) do
		loadInto(env, path)
	end
	env.RegisterAdapter("keys", "test", {
		detect = function()
			return true
		end,
		give = function(playerId, plate, lifetime)
			w.keys[#w.keys + 1] = { action = "give", player = playerId, plate = plate, lifetime = lifetime }
		end,
		remove = function(playerId, plate)
			w.keys[#w.keys + 1] = { action = "remove", player = playerId, plate = plate }
		end,
	})
	loadInto(env, "Bridge/init_server.lua")
	loadInto(env, "Server/main.lua")
	self:advance(0) -- MySQL.ready
	return env
end

--- The player nearest to a position (who OneSync would make the entity's owner).
function World:nearestPlayerTo(coords)
	local best, bestDistance
	for id, p in pairs(self.players) do
		if p.connected then
			local d = dist(self.entities[p.ped].coords, coords)
			if not bestDistance or d < bestDistance then
				best, bestDistance = id, d
			end
		end
	end
	return best
end

--- Fire a server event handler as if a client sent it (a cheat calling events directly).
function World:clientSends(player, name, ...)
	if not self.serverNet[name] then
		return false
	end
	self:_deliverToServer(player, name, wire(...))
	return true
end

--- Run fn after the network's latency (5 ms each way unless w.latency says otherwise).
function World:_later(fn)
	self:_schedule({ fn = fn }, self.now + (self.latency or 5))
end

--- A client's net event reaching the server: each handler in its own thread, `source` set.
function World:_deliverToServer(player, name, args)
	self:_later(function()
		if not player.connected then
			return
		end
		for _, fn in ipairs(self.serverHandlers[name] or {}) do
			self.server.source = player.id
			self:spawn(fn, table.unpack(args, 1, args.n))
			self.server.source = nil
		end
	end)
end

function World:serverCommand(name, playerId, args)
	local command = self.serverCommands[name]
	assert(command, "no server command " .. name)
	self.server.source = playerId
	self:spawn(command.fn, playerId, args or {}, name)
	self.server.source = nil
end

function World:dropPlayer(player)
	player.connected = false
	if player.client then
		player.client.connected = false
	end
	local ped = self.entities[player.ped]
	if ped then
		self:leave(player)
		ped.exists = false
	end
	for _, fn in ipairs(self.serverHandlers.playerDropped or {}) do
		self.server.source = player.id
		self:spawn(fn, "Exiting")
		self.server.source = nil
	end
end

-------------------------------------------------------------------------------------------
-- Players and their game clients
-------------------------------------------------------------------------------------------

--- A connected player with a ped and a game client running the client files.
-- opts: id, name, identifier, job, cash, bank, coords, extraIdentifiers, noClient, files
function World:addPlayer(opts)
	opts = opts or {}
	self.nextPlayerId = (self.nextPlayerId or 0) + 1
	local id = opts.id or self.nextPlayerId
	local ped = self:_newEntity({ kind = "ped", coords = opts.coords or vector3(0, 0, 0), heading = 0.0 })
	local identifier = opts.identifier or ("char1:" .. (opts.name or ("player" .. id)):lower())
	local identifiers = { "license:" .. identifier:gsub("^char%d+:", "") }
	for _, extra in ipairs(opts.extraIdentifiers or {}) do
		identifiers[#identifiers + 1] = extra
	end
	local player = {
		id = id,
		name = opts.name or ("Player" .. id),
		identifier = identifier,
		identifiers = identifiers,
		job = opts.job,
		money = { cash = opts.cash or 0, bank = opts.bank or 0 },
		ped = ped.id,
		connected = true,
	}
	self.players[id] = player
	if not opts.noClient then
		player.client = self:_startClient(player, opts.files or self.clientFiles or {})
	end
	return player
end

function World:_startClient(player, files)
	local w = self
	local env = self:_env("client", "client " .. player.id)
	local client = {
		id = player.id,
		player = player,
		env = env,
		connected = true,
		handlers = {},
		net = {},
		nuiCallbacks = {},
		commands = {},
		stateHandlers = {},
		suggestions = {},
		chat = {},
	}
	player.nui = {} -- every SendNUIMessage
	player.notifications = {} -- every Notify.send
	player.serverEventsSent = {} -- every TriggerServerEvent
	player.focus = false

	env.AddEventHandler = function(name, fn)
		client.handlers[name] = client.handlers[name] or {}
		table.insert(client.handlers[name], fn)
	end
	env.RegisterNetEvent = function(name, fn)
		client.net[name] = true
		if fn then
			env.AddEventHandler(name, fn)
		end
	end
	env.TriggerEvent = function(name, ...)
		if name == "chat:addSuggestion" then
			client.suggestions[(...)] = { help = select(2, ...), params = select(3, ...) }
		elseif name == "chat:addMessage" then
			client.chat[#client.chat + 1] = (...)
		end
		for _, fn in ipairs(client.handlers[name] or {}) do
			w:spawn(fn, ...)
		end
	end
	env.TriggerServerEvent = function(name, ...)
		player.serverEventsSent[#player.serverEventsSent + 1] = { name = name, args = wire(...) }
		if not w.serverNet[name] or not client.connected then
			return -- nobody registered it: dropped, as in FiveM
		end
		w:_deliverToServer(player, name, wire(...))
	end
	env.RegisterCommand = function(name, fn)
		client.commands[name] = fn
	end
	env.RegisterNUICallback = function(name, fn)
		client.nuiCallbacks[name] = fn
	end
	env.SendNUIMessage = function(message)
		player.nui[#player.nui + 1] = copy(message)
	end
	env.SetNuiFocus = function(focus)
		player.focus = focus == true
	end
	env.AddStateBagChangeHandler = function(key, bag, fn)
		client.stateHandlers[#client.stateHandlers + 1] = { key = key, bag = bag, fn = fn }
	end
	env.GetEntityFromStateBagName = function(bag)
		local netId = tonumber(bag:match("^entity:(%d+)$"))
		local e = netId and w:entityByNetId(netId)
		return e and e.id or 0
	end
	env.exports = setmetatable({}, {
		__index = function(_, resource)
			local fake = w.fakeExports[resource]
			if fake then
				return fake
			end
			error("the client called an export of " .. tostring(resource) .. ", which the tests don't fake", 2)
		end,
	})

	-- Natives about this player
	env.PlayerPedId = function()
		return player.ped
	end
	env.PlayerId = function()
		return player.id
	end
	env.GetPlayerServerId = function(index)
		return index
	end
	env.GetActivePlayers = function()
		local list = {}
		for id, p in pairs(w.players) do
			if p.connected then
				list[#list + 1] = id
			end
		end
		table.sort(list)
		return list
	end
	env.GetPlayerPed = function(index)
		local p = w.players[index]
		return p and p.ped or 0
	end
	env.NetworkIsSessionStarted = function()
		return true
	end
	env.IsPedInAnyVehicle = function(pedId)
		local ped = w.entities[pedId]
		return ped ~= nil and ped.vehicle ~= nil
	end
	env.GetVehiclePedIsIn = function(pedId, last)
		local ped = w.entities[pedId]
		if not ped then
			return 0
		end
		if ped.vehicle then
			return ped.vehicle
		end
		return last and ped.lastVehicle or 0
	end
	env.GetEntityForwardVector = function()
		return vector3(0.0, 1.0, 0.0)
	end
	env.GetGamePool = function(pool)
		local list = {}
		if pool == "CVehicle" then
			for id, e in pairs(w.entities) do
				if e.exists and e.kind == "vehicle" then
					list[#list + 1] = id
				end
			end
		end
		table.sort(list)
		return list
	end
	env.NetworkGetEntityIsNetworked = function(id)
		local e = w.entities[id]
		return e ~= nil and e.netId ~= nil
	end
	env.NetworkHasControlOfEntity = function(id)
		local e = w.entities[id]
		return e ~= nil and e.exists and e.owner == player.id
	end
	env.GetVehicleTrailerVehicle = function(id)
		local e = w.entities[id]
		if e and e.trailer then
			return true, e.trailer
		end
		return false, 0
	end
	env.GetDisplayNameFromVehicleModel = function(model)
		return (w.modelNames and w.modelNames[model]) or "CARNOTFOUND"
	end
	env.GetLabelText = function(name)
		return (w.labels and w.labels[name]) or "NULL"
	end
	env.IsPositionOccupied = function(x, y, z, range)
		local at = vector3(x, y, z)
		for _, e in pairs(w.entities) do
			if e.exists and (e.kind == "vehicle" or (e.kind == "ped" and e.id ~= player.ped)) then
				local d = math.sqrt((e.coords.x - at.x) ^ 2 + (e.coords.y - at.y) ^ 2)
				if d <= range then
					return true
				end
			end
		end
		return false
	end
	-- Shape tests: a vertical capsule finds vehicles (and peds) within its radius
	local shapeTests = {}
	env.StartShapeTestCapsule = function(x, y, _, _, _, _, radius)
		shapeTests[#shapeTests + 1] = { x = x, y = y, radius = radius }
		return #shapeTests
	end
	env.StartShapeTestRay = function()
		shapeTests[#shapeTests + 1] = { ray = true }
		return #shapeTests
	end
	env.GetShapeTestResult = function(handle)
		local t = shapeTests[handle]
		if t and not t.ray then
			for id, e in pairs(w.entities) do
				if e.exists and e.kind == "vehicle" then
					local d = math.sqrt((e.coords.x - t.x) ^ 2 + (e.coords.y - t.y) ^ 2)
					if d <= t.radius then
						return 2, true, e.coords, vector3(0, 0, 1), id
					end
				end
			end
		end
		return 2, false, vector3(0, 0, 0), vector3(0, 0, 0), 0
	end

	-- Spawning and driving
	env.HasModelLoaded = function()
		return true
	end
	env.IsModelInCdimage = function()
		return true
	end
	env.HasCollisionLoadedAroundEntity = function()
		return true
	end
	env.CreateVehicle = function(model, x, y, z, heading, networked)
		local v = w:addVehicle({
			model = model,
			coords = vector3(x, y, z),
			heading = heading,
			plate = "NEW" .. (w.nextEntity + 1),
			owner = player.id,
			networked = networked ~= false,
		})
		v.createdBy = player.id
		return v.id
	end
	env.TaskWarpPedIntoVehicle = function(pedId, vehicleId, seat)
		local vehicle = w.entities[vehicleId]
		if vehicle and vehicle.exists then
			w:seat(player, vehicle, seat)
		end
	end
	env.TaskLeaveVehicle = function(pedId, vehicleId)
		-- climbing out takes a moment
		env.SetTimeout(1500, function()
			local ped = w.entities[pedId]
			if ped and ped.vehicle == vehicleId then
				w:leave(player)
			end
		end)
	end
	env.SetEntityCoords = function(id, x, y, z)
		local e = w.entities[id]
		if e then
			if e.kind == "ped" and e.vehicle then
				w:leave(player)
			end
			e.coords = vector3(x, y, z)
		end
	end
	env.SetEntityHeading = function(id, heading)
		local e = w.entities[id]
		if e then
			e.heading = heading
		end
	end
	env.SetNewWaypoint = function(x, y)
		w.waypoints[#w.waypoints + 1] = { player = player.id, x = x, y = y }
	end
	env.SmashVehicleWindow = function(id, window)
		local e = w.entities[id]
		if e then
			e.smashed = e.smashed or {}
			e.smashed[window] = true
		end
	end
	env.SetVehicleTyreBurst = function(id, tyre)
		local e = w.entities[id]
		if e then
			e.burst = e.burst or {}
			e.burst[tyre] = true
		end
	end
	env.SetVehicleDoorBroken = function(id, door)
		local e = w.entities[id]
		if e then
			e.brokenDoors = e.brokenDoors or {}
			e.brokenDoors[door] = true
		end
	end

	-- What GetVehicleProperties reads (the rest are no-ops returning nil)
	local function vehicleField(field, default)
		return function(id)
			local e = w.entities[id]
			return e and e[field] or default
		end
	end
	local function setVehicleField(field)
		return function(id, value)
			local e = w.entities[id]
			if e then
				e[field] = value
			end
		end
	end
	env.GetVehicleBodyHealth = vehicleField("body", 1000.0)
	env.GetVehicleEngineHealth = vehicleField("engine", 1000.0)
	env.GetVehiclePetrolTankHealth = vehicleField("tank", 1000.0)
	env.GetVehicleFuelLevel = vehicleField("fuel", 65.0)
	env.GetVehicleDirtLevel = vehicleField("dirt", 0.0)
	env.GetVehicleOilLevel = vehicleField("oil", 5.0)
	env.SetVehicleBodyHealth = setVehicleField("body")
	env.SetVehicleEngineHealth = setVehicleField("engine")
	env.SetVehicleFuelLevel = setVehicleField("fuel")
	env.GetVehicleNumberPlateTextIndex = function()
		return 0
	end
	env.GetEntityBoneIndexByName = function()
		return -1
	end
	env.IsVehicleTyreBurst = function(id, tyre)
		local e = w.entities[id]
		return e ~= nil and e.burst ~= nil and e.burst[tyre] == true
	end
	env.IsVehicleWindowIntact = function(id, window)
		local e = w.entities[id]
		return not (e and e.smashed and e.smashed[window])
	end
	env.IsVehicleDoorDamaged = function(id, door)
		local e = w.entities[id]
		return e ~= nil and e.brokenDoors ~= nil and e.brokenDoors[door] == true
	end
	env.IsControlJustReleased = function()
		return false
	end
	env.IsDisabledControlJustReleased = function()
		return false
	end

	-- The model checks /ImpoundRelease uses
	local function modelIs(kind)
		return function(model)
			return w.modelKinds ~= nil and w.modelKinds[model] == kind
		end
	end
	env.IsThisModelABoat = modelIs("boat")
	env.IsThisModelAJetski = modelIs("jetski")
	env.IsThisModelAHeli = modelIs("heli")
	env.IsThisModelAPlane = modelIs("plane")
	env.IsThisModelABike = modelIs("bike")
	env.IsThisModelABicycle = modelIs("bicycle")
	env.IsThisModelATrain = modelIs("train")
	env.GetVehicleClassFromName = function()
		return 0
	end

	-- The real client files, in manifest order, with test adapters for the framework and
	-- notifications (Bridge/framework/client/*.lua and Bridge/notify/*.lua aren't loaded)
	for _, path in ipairs(files) do
		loadInto(env, path)
	end
	loadInto(env, "locales/locale.lua")
	loadInto(env, "locales/en.lua")
	loadInto(env, "common.lua")
	loadInto(env, "constants.lua")
	loadInto(env, "Config.lua")
	applyConfig(env, self.config)
	for _, path in ipairs({ "Configs/Aircraft.lua", "Configs/Docks.lua", "Configs/Garages.lua", "Configs/Impounds.lua" }) do
		loadInto(env, path)
	end
	loadInto(env, "VehicleStuff.lua")
	loadInto(env, "Bridge/registry.lua")
	env.RegisterAdapter("framework", "esx", {
		onPlayerLoaded = function(callback)
			client.onPlayerLoaded = callback
		end,
		showPrompt = function()
			return false
		end,
		hidePrompt = function() end,
	})
	env.RegisterAdapter("notify", "esx", {
		send = function(message, kind)
			player.notifications[#player.notifications + 1] = { message = message, kind = kind }
		end,
	})
	for _, path in ipairs(self.clientAdapters or {}) do
		loadInto(env, path)
	end
	loadInto(env, "Bridge/init_client.lua")
	loadInto(env, "Client/utils.lua")
	loadInto(env, "Client/zones.lua")
	loadInto(env, "Client/impound.lua")
	loadInto(env, "Client/main.lua")

	self.clients[#self.clients + 1] = client
	self:advance(0) -- the zones are created once the session has started
	return client
end

-------------------------------------------------------------------------------------------
-- What a player does
-------------------------------------------------------------------------------------------

--- The character finished loading (the framework's playerLoaded).
function World:characterLoaded(player)
	local cb = player.client.onPlayerLoaded
	assert(cb, "the client never asked to hear about the character loading")
	self:spawn(cb)
end

--- Press the interaction key on a zone (as if standing on it).
function World:pressZone(player, zoneId)
	local zone = player.client.env.Zones.Get(zoneId)
	assert(zone, "no zone " .. zoneId)
	self:spawn(zone.onPress, zone)
end

--- Whether a zone shows for the player now (store points only show in an owned vehicle).
function World:zoneVisible(player, zoneId)
	local zone = player.client.env.Zones.Get(zoneId)
	assert(zone, "no zone " .. zoneId)
	if not zone.canShow then
		return true
	end
	return zone.canShow(zone) == true
end

--- Call a NUI callback as the UI would (fetch https://htb_garage/<name>). Returns a function
-- giving { answered = bool, value = what cb received }.
function World:nui(player, name, data)
	local fn = player.client.nuiCallbacks[name]
	assert(fn, "no NUI callback " .. name)
	local result = { answered = false }
	self:spawn(fn, copy(data or {}), function(value)
		result.answered = true
		result.value = copy(value)
	end)
	return result
end

--- Run a client command.
function World:command(player, name, args)
	local fn = player.client.commands[name]
	assert(fn, "no client command " .. name)
	self:spawn(fn, 0, args or {}, name)
end

-------------------------------------------------------------------------------------------
-- Looking at what happened
-------------------------------------------------------------------------------------------

--- NUI messages of a type the player got.
function World:nuiOf(player, messageType)
	local list = {}
	for _, m in ipairs(player.nui) do
		if m.type == messageType then
			list[#list + 1] = m
		end
	end
	return list
end

function World:lastNui(player, messageType)
	local list = self:nuiOf(player, messageType)
	return list[#list]
end

--- Notification texts a player got.
function World:notified(player)
	local list = {}
	for _, n in ipairs(player.notifications) do
		list[#list + 1] = n.message
	end
	return list
end

function World:lastNotification(player)
	local n = player.notifications[#player.notifications]
	return n and n.message
end

function World:wasNotified(player, text)
	for _, n in ipairs(player.notifications) do
		if n.message == text then
			return true
		end
	end
	return false
end

--- The resource's translated text, as the players see it.
function World:text(key, ...)
	return self.server._U(key, ...)
end

function World:flagged(player, needle)
	for _, f in ipairs(self.flags) do
		if f.player == player.id and (needle == nil or tostring(f.reason):find(needle, 1, true)) then
			return true
		end
	end
	return false
end

function World:keysGiven(player, plate)
	local list = {}
	for _, k in ipairs(self.keys) do
		if k.action == "give" and k.player == player.id and (plate == nil or samePlate(k.plate:gsub("^%s+", ""), plate)) then
			list[#list + 1] = k
		end
	end
	return list
end

function World:keysRemoved(player, plate)
	local list = {}
	for _, k in ipairs(self.keys) do
		if k.action == "remove" and k.player == player.id and (plate == nil or samePlate(k.plate, plate)) then
			list[#list + 1] = k
		end
	end
	return list
end

World.vector2, World.vector3, World.vector4 = vector2, vector3, vector4
World.json = Json
World.dist = dist

return World
