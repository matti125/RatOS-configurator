import { existsSync, readFileSync } from 'fs';
import { copyFile, unlink } from 'fs/promises';
import path from 'path';

/**
 * Firmware that was built with the system, for platforms where the configurator doesn't compile it.
 * One directory per USB serial number a board can have (the board id, with the toolhead's suffix for
 * a toolboard), holding the firmware file and the `config` it was built from.
 */

const FIRMWARE_FILES = ['klipper.uf2', 'klipper.bin', 'klipper.elf.hex'];

export class NoPrebuiltFirmwareError extends Error {
	constructor(serial: string) {
		super(`This system has no firmware for ${serial}. Firmware is built with the system and can't be compiled here.`);
		this.name = 'NoPrebuiltFirmwareError';
	}
}

const firmwareDirFor = (firmwareDir: string, serial: string) => {
	if (!/^[a-z0-9][a-z0-9-]*$/.test(serial)) {
		throw new NoPrebuiltFirmwareError(serial);
	}
	const dir = path.join(firmwareDir, serial);
	if (!existsSync(path.join(dir, 'config'))) {
		throw new NoPrebuiltFirmwareError(serial);
	}
	return dir;
};

/** The .config the firmware for `serial` was built from. */
export const readPrebuiltFirmwareConfig = (firmwareDir: string, serial: string): string =>
	readFileSync(path.join(firmwareDirFor(firmwareDir, serial), 'config')).toString();

/**
 * Copies the firmware for `serial` to `destination`, where the configurator offers it for download.
 * Returns the file it copied.
 */
export const copyPrebuiltFirmware = async (firmwareDir: string, serial: string, destination: string) => {
	const dir = firmwareDirFor(firmwareDir, serial);
	// The file the board wants: a .uf2 for boards flashed as a USB drive, a .bin otherwise.
	const wanted = FIRMWARE_FILES.filter((f) => destination.endsWith(path.extname(f)));
	const source = [...wanted, ...FIRMWARE_FILES].map((f) => path.join(dir, f)).find((f) => existsSync(f));
	if (source == null) {
		throw new NoPrebuiltFirmwareError(serial);
	}
	if (existsSync(destination)) {
		await unlink(destination);
	}
	await copyFile(source, destination);
	return source;
};
