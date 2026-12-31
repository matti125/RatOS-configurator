import { exec } from 'child_process';
import { promisify } from 'node:util';

const gitDescribe = async (cwd: string | undefined) =>
	(await promisify(exec)('git describe --tags --always', { cwd })).stdout.trim() as GitVersion;

/**
 * The RatOS version. On an installation that is a git checkout (the Raspberry Pi OS image) it's what
 * `git describe` says in the given directory. Where RatOS is installed without its git history
 * (eg. a NixOS system, where it's built into the system), the version is given by RATOS_VERSION.
 */
export const getRatOSVersion = async (cwd: string | undefined = process.env.RATOS_CONFIGURATION_PATH) => {
	const fromEnvironment = process.env.RATOS_VERSION?.trim();
	if (fromEnvironment) {
		return fromEnvironment as GitVersion;
	}
	return await gitDescribe(cwd);
};

/**
 * The Klipper (or Kalico) host version, with KLIPPER_VERSION taking the place of the git checkout
 * in the same way as RATOS_VERSION does for RatOS.
 */
export const getKlipperVersion = async () => {
	const fromEnvironment = process.env.KLIPPER_VERSION?.trim();
	if (fromEnvironment) {
		return fromEnvironment as GitVersion;
	}
	return await gitDescribe(process.env.KLIPPER_DIR);
};
