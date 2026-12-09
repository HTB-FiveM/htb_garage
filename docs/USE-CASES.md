# htb_garage: use cases

Every flow the resource supports: who starts it, what the client asks the server, what comes back,
what the server checks, and the edge cases. Each has tests; the spec is named at the end of each
section (`tests/*_spec.lua` for Lua, `htb_garage-ui/src/__tests__` and `htb_garage-ui/e2e` for the
UI).

## How a request travels

- **Names** follow HTB Arena's convention: `htb_garage:<lowerCamel>` from client to server,
  `htb_garage:client:<lowerCamel>` from server to client, `htb_garage:server:<lowerCamel>` on the
  server only. Code writes `Ev("<name>")` (`common.lua`); the gate takes the bare name.
- **A question** (the client waits for the answer) is an htb_callbacks callback:
  `Callbacks.Await(Ev("<name>"), ...)` on the client and a handler registered with
  `Security.RegisterCallback` on the server. The gate rejects non-player sources, rate limits each
  player per callback (`cooldownMs`), and type checks the arguments (a wrong type is flagged). A
  refused request is answered at once with nothing (nil on the client), so nobody waits for the
  10 s timeout. The server tells the player why with a notification (`htb_garage:client:notify`).
- **A one-way message** (the client reports something and expects nothing back) is a net event
  through `Security.RegisterNetEvent`: `startTracking`, `spawnCancelled`, `stopTracking`.
- **The server telling clients** what they didn't ask: `client:trackedVehicles` (the tracked
  vehicles, to everyone, on every change), `client:warpToDock`, `client:notify`,
  `client:vehiclePurchased` (to the buyer).
- **The UI** (Vue, `htb_garage-ui`) gets messages from the Lua by `type` (`SendNUIMessage`) and
  asks with `fetch("https://htb_garage/<name>")`. Every NUI callback answers (`cb`) with the
  outcome, on every path.
- **Suspicious requests** (only possible from a modified client) are printed and fire the
  server-only event `htb_garage:server:suspiciousActivity (playerId, requestName, reason)`;
  `Config.Security.KickOnSuspicious` kicks.

| Request | Callback | Arguments | Answer | Cooldown |
|---|---|---|---|---|
| Tracked vehicles on load | `getTrackedVehicles` | none | `{ [plate] = { networkId } }` | 5 s |
| Rename | `setVehicleName` | plate, name? | saved (boolean) | 1 s |
| Do I own this? | `checkOwnership` | plate | owned, type (only if owned) | 0.5 s |
| Garage menu | `getGarageVehicles` | type, garage | rows, or nil | 1 s |
| Take out / recall | `takeOut` | plate, garage, pay? | the row (spawn ticket issued), or nil | 1 s |
| Store | `store` | props, netId, type, garage | true, or nil | 2 s |
| Buyers nearby | `getNearbyPlayers` | none | `{ { name, serverId } }`, nearest first | 1 s |
| Sell | `transfer` | plate, { serverId } | sold, message (or nil when refused) | 2 s |
| /impound | `inspectForImpound` | netId | `{ plate, impounds }`, or nil | 1 s |
| Impound | `impound` | form | message, or nil | 1 s |
| Impound lot list | `getImpoundedVehicles` | lot | rows, or nil | 1 s |
| Pay to collect | `impoundRetrieve` | vehicle, spawn point | row, spot, or nil | 2 s |
| Return to owner | `returnToOwner` | vehicle | message, or nil | 2 s |
| /ImpoundRelease list | `getReleaseList` | none | rows, or nil | 1 s |
| Release | `release` | plate, entity type | plate, or nil | 2 s |

Names are `htb_garage:<callback>`; on the wire `htb_callbacks:req:htb_garage:<callback>`.

## 1. Tracking vehicles out in the world

The server keeps `vehicleInstances[plate] = { networkId }` for every owned vehicle out in the
world, and broadcasts the whole list on every change. Clients use it to refuse a second take-out
and to set GPS waypoints.

- **On character load:** the client asks `getTrackedVehicles` once (cooldown 5 s).
- **Start:** a client that spawned a vehicle it was handed (a spawn ticket) reports
  `startTracking(plate, netId)`. The server waits up to 10 s for the entity, checks the ticket
  is this player's and still current, and checks the model matches the saved one. A different
  model is flagged, deleted and the vehicle returned to the garage. Once confirmed, the server
  tracks the vehicle and gives the player permanent keys.
- **Spawn tickets:** last 60 s (`SpawnTicketSeconds`), checked every 30 s. An expired ticket whose
  vehicle never appeared puts the vehicle back in the garage, as does `spawnCancelled` (from the
  ticket's own player only) and the player dropping. A vehicle that did appear stays out.
- **Stop:** `stopTracking(plate)` from a client whose copy of a tracked vehicle is gone; the
  server forgets it only if the entity really is gone.
- **Exports** for other server resources: `StartTrackingVehicle(plate, netId)`,
  `StopTrackingVehicle(plate)`, `GiveVehicleKeys(playerId, plate, "permanent"|"temporary")`.
- **Edges:** a cheat claiming a vehicle without a ticket is ignored; another player's ticket is
  ignored; a request for a vehicle that's still there is ignored.

Specs: `tracking_spec.lua`, `take_out_spec.lua` (spawn tickets).

## 2. The garage menu

At a garage's menu point (`GarageMenuLocation`), on foot, the player presses the key.

1. The client asks `getGarageVehicles(type, garage)`.
2. The server checks the garage exists for that type (car `Config.Garages`, boat `Config.Docks`,
   plane `Config.Hangars`), and that the player is within `InteractionDistance` (10 m) of its menu
   point. Otherwise it flags and answers nil.
3. The client sends the UI `initVehicleStats` (which bars show: `DisplayFuel`, `DisplayEngine`,
   `DisplayBody`), `setVehicles` (JSON text) and `enableGarage` (`/vehicleMenu`), then takes focus.

- **Edges:** 9.9 m away is allowed, well beyond 10 m is flagged; an empty garage shows "0"; in a vehicle,
  pressing the menu does nothing; a dock lists only boats; a type that doesn't match the garage
  is flagged ("unknown garage").
- **UI:** a search by plate, spawn name, model name or nickname, ignoring case; the total doesn't
  change with the search. Each vehicle shows its model (or its spawn name when the model has no
  label), plate and nickname, ", import" when imported. Opening a vehicle shows:
  stored, "Take out", "Transfer" and "Set Name"; out, "Pay for retrieve", "Transfer",
  "Set GPS marker" and "Set Name"; impounded, a disabled "Impounded" and nothing else.
- **Closing:** Escape, the × button, CLOSE and a click outside all post `close`; the Lua hides the
  page (`toggleVisibility`) and drops focus. The page doesn't hide itself.

Specs: `garage_menu_spec.lua`; UI: `garage.store.spec.ts`, `garage.screens.spec.ts`,
`app.spec.ts`, `e2e/garage.spec.ts`.

## 3. Naming a vehicle

"Set Name", type, Save. The UI posts `setVehicleName { plate, newName }`, the client asks
`setVehicleName`, and the UI renames the row only when the answer is `{ saved: true }`.

- The server trims and cuts the name to `MaxVehicleNameLength` (50) characters; an empty or
  missing name clears it. Only the caller's own vehicle is renamed (the query is by owner), so
  someone else's plate answers saved = false. It works from anywhere (the menu is open).
- "Close" throws the typed name away.

Specs: `garage_menu_spec.lua` (naming), `callbacks_spec.lua`; UI: `garage.store.spec.ts`.

## 4. Taking a vehicle out

"Take out" on a stored vehicle. The UI posts `takeOut { vehicle, payForRetrieve: false }` and
closes; the client checks for player feedback (a tracked copy that still exists: "cannot take
out"; impounded; not stored), then asks `takeOut(plate, garage, false)`.

- **Server:** the vehicle must be the caller's; the garage must exist for the vehicle's type,
  within 10 m. Under the vehicle's lock, it refuses an impounded vehicle, a vehicle with an
  unexpired spawn ticket (a spawn already on its way), and a vehicle that is out or that exists in
  the world (it checks the real world, not the client). Then it marks the vehicle out, issues a
  spawn ticket and answers the row.
- **Client:** a garage spawns the vehicle in the first free bay. Bays are 6 m apart along the
  garage's heading, starting 4 m out, `NumSpawns` of them (`Config.MinSpawns` = 2 by default),
  1.5 m clear. A dock uses its `SpawnPos`; a hangar uses its own `SpawnPoint`, which must be clear
  by `Clearance` (10 m). The saved damage, mods, tyres, windows and doors are applied.
  `Config.TeleportToVehicleOnSpawn` puts the player in. When nothing is free: "spawn point
  occupied", and `spawnCancelled` puts it back.
- **Answer to the UI:** `{ ok }`.

Specs: `take_out_spec.lua`.

## 5. Paying to recall a vehicle that's out

"Pay for retrieve" on a vehicle that's out (or lost). The client asks `takeOut(plate, garage, true)`.
The server charges `Config.RetrieveVehiclePrice` (2500) from cash, else bank. It doesn't split the
fee across accounts, and an exact balance is enough. It deletes any copy in the world, untracks it,
then hands it out as in section 4.

- **Edges:** not enough money in either account: "not enough", nothing changes; a double click
  is caught by the cooldown and the spawn ticket, so it charges once and makes one copy.
- **GPS marker:** "Set GPS marker" sets a waypoint on the tracked copy if this client can see it;
  otherwise "someone is driving it".

Specs: `take_out_spec.lua` (pay to recall, GPS).

## 6. Storing a vehicle

Driving onto a garage's store point (`DeletePoint`). The point only shows while the player is in a
vehicle they own of that kind. Ownership is asked with `checkOwnership`, without waiting, and
remembered for 30 s, or asked again after 5 s if there's no answer. A sale clears the cache.

1. The client sends the vehicle's properties: `store(props, netId, type, garage)`.
2. The server checks: the garage exists, the player is within 10 m of its store point, the
   network id is a real vehicle, the player is its driver, and the properties' plate is the
   vehicle's. Under the lock it also checks the vehicle is a real owned vehicle of that type, not
   impounded, and the same model as saved. The properties' plate and model are replaced by the
   database's, and the encoded properties must be at most 64 KiB (`MaxVehiclePropsBytes`). It then
   saves the vehicle, marks it stored and answers true.
3. The client makes the driver climb out (`AnimateExitOnStore`, not for boats) and says "in the
   garage". The server deletes the vehicle once the driver is out (at most 5 s, then 1 s more).
   Everyone aboard a boat is moved to the dock's `DryPoint` first. The vehicle is untracked.

- **Edges:** anyone may store an owned vehicle (it saves the owner a fee); a different model with
  the same plate is flagged; properties for another vehicle are flagged; a vehicle sold since
  stops showing the point.

Specs: `store_spec.lua`.

## 7. Selling a vehicle

"Transfer" asks `fetchNearbyPlayers`, which the client answers from `getNearbyPlayers`: players
within `NearbyPlayersRadius` (15 m), nearest first, at most `MaxPlayersInTransferList` (5), never
the seller. Each comes as name and server id only, never identifiers. Nobody near: "No players near
you to transfer ownership" for 3 s. The second "Transfer" stays disabled until a buyer is chosen.

The client asks `transfer(plate, { serverId })`. The server checks the buyer is a real, other
player (otherwise it flags), and within `TransferDistance` (15 m) (otherwise "too far"). It moves
the row from the seller's identifier to the buyer's, both taken from the server. Sold: "Sold
vehicle X" for the seller, `client:vehiclePurchased` ("Purchased vehicle X") for the buyer, the seller's
keys removed, and the buyer given keys if the vehicle is out. Not the seller's: "Failed to sell
vehicle X". The UI drops the row only when the answer is `{ sold: true }`.

Specs: `transfer_spec.lua`; UI: `garage.screens.spec.ts`, `e2e/garage.spec.ts`.

## 8. Impounding (/impound)

Staff (`Config.AllowedImpoundJobs`) facing a vehicle: the nearest in a 90° cone, within 5 m,
networked.

1. `inspectForImpound(netId)`. The server checks the job, that the vehicle is real and within
   `VehicleDistance` (10 m), that nobody is in it, that it's an owned vehicle (the plate is read
   from the entity), and that it isn't already impounded. It remembers the vehicle for this
   officer for 5 minutes and answers the plate and the lots, by name.
2. The form: lot, description (at most 300 characters, with a counter), hold time
   (`Config.ImpoundTimePeriods`; 0 is "Can take out immediately"), "Allow personal un-impound"
   (on by default) and the release price (`ImpoundDefaultRetrievePrice`, in the configured
   currency).
3. Send: `impound(form)`. The plate must be the inspected one (otherwise flagged), within its
   5 minutes, and used once. Hold time: one of the configured periods. Price: a whole number from
   0 to `MaxImpoundPrice` (1,000,000); numbers sent as text are read. Lot: configured. Reason:
   text (missing is empty). Under the lock, the vehicle must still be there, within 10 m, empty
   and not impounded meanwhile. The server records the impound (release time = now + hours),
   marks the vehicle impounded, deletes and untracks it, and answers the message; the client
   closes the form. A refusal keeps the form open and says why.

Specs: `impound_spec.lua` (/impound); UI: `impound.screens.spec.ts`, `e2e/impound.spec.ts`.

## 9. The impound lot: the owner's list and paying to collect

At a lot's point, on foot: `getImpoundedVehicles(lot)`. The lot must exist and be within 10 m
(otherwise flagged). The answer is the player's active impounds at every lot, each with:
- the time left ("1h 1m 40s") or expired;
- the lot's display name;
- `canRetrieveHere`;
- `allowPersonalUnimpound`;
- `allowReturn` (always false: see TODO).

None: "no vehicles impounded".

Each row shows the model, plate, price, lot and "Ready" or the time remaining. Opening one shows,
in this order of checks:
- still held: "available for release in ...";
- held at another lot: "visit <lot>";
- owner collection denied: "visit authorities";
- otherwise "Pay for retrieve".

Pay: the client picks a free spot from the lot's `SpawnPoints` (none: "spawn point occupied",
answered `{ retrieved: false }`), then asks `impoundRetrieve(vehicle, spot)`. Under the lock the
server checks:
- the active impound is the caller's;
- owner collection is allowed;
- the release time has passed;
- the caller is within 10 m of that lot;
- the spot is one of the lot's (within 1 m; the lot's own position and heading are used);
- the price, charged cash then bank (price 0: free).

Then it deletes any stray copy, releases the impound, issues a spawn ticket and answers the row
and the spot. The client spawns the vehicle, says "released" and closes.

Specs: `impound_spec.lua` (the lot); UI: `impound.store.spec.ts`, `impound.screens.spec.ts`,
`e2e/impound.spec.ts`.

## 10. Return to owner

Impound staff at the vehicle's lot release it without the fee: `returnToOwner(vehicle)`. Not
their own vehicle, on any character: ESX's `char1:` / `char2:` and every identifier the
connection has are compared. Answers the message. The UI button is hidden for now
(`allowReturn = false`, TODO: a staff list).

Specs: `impound_spec.lua` (return to owner).

## 11. /ImpoundRelease

Staff in `Config.AllowedImpoundReleaseJobs`: `getReleaseList` answers every active impound with:
- owner name ("Unknown" when none);
- reason, time left, lot name and owner collection;
- `ownedByOfficer`: the officer's own vehicle shows "Another officer has to release it" instead of
  the button.

Nothing held: "none". The list stays empty until the officer types. Search covers owner name,
plate (spaces ignored) and type.

"Release Vehicle" (disabled for 2.5 s after a click) asks `release(plate, entityType)`. The entity
type is worked out by the client from the model: automobile, bike, boat, heli, plane, ...; an
unknown type is flagged. Under the lock the server checks:
- the impound is active;
- it isn't the officer's own vehicle;
- the lot and the saved model exist;
- a spot is free (3 m clear; otherwise "spawn point occupied").

It deletes any stray copy, then creates the vehicle server side, with:
- the plate;
- doors locked (2);
- orphan mode 2;
- the saved properties in the `htb_garage:props` state bag. The client that owns the entity
  applies them, locks it and clears the bag.

Then it releases the impound and tracks the vehicle. If the owner is online, they get keys and a
message. The officer gets a message, and the answer `{ released: true }` drops the row. The last
row closes the screen.

Specs: `impound_spec.lua` (/ImpoundRelease); UI: `impound.store.spec.ts`,
`impound.screens.spec.ts`, `e2e/impound.spec.ts`.

## 12. Commands

| Command | Side | Who | Does |
|---|---|---|---|
| `/impound` | client | impound jobs (server checks) | section 8 |
| `/ImpoundRelease` | client | release jobs (server checks) | section 11 |
| `/coords_htb` (F5) | client | anyone | prints position and heading |
| `/garagezones` | client | anyone | traces the points in F8 |
| `/garageToggleDebug` | server | ace `command.garageToggleDebug` | debug output |
| `/dumpVehicleInstances` | server | ace | prints the tracked vehicles |

Each is described for the chat's suggestions on its own side; the server's only to players
allowed to run them. Specs: `callbacks_spec.lua`, the test kit's command check.

## Known bugs and gaps

See `TODO.md`. Pinned by tests (named `BUG:` where the test asserts the wrong behaviour, so a fix
shows up as a failing test to update):

- A take-out of a vehicle someone else is driving isn't caught on the client (padded plates); the
  server refuses it.
- An impound written by an old version with no release time makes the lot list fail (the
  callback answers "error"; the player sees nothing).
- Add-on models with no label show "NULL" in the garage list.
- At 1080p the impound form's buttons start below the panel.
- Every tracked vehicle's network id goes to every client.
- The client chooses the garage spawn bay (impound spots are checked against the config).
- The server allows plane garages when `HangarsEnabled` is false.
