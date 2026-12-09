// The garage screen (VehicleMenu) and each vehicle in it (VehicleItem): what shows in each
// state, and what each button posts to the game.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises } from '@vue/test-utils';
import vSelect from 'vue-select';
import VehicleMenu from '@/views/VehicleMenu.vue';
import VehicleItem from '@/components/VehicleItem.vue';
import { useGarageStore } from '@/stores/garage.store';
import { garageVehicle, mockNui, mountApp } from './helpers';
import type { Vehicle } from '@/types/garageTypes';

let nui: ReturnType<typeof mockNui>;

beforeEach(() => {
  nui = mockNui();
});
afterEach(() => {
  vi.useRealTimers();
});

function buttons(wrapper: ReturnType<typeof mountApp>['wrapper']) {
  return wrapper.findAll('button').map((b) => b.text());
}

async function item(veh: Vehicle, stats = { showFuel: true, showEngine: true, showBody: true }) {
  const mounted = mountApp(VehicleItem, { props: { veh } });
  const store = useGarageStore();
  store.initVehicleStats({ type: 'initVehicleStats', vehicles: '', ...stats });
  store.setVehicles({ type: 'setVehicles', vehicles: JSON.stringify([veh]) });
  await flushPromises();
  return { ...mounted, store };
}

async function expand(wrapper: ReturnType<typeof mountApp>['wrapper']) {
  await wrapper.find('.vehicleListItem').trigger('click');
}

describe('a vehicle in the list', () => {
  it('shows model, plate, nickname and "import"', async () => {
    const { wrapper } = await item(garageVehicle({ displayName: 'Rocket', import: 1 }));
    expect(wrapper.find('.vehicleListItem').text()).toBe('Adder - ABC 123 - Rocket, import');
  });

  it('falls back to the spawn name when the model has no label', async () => {
    const { wrapper } = await item(garageVehicle({ modelName: 'null' }));
    expect(wrapper.find('.vehicleListItem').text()).toContain('ADDER - ');
  });

  // GetLabelText answers "NULL" (capitals) for a model with no label, which this check misses
  it('BUG: shows "NULL" for an add-on model with no label', async () => {
    const { wrapper } = await item(garageVehicle({ modelName: 'NULL' }));
    expect(wrapper.find('.vehicleListItem').text()).toContain('NULL - ');
  });

  it('starts collapsed and opens on a click, then closes again', async () => {
    const { wrapper } = await item(garageVehicle());
    expect(wrapper.find('.details-body').exists()).toBe(false);
    await expand(wrapper);
    expect(wrapper.find('.details-body').exists()).toBe(true);
    await expand(wrapper);
    expect(wrapper.find('.details-body').exists()).toBe(false);
  });

  it('a stored vehicle: Take out, Transfer, Set Name', async () => {
    const { wrapper } = await item(garageVehicle({ stored: true as unknown as number }));
    await expand(wrapper);
    expect(buttons(wrapper)).toEqual(['Take out', 'Transfer', 'Set Name']);
  });

  it('a vehicle that is out: Pay for retrieve, Transfer, Set GPS marker, Set Name', async () => {
    const { wrapper } = await item(garageVehicle({ stored: false as unknown as number }));
    await expand(wrapper);
    expect(buttons(wrapper)).toEqual(['Pay for retrieve', 'Transfer', 'Set GPS marker', 'Set Name']);
  });

  it('an impounded vehicle: only a disabled "Impounded"', async () => {
    const { wrapper } = await item(garageVehicle({ pound: 1 }));
    await expand(wrapper);
    expect(buttons(wrapper)).toEqual([]);
    expect(wrapper.find('a.disabled').text()).toBe('Impounded');
  });

  it('shows the bars the server allows, values out of 100', async () => {
    const { wrapper } = await item(garageVehicle({ fuel: 42, engine: 900, body: 350 }));
    await expand(wrapper);
    const values = wrapper.findAll('.value').map((v) => v.text());
    expect(values).toEqual(['42%', '90%', '35%']);
    const fills = wrapper.findAll('.progress-bar-fill').map((f) => (f.element as HTMLElement).style.width);
    expect(fills).toEqual(['42%', '90%', '35%']);
  });

  it('hides the bars the server turns off', async () => {
    const { wrapper } = await item(garageVehicle(), { showFuel: false, showEngine: true, showBody: false });
    await expand(wrapper);
    expect(wrapper.findAll('.container').map((c) => c.find('small').text())).toEqual(['Engine']);
  });

  it('Take out posts the vehicle (no payment) and closes the app', async () => {
    const veh = garageVehicle();
    const { wrapper, closeApp } = await item(veh);
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Take out')!.trigger('click');
    await flushPromises();
    expect(nui.last('takeOut')?.body).toEqual({ vehicle: veh, payForRetrieve: false });
    expect(closeApp).toHaveBeenCalledTimes(1);
  });

  it('Pay for retrieve posts with payment and closes the app', async () => {
    const veh = garageVehicle({ stored: false as unknown as number });
    const { wrapper, closeApp } = await item(veh);
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Pay for retrieve')!.trigger('click');
    await flushPromises();
    expect(nui.last('takeOut')?.body).toEqual({ vehicle: veh, payForRetrieve: true });
    expect(closeApp).toHaveBeenCalledTimes(1);
  });

  it('Set GPS marker posts the vehicle and leaves the app open', async () => {
    const veh = garageVehicle({ stored: false as unknown as number });
    const { wrapper, closeApp } = await item(veh);
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Set GPS marker')!.trigger('click');
    await flushPromises();
    expect(nui.last('setGpsMarker')?.body).toEqual({ vehicle: veh });
    expect(closeApp).not.toHaveBeenCalled();
  });

  it('Set Name: type a name, Save posts it and closes the panel', async () => {
    nui = mockNui({ setVehicleName: { saved: true } });
    const { wrapper, store } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Set Name')!.trigger('click');
    await wrapper.find('#vehicleNickName').setValue('Rocket');
    await wrapper.findAll('button').find((b) => b.text() === 'Save')!.trigger('click');
    await flushPromises();
    expect(nui.last('setVehicleName')?.body).toEqual({ plate: 'ABC 123', newName: 'Rocket' });
    expect(store.vehicles[0].displayName).toBe('Rocket');
    expect(wrapper.find('#vehicleNickName').exists()).toBe(false);
  });

  it('Set Name: Close throws the typed name away', async () => {
    const { wrapper } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Set Name')!.trigger('click');
    await wrapper.find('#vehicleNickName').setValue('Typo');
    await wrapper.findAll('button').find((b) => b.text() === 'Close')!.trigger('click');
    expect(nui.callsTo('setVehicleName')).toHaveLength(0);
    await wrapper.findAll('button').find((b) => b.text() === 'Set Name')!.trigger('click');
    expect((wrapper.find('#vehicleNickName').element as HTMLInputElement).value).toBe('');
  });

  it('Set Name: an empty name is sent as empty text', async () => {
    const { wrapper } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Set Name')!.trigger('click');
    await wrapper.findAll('button').find((b) => b.text() === 'Save')!.trigger('click');
    await flushPromises();
    expect(nui.last('setVehicleName')?.body).toEqual({ plate: 'ABC 123', newName: '' });
  });

  it('Transfer asks for nearby players; the second Transfer is disabled until a buyer is chosen', async () => {
    nui = mockNui({ fetchNearbyPlayers: { players: [{ name: 'Bob', serverId: 2 }] }, transferOwnership: { sold: true } });
    const { wrapper, store } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Transfer')!.trigger('click');
    await flushPromises();
    expect(nui.callsTo('fetchNearbyPlayers')).toHaveLength(1);
    expect(store.nearbyPlayers).toEqual([{ name: 'Bob', serverId: 2 }]);
    expect(wrapper.find('.no-players').exists()).toBe(false);

    const confirm = () => wrapper.findAll('.transfer-ownership button').find((b) => b.text() === 'Transfer')!;
    expect(confirm().attributes('disabled')).toBeDefined();

    wrapper.findComponent(vSelect).vm.$emit('update:modelValue', { name: 'Bob', serverId: 2 });
    await flushPromises();
    expect(confirm().attributes('disabled')).toBeUndefined();

    await confirm().trigger('click');
    await flushPromises();
    expect(nui.last('transferOwnership')?.body).toEqual({ plate: 'ABC 123', newOwner: { name: 'Bob', serverId: 2 } });
    expect(wrapper.find('.transfer-ownership').exists()).toBe(false);
    expect(store.nearbyPlayers).toEqual([]);
    expect(store.vehicles).toEqual([]); // sold: gone from the list
  });

  it('Transfer: Close hides the panel and forgets the buyers', async () => {
    nui = mockNui({ fetchNearbyPlayers: { players: [{ name: 'Bob', serverId: 2 }] } });
    const { wrapper, store } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Transfer')!.trigger('click');
    await flushPromises();
    expect(store.nearbyPlayersLoaded).toBe(true);
    await wrapper.findAll('.transfer-ownership button').find((b) => b.text() === 'Close')!.trigger('click');
    expect(wrapper.find('.transfer-ownership').exists()).toBe(false);
    expect(store.nearbyPlayersLoaded).toBe(false);
  });

  it('"No players near you" shows for 3 s when nobody is near', async () => {
    vi.useFakeTimers();
    nui = mockNui({ fetchNearbyPlayers: { players: [] } });
    const { wrapper } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Transfer')!.trigger('click');
    await vi.advanceTimersByTimeAsync(0);
    expect(wrapper.find('.no-players').exists()).toBe(true);
    await vi.advanceTimersByTimeAsync(3000);
    expect(wrapper.find('.no-players').exists()).toBe(false);
  });

  it('opening Set Name closes Transfer, and the other way round', async () => {
    const { wrapper } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Transfer')!.trigger('click');
    await wrapper.findAll('button').find((b) => b.text() === 'Set Name')!.trigger('click');
    expect(wrapper.find('.transfer-ownership').exists()).toBe(false);
    expect(wrapper.find('.setVehicleName').exists()).toBe(true);
    await wrapper.findAll('.action-buttons button').find((b) => b.text() === 'Transfer')!.trigger('click');
    await flushPromises();
    expect(wrapper.find('.setVehicleName').exists()).toBe(false);
    expect(wrapper.find('.transfer-ownership').exists()).toBe(true);
  });

  it('collapsing closes any open panel', async () => {
    const { wrapper } = await item(garageVehicle());
    await expand(wrapper);
    await wrapper.findAll('button').find((b) => b.text() === 'Set Name')!.trigger('click');
    await expand(wrapper);
    await expand(wrapper);
    expect(wrapper.find('.setVehicleName').exists()).toBe(false);
  });
});

describe('the garage screen', () => {
  async function menu() {
    const mounted = mountApp(VehicleMenu);
    const store = useGarageStore();
    store.setVehicles({
      type: 'setVehicles',
      vehicles: JSON.stringify([
        garageVehicle({ plate: 'ABC 123' }),
        garageVehicle({ plate: 'DEF 456', spawnName: 'ZENTORNO', modelName: 'Zentorno' }),
      ]),
    });
    await flushPromises();
    return { ...mounted, store };
  }

  it('shows the total and every vehicle', async () => {
    const { wrapper } = await menu();
    expect(wrapper.find('#vehicle-count').text()).toBe('2');
    expect(wrapper.findAll('.garage-list-item')).toHaveLength(2);
  });

  it('filters as the player types; the total stays the same', async () => {
    const { wrapper } = await menu();
    await wrapper.find('input.form-control').setValue('zent');
    expect(wrapper.findAll('.garage-list-item')).toHaveLength(1);
    expect(wrapper.find('.garage-list-item').text()).toContain('DEF 456');
    expect(wrapper.find('#vehicle-count').text()).toBe('2');
    await wrapper.find('input.form-control').setValue('');
    expect(wrapper.findAll('.garage-list-item')).toHaveLength(2);
  });

  it('CLOSE closes the app', async () => {
    const { wrapper, closeApp } = await menu();
    await wrapper.find('button.btn-danger').trigger('click');
    expect(closeApp).toHaveBeenCalledTimes(1);
  });

  it('an empty garage shows a total of 0 and no rows', async () => {
    const { wrapper, store } = await menu();
    store.setVehicles({ type: 'setVehicles', vehicles: '[]' });
    await flushPromises();
    expect(wrapper.find('#vehicle-count').text()).toBe('0');
    expect(wrapper.findAll('.garage-list-item')).toHaveLength(0);
  });
});
