import { ToolheadHelper } from '@/helpers/toolhead';
import type { SerializedPrinterConfiguration } from '@/zods/printer-configuration';
import type { ToolheadConfiguration } from '@/zods/toolhead';
import type { Fan } from '@/zods/hardware';
import type { z } from 'zod';

/**
 * The printer description as the server hands it to the wizard: the file's content plus the parts
 * the wizard state holds in resolved form.
 */
export type DescriptionState = {
	description: SerializedPrinterConfiguration;
	size: unknown;
	toolheads: ToolheadConfiguration<any>[];
	controllerFan: z.infer<typeof Fan>;
};

// Recoil's atomFamily keys are `${key}__${stableStringify(param)}`.
const RAIL_KEY_PREFIX = 'PrinterRail__';
const TOOLHEAD_KEY_PREFIX = 'PrinterToolhead__';

const DESCRIPTION_KEYS = [
	'Printer',
	'PrinterOption',
	'Controlboard',
	'ControllerFan',
	'PerformanceMode',
	'Stealchop',
	'StandstillStealth',
	'ChamberLightingRef',
	'ChamberAirFilterRef',
	'ToolheadAlignmentSystemRef',
];

/**
 * Whether the sync item (a recoil atom key) holds a value that is defined by the printer description.
 * For those keys the description wins over moonraker's database.
 */
export const isDescriptionKey = (itemKey: string) =>
	DESCRIPTION_KEYS.includes(itemKey) || itemKey.startsWith(RAIL_KEY_PREFIX) || itemKey.startsWith(TOOLHEAD_KEY_PREFIX);

/**
 * Maps the printer description to the items the wizard's atoms read through recoil-sync, in the same
 * shapes the atoms would otherwise find in moonraker's database. Keys that are absent from the result
 * are unset in the description and resolve to the atom's default.
 */
export const descriptionToAtomItems = (state: DescriptionState): Record<string, unknown> => {
	const { description } = state;
	const items: Record<string, unknown> = {
		Printer: { id: description.printer },
		PrinterOption: state.size ?? description.size,
		Controlboard: { id: description.controlboard },
		ControllerFan: state.controllerFan,
		PerformanceMode: description.performanceMode,
		Stealchop: description.stealthchop,
		StandstillStealth: description.standstillStealth,
		ChamberLightingRef: description.chamberLighting,
		ChamberAirFilterRef: description.chamberAirFilter,
		ToolheadAlignmentSystemRef: description.toolheadAlignmentSystem,
	};
	description.rails.forEach((rail) => {
		items[`${RAIL_KEY_PREFIX}${JSON.stringify(rail.axis)}`] = rail;
	});
	state.toolheads.forEach((toolhead) => {
		const toolNumber = new ToolheadHelper(toolhead).getTool();
		items[`${TOOLHEAD_KEY_PREFIX}${toolNumber}`] = { ...toolhead, toolNumber };
	});
	return items;
};
