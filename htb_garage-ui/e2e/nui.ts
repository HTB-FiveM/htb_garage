// The game's side of the NUI for the end-to-end tests: send messages to the page as
// SendNUIMessage does, and answer (and record) its requests to https://htb_garage/<name>.
import type { Page } from '@playwright/test';

export interface NuiRequest {
  endpoint: string;
  body: unknown;
}

export class FakeGame {
  readonly requests: NuiRequest[] = [];
  private replies: Record<string, unknown> = {};
  private onRequest: Record<string, (body: unknown) => void | Promise<void>> = {};

  constructor(private readonly page: Page) {}

  /** Start at the empty page and take over https://htb_garage/*. */
  async open() {
    await this.page.route('https://htb_garage/**', async (route) => {
      const url = new URL(route.request().url());
      const endpoint = url.pathname.replace(/^\//, '');
      const raw = route.request().postData();
      let body: unknown = undefined;
      if (raw) {
        try {
          body = JSON.parse(raw);
        } catch {
          body = raw;
        }
      }
      this.requests.push({ endpoint, body });
      const handler = this.onRequest[endpoint];
      if (handler) await handler(body);
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify(endpoint in this.replies ? this.replies[endpoint] : 'ok'),
      });
    });
    await this.page.goto('/');
    // The app hides the page until the game shows it
    await this.page.waitForFunction(() => document.body.style.display === 'none');
  }

  /** What a NUI callback answers (cb(value)); "ok" when not set. */
  reply(endpoint: string, value: unknown) {
    this.replies[endpoint] = value;
  }

  /** Run something when the page asks (e.g. send the follow-up messages the game would). */
  when(endpoint: string, handler: (body: unknown) => void | Promise<void>) {
    this.onRequest[endpoint] = handler;
  }

  async send(message: Record<string, unknown>) {
    await this.page.evaluate((m) => window.postMessage(m, '*'), message);
  }

  requestsTo(endpoint: string) {
    return this.requests.filter((r) => r.endpoint === endpoint);
  }

  endpoints() {
    return this.requests.map((r) => r.endpoint);
  }

  // What Client/main.lua sends to open the garage
  async openGarage(vehicles: Record<string, unknown>[], stats = { showFuel: true, showEngine: true, showBody: true }) {
    await this.send({ type: 'initVehicleStats', ...stats });
    await this.send({ type: 'setVehicles', vehicles: JSON.stringify(vehicles) });
    await this.send({ type: 'enableGarage', route: '/vehicleMenu', isVisible: true });
  }

  // What Client/impound.lua sends for /impound
  async openImpoundForm(plate: string, lots: { id: string; displayName: string }[], periods: number[], price: number) {
    await this.send({ type: 'setupImpoundStoreVehicle', vehiclePlate: plate, availableImpounds: lots, timePeriods: periods, retrievePrice: price });
    await this.send({ type: 'enableImpound', route: '/impound', isVisible: true });
  }

  async openRetrieve(vehicles: Record<string, unknown>[]) {
    await this.send({ type: 'setupImpoundRetrieveVehicle', vehicles });
    await this.send({ type: 'enableImpound', route: '/retrieve', isVisible: true });
  }

  async openRelease(vehicles: Record<string, unknown>[]) {
    await this.send({ type: 'setupImpoundReleaseVehicle', vehicles });
    await this.send({ type: 'enableImpound', route: '/impoundRelease', isVisible: true });
  }

  async hide() {
    await this.send({ type: 'toggleVisibility', isVisible: false });
  }
}

export function garageVehicle(overrides: Record<string, unknown> = {}) {
  const plate = (overrides.plate as string) ?? 'ABC 123';
  return {
    garage: 'Garage_Postcode_584',
    spawnName: 'ADDER',
    model: 3078201489,
    modelName: 'Adder',
    body: 1000,
    engine: 1000,
    fuel: 65,
    stored: true,
    pound: 0,
    // no displayName: the Lua leaves out a nickname that isn't set (nil is dropped, never null)
    plate,
    htmlId: plate.replace(/\s+/g, ''),
    href: '#' + plate.replace(/\s+/g, ''),
    tempNickName: '',
    selectedNewOwner: '',
    transferOwnership: false,
    showSetName: false,
    ...overrides,
  };
}

export function impoundVehicle(overrides: Record<string, unknown> = {}) {
  return {
    type: 'car',
    plate: 'ABC 123',
    model: 3078201489,
    spawnName: 'ADDER',
    priceToRelease: 500,
    impoundId: 'LosSantos',
    impoundName: 'Los Santos',
    impoundVehicleId: 1,
    releaseDateTime: '2026-11-24 10:00:00',
    allowPersonalUnimpound: true,
    canRetrieveHere: 1,
    expired: true,
    allowReturn: false,
    ...overrides,
  };
}

export const LOTS = [
  { id: 'LosSantos', displayName: 'Los Santos' },
  { id: 'PaletoBay', displayName: 'Paleto Bay' },
  { id: 'SandyShores', displayName: 'Sandy Shores' },
];

export const PERIODS = [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42, 44, 46, 48];
