import type { Player } from '@/types/garageTypes';
import { defineStore } from 'pinia';
import type { Vehicle, GarageStore } from '@/types/garageTypes';
import type { EnableGarageData, InitVehicleStatsData, SetVehiclesData } from '@/types/nuiMessageTypes';
import { useAppStore } from '@/stores/app.store';

// What a NUI callback answered (the JSON its cb(...) was given), or null when it couldn't be read
async function answer<T>(response: Response): Promise<T | null> {
  try {
    return (await response.json()) as T;
  } catch {
    return null;
  }
}

export const useGarageStore = defineStore('garage', {
  state: () =>
    ({
      vehicles: [],
      showFuel: false,
      showEngine: false,
      showBody: false,
      nearbyPlayers: [],
      nearbyPlayersLoaded: false,
    }) as GarageStore,
  getters: {
    vehicleCount: (state) => state.vehicles.length,
    filteredVehicles: (state) => {
      return (searchTerm: string) => {
        if (searchTerm === '') {
          return state.vehicles;
        }

        return state.vehicles.filter((veh) => {
          const searchLower = searchTerm.toLowerCase();
          return (
            veh.plate.toLowerCase().indexOf(searchLower) > -1 ||
            (veh.spawnName !== undefined && veh.spawnName.toLowerCase().indexOf(searchLower) > -1) ||
            (veh.modelName !== undefined && veh.modelName.toLowerCase().indexOf(searchLower) > -1) ||
            (veh.displayName !== undefined && veh.displayName.toLowerCase().indexOf(searchLower) > -1)
          );
        });
      };
    },
    nearbyPlayersReady: (state) => state.nearbyPlayers.length > 0 && state.nearbyPlayersLoaded,
  },
  actions: {
    // Handle messages from game client
    initStore(messageData: EnableGarageData) {
      const appStore = useAppStore();
      appStore.isVisible = messageData.isVisible;
    },
    initVehicleStats(messageData: InitVehicleStatsData) {
      this.showFuel = messageData.showFuel;
      this.showEngine = messageData.showEngine;
      this.showBody = messageData.showBody;
    },
    setVehicles(messageData: SetVehiclesData) {
      this.vehicles = JSON.parse(messageData.vehicles);
    },
    removeVehicle(plate: string) {
      const index = this.vehicles.findIndex((vehicle) => vehicle.plate === plate);
      if (index !== -1) {
        this.vehicles.splice(index, 1);
      }
    },

    // Actions specific to business of the Vue interface
    async takeOut(vehicle: Vehicle, payForRetrieve: boolean) {
      const requestOptions = {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          vehicle,
          payForRetrieve,
        }),
      };
      await fetch('https://htb_garage/takeOut', requestOptions);
    },
    async setGpsMarker(vehicle: Vehicle) {
      const requestOptions = {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ vehicle }),
      };
      await fetch('https://htb_garage/setGpsMarker', requestOptions);
    },
    async setVehicleName(vehicle: Vehicle, nickName: string) {
      const requestOptions = {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ plate: vehicle.plate, newName: nickName }),
      };

      const result = await answer<{ saved?: boolean }>(
        await fetch('https://htb_garage/setVehicleName', requestOptions),
      );
      if (result?.saved !== true) {
        return; // not the player's vehicle any more (sold meanwhile), or refused
      }

      // Update the vehicle name
      this.vehicles = this.vehicles.map((veh: Vehicle) =>
        veh.plate === vehicle.plate
          ? ({
              ...veh,
              displayName: nickName,
            } as Vehicle)
          : veh,
      );
    },
    async fetchNearbyPlayers() {
      const requestOptions = {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
      };
      // The game answers with the players near enough to sell to, nearest first
      const result = await answer<{ players?: unknown }>(
        await fetch('https://htb_garage/fetchNearbyPlayers', requestOptions),
      );
      // An empty Lua table can arrive as {} rather than []
      this.nearbyPlayers = Array.isArray(result?.players) ? (result.players as Player[]) : [];
      this.nearbyPlayersLoaded = true;
    },
    clearNearbyPlayers() {
      this.nearbyPlayers = [];
      this.nearbyPlayersLoaded = false;
    },
    async transferVehicleOwnership(vehicle: Vehicle, newOwner: Player) {
      const requestOptions = {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          plate: vehicle.plate,
          newOwner: newOwner,
        }),
      };
      const result = await answer<{ sold?: boolean }>(
        await fetch('https://htb_garage/transferOwnership', requestOptions),
      );
      if (result?.sold === true) {
        this.removeVehicle(vehicle.plate);
      }
    },
  },
});
