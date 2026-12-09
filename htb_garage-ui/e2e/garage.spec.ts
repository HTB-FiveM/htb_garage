// The garage screen end to end, in a real browser.
import { expect, test } from '@playwright/test';
import { FakeGame, garageVehicle } from './nui';

const SHOTS = 'test-results/screens';

let game: FakeGame;

test.beforeEach(async ({ page }) => {
  game = new FakeGame(page);
  await game.open();
});

const fleet = [
  garageVehicle({ plate: 'ABC 123', displayName: 'Rocket', fuel: 42, engine: 900, body: 350 }),
  garageVehicle({ plate: 'DEF 456', spawnName: 'ZENTORNO', modelName: 'Zentorno', stored: false }),
  garageVehicle({ plate: 'GHI 789', spawnName: 'T20', modelName: 'T20', pound: 1 }),
];

test('opens with every vehicle and the total', async ({ page }) => {
  await game.openGarage(fleet);
  await expect(page.locator('#vehicle-count')).toHaveText('3');
  await expect(page.locator('.garage-list-item')).toHaveCount(3);
  await expect(page.locator('#outer-panel')).toBeVisible();
  await page.screenshot({ path: `${SHOTS}/garage-list.png` });
});

test('search narrows the list as the player types', async ({ page }) => {
  await game.openGarage(fleet);
  await page.getByPlaceholder('Search vehicle by plate or name').fill('zent');
  await expect(page.locator('.garage-list-item')).toHaveCount(1);
  await expect(page.locator('.garage-list-item')).toContainText('DEF 456');
  await page.getByPlaceholder('Search vehicle by plate or name').fill('rocket');
  await expect(page.locator('.garage-list-item')).toContainText('ABC 123');
});

test('a stored vehicle: Take out posts it and asks to close', async ({ page }) => {
  await game.openGarage(fleet);
  await page.getByText('Adder - ABC 123').click();
  await expect(page.getByRole('button', { name: 'Take out' })).toBeVisible();
  await page.screenshot({ path: `${SHOTS}/garage-stored-vehicle.png` });
  await page.getByRole('button', { name: 'Take out' }).click();
  await expect.poll(() => game.endpoints()).toEqual(['takeOut', 'close']);
  const body = game.requestsTo('takeOut')[0].body as { vehicle: { plate: string }; payForRetrieve: boolean };
  expect(body.vehicle.plate).toBe('ABC 123');
  expect(body.payForRetrieve).toBe(false);
});

test('a vehicle left out: pay to recall it, or set a waypoint', async ({ page }) => {
  await game.openGarage(fleet);
  await page.getByText('Zentorno - DEF 456').click();
  await page.screenshot({ path: `${SHOTS}/garage-vehicle-out.png` });
  await page.getByRole('button', { name: 'Set GPS marker' }).click();
  await page.getByRole('button', { name: 'Pay for retrieve' }).click();
  await expect.poll(() => game.endpoints()).toEqual(['setGpsMarker', 'takeOut', 'close']);
  expect((game.requestsTo('takeOut')[0].body as { payForRetrieve: boolean }).payForRetrieve).toBe(true);
});

test('an impounded vehicle has no actions', async ({ page }) => {
  await game.openGarage(fleet);
  await page.getByText('T20 - GHI 789').click();
  await expect(page.locator('.details-body').getByText('Impounded')).toBeVisible();
  await expect(page.locator('.details-body button')).toHaveCount(0);
});

test('the bars show the vehicle\'s fuel, engine and body', async ({ page }) => {
  await game.openGarage(fleet);
  await page.getByText('Adder - ABC 123').click();
  await expect(page.locator('.details-body .value')).toHaveText(['42%', '90%', '35%']);
});

test('naming a vehicle', async ({ page }) => {
  game.reply('setVehicleName', { saved: true });
  await game.openGarage(fleet);
  await page.getByText('Adder - ABC 123').click();
  await page.getByRole('button', { name: 'Set Name' }).click();
  await page.locator('#vehicleNickName').fill('Weekend car');
  await page.screenshot({ path: `${SHOTS}/garage-set-name.png` });
  await page.getByRole('button', { name: 'Save' }).click();
  await expect(page.locator('.garage-list-item').first()).toContainText('Weekend car');
  expect(game.requestsTo('setVehicleName')[0].body).toEqual({ plate: 'ABC 123', newName: 'Weekend car' });
});

test('selling a vehicle: the buyers arrive, one is chosen, the vehicle leaves the list', async ({ page }) => {
  // The game answers each request (the NUI callback's cb), no follow-up messages
  game.reply('fetchNearbyPlayers', { players: [{ name: 'Bob', serverId: 2 }, { name: 'Carl', serverId: 3 }] });
  game.reply('transferOwnership', { sold: true });
  await game.openGarage(fleet);
  await page.getByText('Adder - ABC 123').click();
  await page.locator('.action-buttons').getByRole('button', { name: 'Transfer' }).click();
  const confirm = page.locator('.transfer-ownership').getByRole('button', { name: 'Transfer' });
  await expect(confirm).toBeDisabled();
  await page.locator('.the-dropdown').click();
  await expect(page.getByRole('option')).toHaveCount(2);
  await page.screenshot({ path: `${SHOTS}/garage-transfer.png` });
  await expect(page.getByText('No players near you to transfer ownership')).toHaveCount(0);
  await page.getByRole('option', { name: 'Carl' }).click();
  await expect(confirm).toBeEnabled();
  await confirm.click();
  await expect(page.locator('.garage-list-item')).toHaveCount(2);
  expect(game.requestsTo('transferOwnership')[0].body).toEqual({ plate: 'ABC 123', newOwner: { name: 'Carl', serverId: 3 } });
});

test('nobody near: says so, and nothing can be chosen', async ({ page }) => {
  game.reply('fetchNearbyPlayers', { players: [] });
  await game.openGarage(fleet);
  await page.getByText('Adder - ABC 123').click();
  await page.locator('.action-buttons').getByRole('button', { name: 'Transfer' }).click();
  await expect(page.getByText('No players near you to transfer ownership')).toBeVisible();
  await page.screenshot({ path: `${SHOTS}/garage-transfer-nobody.png` });
  await expect(page.locator('.transfer-ownership').getByRole('button', { name: 'Transfer' })).toBeDisabled();
});

test('a sale the server refuses leaves the vehicle in the list', async ({ page }) => {
  game.reply('fetchNearbyPlayers', { players: [{ name: 'Bob', serverId: 2 }] });
  game.reply('transferOwnership', { sold: false });
  await game.openGarage(fleet);
  await page.getByText('Adder - ABC 123').click();
  await page.locator('.action-buttons').getByRole('button', { name: 'Transfer' }).click();
  await page.locator('.the-dropdown').click();
  await page.getByRole('option', { name: 'Bob' }).click();
  await page.locator('.transfer-ownership').getByRole('button', { name: 'Transfer' }).click();
  await expect.poll(() => game.requestsTo('transferOwnership').length).toBe(1);
  await expect(page.locator('.garage-list-item')).toHaveCount(3);
});

test('closing: Escape, the × button, CLOSE and a click outside each ask the game', async ({ page }) => {
  await game.openGarage(fleet);
  await page.keyboard.press('Escape');
  await page.locator('.close-button').click();
  await page.getByRole('button', { name: 'CLOSE' }).click();
  await page.mouse.click(10, 10);
  await expect.poll(() => game.requestsTo('close').length).toBe(4);
  // the page stays until the game hides it
  await expect(page.locator('#outer-panel')).toBeVisible();
  await game.hide();
  await expect(page.locator('#outer-panel')).toBeHidden();
});

test('a long list scrolls inside the panel, which stays on screen', async ({ page }) => {
  const many = Array.from({ length: 60 }, (_, i) => garageVehicle({ plate: `CAR ${String(i).padStart(3, '0')}` }));
  await game.openGarage(many);
  await expect(page.locator('#vehicle-count')).toHaveText('60');
  const panel = await page.locator('#outer-panel').boundingBox();
  expect(panel!.y).toBeGreaterThanOrEqual(0);
  expect(panel!.y + panel!.height).toBeLessThanOrEqual(1080);
  await page.locator('.garage-list-item').last().scrollIntoViewIfNeeded();
  await expect(page.locator('.garage-list-item').last()).toBeInViewport();
  await page.screenshot({ path: `${SHOTS}/garage-60-vehicles.png` });
});

test('an empty garage', async ({ page }) => {
  await game.openGarage([]);
  await expect(page.locator('#vehicle-count')).toHaveText('0');
  await page.screenshot({ path: `${SHOTS}/garage-empty.png` });
});

test('a long nickname and an import', async ({ page }) => {
  await game.openGarage([garageVehicle({ displayName: 'x'.repeat(50), import: 1 })]);
  await page.screenshot({ path: `${SHOTS}/garage-long-name.png` });
  const panel = await page.locator('#outer-panel').boundingBox();
  expect(panel!.x + panel!.width).toBeLessThanOrEqual(1920);
});
