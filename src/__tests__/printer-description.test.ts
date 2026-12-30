import { afterEach, beforeEach, describe, expect, test } from 'vitest';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'fs';
import os from 'os';
import path from 'path';
import {
	compareSettings,
	deserializePrinterConfiguration,
	generateKlipperConfiguration,
	getFilesToWrite,
	getPrinterDescriptionState,
	isNeverWrittenFile,
	regenerateKlipperConfiguration,
	saveConfigurationFromWizard,
} from '@/server/routers/printer';
import {
	formatPrinterDescription,
	getLastPrinterSettings,
	getLegacyPrinterSettingsPath,
	getPrinterDescriptionPath,
	getVaocCameraSettings,
	hasLastPrinterSettings,
	readPrinterDescription,
	savePrinterSettings,
	saveVaocCameraSettings,
} from '@/server/helpers/printer-settings';
import { SerializedPrinterConfiguration } from '@/zods/printer-configuration';
import { ToolheadConfiguration } from '@/zods/toolhead';
import { descriptionToAtomItems, isDescriptionKey, resolveDescriptionItems } from '@/utils/description-atoms';

const fixture = (name: string): SerializedPrinterConfiguration =>
	SerializedPrinterConfiguration.parse(
		JSON.parse(readFileSync(path.join(__dirname, 'fixtures', `${name}.json`)).toString()),
	);

// Serialising a configuration normalises it, so a saved description is compared by what identifies the printer.
const identity = (name: string) => {
	const { printer, controlboard } = fixture(name);
	return { printer, controlboard };
};

const SAVE_CONFIG_BLOCK = [
	'#*# <---------------------- SAVE_CONFIG ---------------------->',
	'#*# DO NOT EDIT THIS BLOCK OR BELOW. The contents are auto-generated.',
	'#*#',
	'#*# [extruder]',
	'#*# control = pid',
	'#*# pid_kp = 21.123',
].join('\n');

describe('printer description', () => {
	let tmp: string;
	let configDir: string;
	let dataDir: string;
	const originalEnv = { config: process.env.KLIPPER_CONFIG_PATH, data: process.env.RATOS_DATA_DIR };

	beforeEach(() => {
		tmp = mkdtempSync(path.join(os.tmpdir(), 'ratos-description-'));
		configDir = path.join(tmp, 'config');
		dataDir = path.join(tmp, 'ratos');
		mkdirSync(configDir);
		mkdirSync(dataDir);
		process.env.KLIPPER_CONFIG_PATH = configDir;
		process.env.RATOS_DATA_DIR = dataDir;
	});

	afterEach(() => {
		process.env.KLIPPER_CONFIG_PATH = originalEnv.config;
		process.env.RATOS_DATA_DIR = originalEnv.data;
		rmSync(tmp, { recursive: true, force: true });
	});

	const readDescriptionFile = () => readFileSync(getPrinterDescriptionPath()).toString();
	const readConfigFile = (name: string) => readFileSync(path.join(configDir, name)).toString();
	const writeDescription = (config: SerializedPrinterConfiguration, extras?: Record<string, unknown>) =>
		writeFileSync(getPrinterDescriptionPath(), JSON.stringify({ ...config, ...extras }, null, 2));
	const writeLegacy = (config: SerializedPrinterConfiguration) =>
		writeFileSync(getLegacyPrinterSettingsPath(), JSON.stringify(config));

	describe('file precedence and migration', () => {
		test('lives next to printer.cfg', () => {
			expect(getPrinterDescriptionPath()).toBe(path.join(configDir, 'ratos-printer.json'));
		});

		test('reports no settings when neither file exists', async () => {
			expect(hasLastPrinterSettings()).toBe(false);
			expect(await readPrinterDescription()).toBeNull();
			await expect(getLastPrinterSettings()).rejects.toThrow(/Couldn't find printer settings file/);
		});

		test('migrates the legacy settings file on first read', async () => {
			const legacy = fixture('v-core-200');
			writeLegacy(legacy);
			expect(hasLastPrinterSettings()).toBe(true);
			expect(existsSync(getPrinterDescriptionPath())).toBe(false);

			const settings = await getLastPrinterSettings(undefined, true);

			expect(settings).toEqual(legacy);
			expect(existsSync(getPrinterDescriptionPath())).toBe(true);
			expect(JSON.parse(readDescriptionFile())).toEqual(legacy);
			// Human readable: one key per line.
			expect(readDescriptionFile()).toContain('\n  "printer": "v-core-3",\n');
			// The legacy file is left alone.
			expect(JSON.parse(readFileSync(getLegacyPrinterSettingsPath()).toString())).toEqual(legacy);
		});

		test('prefers the description over the legacy settings file', async () => {
			const legacy = fixture('v-core-200');
			writeLegacy(legacy);
			writeDescription({ ...legacy, stealthchop: !legacy.stealthchop });
			const before = readDescriptionFile();

			const settings = await getLastPrinterSettings(undefined, true);

			expect(settings.stealthchop).toBe(!legacy.stealthchop);
			// Reading doesn't rewrite the description.
			expect(readDescriptionFile()).toBe(before);
		});

		test('returns the deserialized configuration by default', async () => {
			writeDescription(fixture('v-core-200'));
			const config = await getLastPrinterSettings();
			expect(config.printer.id).toBe('v-core-3');
			expect(config.controlboard.id).toBe('btt-octopus-11');
		});

		test('an invalid description is an error, not a silent fallback to the legacy file', async () => {
			writeLegacy(fixture('v-core-200'));
			writeFileSync(getPrinterDescriptionPath(), '{ "printer": "v-core-3", ');
			await expect(getLastPrinterSettings()).rejects.toThrow(/ratos-printer\.json is not valid JSON/);

			writeDescription({ ...fixture('v-core-200'), notAKey: true } as any);
			await expect(getLastPrinterSettings()).rejects.toThrow(/ratos-printer\.json is not a valid printer description/);
		});

		test('saving writes the description and mirrors it to the legacy file', async () => {
			const config = fixture('v-core-200');
			await savePrinterSettings(config);
			expect(readDescriptionFile()).toBe(formatPrinterDescription(config));
			expect(JSON.parse(readFileSync(getLegacyPrinterSettingsPath()).toString())).toEqual(config);
			expect(readdirSync(configDir)).toEqual(['ratos-printer.json']);
		});
	});

	describe('VAOC camera settings', () => {
		const camera = { pixelPrMm: 300, outerNozzleDiameter: 1.2, flipVertical: true, flipHorizontal: false };

		test('are stored in the description', async () => {
			expect(await saveVaocCameraSettings(camera)).toBe(false);
			expect(await getVaocCameraSettings()).toBeNull();

			writeDescription(fixture('idex-config'));
			expect(await getVaocCameraSettings()).toBeNull();
			expect(await saveVaocCameraSettings(camera)).toBe(true);

			expect(await getVaocCameraSettings()).toEqual(camera);
			expect(JSON.parse(readDescriptionFile()).vaocCamera).toEqual(camera);
			// ...without getting in the way of the printer configuration.
			expect(await getLastPrinterSettings(undefined, true)).toEqual(fixture('idex-config'));
		});

		test('survive saving a new printer configuration', async () => {
			const config = fixture('idex-config');
			writeDescription(config, { vaocCamera: camera });
			await savePrinterSettings({ ...config, stealthchop: !config.stealthchop });
			expect(await getVaocCameraSettings()).toEqual(camera);
			expect((await getLastPrinterSettings(undefined, true)).stealthchop).toBe(!config.stealthchop);
		});

		test('are validated', async () => {
			writeDescription(fixture('idex-config'), { vaocCamera: { ...camera, pixelPrMm: 'a lot' } });
			await expect(getVaocCameraSettings()).rejects.toThrow(/vaocCamera\.pixelPrMm/);
		});
	});

	describe('an invalid description', () => {
		const BROKEN_JSON = '{\n  "printer": "v-core-3",\n  "vaocCamera": { "pixelPrMm": 123 },\n';
		const cameraSettings = { pixelPrMm: 123, outerNozzleDiameter: 1.1, flipVertical: true, flipHorizontal: false };
		const writeBroken = () => writeFileSync(getPrinterDescriptionPath(), BROKEN_JSON);
		const descriptionBackups = () =>
			readdirSync(configDir).filter((f) => /^ratos-printer-invalid-\d+_\d+\.json$/.test(f));

		test('is reported with the file and the problem', async () => {
			writeBroken();
			const broken = await getPrinterDescriptionState();
			expect(broken).toMatchObject({ state: 'invalid', file: getPrinterDescriptionPath() });
			expect((broken as any).problem).toMatch(/^is not valid JSON: /);

			writeDescription({ ...fixture('v-core-200'), notAKey: true } as any);
			const unknownKey = await getPrinterDescriptionState();
			expect(unknownKey).toMatchObject({ state: 'invalid', file: getPrinterDescriptionPath() });
			expect((unknownKey as any).problem).toMatch(/^is not a valid printer description: .*notAKey/);

			// Well formed, but there's no such printer.
			writeDescription({ ...fixture('v-core-200'), printer: 'no-such-printer' });
			const unknownPrinter = await getPrinterDescriptionState();
			expect(unknownPrinter).toMatchObject({ state: 'invalid', file: getPrinterDescriptionPath() });
			expect((unknownPrinter as any).problem).toMatch(/^could not be resolved: /);
		});

		test('is reported even when the legacy file is fine', async () => {
			writeLegacy(fixture('v-core-200'));
			writeBroken();
			expect((await getPrinterDescriptionState()).state).toBe('invalid');
		});

		test('a missing description is reported as missing, a good one as valid', async () => {
			expect(await getPrinterDescriptionState()).toEqual({ state: 'missing' });
			writeDescription(fixture('v-core-200'));
			const state = await getPrinterDescriptionState();
			expect(state).toMatchObject({ state: 'valid', description: fixture('v-core-200') });
		});

		test('the wizard only reads moonraker when the description is missing', async () => {
			// Not configured yet: as before, the wizard's progress comes from moonraker's database.
			expect(await resolveDescriptionItems(async () => ({ state: 'missing' }))).toEqual({ source: 'moonraker' });

			// Invalid: neither the description nor moonraker, and the problem is passed on.
			const errors: string[] = [];
			const invalid = await resolveDescriptionItems(
				async () => ({ state: 'invalid', file: '/config/ratos-printer.json', problem: 'is not valid JSON: oops' }),
				(e) => errors.push((e as Error).message),
			);
			expect(invalid).toEqual({ source: 'none', items: {} });
			expect(errors).toEqual(['/config/ratos-printer.json is not valid JSON: oops']);

			// The server couldn't be asked: moonraker is not a stand-in then either.
			const failed = await resolveDescriptionItems(async () => {
				throw new Error('fetch failed');
			});
			expect(failed).toEqual({ source: 'none', items: {} });

			writeDescription(fixture('idex-config'));
			const state = JSON.parse(JSON.stringify(await getPrinterDescriptionState()));
			const valid = await resolveDescriptionItems(async () => state);
			expect(valid.source).toBe('description');
			expect((valid as any).items.Printer).toEqual({ id: 'v-core-4-idex' });
		});

		test('is not overwritten by saving the wizard', async () => {
			writeBroken();
			await expect(saveConfigurationFromWizard(fixture('v-core-200'))).rejects.toThrow(
				/ratos-printer\.json is not valid JSON.*It has not been changed/s,
			);
			await expect(
				saveConfigurationFromWizard(fixture('v-core-200'), ['*'], [], { replaceInvalidDescription: false }),
			).rejects.toThrow(/ratos-printer\.json is not valid JSON/);
			expect(readDescriptionFile()).toBe(BROKEN_JSON);
			// Refused before anything was generated.
			expect(readdirSync(configDir)).toEqual(['ratos-printer.json']);
			expect(existsSync(getLegacyPrinterSettingsPath())).toBe(false);
		});

		test('is not overwritten by the lower level save either', async () => {
			writeBroken();
			await expect(savePrinterSettings(fixture('v-core-200'))).rejects.toThrow(/is not valid JSON/);
			const config = await deserializePrinterConfiguration(fixture('v-core-200'));
			await expect(generateKlipperConfiguration<false>(config)).rejects.toThrow();
			expect(readDescriptionFile()).toBe(BROKEN_JSON);
			await expect(saveVaocCameraSettings(cameraSettings)).rejects.toThrow(/is not valid JSON/);
			expect(readDescriptionFile()).toBe(BROKEN_JSON);
		});

		test('is replaced, with a backup, when the user explicitly chooses to', async () => {
			writeDescription(fixture('v-core-200'), { vaocCamera: cameraSettings, notAKey: 1 });
			const invalid = readDescriptionFile();

			await saveConfigurationFromWizard(fixture('idex-config'), [], [], { replaceInvalidDescription: true });

			const backups = descriptionBackups();
			expect(backups).toHaveLength(1);
			expect(readConfigFile(backups[0])).toBe(invalid);
			expect(await getLastPrinterSettings(undefined, true)).toMatchObject(identity('idex-config'));
			// What could be recovered from the invalid file is kept.
			expect(await getVaocCameraSettings()).toEqual(cameraSettings);
			expect((await getPrinterDescriptionState()).state).toBe('valid');
		});

		test('the explicit choice changes nothing for a valid or missing description', async () => {
			await saveConfigurationFromWizard(fixture('v-core-200'), [], [], { replaceInvalidDescription: true });
			await saveConfigurationFromWizard(fixture('v-core-200'), [], [], { replaceInvalidDescription: true });
			expect(descriptionBackups()).toEqual([]);
			expect(await getLastPrinterSettings(undefined, true)).toMatchObject(identity('v-core-200'));
		});

		test('file changes can still be compared, against what was last saved', async () => {
			await saveConfigurationFromWizard(fixture('v-core-200'));
			writeBroken();
			const files = await compareSettings(fixture('v-core-200'));
			expect(files.find((f) => f.fileName === 'RatOS.cfg')?.state).toBe('unchanged');
		});
	});

	describe('a deleted description', () => {
		test('is not recreated from the legacy copy', async () => {
			await saveConfigurationFromWizard(fixture('v-core-200'));
			expect(existsSync(getLegacyPrinterSettingsPath())).toBe(true);
			rmSync(getPrinterDescriptionPath());

			expect(hasLastPrinterSettings()).toBe(false);
			expect(await readPrinterDescription()).toBeNull();
			expect(await getPrinterDescriptionState()).toEqual({ state: 'missing' });
			await expect(getLastPrinterSettings()).rejects.toThrow(/Couldn't find printer settings file/);
			expect(existsSync(getPrinterDescriptionPath())).toBe(false);
		});

		test('is not recreated after a migration either', async () => {
			writeLegacy(fixture('v-core-200'));
			expect(await readPrinterDescription()).not.toBeNull();
			rmSync(getPrinterDescriptionPath());
			expect(await readPrinterDescription()).toBeNull();
			expect(hasLastPrinterSettings()).toBe(false);
		});

		test('the printer can be configured again', async () => {
			await saveConfigurationFromWizard(fixture('v-core-200'));
			rmSync(getPrinterDescriptionPath());
			await saveConfigurationFromWizard(fixture('idex-config'));
			expect(await getLastPrinterSettings(undefined, true)).toMatchObject(identity('idex-config'));
		});
	});

	describe('generation', () => {
		test('regenerating follows a hand edited description and leaves it untouched', async () => {
			const config = fixture('v-core-200');
			writeDescription(config);
			await regenerateKlipperConfiguration<false>();
			const before = readConfigFile('RatOS.cfg');
			expect(before).not.toContain('0.777');

			// Edit by hand, with formatting that isn't ours.
			const handEdited = {
				...config,
				performanceMode: true,
				rails: config.rails.map((r) => (r.axis === 'x' ? { ...r, current: 0.777 } : r)),
			};
			const edited = JSON.stringify(handEdited, null, '\t') + '\n\n';
			writeFileSync(getPrinterDescriptionPath(), edited);
			const results = await regenerateKlipperConfiguration<false>();

			expect(results.find((r) => r.fileName === 'RatOS.cfg')?.action).toBe('overwritten');
			const after = readConfigFile('RatOS.cfg');
			expect(after).not.toBe(before);
			expect(after).toContain('run_current: 0.777');
			expect(readDescriptionFile()).toBe(edited);
			// The legacy mirror follows.
			expect(JSON.parse(readFileSync(getLegacyPrinterSettingsPath()).toString()).performanceMode).toBe(true);
		});

		test.each(['v-core-200', 'idex-config', 'hybrid-config'])(
			'round trip: description -> generated files -> unchanged description (%s)',
			async (name) => {
				// What the wizard does: save the configuration, which writes the description.
				const wizardConfig = await deserializePrinterConfiguration(fixture(name));
				await generateKlipperConfiguration<false>(wizardConfig);
				const description = readDescriptionFile();
				const ratosCfg = readConfigFile('RatOS.cfg');

				// Generating from the description reproduces the same files...
				const regenerated = await regenerateKlipperConfiguration<false>();
				expect(regenerated.filter((r) => r.action !== 'unchanged' && r.action !== 'skipped')).toEqual([]);
				expect(readConfigFile('RatOS.cfg')).toBe(ratosCfg);
				expect(readDescriptionFile()).toBe(description);

				// ...and saving what the description says through the wizard writes the same description.
				await generateKlipperConfiguration<false>(await getLastPrinterSettings());
				expect(readDescriptionFile()).toBe(description);
				expect(readConfigFile('RatOS.cfg')).toBe(ratosCfg);
			},
		);
	});

	describe('user owned files', () => {
		const setupInitialisedPrinter = async () => {
			const config = await deserializePrinterConfiguration(fixture('idex-config'));
			const first = await generateKlipperConfiguration<false>(config);
			expect(first.find((r) => r.fileName === 'printer.cfg')?.action).toBe('created');
			// The user makes printer.cfg their own.
			const userCfg = [
				readConfigFile('printer.cfg'),
				'[include local/local.cfg]',
				'[stepper_x]',
				'position_max: 399',
				'',
				SAVE_CONFIG_BLOCK,
				'',
			].join('\n');
			writeFileSync(path.join(configDir, 'printer.cfg'), userCfg);
			mkdirSync(path.join(configDir, 'local'));
			writeFileSync(path.join(configDir, 'local', 'local.cfg'), '# mine\n');
			return { config, userCfg };
		};

		test('an uninitialised printer.cfg is replaced', async () => {
			writeFileSync(path.join(configDir, 'printer.cfg'), '[include RatOS/printers/initial-setup.cfg]\n');
			const config = await deserializePrinterConfiguration(fixture('idex-config'));
			const files = await getFilesToWrite(config);
			expect(files.find((f) => f.fileName === 'printer.cfg')).toMatchObject({ overwrite: true, userOwned: false });
			const results = await generateKlipperConfiguration<false>(config);
			expect(results.find((r) => r.fileName === 'printer.cfg')?.action).toBe('overwritten');
			expect(readConfigFile('printer.cfg')).not.toContain('initial-setup.cfg');
		});

		test.each([[['printer.cfg']], [['*']], [['*', 'printer.cfg']], [undefined]])(
			'an initialised printer.cfg is never overwritten (overwriteFiles: %j)',
			async (overwriteFiles) => {
				const { config, userCfg } = await setupInitialisedPrinter();

				const files = await getFilesToWrite(config, overwriteFiles);
				expect(files.find((f) => f.fileName === 'printer.cfg')).toMatchObject({ overwrite: false, userOwned: true });

				// Also when the configuration changes in a way that changes the printer.cfg template output.
				for (const cfg of [config, { ...config, performanceMode: !config.performanceMode }]) {
					const results = await generateKlipperConfiguration<false>(cfg, overwriteFiles);
					expect(results.find((r) => r.fileName === 'printer.cfg')?.action).toBe('skipped');
					expect(readConfigFile('printer.cfg')).toBe(userCfg);
				}
				await regenerateKlipperConfiguration<false>(undefined, overwriteFiles);
				expect(readConfigFile('printer.cfg')).toBe(userCfg);
				// No backups means nothing was ever replaced.
				expect(readdirSync(configDir).filter((f) => /^printer-\d+_\d+\.cfg$/.test(f))).toEqual([]);
				expect(readConfigFile('local/local.cfg')).toBe('# mine\n');
			},
		);

		test('the explicit reset replaces printer.cfg, backs it up and keeps the SAVE_CONFIG block', async () => {
			const { userCfg } = await setupInitialisedPrinter();

			const results = await regenerateKlipperConfiguration<false>(undefined, undefined, undefined, {
				resetPrinterCfg: true,
			});

			expect(results.find((r) => r.fileName === 'printer.cfg')?.action).toBe('overwritten');
			const reset = readConfigFile('printer.cfg');
			expect(reset).not.toContain('[include local/local.cfg]');
			expect(reset).toContain(SAVE_CONFIG_BLOCK);
			const backups = readdirSync(configDir).filter((f) => /^printer-\d+_\d+\.cfg$/.test(f));
			expect(backups).toHaveLength(1);
			expect(readConfigFile(backups[0])).toBe(userCfg);
			expect(readConfigFile('local/local.cfg')).toBe('# mine\n');
		});

		test('saving the wizard records the template printer.cfg was compared with', async () => {
			const { config, userCfg } = await setupInitialisedPrinter();
			const lastSaved = () => readFileSync(path.join(dataDir, 'last-printer.cfg')).toString();
			const printerCfgState = async (settings: SerializedPrinterConfiguration) =>
				(await compareSettings(settings)).find((f) => f.fileName === 'printer.cfg');
			const templateOf = async (settings: SerializedPrinterConfiguration) =>
				(await getFilesToWrite(await deserializePrinterConfiguration(settings))).find(
					(f) => f.fileName === 'printer.cfg',
				)!.content;

			// A different printer size changes the printer.cfg template.
			const changed = { ...fixture('idex-config'), size: 300 };
			const original = fixture('idex-config');
			const originalTemplate = await templateOf(original);
			const changedTemplate = await templateOf(changed);
			expect(changedTemplate).not.toBe(originalTemplate);
			// What was written when printer.cfg was created.
			const recordedAtCreation = lastSaved();
			expect(recordedAtCreation).not.toBe(changedTemplate);
			expect(await printerCfgState(changed)).toMatchObject({
				userOwned: true,
				state: 'changed',
				changedFromConfig: true,
			});

			// Regenerating from the description (startup, CLI) doesn't record anything: nobody was shown the diff.
			writeDescription(changed);
			await regenerateKlipperConfiguration<false>();
			expect(lastSaved()).toBe(recordedAtCreation);
			expect(await printerCfgState(changed)).toMatchObject({ state: 'changed', changedFromConfig: true });

			// Saving the wizard does, and the note clears.
			await saveConfigurationFromWizard(changed);
			expect(lastSaved()).toBe(changedTemplate);
			expect(await printerCfgState(changed)).toMatchObject({ userOwned: true, changedFromConfig: false });
			expect(readConfigFile('printer.cfg')).toBe(userCfg);
			expect(config.printer.id).toBe('v-core-4-idex');
		});

		test('nothing under local/ or outside the config directory is ever written', () => {
			expect(isNeverWrittenFile('local/local.cfg')).toBe(true);
			expect(isNeverWrittenFile('local')).toBe(true);
			expect(isNeverWrittenFile('./local/macros/mine.cfg')).toBe(true);
			expect(isNeverWrittenFile('RatOS/../local/local.cfg')).toBe(true);
			expect(isNeverWrittenFile('../moonraker.conf')).toBe(true);
			expect(isNeverWrittenFile('/etc/passwd')).toBe(true);
			expect(isNeverWrittenFile('printer.cfg')).toBe(false);
			expect(isNeverWrittenFile('RatOS.cfg')).toBe(false);
			expect(isNeverWrittenFile('local-overrides.cfg')).toBe(false);
			expect(isNeverWrittenFile('ratos-variables.cfg')).toBe(false);
		});
	});

	describe('wizard state', () => {
		test('maps the description to the items the wizard atoms read', async () => {
			const description = fixture('idex-config');
			const config = await deserializePrinterConfiguration(description);
			// The server sends this over JSON.
			const state = JSON.parse(
				JSON.stringify({
					description,
					size: config.size,
					toolheads: config.toolheads,
					controllerFan: config.controllerFan,
				}),
			);

			const items = descriptionToAtomItems(state);

			expect(items.Printer).toEqual({ id: 'v-core-4-idex' });
			expect(items.Controlboard).toEqual({ id: description.controlboard });
			expect(items.PrinterOption).toEqual(config.size);
			expect(items.PerformanceMode).toBe(description.performanceMode);
			expect(items.Stealchop).toBe(description.stealthchop);
			expect(items.StandstillStealth).toBe(description.standstillStealth);
			expect(items.ControllerFan).toMatchObject({ id: description.controllerFan });
			expect(items.ToolheadAlignmentSystemRef).toEqual(description.toolheadAlignmentSystem);
			expect(items.ChamberLightingRef).toEqual(description.chamberLighting);
			expect(items.ChamberAirFilterRef).toEqual(description.chamberAirFilter);
			description.rails.forEach((rail) => {
				expect(items[`PrinterRail__"${rail.axis}"`]).toEqual(rail);
			});
			// Both toolheads, in the shape the toolhead atom accepts as-is.
			[0, 1].forEach((tool) => {
				const { toolNumber, ...toolhead } = items[`PrinterToolhead__${tool}`] as any;
				expect(toolNumber).toBe(tool);
				expect(ToolheadConfiguration.safeParse(toolhead).success).toBe(true);
			});
			expect(Object.keys(items).every(isDescriptionKey)).toBe(true);
		});

		test('only claims the keys that the description defines', () => {
			expect(isDescriptionKey('Printer')).toBe(true);
			expect(isDescriptionKey('PrinterRail__"x"')).toBe(true);
			expect(isDescriptionKey('PrinterToolhead__1')).toBe(true);
			expect(isDescriptionKey('camera-settings')).toBe(false);
			expect(isDescriptionKey('__recoil')).toBe(false);
		});
	});
});
