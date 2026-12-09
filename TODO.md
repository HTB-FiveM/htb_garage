# TODO

Outstanding items from the security review of the 2.1.0 changes.

## Bugs

- [ ] **Old impound rows with no release time.** `FetchImpoundedPlayerVehicles` passes `releaseDateTime` to `ParseDateTime`, which errors on `NULL`. The server always sets it now, but rows created by older versions could break the impound list. Treat a missing value as already expired.
- [ ] **Take out: the "someone is driving it" check never matches.** `IsPlayerDrivingVehicle` (`Client/main.lua`) compares the UI's plate with `GetVehicleNumberPlateText`, which is padded to 8 characters. Harmless (the server refuses a vehicle that's out), but the player gets the server's message instead of the client's.
- [ ] **Add-on models show "NULL".** `VehicleItem.vue` falls back to the spawn name when `modelName` is `'null'`, but `GetLabelText` answers `"NULL"`.
- [ ] **Hangars when they're turned off.** The server lists and spawns `plane` garages even when `Config.HangarsEnabled` is false (only the client hides them).
- [ ] **QBCore: spawning newly bought vehicles.** Spawning reads the model from the `mods` JSON (`json_value(mods, '$.model')` and `vehicleProps.model`), but qb-vehicleshop saves `mods` as `{}` and stores the model in the `vehicle` / `hash` columns. Fall back to `hash` when `mods` has no model. (Pre-existing; affects QBCore only.)

## Features

- [ ] **Staff view for returning vehicles to their owners.** The impound retrieve list only shows the player's own vehicles, so the "Return to owner" button is hidden (`allowReturn = false` in `Server/main.lua`). The callback `htb_garage:returnToOwner` is already secured (impound job, at the lot, not their own vehicle). Still needed:
    - a callback listing all impounded vehicles at a lot for impound staff
    - set `allowReturn` for staff in that list
- [ ] **Enforce impound hold time and "allow personal unimpound" server side.** Currently only the UI hides the retrieve button until the hold time has passed. Deliberately left open for now so owners can always retrieve by paying the fee.

## Hardening

- [ ] **Only send players their own tracked vehicles.** `htb_garage:UpdateLocalVehicleInstances` broadcasts the network ids of every tracked vehicle to every client, which lets anyone locate other players' vehicles. Each client only needs its own vehicles (for duplicate checks and GPS waypoints).
- [ ] **Vehicle mods are trusted from the client.** The server can't read most vehicle mods, so the properties saved on store come from the client. Plate, model and ownership are verified; mods and colours can't be.
- [ ] **Garage spawn bay is chosen by the client.** Impound spawn points are validated against the config, but garage spawn positions are calculated client side.

## UI

- [ ] **Impound form at 1080p:** the Send to impound and Cancel buttons start below the bottom of the panel and need a scroll (pinned by an e2e test).
- [ ] **Release price field:** clicking into it swaps the formatted price for the raw number, so typing appends to the old price; select all first. Selecting the text on focus would fix it.
- [ ] **Disabled buttons look enabled** (e.g. Transfer before a buyer is chosen).
- [ ] **The garage search** throws on a vehicle whose `displayName` is `null` (the Lua never sends one: nil is dropped), and the impound search's `filteredVehicles` handles it; make them the same.

## Clean up

- [ ] **Check translated text in the built UI.** The impound "Pay for retrieve" button went blank because a leftover `$t('greeting', ...)` threw a `SyntaxError` in the built UI (removed). The cause isn't known: it is *not* the `[htb]` folder name (checked: the i18n plugin matches bracketed paths fine, and the HTB resource template builds and renders `$t` text from a `[htb]` folder). Before adding translated text here, build and open the screen in game (or follow the template's built-UI check) to confirm it renders.

- [ ] Remove the `/settime` debug command (`Server/main.lua`) and the `timeSync:updateTime` client handler (`Client/main.lua`).
