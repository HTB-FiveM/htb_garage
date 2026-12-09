-------------------------------------------------------------------------------------------
-- The "data" adapter for a MySQL database through oxmysql: the queries come from the
-- framework's Bridge/queries file (the tables differ per framework), registered with the
-- database once it's ready. Each function is one of the operations Bridge/registry.lua lists.
--
-- Another storage (an in-memory store, another database) registers its own "data" adapter
-- with the same functions and is picked with Config.Data.
-------------------------------------------------------------------------------------------

-- oxmysql's dates come back as text or a number; the release time is stored as text
local function releaseText(epochSeconds)
	return os.date("%Y-%m-%d %H:%M:%S", epochSeconds)
end

local function sqlData(framework)
	local q -- the framework's queries; also the global Queries (tests look handles up there)

	return {
		init = function()
			Queries = LoadAdapter("queries", framework)
			q = Queries
			MySQL.ready(function()
				for _, entry in pairs(q) do
					MySQL.Async.store(entry.query, function(id)
						entry.handle = id
					end)
				end
			end)
		end,

		getGarageVehicles = function(identifier, vehicleType)
			return MySQL.query.await(q.SqlGetAllVehicles.handle, {
				["@identifier"] = identifier,
				["@type"] = vehicleType,
			})
		end,

		getOwnedVehicle = function(identifier, plate)
			return MySQL.single.await(q.SqlGetVehicle.handle, {
				["@identifier"] = identifier,
				["@plate"] = plate,
			})
		end,

		getVehicleByPlate = function(plate)
			return MySQL.single.await(q.SqlGetVehicleByPlate.handle, { ["@plate"] = plate })
		end,

		setStored = function(identifier, plate, stored)
			MySQL.update.await(q.SqlSetVehicleStored.handle, {
				["@stored"] = stored and 1 or 0,
				["@identifier"] = identifier,
				["@plate"] = plate,
			})
		end,

		saveAndStore = function(plate, encodedProperties)
			MySQL.update.await(q.SqlSaveAndStoreVehicle.handle, {
				["@vehicle"] = encodedProperties,
				["@stored"] = 1,
				["@plate"] = plate,
			})
		end,

		setName = function(identifier, plate, name)
			local affected = MySQL.update.await(q.SqlSetVehicleName.handle, {
				["@newName"] = name,
				["@identifier"] = identifier,
				["@plate"] = plate,
			})
			return (tonumber(affected) or 0) > 0
		end,

		transfer = function(fromIdentifier, toIdentifier, plate)
			local affected = MySQL.update.await(q.SqlTransferOwnership.handle, {
				["@newOwner"] = toIdentifier,
				["@currentOwner"] = fromIdentifier,
				["@plate"] = plate,
			})
			return (tonumber(affected) or 0) > 0
		end,

		getActiveImpound = function(plate)
			return MySQL.single.await(q.SqlGetActiveImpoundByPlate.handle, { ["@plate"] = plate })
		end,

		impound = function(entry)
			MySQL.insert.await(q.SqlAddImpoundEntry.handle, {
				["@vehiclePlate"] = entry.plate,
				["@impoundName"] = entry.impoundName,
				["@reasonForImpound"] = entry.reason,
				["@releaseDateTime"] = releaseText(entry.releaseAt),
				["@allowPersonalUnimpound"] = entry.allowPersonalUnimpound == true,
				["@priceToRelease"] = entry.price,
				["@impoundedByUser"] = entry.impoundedBy,
			})
			MySQL.update.await(q.SqlImpoundVehicle.handle, {
				["@pound"] = 1,
				["@plate"] = entry.plate,
			})
		end,

		releaseImpound = function(plate)
			MySQL.update.await(q.SqlReleaseImpoundVehicle.handle, { ["@plate"] = plate })
		end,

		getImpoundedVehicles = function(identifier, impoundName)
			return MySQL.query.await(q.SqlGetImpoundedPlayerVehicles.handle, {
				["@license"] = identifier,
				["@impoundName"] = impoundName,
			})
		end,

		getActiveImpounds = function()
			return MySQL.query.await(q.SqlGetAllActiveImpounds.handle, {})
		end,
	}
end

RegisterAdapter("data", "esx", sqlData("esx"))
RegisterAdapter("data", "qbcore", sqlData("qbcore"))
