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

/** One of the systems kept on the printer. Any of them can be started on the next boot. */
export type InstalledSystem = {
	number: number;
	version: string;
	path: string;
	/** When it was installed, as an ISO date, or null if that isn't known. */
	installed: string | null;
	/** When its source is from (the commit's time), as an ISO date, or null if that isn't known. */
	sourceDate: string | null;
	running: boolean;
	nextBoot: boolean;
};

export interface SystemUpdate {
	/** What runs now, what boots next and what is on offer, as text for the user. */
	status(): Promise<string>;
	/** Whether another system than the one that boots next is on offer. */
	isUpdateAvailable(): Promise<boolean>;
	/** Fetches the offered system and makes it the one that boots next. Takes effect on reboot. */
	apply(): Promise<ScriptResult>;
	/** Makes the previous system the one that boots next. Takes effect on reboot. */
	rollback(): Promise<ScriptResult>;
	/** The systems kept on the printer, oldest first. */
	systems(): Promise<InstalledSystem[]>;
	/** Makes the kept system with this number the one that boots next. Takes effect on reboot. */
	select(number: number): Promise<ScriptResult>;
}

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
	 * Kernel and system logs for the debug archive, as files to include. Where the system keeps them in
	 * a journal instead of files, this writes them out first.
	 */
	collectSystemLogs(): Promise<string[]>;
	/**
	 * Updating the system as a whole, where the platform does that itself. Null where the parts are
	 * updated one by one through Moonraker's update manager.
	 */
	systemUpdate: SystemUpdate | null;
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
