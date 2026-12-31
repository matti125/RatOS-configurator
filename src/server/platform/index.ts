import type { Network } from '@/server/helpers/iw';
import { raspberryPiOs } from '@/server/platform/raspberry-pi-os';
import { nixos } from '@/server/platform/nixos';

export type WifiNetworkInput = {
	ssid: string;
	passphrase: string;
	country?: string;
	frequencies: string;
	hidden?: boolean;
};

export type ScriptResult = { stdout: string; stderr: string };

/**
 * What the configurator asks of the operating system it runs on, for everything that needs more than
 * the configurator's own user may do.
 *
 * On the Raspberry Pi OS image these are sudo scripts. A system that is defined declaratively (NixOS)
 * has neither a sudo rule for the configurator nor files the scripts could edit, so it answers the same
 * requests through the system's own services (NetworkManager, hostnamed, logind), or says that the
 * request isn't available there.
 */
export interface Platform {
	name: 'raspberry-pi-os' | 'nixos';
	setHostname(hostname: string): Promise<void>;
	/** Saves a wifi network so the printer joins it. */
	saveWifiNetwork(network: WifiNetworkInput): Promise<void>;
	scanWifi(interfaceName: string, options: { showHidden?: boolean }): Promise<Network[]>;
	/** Whether the wifi interface is connected to a network (as opposed to hosting the setup hotspot). */
	isConnectedToWifi(interfaceName: string): Promise<boolean>;
	reboot(): Promise<void>;
	/**
	 * Runs one of the configurator's privileged scripts (compiling and flashing MCU firmware, updating
	 * Beacon firmware). `script` is relative to the configurator's script directory.
	 */
	runPrivilegedScript(script: string, ...args: string[]): Promise<ScriptResult>;
	/**
	 * Where firmware that was built with the system is, on a platform that doesn't compile firmware on
	 * the printer. Null where the configurator compiles it in the Klipper checkout.
	 */
	prebuiltFirmwareDir(): string | null;
	/**
	 * Whether Klipper and Moonraker extensions are installed by linking them into the Klipper and
	 * Moonraker checkouts at run time. False where they are part of the installed software.
	 */
	linksExtensionsAtRuntime: boolean;
}

/**
 * Thrown when the platform has no way to do what was asked. The message is meant for the user.
 */
export class PlatformUnsupportedError extends Error {
	constructor(what: string, platform: Platform['name']) {
		super(`${what} is not available on this system (${platform}) yet.`);
		this.name = 'PlatformUnsupportedError';
	}
}

/**
 * The platform is chosen by RATOS_PLATFORM, which the system sets for the configurator's service.
 * Without it, the configurator behaves as it always has on the Raspberry Pi OS image.
 */
export const getPlatform = (): Platform => (process.env.RATOS_PLATFORM === 'nixos' ? nixos : raspberryPiOs);
