// Shared by the unit tests: a fake NUI (fetch to https://htb_garage/<name>), mounting with the
// app's plugins, and vehicles shaped like the ones the Lua sends.
import { vi } from 'vitest';
import { mount, type ComponentMountingOptions } from '@vue/test-utils';
import { createPinia, setActivePinia, type Pinia } from 'pinia';
import vSelect from 'vue-select';
import type { Component } from 'vue';
import { resourcePlugin } from '@/plugins/resourceName.plugin';
import { config } from '@/config';
import type { Vehicle } from '@/types/garageTypes';
import type { ImpoundVehicle } from '@/types/impoundTypes';

export interface NuiCall {
  endpoint: string;
  method: string | undefined;
  body: unknown;
}

/** Replace fetch with a recorder. Each call to https://htb_garage/<name> answers `replies[name]`
 * (default "ok"), like a NUI callback calling cb(...). */
export function mockNui(replies: Record<string, unknown> = {}) {
  const calls: NuiCall[] = [];
  const fetchMock = vi.fn(async (url: string, init?: RequestInit) => {
    const endpoint = String(url).replace(/^https:\/\/htb_garage\//, '');
    const raw = init?.body;
    calls.push({
      endpoint,
      method: init?.method,
      body: typeof raw === 'string' ? JSON.parse(raw) : raw,
    });
    const reply = endpoint in replies ? replies[endpoint] : 'ok';
    return {
      ok: true,
      status: 200,
      json: async () => reply,
      text: async () => JSON.stringify(reply),
    } as Response;
  });
  vi.stubGlobal('fetch', fetchMock);
  return {
    calls,
    fetchMock,
    endpoints: () => calls.map((c) => c.endpoint),
    callsTo: (endpoint: string) => calls.filter((c) => c.endpoint === endpoint),
    last: (endpoint: string) => calls.filter((c) => c.endpoint === endpoint).at(-1),
  };
}

export function freshPinia(): Pinia {
  const pinia = createPinia();
  pinia.use(resourcePlugin);
  setActivePinia(pinia);
  return pinia;
}

/** Mount with what main.ts provides: pinia, v-select, the app config and closeApp. */
export function mountApp<C extends Component>(
  component: C,
  options: ComponentMountingOptions<C> & { closeApp?: () => void } = {},
) {
  const pinia = freshPinia();
  const closeApp = options.closeApp ?? vi.fn();
  const wrapper = mount(component, {
    ...options,
    global: {
      plugins: [pinia],
      components: { 'v-select': vSelect },
      provide: { appConfig: config, closeApp },
      ...(options.global ?? {}),
    },
  } as ComponentMountingOptions<C>);
  return { wrapper, pinia, closeApp };
}

/** A garage vehicle as Client/main.lua sends it (setVehicles). */
export function garageVehicle(overrides: Partial<Vehicle> & Record<string, unknown> = {}): Vehicle {
  return {
    garage: 'Garage_Postcode_584',
    type: 'car',
    plate: 'ABC 123',
    spawnName: 'ADDER',
    model: 3078201489,
    modelName: 'Adder',
    displayName: '',
    import: 0,
    pound: 0,
    stored: true as unknown as number, // tinyint(1) arrives as a boolean
    htmlId: 'ABC123',
    href: '#ABC123',
    fuel: 65,
    engine: 1000,
    body: 1000,
    tempNickName: '',
    selectedNewOwner: '',
    transferOwnership: false,
    showSetName: false,
    ...overrides,
  } as unknown as Vehicle;
}

/** An impounded vehicle as Server/main.lua lists it for its owner. */
export function impoundVehicle(overrides: Partial<ImpoundVehicle> & Record<string, unknown> = {}): ImpoundVehicle {
  return {
    type: 'car',
    plate: 'ABC 123',
    displayName: '',
    modelName: 'Adder',
    spawnName: 'ADDER',
    model: 3078201489,
    import: false,
    priceToRelease: 500,
    timeLeft: null,
    expired: true,
    impoundId: 'LosSantos',
    impoundName: 'Los Santos',
    impoundVehicleId: 1,
    canRetrieveHere: 1 as unknown as boolean, // CASE ... THEN 1 ELSE 0
    allowPersonalUnimpound: true,
    allowReturn: false,
    ...overrides,
  } as ImpoundVehicle;
}

/** Let pending promises (fetch, router) settle. */
export async function flush() {
  for (let i = 0; i < 5; i++) {
    await Promise.resolve();
    await new Promise((r) => setTimeout(r, 0));
  }
}
