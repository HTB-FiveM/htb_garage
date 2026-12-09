// The impound store: the three screens' messages, the filters, and what it posts.
import { beforeEach, describe, expect, it } from 'vitest';
import { useImpoundStore } from '@/stores/impound.store';
import { useAppStore } from '@/stores/app.store';
import { freshPinia, impoundVehicle, mockNui } from './helpers';

let nui: ReturnType<typeof mockNui>;

beforeEach(() => {
  freshPinia();
  nui = mockNui();
});

const lots = [
  { id: 'LosSantos', displayName: 'Los Santos' },
  { id: 'PaletoBay', displayName: 'Paleto Bay' },
];

function setupStore(store = useImpoundStore()) {
  store.setupImpoundStoreVehicle({
    type: 'setupImpoundStoreVehicle',
    vehiclePlate: 'ABC 123' as 'abc123',
    availableImpounds: lots,
    timePeriods: [0, 2, 4],
    retrievePrice: 1000,
  });
  return store;
}

describe('the impound form (/impound)', () => {
  it('setup then enable (the order the game sends): keeps the plate and fee, resets the rest', () => {
    const store = setupStore();
    store.storeVehicle!.reasonForImpound = 'left over from last time';
    store.initStore({ type: 'enableImpound', route: '/impound', isVisible: true });
    expect(store.mode).toBe('store');
    expect(store.storeVehicle).toEqual({
      vehiclePlate: 'ABC 123',
      impoundId: null,
      reasonForImpound: null,
      expiryHours: null,
      allowPersonalUnimpound: true,
      retrievePrice: 1000,
    });
    expect(store.availableImpounds).toEqual(lots);
    expect(store.timePeriods).toEqual([0, 2, 4]);
    expect(useAppStore().isVisible).toBe(true);
  });

  it('enable before any setup starts an empty form with a fee of 0', () => {
    const store = useImpoundStore();
    store.initStore({ type: 'enableImpound', route: '/retrieve', isVisible: true });
    expect(store.storeVehicle?.vehiclePlate).toBeNull();
    expect(store.storeVehicle?.retrievePrice).toBe(0);
  });

  it('copies the lists rather than keeping the message', () => {
    const msgLots = [...lots];
    const store = useImpoundStore();
    store.setupImpoundStoreVehicle({ type: 'setupImpoundStoreVehicle', vehiclePlate: 'abc123', availableImpounds: msgLots, timePeriods: [1], retrievePrice: 5 });
    msgLots.pop();
    expect(store.availableImpounds).toHaveLength(2);
  });

  it('impoundVehicle posts the form as it is', async () => {
    const store = setupStore();
    store.initStore({ type: 'enableImpound', route: '/impound', isVisible: true });
    Object.assign(store.storeVehicle!, { impoundId: 'LosSantos', reasonForImpound: 'Blocking', expiryHours: 4 });
    await store.impoundVehicle({ ...store.storeVehicle! });
    expect(nui.last('impoundStore')?.body).toEqual({
      vehiclePlate: 'ABC 123',
      impoundId: 'LosSantos',
      reasonForImpound: 'Blocking',
      expiryHours: 4,
      allowPersonalUnimpound: true,
      retrievePrice: 1000,
    });
  });
});

describe("the owner's list (/retrieve)", () => {
  function retrieveStore() {
    const store = useImpoundStore();
    store.setImpoundRetrieveVehicle({
      type: 'setupImpoundRetrieveVehicle',
      vehicles: [
        impoundVehicle({ plate: 'ABC 123', spawnName: 'ADDER', modelName: 'Adder', displayName: 'Rocket' }),
        impoundVehicle({ plate: 'DEF 456', spawnName: 'ZENTORNO', modelName: 'Zentorno', displayName: '' }),
      ],
    });
    return store;
  }

  it('switches to retrieve mode', () => {
    expect(retrieveStore().mode).toBe('retrieve');
  });

  it.each([
    ['', ['ABC 123', 'DEF 456']],
    ['   ', ['ABC 123', 'DEF 456']], // only spaces: everything
    ['def', ['DEF 456']],
    ['ZENT', ['DEF 456']],
    ['adder', ['ABC 123']],
    ['rocket', ['ABC 123']],
    ['  abc  ', ['ABC 123']], // trimmed
    ['xyz', []],
  ])('filter "%s" gives %j', (term, plates) => {
    expect(retrieveStore().filteredVehicles(term)?.map((v) => v.plate)).toEqual(plates);
  });

  it('a null search shows everything', () => {
    expect(retrieveStore().filteredVehicles(null as unknown as string)).toHaveLength(2);
  });

  it('impoundRetrieve posts the vehicle as listed', async () => {
    const store = retrieveStore();
    await store.impoundRetrieve(store.retrieveVehicle!.vehicles[0]);
    expect(nui.last('impoundRetrieve')?.body).toEqual(store.retrieveVehicle!.vehicles[0]);
  });

  it('returnToOwner posts the vehicle wrapped in { vehicle }', async () => {
    const store = retrieveStore();
    await store.returnToOwner(store.retrieveVehicle!.vehicles[1]);
    expect(nui.last('returnToOwner')?.body).toEqual({ vehicle: store.retrieveVehicle!.vehicles[1] });
  });
});

describe('the release screen (/impoundRelease)', () => {
  function releaseStore() {
    const store = useImpoundStore();
    store.setupImpoundReleaseVehicle({
      type: 'setupImpoundReleaseVehicle',
      vehicles: [
        impoundVehicle({ plate: 'ABC 123', ownerName: 'Alice Smith', type: 'car', spawnName: 'ADDER', modelName: 'Adder', model: 1 }),
        impoundVehicle({ plate: 'BOAT 1', ownerName: null, type: 'boat', spawnName: 'DINGHY', modelName: 'Dinghy', model: 2 }),
      ],
    });
    return store;
  }

  it('switches to release mode', () => {
    expect(releaseStore().mode).toBe('release');
  });

  it.each([
    ['', []], // nothing until the operator types
    ['   ', []],
    ['alice', ['ABC 123']],
    ['SMITH', ['ABC 123']],
    ['abc123', ['ABC 123']], // spaces in plates are ignored
    ['a b c 1', ['ABC 123']],
    ['boat', ['BOAT 1']], // type
    ['dinghy', ['BOAT 1']],
    ['nobody', []],
  ])('search "%s" gives %j', (term, plates) => {
    expect(releaseStore().releaseMatches(term).map((v) => v.plate)).toEqual(plates);
  });

  it('a null search gives nothing', () => {
    expect(releaseStore().releaseMatches(null)).toEqual([]);
  });

  it('a released vehicle leaves the list and the screen stays open', async () => {
    nui = mockNui({ impoundRelease: { released: true } });
    const store = releaseStore();
    await store.impoundRelease(store.releaseVehicles[0]);
    expect(store.releaseVehicles.map((v) => v.plate)).toEqual(['BOAT 1']);
    expect(nui.endpoints()).toEqual(['impoundRelease']);
  });

  it('releasing the last vehicle closes the screen', async () => {
    nui = mockNui({ impoundRelease: { released: true } });
    const store = releaseStore();
    await store.impoundRelease(store.releaseVehicles[0]);
    await store.impoundRelease(store.releaseVehicles[0]);
    expect(store.releaseVehicles).toEqual([]);
    expect(nui.endpoints()).toEqual(['impoundRelease', 'impoundRelease', 'close']);
  });

  it.each([[{ released: false }], ['ok'], [null]])('a release answered %j keeps the vehicle listed', async (reply) => {
    nui = mockNui({ impoundRelease: reply });
    const store = releaseStore();
    await store.impoundRelease(store.releaseVehicles[0]);
    expect(store.releaseVehicles).toHaveLength(2);
  });

  it('impoundRelease posts only the plate and model', async () => {
    const store = releaseStore();
    await store.impoundRelease(store.releaseVehicles[1]);
    expect(nui.last('impoundRelease')?.body).toEqual({ plate: 'BOAT 1', model: 2 });
  });
});
