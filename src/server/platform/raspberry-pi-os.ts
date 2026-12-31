import { exec } from 'child_process';
import { glob } from 'glob';
import path from 'path';
import { promisify } from 'util';
import { getScriptRoot } from '@/server/helpers/file-operations';
import { scan } from '@/server/helpers/iw';
import { runSudoScript } from '@/server/helpers/run-script';
import type { Platform } from '@/server/platform';

/**
 * The Raspberry Pi OS image: the configurator's user may run the configurator's scripts with sudo.
 * These are the calls the routers used to make themselves, unchanged.
 */
export const raspberryPiOs: Platform = {
	name: 'raspberry-pi-os',
	setHostname: async (hostname) => {
		await promisify(exec)(`sudo ${path.join(getScriptRoot(), 'change-hostname.sh')} ${hostname}`);
	},
	saveWifiNetwork: async (network) => {
		await runSudoScript(
			'add-wifi-network.sh',
			network.ssid,
			network.passphrase,
			network.country ?? 'GB',
			network.frequencies,
			network.hidden ? 'hidden' : 'shown',
		);
	},
	scanWifi: async (interfaceName, options) =>
		await scan(interfaceName, { apForce: true, showHidden: options.showHidden }),
	isConnectedToWifi: async (interfaceName) => {
		try {
			const res = await promisify(exec)(`sudo wpa_cli -i "${interfaceName}" status | grep 'ip_address'`);
			// 192.168.50.1 is the printer's own address when it hosts the setup hotspot.
			return res.stdout.indexOf('ip_address=192.168.50.1') === -1;
		} catch (e) {
			return false;
		}
	},
	reboot: async () => {
		await promisify(exec)('reboot');
	},
	runPrivilegedScript: async (script, ...args) => await runSudoScript(script, ...args),
	prebuiltFirmwareDir: () => null,
	collectSystemLogs: async () => await glob(['/var/log/kern.+(log|log.1)']),
	systemUpdate: null,
	linksExtensionsAtRuntime: true,
};
