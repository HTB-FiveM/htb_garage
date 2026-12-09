// The impound screen (Impound.vue) in its three modes: the form (/impound), the owner's list
// (/retrieve) and the release search (/impoundRelease); and each row (ImpoundVehicleItem).
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises } from '@vue/test-utils';
import Impound from '@/views/Impound.vue';
import ImpoundVehicleItem from '@/components/ImpoundVehicleItem.vue';
import { useImpoundStore } from '@/stores/impound.store';
import { impoundVehicle, mockNui, mountApp } from './helpers';
import type { ImpoundVehicle } from '@/types/impoundTypes';

let nui: ReturnType<typeof mockNui>;

beforeEach(() => {
  nui = mockNui();
});
afterEach(() => {
  vi.useRealTimers();
});

type Wrapper = ReturnType<typeof mountApp>['wrapper'];
const button = (wrapper: Wrapper, text: string) => wrapper.findAll('button').find((b) => b.text() === text);

describe('the impound form (/impound)', () => {
  async function form() {
    const mounted = mountApp(Impound);
    const store = useImpoundStore();
    store.setupImpoundStoreVehicle({
      type: 'setupImpoundStoreVehicle',
      vehiclePlate: 'ABC 123' as 'abc123',
      availableImpounds: [
        { id: 'LosSantos', displayName: 'Los Santos' },
        { id: 'PaletoBay', displayName: 'Paleto Bay' },
      ],
      timePeriods: [0, 2, 4],
      retrievePrice: 1000,
    });
    store.initStore({ type: 'enableImpound', route: '/impound', isVisible: true });
    await flushPromises();
    return { ...mounted, store };
  }

  it('shows the plate, the lots and the hold times', async () => {
    const { wrapper } = await form();
    expect(wrapper.find('.menu-header').text()).toBe('Impound a vehicle - ABC 123');
    expect(wrapper.findAll('#selectImpound option').map((o) => o.text())).toEqual(['Los Santos', 'Paleto Bay']);
    expect(wrapper.findAll('#impoundFor option').map((o) => o.text())).toEqual([
      '0 hours - Can take out immediately',
      '2 hours',
      '4 hours',
    ]);
    expect((wrapper.find('#allowPersonal').element as HTMLInputElement).checked).toBe(true);
    expect(wrapper.find('.char-counter').text()).toBe('0 / 300');
  });

  it('shows the default fee in the configured currency', async () => {
    const { wrapper } = await form();
    const shown = (wrapper.find('#releasePrice').element as HTMLInputElement).value;
    expect(shown.replace(/\s/g, ' ')).toBe(new Intl.NumberFormat('fr', { style: 'currency', currency: 'AUD', maximumFractionDigits: 0, minimumFractionDigits: 0 }).format(1000).replace(/\s/g, ' '));
  });

  it('Send to impound posts what was filled in', async () => {
    const { wrapper } = await form();
    await wrapper.find('#selectImpound').setValue('1');
    await wrapper.find('#description').setValue('Blocking the fire station');
    await wrapper.find('#impoundFor').setValue('2');
    await wrapper.find('#allowPersonal').setValue(false);
    const price = wrapper.find('#releasePrice');
    await price.trigger('focus');
    await price.setValue('2500');
    await price.trigger('blur');
    await button(wrapper, 'Send to impound')!.trigger('click');
    await flushPromises();
    expect(nui.last('impoundStore')?.body).toEqual({
      vehiclePlate: 'ABC 123',
      impoundId: 'PaletoBay',
      reasonForImpound: 'Blocking the fire station',
      expiryHours: 4,
      allowPersonalUnimpound: false,
      retrievePrice: 2500,
    });
  });

  it('sends nulls for what was left empty (the server checks it)', async () => {
    const { wrapper } = await form();
    await button(wrapper, 'Send to impound')!.trigger('click');
    await flushPromises();
    expect(nui.last('impoundStore')?.body).toEqual({
      vehiclePlate: 'ABC 123',
      impoundId: null,
      reasonForImpound: null,
      expiryHours: null,
      allowPersonalUnimpound: true,
      retrievePrice: 1000,
    });
  });

  it('a cleared description is sent as null, not ""', async () => {
    const { wrapper } = await form();
    await wrapper.find('#description').setValue('x');
    await wrapper.find('#description').setValue('');
    await button(wrapper, 'Send to impound')!.trigger('click');
    await flushPromises();
    expect((nui.last('impoundStore')?.body as { reasonForImpound: unknown }).reasonForImpound).toBeNull();
  });

  it('limits the description to 300 characters and counts them', async () => {
    const { wrapper } = await form();
    expect(wrapper.find('#description').attributes('maxlength')).toBe('300');
    await wrapper.find('#description').setValue('abc');
    expect(wrapper.find('.char-counter').text()).toBe('3 / 300');
  });

  it('the fee field reads typed separators and symbols', async () => {
    const { wrapper, store } = await form();
    const price = wrapper.find('#releasePrice');
    await price.trigger('focus');
    await price.setValue('1 234 $');
    expect(store.storeVehicle!.retrievePrice).toBe(1234);
    await price.setValue('');
    expect(store.storeVehicle!.retrievePrice).toBeNull();
  });

  it('Send to impound leaves closing to the game; Cancel closes', async () => {
    const { wrapper, closeApp } = await form();
    await button(wrapper, 'Send to impound')!.trigger('click');
    expect(closeApp).not.toHaveBeenCalled();
    await button(wrapper, 'Cancel')!.trigger('click');
    expect(closeApp).toHaveBeenCalledTimes(1);
  });
});

describe("the owner's list (/retrieve)", () => {
  async function list(vehicles: ImpoundVehicle[]) {
    const mounted = mountApp(Impound);
    const store = useImpoundStore();
    store.setImpoundRetrieveVehicle({ type: 'setupImpoundRetrieveVehicle', vehicles });
    store.initStore({ type: 'enableImpound', route: '/retrieve', isVisible: true });
    await flushPromises();
    return { ...mounted, store };
  }
  const open = async (wrapper: Wrapper, index = 0) => {
    await wrapper.findAll('.impound-list-item')[index].find('div').trigger('click');
  };

  it('shows the total, and no header or Send button', async () => {
    const { wrapper } = await list([impoundVehicle(), impoundVehicle({ plate: 'DEF 456' })]);
    expect(wrapper.text()).toContain('Total vehicles: 2');
    expect(wrapper.find('.menu-header').exists()).toBe(false);
    expect(button(wrapper, 'Send to impound')).toBeUndefined();
  });

  it('ready, here, collectable: Pay for retrieve posts the vehicle and closes', async () => {
    const veh = impoundVehicle();
    const { wrapper, closeApp } = await list([veh]);
    await open(wrapper);
    await button(wrapper, 'Pay for retrieve')!.trigger('click');
    await flushPromises();
    expect(nui.last('impoundRetrieve')?.body).toEqual(veh);
    expect(closeApp).toHaveBeenCalledTimes(1);
  });

  it('still held: says when it will be available, no button', async () => {
    const { wrapper } = await list([impoundVehicle({ expired: false, timeLeft: '1h 2m 3s' })]);
    await open(wrapper);
    expect(button(wrapper, 'Pay for retrieve')).toBeUndefined();
    expect(wrapper.find('.details-panel').text()).toContain('Your vehicle will be available for release in 1h 2m 3s');
  });

  it('held at another lot: says which one', async () => {
    const { wrapper } = await list([impoundVehicle({ canRetrieveHere: 0 as unknown as boolean, impoundName: 'Paleto Bay' })]);
    await open(wrapper);
    expect(button(wrapper, 'Pay for retrieve')).toBeUndefined();
    expect(wrapper.find('.details-panel').text()).toContain('Your vehicle is not held here. Please visit Paleto Bay to retrieve.');
  });

  it('personal collection denied: sends the owner to the authorities', async () => {
    const { wrapper } = await list([impoundVehicle({ allowPersonalUnimpound: false })]);
    await open(wrapper);
    expect(button(wrapper, 'Pay for retrieve')).toBeUndefined();
    expect(wrapper.find('.details-panel').text()).toContain('Personal unimpounding has been denied on this vehicle.');
  });

  it('Return to owner only when the server allows it; it posts and closes', async () => {
    const veh = impoundVehicle({ allowReturn: true });
    const { wrapper, closeApp } = await list([veh, impoundVehicle({ plate: 'DEF 456' })]);
    await open(wrapper);
    await button(wrapper, 'Return to owner')!.trigger('click');
    await flushPromises();
    expect(nui.last('returnToOwner')?.body).toEqual({ vehicle: veh });
    expect(closeApp).toHaveBeenCalledTimes(1);
    await open(wrapper, 1);
    expect(button(wrapper, 'Return to owner')).toBeUndefined();
  });

  it('one row open at a time', async () => {
    const { wrapper } = await list([impoundVehicle(), impoundVehicle({ plate: 'DEF 456' })]);
    await open(wrapper, 0);
    await open(wrapper, 1);
    expect(wrapper.findAll('.details-panel')).toHaveLength(1);
    await open(wrapper, 1);
    expect(wrapper.findAll('.details-panel')).toHaveLength(0);
  });

  it('search filters, and says when nothing matches', async () => {
    const { wrapper } = await list([impoundVehicle(), impoundVehicle({ plate: 'DEF 456' })]);
    await wrapper.find('input').setValue('def');
    expect(wrapper.findAll('.impound-list-item')).toHaveLength(1);
    await wrapper.find('input').setValue('zzz');
    expect(wrapper.findAll('.impound-list-item')).toHaveLength(0);
    expect(wrapper.text()).toContain('No vehicles matching criteria');
  });
});

describe('the release search (/impoundRelease)', () => {
  async function release(vehicles: ImpoundVehicle[]) {
    const mounted = mountApp(Impound);
    const store = useImpoundStore();
    store.setupImpoundReleaseVehicle({ type: 'setupImpoundReleaseVehicle', vehicles });
    store.initStore({ type: 'enableImpound', route: '/impoundRelease', isVisible: true });
    await flushPromises();
    return { ...mounted, store };
  }
  const held = [
    impoundVehicle({ plate: 'ABC 123', ownerName: 'Alice Smith', reasonForImpound: 'Evidence', allowPersonalUnimpound: false, model: 11 }),
    impoundVehicle({ plate: 'PAT 3', ownerName: 'Pat Jones', ownedByOfficer: true, model: 22 }),
  ];

  it('shows the header and the count, and lists nothing until the operator types', async () => {
    const { wrapper } = await release(held);
    expect(wrapper.find('.menu-header').text()).toBe('Release an impounded vehicle');
    expect(wrapper.text()).toContain('Vehicles impounded: 2');
    expect(wrapper.findAll('.impound-list-item')).toHaveLength(0);
    expect(wrapper.text()).not.toContain('No impounded vehicles match');
  });

  it('finds by owner and shows the details', async () => {
    const { wrapper } = await release(held);
    await wrapper.find('input').setValue('alice');
    expect(wrapper.findAll('.impound-list-item')).toHaveLength(1);
    expect(wrapper.find('.owner').text()).toBe('Owner: Alice Smith');
    await wrapper.find('.impound-list-item > div').trigger('click');
    const details = wrapper.find('.details-panel').text();
    expect(details).toContain('Type: car');
    expect(details).toContain('Reason: Evidence');
    expect(details).toContain('Owner collection: not allowed');
  });

  it('says when nothing matches', async () => {
    const { wrapper } = await release(held);
    await wrapper.find('input').setValue('nobody');
    expect(wrapper.text()).toContain('No impounded vehicles match');
  });

  it("the operator's own vehicle: a warning instead of the button", async () => {
    const { wrapper } = await release(held);
    await wrapper.find('input').setValue('pat 3');
    await wrapper.find('.impound-list-item > div').trigger('click');
    expect(button(wrapper, 'Release Vehicle')).toBeUndefined();
    expect(wrapper.text()).toContain('This is your own vehicle. Another officer has to release it.');
  });

  it('Release posts the plate and model, and holds the button for 2.5 s', async () => {
    vi.useFakeTimers();
    const { wrapper, closeApp } = await release(held);
    await wrapper.find('input').setValue('abc');
    await wrapper.find('.impound-list-item > div').trigger('click');
    await button(wrapper, 'Release Vehicle')!.trigger('click');
    await vi.advanceTimersByTimeAsync(0);
    expect(nui.last('impoundRelease')?.body).toEqual({ plate: 'ABC 123', model: 11 });
    expect(button(wrapper, 'Release Vehicle')!.attributes('disabled')).toBeDefined();
    await button(wrapper, 'Release Vehicle')!.trigger('click');
    expect(nui.callsTo('impoundRelease')).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(2500);
    expect(button(wrapper, 'Release Vehicle')!.attributes('disabled')).toBeUndefined();
    expect(closeApp).not.toHaveBeenCalled();
  });

  it('the released vehicle leaves the list when the game answers released', async () => {
    nui = mockNui({ impoundRelease: { released: true } });
    const { wrapper } = await release(held);
    await wrapper.find('input').setValue('a');
    await wrapper.find('.impound-list-item > div').trigger('click');
    await button(wrapper, 'Release Vehicle')!.trigger('click');
    await flushPromises();
    expect(wrapper.text()).toContain('Vehicles impounded: 1');
    expect(wrapper.findAll('.impound-list-item').map((r) => r.text()).join()).not.toContain('ABC 123');
  });
});

describe('an impounded vehicle row', () => {
  it('model, plate, nickname, price and lot; "Ready" once released', () => {
    const { wrapper } = mountApp(ImpoundVehicleItem, { props: { veh: impoundVehicle({ displayName: 'Rocket', import: true }) } });
    expect(wrapper.find('.vehicleListItem').text()).toBe('Adder, import - ABC 123 - Rocket');
    expect(wrapper.find('.impound-details').text()).toBe('Los SantosReady');
    const price = wrapper.findAll('.vehicle-details > div').at(-1)!.text();
    expect(price.replace(/\s/g, ' ')).toBe(new Intl.NumberFormat('fr', { style: 'currency', currency: 'AUD', maximumFractionDigits: 0, minimumFractionDigits: 0 }).format(500).replace(/\s/g, ' '));
  });

  it('the time left while held', () => {
    const { wrapper } = mountApp(ImpoundVehicleItem, { props: { veh: impoundVehicle({ timeLeft: '2h 0m 5s', expired: false }) } });
    expect(wrapper.find('.impound-details').text()).toContain('2h 0m 5s remaining');
  });

  it('the owner only on the release list, "Unknown" with no name', () => {
    const owners = (veh: ImpoundVehicle) => mountApp(ImpoundVehicleItem, { props: { veh } }).wrapper.find('.owner');
    expect(owners(impoundVehicle()).exists()).toBe(false);
    expect(owners(impoundVehicle({ ownerName: null })).text()).toBe('Owner: Unknown');
    expect(owners(impoundVehicle({ ownerName: 'Alice Smith' })).text()).toBe('Owner: Alice Smith');
  });

  it('the spawn name when the model has no label', () => {
    const { wrapper } = mountApp(ImpoundVehicleItem, { props: { veh: impoundVehicle({ modelName: undefined as unknown as string }) } });
    expect(wrapper.find('.vehicleListItem').text()).toContain('ADDER');
  });
});
