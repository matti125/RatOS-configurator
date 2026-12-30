import { existsSync, mkdirSync } from 'fs';
import { readFile, rename, writeFile } from 'fs/promises';
import path from 'path';
import { z } from 'zod';
import { serverSchema } from '@/env/schema.mjs';
import { deserializePrinterConfiguration } from '@/server/routers/printer';
import {
	PrinterConfiguration,
	PrinterDescriptionExtras,
	SerializedPrinterConfiguration,
	VaocCameraSettings,
} from '@/zods/printer-configuration';
import { getLogger } from '@/server/helpers/logger';

/**
 * The printer description is the single source of truth for the printer's configuration.
 *
 * It lives next to printer.cfg so it is visible, editable and backed up together with the rest of the
 * klipper configuration. It has the same shape as `SerializedPrinterConfiguration`, plus the optional
 * keys in `PrinterDescriptionExtras` (settings that aren't part of the generated klipper config, but
 * belong to the printer and should travel with it).
 *
 * `<RATOS_DATA_DIR>/last-printer-settings.json` is the legacy location. It is migrated to the description
 * on first read, and kept as a mirror of the description afterwards so that older versions keep working.
 */
export const PRINTER_DESCRIPTION_FILENAME = 'ratos-printer.json';
export const LEGACY_PRINTER_SETTINGS_FILENAME = 'last-printer-settings.json';

// Environment is read on every call (rather than at module load) so paths follow the current environment.
export const getPrinterDescriptionPath = () =>
	path.join(serverSchema.parse(process.env).KLIPPER_CONFIG_PATH, PRINTER_DESCRIPTION_FILENAME);

export const getLegacyPrinterSettingsPath = () =>
	path.join(serverSchema.parse(process.env).RATOS_DATA_DIR, LEGACY_PRINTER_SETTINGS_FILENAME);

type PrinterDescription = {
	config: SerializedPrinterConfiguration;
	extras: PrinterDescriptionExtras;
};

// Order of the keys in the description file, most identifying first. Unknown keys are appended.
const DESCRIPTION_KEY_ORDER: string[] = [
	'printer',
	'size',
	'controlboard',
	'controllerFan',
	'performanceMode',
	'stealthchop',
	'standstillStealth',
	'chamberLighting',
	'chamberAirFilter',
	'toolheadAlignmentSystem',
	'vaocCamera',
	'toolheads',
	'rails',
];

const extraKeys = Object.keys(PrinterDescriptionExtras.shape);

const parseDescription = (json: string, filePath: string): PrinterDescription => {
	let raw: unknown;
	try {
		raw = JSON.parse(json);
	} catch (e) {
		throw new Error(`${filePath} is not valid JSON: ${e instanceof Error ? e.message : e}`);
	}
	if (raw == null || typeof raw !== 'object' || Array.isArray(raw)) {
		throw new Error(`${filePath} must contain a JSON object`);
	}
	const configPart = Object.fromEntries(Object.entries(raw).filter(([key]) => !extraKeys.includes(key)));
	const extrasPart = Object.fromEntries(Object.entries(raw).filter(([key]) => extraKeys.includes(key)));
	const config = SerializedPrinterConfiguration.safeParse(configPart);
	if (!config.success) {
		throw new Error(`${filePath} is not a valid printer description: ${formatZodError(config.error)}`);
	}
	const extras = PrinterDescriptionExtras.safeParse(extrasPart);
	if (!extras.success) {
		throw new Error(`${filePath} is not a valid printer description: ${formatZodError(extras.error)}`);
	}
	return { config: config.data, extras: extras.data };
};

const formatZodError = (error: z.ZodError) =>
	error.issues.map((issue) => `${issue.path.join('.') || '(root)'}: ${issue.message}`).join('; ');

export const formatPrinterDescription = (
	config: SerializedPrinterConfiguration,
	extras: PrinterDescriptionExtras = {},
): string => {
	const merged: Record<string, unknown> = { ...config, ...extras };
	const ordered: Record<string, unknown> = {};
	DESCRIPTION_KEY_ORDER.forEach((key) => {
		if (merged[key] !== undefined) {
			ordered[key] = merged[key];
		}
	});
	Object.keys(merged).forEach((key) => {
		if (!(key in ordered) && merged[key] !== undefined) {
			ordered[key] = merged[key];
		}
	});
	return JSON.stringify(ordered, null, 2) + '\n';
};

const writeFileAtomic = async (filePath: string, content: string) => {
	const dir = path.dirname(filePath);
	if (!existsSync(dir)) {
		mkdirSync(dir, { recursive: true });
	}
	const tmpPath = path.join(dir, `.${path.basename(filePath)}.tmp`);
	await writeFile(tmpPath, content);
	await rename(tmpPath, filePath);
};

/**
 * Creates the description from the legacy settings file if the description doesn't exist yet.
 * The legacy file is left in place.
 */
const migrateLegacyPrinterSettings = async () => {
	const descriptionPath = getPrinterDescriptionPath();
	const legacyPath = getLegacyPrinterSettingsPath();
	if (existsSync(descriptionPath) || !existsSync(legacyPath)) {
		return;
	}
	const legacy = parseDescription((await readFile(legacyPath)).toString(), legacyPath);
	await writeFileAtomic(descriptionPath, formatPrinterDescription(legacy.config, legacy.extras));
	getLogger().info(`Migrated ${legacyPath} to ${descriptionPath}`);
};

/**
 * Reads the printer description, migrating the legacy settings file if necessary.
 * Returns null if the printer hasn't been configured yet. Throws if the file is invalid.
 */
export const readPrinterDescription = async (): Promise<PrinterDescription | null> => {
	await migrateLegacyPrinterSettings();
	const descriptionPath = getPrinterDescriptionPath();
	if (!existsSync(descriptionPath)) {
		return null;
	}
	return parseDescription((await readFile(descriptionPath)).toString(), descriptionPath);
};

export const getLastPrinterSettings = async <T>(
	fromFile?: string,
	serialized?: T,
): Promise<T extends Boolean ? SerializedPrinterConfiguration : PrinterConfiguration> => {
	type Result = T extends Boolean ? SerializedPrinterConfiguration : PrinterConfiguration;
	let config: SerializedPrinterConfiguration;
	if (fromFile != null) {
		if (!existsSync(fromFile)) {
			throw new Error("Couldn't find printer settings file: " + fromFile);
		}
		config = parseDescription((await readFile(fromFile)).toString(), fromFile).config;
	} else {
		const description = await readPrinterDescription();
		if (description == null) {
			throw new Error("Couldn't find printer settings file: " + getPrinterDescriptionPath());
		}
		config = description.config;
	}
	if (serialized) {
		return config as Result;
	}
	return (await deserializePrinterConfiguration(config)) as Result;
};

const readExistingExtras = async (): Promise<PrinterDescriptionExtras> => {
	try {
		return (await readPrinterDescription())?.extras ?? {};
	} catch (e) {
		// The existing description is invalid and is about to be replaced. Try to keep the extras anyway.
		try {
			const raw = JSON.parse((await readFile(getPrinterDescriptionPath())).toString());
			const extras = PrinterDescriptionExtras.safeParse(
				Object.fromEntries(Object.entries(raw).filter(([key]) => extraKeys.includes(key))),
			);
			return extras.success ? extras.data : {};
		} catch {
			return {};
		}
	}
};

const writeLegacyMirror = async (serializedConfig: SerializedPrinterConfiguration) => {
	try {
		await writeFileAtomic(getLegacyPrinterSettingsPath(), JSON.stringify(serializedConfig));
	} catch (e) {
		// The mirror only exists for older versions, the description is what counts.
		getLogger().warn(e, `Couldn't update ${getLegacyPrinterSettingsPath()}`);
	}
};

/**
 * Writes the printer description. Extras already present in the description (eg. VAOC camera settings) are kept.
 */
export const savePrinterSettings = async (serializedConfig: SerializedPrinterConfiguration) => {
	const config = SerializedPrinterConfiguration.parse(serializedConfig);
	const extras = await readExistingExtras();
	await writeFileAtomic(getPrinterDescriptionPath(), formatPrinterDescription(config, extras));
	await writeLegacyMirror(config);
};

/**
 * Brings the legacy mirror up to date with the description without touching the description itself.
 * Used when the configuration is generated *from* the description, where rewriting it would only
 * destroy hand formatting.
 */
export const syncLegacyPrinterSettings = async (serializedConfig: SerializedPrinterConfiguration) => {
	await writeLegacyMirror(SerializedPrinterConfiguration.parse(serializedConfig));
};

export const hasLastPrinterSettings = () => {
	return existsSync(getPrinterDescriptionPath()) || existsSync(getLegacyPrinterSettingsPath());
};

export const getVaocCameraSettings = async (): Promise<VaocCameraSettings | null> => {
	return (await readPrinterDescription())?.extras.vaocCamera ?? null;
};

/**
 * Stores the VAOC camera settings in the printer description.
 * Returns false if there's no description to store them in yet.
 */
export const saveVaocCameraSettings = async (settings: VaocCameraSettings): Promise<boolean> => {
	const description = await readPrinterDescription();
	if (description == null) {
		return false;
	}
	await writeFileAtomic(
		getPrinterDescriptionPath(),
		formatPrinterDescription(description.config, {
			...description.extras,
			vaocCamera: VaocCameraSettings.parse(settings),
		}),
	);
	return true;
};
