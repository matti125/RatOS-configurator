import { execFile } from 'child_process';
import { promisify } from 'util';
import type { Network } from '@/server/helpers/iw';
import { PlatformUnsupportedError, type Platform, type WifiNetworkInput } from '@/server/platform';

const run = async (command: string, args: string[]) => await promisify(execFile)(command, args);

/** The name of the one wifi connection the configurator manages, as on the Raspberry Pi OS image. */
export const WIFI_CONNECTION_NAME = 'ratos-wifi';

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
			const { stdout } = await run('nmcli', ['-t', '-f', 'DEVICE,STATE', 'device', 'status']);
			return stdout
				.split('\n')
				.map(splitNmcliLine)
				.some(([device, state]) => device === interfaceName && state === 'connected');
		} catch (e) {
			return false;
		}
	},
	reboot: async () => {
		await run('systemctl', ['reboot']);
	},
	runPrivilegedScript: async () => {
		// MCU and Beacon firmware are compiled in the Klipper checkout and flashed by root scripts on
		// the Raspberry Pi OS image. Here Klipper is read-only and there is no sudo.
		throw new PlatformUnsupportedError('Compiling and flashing firmware from the configurator', 'nixos');
	},
	linksExtensionsAtRuntime: false,
};
