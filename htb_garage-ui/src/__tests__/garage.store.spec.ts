// The garage store: what it does with each message from the game, and what it posts back.
import { beforeEach, describe, expect, it } from 'vitest';
import { useGarageStore } from '@/stores/garage.store';
import { useAppStore } from '@/stores/app.store';
import { freshPinia, garageVehicle, mockNui } from './helpers';

let nui: ReturnType<typeof mockNui>;

beforeEach(() => {
  freshPinia();
  nui = mockNui();
});

function loaded() {
  const store = useGarageStore();
  store.setVehicles({
    type: 'setVehicles',
    vehicles: JSON.stringify([
      garageVehicle({ plate: 'ABC 123', spawnName: 'ADDER', modelName: 'Adder', displayName: 'Rocket' }),
      garageVehicle({ plate: 'DEF 456', spawnName: 'ZENTORNO', modelName: 'Zentorno', displayName: '', stored: false as unknown as number }),
      garageVehicle({ plate: 'GHI 789', spawnName: 'T20', modelName: 'NULL', displayName: undefined as unknown as string }),
    ]),
  });
  return store;
}

describe('messages from the game', () => {
  it('enableGarage shows the app', () => {
    const store = useGarageStore();
    store.initStore({ type: 'enableGarage', route: '/vehicleMenu', isVisible: true });
    expect(useAppStore().isVisible).toBe(true);
  });

  it('initVehicleStats sets which bars show', () => {
    const store = useGarageStore();
    store.initVehicleStats({ type: 'initVehicleStats', vehicles: '', showFuel: true, showEngine: false, showBody: true });
    expect([store.showFuel, store.showEngine, store.showBody]).toEqual([true, false, true]);
  });

  it('setVehicles replaces the list from its JSON text', () => {
    const store = loaded();
    expect(store.vehicleCount).toBe(3);
    store.setVehicles({ type: 'setVehicles', vehicles: '[]' });
    expect(store.vehicles).toEqual([]);
  });

  it('removeVehicle removes that vehicle only, and ignores plates it does not have', () => {
    const store = loaded();
    store.removeVehicle('DEF 456');
    expect(store.vehicles.map((v) => v.plate)).toEqual(['ABC 123', 'GHI 789']);
    store.removeVehicle('NOPE');
    store.removeVehicle('');
    expect(store.vehicleCount).toBe(2);
  });
});

describe('the buyers: the answer to fetchNearbyPlayers', () => {
  it('fills the buyers and marks them loaded', async () => {
    nui = mockNui({ fetchNearbyPlayers: { players: [{ name: 'Bob', serverId: 2 }] } });
    const store = useGarageStore();
    expect(store.nearbyPlayersReady).toBe(false);
    await store.fetchNearbyPlayers();
    expect(store.nearbyPlayers).toEqual([{ name: 'Bob', serverId: 2 }]);
    expect(store.nearbyPlayersLoaded).toBe(true);
    expect(store.nearbyPlayersReady).toBe(true);
  });

  it.each([
    ['an empty list', { players: [] }],
    ['an empty Lua table (encoded as an object)', { players: {} }],
    ['no players field', {}],
    ['something else entirely', 'ok'],
  ])('%s: loaded, nobody to sell to', async (_, reply) => {
    nui = mockNui({ fetchNearbyPlayers: reply });
    const store = useGarageStore();
    await store.fetchNearbyPlayers();
    expect(store.nearbyPlayers).toEqual([]);
    expect(store.nearbyPlayersLoaded).toBe(true);
    expect(store.nearbyPlayersReady).toBe(false);
  });
});

describe('filtering the list', () => {
  it('an empty search shows everything', () => {
    expect(loaded().filteredVehicles('')).toHaveLength(3);
  });

  it.each([
    ['abc', ['ABC 123']],
    ['DEF 4', ['DEF 456']],
    ['zent', ['DEF 456']], // spawn name
    ['adder', ['ABC 123']], // model name
    ['rock', ['ABC 123']], // nickname
    ['t20', ['GHI 789']],
    ['nothing like it', []],
  ])('"%s" matches %j, ignoring case', (term, plates) => {
    expect(loaded().filteredVehicles(term).map((v) => v.plate)).toEqual(plates);
  });

  it('a search of spaces is a search (not "everything")', () => {
    expect(loaded().filteredVehicles(' ')).toHaveLength(3); // every plate has a space
  });
});

describe('what the store posts to the game', () => {
  it('takeOut sends the whole vehicle and whether to pay', async () => {
    const store = loaded();
    await store.takeOut(store.vehicles[0], false);
    await store.takeOut(store.vehicles[1], true);
    const [first, second] = nui.callsTo('takeOut');
    expect(first.method).toBe('POST');
    expect(first.body).toEqual({ vehicle: store.vehicles[0], payForRetrieve: false });
    expect(second.body).toEqual({ vehicle: store.vehicles[1], payForRetrieve: true });
  });

  it('setGpsMarker sends the vehicle', async () => {
    const store = loaded();
    await store.setGpsMarker(store.vehicles[1]);
    expect(nui.last('setGpsMarker')?.body).toEqual({ vehicle: store.vehicles[1] });
  });

  it('setVehicleName sends the plate and name, and renames it in the list once saved', async () => {
    nui = mockNui({ setVehicleName: { saved: true } });
    const store = loaded();
    await store.setVehicleName(store.vehicles[1], 'Daily');
    expect(nui.last('setVehicleName')?.body).toEqual({ plate: 'DEF 456', newName: 'Daily' });
    expect(store.vehicles[1].displayName).toBe('Daily');
    expect(store.vehicles[0].displayName).toBe('Rocket');
  });

  it.each([[{ saved: false }], ['ok'], [null]])('setVehicleName keeps the old name when the answer is %j', async (reply) => {
    nui = mockNui({ setVehicleName: reply });
    const store = loaded();
    await store.setVehicleName(store.vehicles[0], 'Daily');
    expect(store.vehicles[0].displayName).toBe('Rocket');
  });

  it('fetchNearbyPlayers posts with no body', async () => {
    const store = useGarageStore();
    await store.fetchNearbyPlayers();
    const call = nui.last('fetchNearbyPlayers');
    expect(call?.method).toBe('POST');
    expect(call?.body).toBeUndefined();
  });

  it('transferVehicleOwnership sends the plate and the chosen buyer', async () => {
    const store = loaded();
    const buyer = { name: 'Bob', serverId: '2', identifier: '' };
    await store.transferVehicleOwnership(store.vehicles[0], buyer);
    expect(nui.last('transferOwnership')?.body).toEqual({ plate: 'ABC 123', newOwner: buyer });
    expect(store.vehicleCount).toBe(3); // the default answer isn't { sold: true }
  });

  it('a sold vehicle leaves the list; one that failed to sell stays', async () => {
    nui = mockNui({ transferOwnership: { sold: true } });
    const store = loaded();
    await store.transferVehicleOwnership(store.vehicles[1], { name: 'Bob', serverId: '2', identifier: '' });
    expect(store.vehicles.map((v) => v.plate)).toEqual(['ABC 123', 'GHI 789']);
    nui = mockNui({ transferOwnership: { sold: false } });
    await store.transferVehicleOwnership(store.vehicles[0], { name: 'Bob', serverId: '2', identifier: '' });
    expect(store.vehicleCount).toBe(2);
  });

  it('clearNearbyPlayers empties the buyers', async () => {
    nui = mockNui({ fetchNearbyPlayers: { players: [{ name: 'Bob', serverId: 2 }] } });
    const store = useGarageStore();
    await store.fetchNearbyPlayers();
    store.clearNearbyPlayers();
    expect(store.nearbyPlayers).toEqual([]);
    expect(store.nearbyPlayersLoaded).toBe(false);
  });
});
