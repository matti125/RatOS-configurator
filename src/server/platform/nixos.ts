import { execFile } from 'child_process';
import { existsSync, readFileSync } from 'fs';
import { lstat, mkdtemp, readFile, realpath, writeFile } from 'fs/promises';
import { tmpdir } from 'os';
import path from 'path';
import { promisify } from 'util';
import type { Network } from '@/server/helpers/iw';
import {
	PlatformUnsupportedError,
	type InstalledSystem,
	type Platform,
	type ScriptResult,
	type WifiNetworkInput,
} from '@/server/platform';

const run = async (command: string, args: string[]) => await promisify(execFile)(command, args);

/**
 * Turns one of the configurator's flashing scripts and its arguments into a request for the system's
 * flashing service: `<mode>|<firmware name>|<mcu path>|<flash path>`. The firmware name is the MCU's
 * USB serial number, which is also the last part of its path.
 *
 * Returns null for scripts that have no counterpart here: compiling (firmware is built with the
 * system), board flash scripts that don't flash over USB, and Beacon's firmware update.
 */
export const flashRequest = (script: string, args: string[]): string | null => {
	if (args.some((arg) => arg.includes('|'))) {
		return null;
	}
	const forMcu = (mode: 'path' | 'dfu', mcu: string | undefined, flashPath?: string) =>
		mcu == null || mcu === '' ? null : `${mode}|${path.basename(mcu)}|${mcu}|${flashPath ?? ''}`;
	if (script === 'flash-path.sh') {
		return forMcu('path', args[0], args[1]);
	}
	if (script === 'dfu-flash.sh') {
		return forMcu('dfu', args[0]);
	}
	if (script === 'board-script.sh' && args[0] != null && process.env.RATOS_CONFIGURATION_PATH != null) {
		// A control board's own flash script. Nearly all of them only name the board's path and hand it
		// to flash-path.sh; those can be flashed here, the others (flashing through an SD card) can't.
		const boardScript = path.join(process.env.RATOS_CONFIGURATION_PATH, 'boards', args[0]);
		if (!existsSync(boardScript)) {
			return null;
		}
		const content = readFileSync(boardScript).toString();
		const mcu = content.match(/^MCU=(\/dev\/[A-Za-z0-9._\/-]+)\s*$/m)?.[1];
		return content.includes('flash-path.sh') ? forMcu('path', mcu) : null;
	}
	return null;
};

/**
 * Starts one of the system's root services and returns what it printed. This is what takes the place
 * of sudo: the services are part of the system, and the configurator's user is allowed to start them
 * and to read their log.
 */
const runUnit = async (unit: string, what: string): Promise<ScriptResult> => {
	// Where the journal is now, so that only this run's lines are read: a time is too coarse when
	// the same unit ran a moment ago.
	const cursor = await run('journalctl', ['--lines', '0', '--show-cursor', '--quiet'])
		.then((res) => res.stdout.match(/-- cursor: (\S+)/)?.[1])
		.catch(() => undefined);
	const since = cursor != null ? ['--after-cursor', cursor] : ['--since', `@${Math.floor(Date.now() / 1000)}`];
	let failed = false;
	try {
		await run('systemctl', ['start', unit]);
	} catch (e) {
		failed = true;
	}
	const log = await run('journalctl', ['--unit', unit, ...since, '--output', 'cat', '--no-pager'])
		.then((res) => res.stdout)
		.catch(() => '');
	if (failed) {
		// The log has been read; don't leave the unit behind as a failed part of the system.
		await run('systemctl', ['reset-failed', unit]).catch(() => undefined);
		throw new Error(`An error occured while attempting to ${what}: \n` + log);
	}
	return { stdout: log, stderr: '' };
};

/** The name of the one wifi connection the configurator manages, as on the Raspberry Pi OS image. */
export const WIFI_CONNECTION_NAME = 'ratos-wifi';
/** NetworkManager's name for the setup hotspot the system opens when it is on no wifi network. */
export const HOTSPOT_CONNECTION_NAME = 'ratos-hotspot';
/** Whether a line of `nmcli -t -f DEVICE,STATE,CONNECTION device status` says the device has joined a network. */
export const isJoinedToWifi = (fields: string[], interfaceName: string): boolean =>
	fields[0] === interfaceName && fields[1] === 'connected' && fields[2] !== HOTSPOT_CONNECTION_NAME;

/**
 * Splits a line of `nmcli -t` output. Fields are separated by ':', and a ':' or '\' inside a field
 * is escaped with a backslash.
 */
export const splitNmcliLine = (line: string): string[] => {
	const fields: string[] = [];
	let current = '';
	for (let i = 0; i < line.length; i++) {
		const char = line[i];
		if (char === '\\' && i + 1 < line.length) {
			current += line[++i];
		} else if (char === ':') {
			fields.push(current);
			current = '';
		} else {
			current += char;
		}
	}
	fields.push(current);
	return fields;
};

const securityFromNmcli = (security: string): string => {
	if (/WPA2|WPA3|RSN/i.test(security)) {
		return 'wpa2';
	}
	if (/WPA/i.test(security)) {
		return 'wpa';
	}
	if (/WEP/i.test(security)) {
		return 'wep';
	}
	return 'open';
};

/**
 * Parses `nmcli -t -f BSSID,SSID,FREQ,CHAN,SIGNAL,SECURITY device wifi list` into the shape the
 * wizard gets from `iw scan` on the Raspberry Pi OS image, strongest first.
 *
 * NetworkManager reports signal as a quality from 0 to 100 rather than in dBm. It's converted with
 * NetworkManager's own mapping (quality = 2 * (dBm + 100)), so -50 dBm and better all read as -50.
 */
export const parseNmcliWifiList = (stdout: string, showHidden: boolean): Network[] =>
	stdout
		.split('\n')
		.filter((line) => line.trim() !== '')
		.map((line) => {
			const [address, ssid, frequency, channel, signal, security] = splitNmcliLine(line);
			const network: Network = {
				address: (address ?? '').toLowerCase(),
				frequency: parseInt(frequency ?? '', 10),
				channel: parseInt(channel ?? '', 10),
				signal: parseInt(signal ?? '0', 10) / 2 - 100,
				lastSeenMs: 0,
				security: securityFromNmcli(security ?? ''),
			};
			if (ssid != null && ssid !== '' && ssid !== '--') {
				network.ssid = ssid;
			}
			return network;
		})
		.filter((network) => network.address !== '' && (showHidden || network.ssid != null))
		.sort((a, b) => b.signal - a.signal);

/** The arguments for `nmcli` that save a wifi network. */
export const nmcliAddWifiArgs = (interfaceName: string, network: WifiNetworkInput): string[] => [
	'connection',
	'add',
	'type',
	'wifi',
	'ifname',
	interfaceName,
	'con-name',
	WIFI_CONNECTION_NAME,
	'ssid',
	network.ssid,
	'wifi.hidden',
	network.hidden ? 'yes' : 'no',
	'wifi-sec.key-mgmt',
	'wpa-psk',
	'wifi-sec.psk',
	network.passphrase,
	'connection.autoconnect',
	'yes',
	'connection.autoconnect-priority',
	'10',
];

const getWifiDevice = async (): Promise<string | null> => {
	const { stdout } = await run('nmcli', ['-t', '-f', 'DEVICE,TYPE', 'device', 'status']);
	const device = stdout
		.split('\n')
		.map(splitNmcliLine)
		.find(([, type]) => type === 'wifi');
	return device?.[0] ?? null;
};

/**
 * NixOS: no sudo. The configurator's user is allowed, through polkit, to manage network connections
 * (NetworkManager), set the host name (hostnamed) and reboot (logind), and that's all it uses here.
 */
const systemProfile = '/nix/var/nix/profiles/system';

/**
 * Reads the lines of `ratos-update list`: a `*` for the system that boots next, its number, its
 * version and its store path.
 */
export const parseSystemList = async (list: string): Promise<InstalledSystem[]> => {
	const running = await realpath('/run/current-system').catch(() => null);
	const systems: InstalledSystem[] = [];
	for (const line of list.split('\n')) {
		const match = /^([* ])\s+(\d+)\s+(\S+)\s+(\/nix\/store\/\S+)$/.exec(line);
		if (match == null) {
			continue;
		}
		const number = parseInt(match[2], 10);
		const installed = await lstat(`${systemProfile}-${number}-link`)
			.then((stat) => stat.mtime.toISOString())
			.catch(() => null);
		const sourceDate = await readFile(path.join(match[4], 'ratos-source-date'), 'utf8')
			.then((seconds) => parseInt(seconds, 10))
			.then((seconds) => (seconds > 0 ? new Date(seconds * 1000).toISOString() : null))
			.catch(() => null);
		systems.push({
			number,
			version: match[3],
			path: match[4],
			installed,
			sourceDate,
			running: match[4] === running,
			nextBoot: match[1] === '*',
		});
	}
	return systems;
};

export const nixos: Platform = {
	name: 'nixos',
	setHostname: async (hostname) => {
		await run('hostnamectl', ['set-hostname', hostname]);
	},
	saveWifiNetwork: async (network) => {
		const device = await getWifiDevice();
		if (device == null) {
			throw new Error('No wifi device found');
		}
		// Replace the network previously supplied by the configurator, if any.
		await run('nmcli', ['connection', 'delete', WIFI_CONNECTION_NAME]).catch(() => undefined);
		// The wifi country is part of the system's configuration here and isn't changed.
		await run('nmcli', nmcliAddWifiArgs(device, network));
	},
	scanWifi: async (interfaceName, options) => {
		const { stdout } = await run('nmcli', [
			'-t',
			'-f',
			'BSSID,SSID,FREQ,CHAN,SIGNAL,SECURITY',
			'device',
			'wifi',
			'list',
			'ifname',
			interfaceName,
			'--rescan',
			'yes',
		]);
		// FREQ is printed as "2437 MHz"; parseInt stops at the space.
		return parseNmcliWifiList(stdout, options.showHidden ?? false);
	},
	isConnectedToWifi: async (interfaceName) => {
		try {
			// Hosting the setup hotspot also counts as "connected" to NetworkManager.
			const { stdout } = await run('nmcli', ['-t', '-f', 'DEVICE,STATE,CONNECTION', 'device', 'status']);
			return stdout
				.split('\n')
				.map(splitNmcliLine)
				.some((fields) => isJoinedToWifi(fields, interfaceName));
		} catch (e) {
			return false;
		}
	},
	reboot: async () => {
		await run('systemctl', ['reboot']);
	},
	runPrivilegedScript: async (script, ...args) => {
		if (path.basename(script) === 'beacon-update.sh') {
			return await runUnit('ratos-beacon-update.service', 'update the Beacon firmware');
		}
		const request = flashRequest(script, args);
		if (request == null) {
			throw new PlatformUnsupportedError(`Running ${path.basename(script)} from the configurator`, 'nixos');
		}
		const unit = (await run('systemd-escape', ['--template=ratos-flash@.service', request])).stdout.trim();
		return await runUnit(unit, 'flash');
	},
	prebuiltFirmwareDir: () => process.env.RATOS_FIRMWARE_DIR ?? null,
	collectSystemLogs: async () => {
		// There are no log files: the kernel's and the services' messages are in the journal, which the
		// configurator's user may read.
		const logs: [string, string[]][] = [
			['kern.log', ['--dmesg', '--boot']],
			['system-warnings.log', ['--boot', '--priority', 'warning']],
		];
		const dir = await mkdtemp(path.join(tmpdir(), 'ratos-system-logs-'));
		const files: string[] = [];
		for (const [name, args] of logs) {
			try {
				const { stdout } = await promisify(execFile)('journalctl', ['--no-pager', '--output', 'short-iso', ...args], {
					maxBuffer: 64 * 1024 * 1024,
				});
				const file = path.join(dir, name);
				await writeFile(file, stdout);
				files.push(file);
			} catch (e) {
				// A missing log shouldn't stop the debug archive.
			}
		}
		return files;
	},
	systemUpdate: {
		status: async () => (await run('ratos-update', ['status'])).stdout,
		isUpdateAvailable: async () =>
			await run('ratos-update', ['check']).then(
				() => true,
				() => false,
			),
		apply: async () => await runUnit('ratos-update@apply.service', 'update the system'),
		rollback: async () => await runUnit('ratos-update@rollback.service', 'go back to the previous system'),
		systems: async () => parseSystemList((await run('ratos-update', ['list'])).stdout),
		select: async (number) => {
			if (!Number.isSafeInteger(number) || number < 1) {
				throw new Error(`${number} is not the number of a system`);
			}
			return await runUnit(`ratos-update@select-${number}.service`, `select system ${number}`);
		},
	},
	linksExtensionsAtRuntime: false,
};
