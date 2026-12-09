// The impound screens end to end, in a real browser: the /impound form, the owner's list and
// the /ImpoundRelease search.
import { expect, test } from '@playwright/test';
import { FakeGame, impoundVehicle, LOTS, PERIODS } from './nui';

const SHOTS = 'test-results/screens';

let game: FakeGame;

test.beforeEach(async ({ page }) => {
  game = new FakeGame(page);
  await game.open();
});

test.describe('the impound form', () => {
  test('opens with the plate, the lots, the hold times and the default fee', async ({ page }) => {
    await game.openImpoundForm('ABC 123', LOTS, PERIODS, 1000);
    await expect(page.getByText('Impound a vehicle - ABC 123')).toBeVisible();
    await expect(page.locator('#selectImpound option')).toHaveText(['Los Santos', 'Paleto Bay', 'Sandy Shores']);
    await expect(page.locator('#impoundFor option')).toHaveCount(25);
    await expect(page.locator('#impoundFor option').first()).toHaveText('0 hours - Can take out immediately');
    await expect(page.locator('#allowPersonal')).toBeChecked();
    await page.screenshot({ path: `${SHOTS}/impound-form.png` });
  });

  test('BUG: at 1080p the buttons start below the bottom of the panel (they scroll into view)', async ({ page }) => {
    await game.openImpoundForm('ABC 123', LOTS, PERIODS, 1000);
    const send = page.getByRole('button', { name: 'Send to impound' });
    // the scrolling content area ends where the black footer starts
    const contentBottom = await page.locator('.panel-content').evaluate((el) => el.getBoundingClientRect().bottom);
    const before = await send.boundingBox();
    expect(before!.y + before!.height).toBeGreaterThan(contentBottom);
    await send.scrollIntoViewIfNeeded();
    await expect(send).toBeInViewport();
  });

  test('sends what the officer filled in', async ({ page }) => {
    await game.openImpoundForm('ABC 123', LOTS, PERIODS, 1000);
    await page.locator('#selectImpound').selectOption({ label: 'Sandy Shores' });
    await page.locator('#description').fill('Abandoned on the runway');
    await page.locator('#impoundFor').selectOption({ label: '24 hours' });
    await page.locator('label[for="allowPersonal"].toggle-switch').click();
    // as a player does it: click in, select what's there, type. (fill() would append: focusing
    // swaps the formatted fee for the raw number under the selection.)
    await page.locator('#releasePrice').click();
    await page.keyboard.press('Control+A');
    await page.keyboard.type('7500');
    await page.locator('#releasePrice').blur();
    await page.screenshot({ path: `${SHOTS}/impound-form-filled.png` });
    await page.getByRole('button', { name: 'Send to impound' }).click();
    await expect.poll(() => game.requestsTo('impoundStore').length).toBe(1);
    expect(game.requestsTo('impoundStore')[0].body).toEqual({
      vehiclePlate: 'ABC 123',
      impoundId: 'SandyShores',
      reasonForImpound: 'Abandoned on the runway',
      expiryHours: 24,
      allowPersonalUnimpound: false,
      retrievePrice: 7500,
    });
  });

  test('stops the description at 300 characters', async ({ page }) => {
    await game.openImpoundForm('ABC 123', LOTS, PERIODS, 1000);
    await page.locator('#description').fill('r'.repeat(320));
    await expect(page.locator('#description')).toHaveValue('r'.repeat(300));
    await expect(page.locator('.char-counter')).toHaveText('300 / 300');
  });

  test('Cancel asks to close and sends nothing else', async ({ page }) => {
    await game.openImpoundForm('ABC 123', LOTS, PERIODS, 1000);
    await page.getByRole('button', { name: 'Cancel' }).click();
    await expect.poll(() => game.endpoints()).toEqual(['close']);
  });

  test('a second /impound shows the new plate and a fresh form', async ({ page }) => {
    await game.openImpoundForm('ABC 123', LOTS, PERIODS, 1000);
    await page.locator('#description').fill('first');
    await game.hide();
    await game.openImpoundForm('XYZ 999', LOTS, PERIODS, 1000);
    await expect(page.getByText('Impound a vehicle - XYZ 999')).toBeVisible();
    await expect(page.locator('#description')).toHaveValue('');
  });
});

test.describe("the owner's list at the lot", () => {
  const held = [
    impoundVehicle({ plate: 'ABC 123' }),
    impoundVehicle({ plate: 'DEF 456', spawnName: 'ZENTORNO', expired: false, timeLeft: '1h 1m 40s', priceToRelease: 1500 }),
    impoundVehicle({ plate: 'GHI 789', canRetrieveHere: 0, impoundId: 'PaletoBay', impoundName: 'Paleto Bay' }),
    impoundVehicle({ plate: 'JKL 012', allowPersonalUnimpound: false }),
  ];

  test('lists the vehicles with their fee, lot and time left', async ({ page }) => {
    await game.openRetrieve(held);
    await expect(page.locator('.impound-list-item')).toHaveCount(4);
    await expect(page.getByText('Total vehicles: 4')).toBeVisible();
    await expect(page.locator('.impound-list-item').nth(1)).toContainText('1h 1m 40s remaining');
    await expect(page.locator('.impound-list-item').first()).toContainText('Ready');
    await page.screenshot({ path: `${SHOTS}/impound-retrieve-list.png` });
  });

  test('a ready vehicle: Pay for retrieve posts it and asks to close', async ({ page }) => {
    await game.openRetrieve(held);
    await page.locator('.impound-list-item').first().locator('> div').first().click();
    await page.screenshot({ path: `${SHOTS}/impound-retrieve-ready.png` });
    await page.getByRole('button', { name: 'Pay for retrieve' }).click();
    await expect.poll(() => game.endpoints()).toEqual(['impoundRetrieve', 'close']);
    expect((game.requestsTo('impoundRetrieve')[0].body as { plate: string }).plate).toBe('ABC 123');
  });

  test('held, elsewhere and denied each explain themselves', async ({ page }) => {
    await game.openRetrieve(held);
    const rows = page.locator('.impound-list-item');
    await rows.nth(1).locator('> div').first().click();
    await expect(page.locator('.details-panel')).toContainText('available for release in 1h 1m 40s');
    await rows.nth(2).locator('> div').first().click();
    await expect(page.locator('.details-panel')).toContainText('Please visit Paleto Bay to retrieve.');
    await rows.nth(3).locator('> div').first().click();
    await expect(page.locator('.details-panel')).toContainText('Personal unimpounding has been denied');
    await expect(page.getByRole('button', { name: 'Pay for retrieve' })).toHaveCount(0);
    await page.screenshot({ path: `${SHOTS}/impound-retrieve-denied.png` });
  });

  test('search', async ({ page }) => {
    await game.openRetrieve(held);
    await page.getByPlaceholder('Search the vehicles by plate or name').fill('zent');
    await expect(page.locator('.impound-list-item')).toHaveCount(1);
    await page.getByPlaceholder('Search the vehicles by plate or name').fill('nope');
    await expect(page.getByText('No vehicles matching criteria')).toBeVisible();
  });
});

test.describe('/ImpoundRelease', () => {
  const held = [
    impoundVehicle({ plate: 'ABC 123', ownerName: 'Alice Smith', reasonForImpound: 'Evidence', allowPersonalUnimpound: false, timeLeft: '1h 1m 40s', expired: false, modelName: 'Adder' }),
    impoundVehicle({ plate: 'BOAT 1', ownerName: null, type: 'boat', spawnName: 'DINGHY', modelName: 'Dinghy', model: 1033245328 }),
    impoundVehicle({ plate: 'PAT 3', ownerName: 'Pat Jones', ownedByOfficer: true, modelName: 'Adder' }),
  ];

  test('lists nothing until the operator types, then the matches', async ({ page }) => {
    await game.openRelease(held);
    await expect(page.getByText('Vehicles impounded: 3')).toBeVisible();
    await expect(page.locator('.impound-list-item')).toHaveCount(0);
    await page.screenshot({ path: `${SHOTS}/impound-release-empty.png` });
    await page.getByPlaceholder('Search by owner name, plate or vehicle type').fill('alice');
    await expect(page.locator('.impound-list-item')).toHaveCount(1);
    await expect(page.locator('.owner')).toHaveText('Owner: Alice Smith');
  });

  test('releasing posts the plate and model; the row goes when the game confirms', async ({ page }) => {
    game.reply('impoundRelease', { released: true });
    await game.openRelease(held);
    await page.getByPlaceholder('Search by owner name, plate or vehicle type').fill('boat');
    await page.locator('.impound-list-item > div').first().click();
    await expect(page.locator('.owner')).toHaveText('Owner: Unknown');
    await page.screenshot({ path: `${SHOTS}/impound-release-details.png` });
    await page.getByRole('button', { name: 'Release Vehicle' }).click();
    await expect(page.getByText('Vehicles impounded: 2')).toBeVisible();
    await expect(page.getByText('No impounded vehicles match')).toBeVisible();
    expect(game.requestsTo('impoundRelease')[0].body).toEqual({ plate: 'BOAT 1', model: 1033245328 });
  });

  test('a release the server refuses keeps the vehicle listed', async ({ page }) => {
    game.reply('impoundRelease', { released: false });
    await game.openRelease(held);
    await page.getByPlaceholder('Search by owner name, plate or vehicle type').fill('boat');
    await page.locator('.impound-list-item > div').first().click();
    await page.getByRole('button', { name: 'Release Vehicle' }).click();
    await expect.poll(() => game.requestsTo('impoundRelease').length).toBe(1);
    await expect(page.getByText('Vehicles impounded: 3')).toBeVisible();
    await expect(page.locator('.impound-list-item')).toHaveCount(1);
  });

  test("the operator's own vehicle can't be released by them", async ({ page }) => {
    await game.openRelease(held);
    await page.getByPlaceholder('Search by owner name, plate or vehicle type').fill('pat');
    await page.locator('.impound-list-item > div').first().click();
    await expect(page.getByText('Another officer has to release it.')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Release Vehicle' })).toHaveCount(0);
  });

  test('releasing the last one asks to close', async ({ page }) => {
    game.reply('impoundRelease', { released: true });
    await game.openRelease([held[0]]);
    await page.getByPlaceholder('Search by owner name, plate or vehicle type').fill('abc');
    await page.locator('.impound-list-item > div').first().click();
    await page.getByRole('button', { name: 'Release Vehicle' }).click();
    await expect.poll(() => game.endpoints()).toEqual(['impoundRelease', 'close']);
  });
});
