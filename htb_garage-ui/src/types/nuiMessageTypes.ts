import type { Impound, ImpoundVehicle } from '@/types/impoundTypes';

export interface ToggleVisibilityData {
  type: "toggleVisibility";
  isVisible: boolean;
}

export interface EnableGarageData {
  type: "enableGarage";
  route: string;
  isVisible: boolean;
}

export interface SetVehiclesData {
  type: "setVehicles";
  vehicles: string; // Assuming this is a JSON string that needs parsing
}

export interface InitVehicleStatsData {
  type: "initVehicleStats";
  vehicles: string; // Assuming this is a JSON string that needs parsing
  showFuel: boolean;
  showEngine: boolean;
  showBody: boolean;
}

export interface EnableImpoundData {
  type: "enableImpound";
  route: string;
  isVisible: boolean;
}

export interface SetupImpoundStoreVehicleData {
  type: "setupImpoundStoreVehicle";
  vehiclePlate: "abc123";
  availableImpounds: Impound[];
  timePeriods: number[];
  retrievePrice: number;
}

export interface SetupImpoundRetrieveVehicleData {
  type: "setupImpoundRetrieveVehicle";
  vehicles: ImpoundVehicle[];
}

export interface SetupImpoundReleaseVehicleData {
  type: "setupImpoundReleaseVehicle";
  vehicles: ImpoundVehicle[];
}

// Union type for all message types
export type NuiMessageData =
  | ToggleVisibilityData
  | EnableGarageData
  | InitVehicleStatsData
  | SetVehiclesData
  | EnableImpoundData
  | SetupImpoundStoreVehicleData
  | SetupImpoundRetrieveVehicleData
  | SetupImpoundReleaseVehicleData;

export type MessageHandlers = {
  toggleVisibility: (msg: ToggleVisibilityData) => void;

  enableGarage: (msg: EnableGarageData) => void;
  initVehicleStats: (msg: InitVehicleStatsData) => void;
  setVehicles: (msg: SetVehiclesData) => void;

  enableImpound: (msg: EnableImpoundData) => void;
  setupImpoundStoreVehicle: (msg: SetupImpoundStoreVehicleData) => void;
  setupImpoundRetrieveVehicle: (msg: SetupImpoundRetrieveVehicleData) => void;
  setupImpoundReleaseVehicle: (msg: SetupImpoundReleaseVehicleData) => void;
};
