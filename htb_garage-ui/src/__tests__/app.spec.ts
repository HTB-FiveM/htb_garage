// The app shell (App.vue): routing the game's messages, showing and hiding, and closing.
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import vSelect from 'vue-select';
import App from '@/App.vue';
import router from '@/router';
import { config } from '@/config';
import { useAppStore } from '@/stores/app.store';
import { useGarageStore } from '@/stores/garage.store';
import { useImpoundStore } from '@/stores/impound.store';
import { freshPinia, garageVehicle, mockNui } from './helpers';
// The router loads its views lazily; load them up front so navigation settles quickly
import '@/views/VehicleMenu.vue';
import '@/views/Impound.vue';

let nui: ReturnType<typeof mockNui>;
let wrapper: VueWrapper;

async function start() {
  const pinia = freshPinia();
  await router.push('/');
  await router.isReady();
  wrapper = mount(App, {
    attachTo: document.body,
    global: { plugins: [pinia, router], components: { 'v-select': vSelect }, provide: { appConfig: config } },
  });
  await flushPromises();
}

/** A message from the game, as SendNUIMessage delivers it. */
async function send(data: Record<string, unknown>) {
  window.dispatchEvent(new MessageEvent('message', { data }));
  // the handler doesn't wait for router.push; give the navigation time to finish
  for (let i = 0; i < 10; i++) {
    await flushPromises();
    await new Promise((r) => setTimeout(r, 5));
  }
}

beforeEach(async () => {
  nui = mockNui();
  await start();
});
afterEach(() => {
  wrapper.unmount();
});

describe('messages from the game', () => {
  it('starts hidden', () => {
    expect(useAppStore().isVisible).toBe(false);
    expect(document.body.style.display).toBe('none');
  });

  it('the garage, in the order the game sends it: stats, vehicles, then open', async () => {
    await send({ type: 'initVehicleStats', showFuel: true, showEngine: false, showBody: true });
    await send({ type: 'setVehicles', vehicles: JSON.stringify([garageVehicle()]) });
    await send({ type: 'enableGarage', route: '/vehicleMenu', isVisible: true });
    expect(router.currentRoute.value.path).toBe('/vehicleMenu');
    expect(document.body.style.display).toBe('block');
    expect(useGarageStore().showEngine).toBe(false);
    expect(wrapper.find('#vehicle-count').text()).toBe('1');
  });

  it('toggleVisibility hides and shows', async () => {
    await send({ type: 'enableGarage', route: '/vehicleMenu', isVisible: true });
    await send({ type: 'toggleVisibility', isVisible: false });
    expect(document.body.style.display).toBe('none');
    await send({ type: 'toggleVisibility', isVisible: true });
    expect(document.body.style.display).toBe('block');
  });

  it('a route by name works as well as a path', async () => {
    await send({ type: 'enableImpound', route: 'impoundRelease', isVisible: true });
    expect(router.currentRoute.value.path).toBe('/impoundRelease');
  });

  it('the impound form, release list and owner list each open their screen', async () => {
    await send({ type: 'setupImpoundStoreVehicle', vehiclePlate: 'ABC 123', availableImpounds: [], timePeriods: [0], retrievePrice: 5 });
    await send({ type: 'enableImpound', route: '/impound', isVisible: true });
    expect(wrapper.text()).toContain('Impound a vehicle - ABC 123');

    await send({ type: 'setupImpoundRetrieveVehicle', vehicles: [] });
    await send({ type: 'enableImpound', route: '/retrieve', isVisible: true });
    expect(router.currentRoute.value.path).toBe('/retrieve');
    expect(wrapper.text()).toContain('Total vehicles: 0');

    await send({ type: 'setupImpoundReleaseVehicle', vehicles: [] });
    await send({ type: 'enableImpound', route: '/impoundRelease', isVisible: true });
    expect(wrapper.text()).toContain('Release an impounded vehicle');
  });

  // These are answers to the UI's own requests now (the fetch response), not messages
  it('ignores the retired setNearbyPlayersList, transferComplete and impoundReleaseComplete', async () => {
    await send({ type: 'setVehicles', vehicles: JSON.stringify([garageVehicle({ plate: 'ABC 123' })]) });
    await send({ type: 'setNearbyPlayersList', nearbyPlayers: JSON.stringify([{ name: 'Bob', serverId: 2 }]) });
    expect(useGarageStore().nearbyPlayers).toHaveLength(0);
    await send({ type: 'transferComplete', plate: 'ABC 123' });
    expect(useGarageStore().vehicles).toHaveLength(1);
    await send({ type: 'setupImpoundReleaseVehicle', vehicles: [{ plate: 'X' }, { plate: 'Y' }] });
    await send({ type: 'impoundReleaseComplete', plate: 'X' });
    expect(useImpoundStore().releaseVehicles.map((v) => v.plate)).toEqual(['X', 'Y']);
  });

  it('ignores messages it doesn\'t know, and ones with no type', async () => {
    await send({ type: 'somethingElse', foo: 1 });
    await send({ hello: 'world' });
    expect(useAppStore().isVisible).toBe(false);
    expect(nui.calls).toHaveLength(0);
  });
});

describe('closing', () => {
  beforeEach(async () => {
    await send({ type: 'setVehicles', vehicles: JSON.stringify([garageVehicle()]) });
    await send({ type: 'enableGarage', route: '/vehicleMenu', isVisible: true });
  });

  it('Escape asks the game to close', async () => {
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    await flushPromises();
    expect(nui.endpoints()).toEqual(['close']);
  });

  it('other keys do nothing', async () => {
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }));
    await flushPromises();
    expect(nui.calls).toHaveLength(0);
  });

  it('the × button asks the game to close', async () => {
    await wrapper.find('.close-button').trigger('click');
    expect(nui.endpoints()).toContain('close');
  });

  it('a click outside the panel closes; inside does not', async () => {
    (wrapper.find('#vehicle-count').element as HTMLElement).dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    await flushPromises();
    expect(nui.calls).toHaveLength(0);
    document.body.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    await flushPromises();
    expect(nui.endpoints()).toEqual(['close']);
  });

  it('closing doesn\'t hide the app by itself: the game sends toggleVisibility', async () => {
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    await flushPromises();
    expect(useAppStore().isVisible).toBe(true);
  });
});

describe('panel width per screen', () => {
  it.each([
    ['/vehicleMenu', '20%'],
    ['/impound', '30%'],
    ['/retrieve', '30%'],
    ['/impoundRelease', '35%'],
  ])('%s is %s wide', async (route, width) => {
    await send({ type: 'toggleVisibility', route, isVisible: true });
    expect((wrapper.find('#outer-panel').element as HTMLElement).style.width).toBe(width);
  });
});
