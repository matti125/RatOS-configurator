import { afterEach, beforeEach, describe, expect, test } from 'vitest';
import { getPlatform, PlatformUnsupportedError } from '@/server/platform';
import {
	flashRequest,
	isJoinedToWifi,
	nmcliAddWifiArgs,
	parseNmcliWifiList,
	parseSystemList,
	splitNmcliLine,
} from '@/server/platform/nixos';
import {
	copyPrebuiltFirmware,
	NoPrebuiltFirmwareError,
	readPrebuiltFirmwareConfig,
} from '@/server/platform/prebuilt-firmware';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import path from 'path';
import { parseMcuVersion } from '@/server/routers/mcu';

describe('platform', () => {
	test('reads the list of kept systems', async () => {
		const systems = await parseSystemList(
			[
				'  12  source/v2.1.3-37-g577521dc3-dirty  /nix/store/y5ygnx919jvpxmsgwjwp0waaygqxg7zf-nixos-system',
				'* 13  source/v2.1.3-38-gcb809ed81  /nix/store/jcm17m2y04rw91zndk8z8gppdh41vndv-nixos-system',
				'something else',
				'',
			].join('\n'),
		);
		expect(systems.map((s) => [s.number, s.version, s.nextBoot])).toEqual([
			[12, 'source/v2.1.3-37-g577521dc3-dirty', false],
			[13, 'source/v2.1.3-38-gcb809ed81', true],
		]);
		expect(systems[1].path).toBe('/nix/store/jcm17m2y04rw91zndk8z8gppdh41vndv-nixos-system');
		// Neither the running system nor the profile exists where the tests run.
		expect(systems.every((s) => !s.running && s.installed == null && s.sourceDate == null)).toBe(true);
	});

	test('does not take hosting the setup hotspot for being on a wifi network', () => {
		expect(isJoinedToWifi(['wld0', 'connected', 'ratos-wifi'], 'wld0')).toBe(true);
		expect(isJoinedToWifi(['wld0', 'connected', 'ratos-hotspot'], 'wld0')).toBe(false);
		expect(isJoinedToWifi(['wld0', 'disconnected', ''], 'wld0')).toBe(false);
		expect(isJoinedToWifi(['end0', 'connected', 'Wired connection 1'], 'wld0')).toBe(false);
	});

	const original = process.env.RATOS_PLATFORM;
	afterEach(() => {
		if (original == null) {
			delete process.env.RATOS_PLATFORM;
		} else {
			process.env.RATOS_PLATFORM = original;
		}
	});

	test('is the Raspberry Pi OS image unless the system says otherwise', () => {
		delete process.env.RATOS_PLATFORM;
		expect(getPlatform().name).toBe('raspberry-pi-os');
		expect(getPlatform().linksExtensionsAtRuntime).toBe(true);
		process.env.RATOS_PLATFORM = 'something-else';
		expect(getPlatform().name).toBe('raspberry-pi-os');
	});

	test('is NixOS when RATOS_PLATFORM says so', () => {
		process.env.RATOS_PLATFORM = 'nixos';
		expect(getPlatform().name).toBe('nixos');
		expect(getPlatform().linksExtensionsAtRuntime).toBe(false);
	});

	test('NixOS refuses scripts it has no counterpart for, with a message for the user', async () => {
		process.env.RATOS_PLATFORM = 'nixos';
		await expect(getPlatform().runPrivilegedScript('klipper-compile.sh')).rejects.toThrow(PlatformUnsupportedError);
		await expect(getPlatform().runPrivilegedScript('klipper-compile.sh')).rejects.toThrow(
			/not available on this system \(nixos\)/,
		);
	});

	test('firmware is prebuilt on NixOS only', () => {
		const original = process.env.RATOS_FIRMWARE_DIR;
		process.env.RATOS_FIRMWARE_DIR = '/firmware';
		delete process.env.RATOS_PLATFORM;
		expect(getPlatform().prebuiltFirmwareDir()).toBeNull();
		process.env.RATOS_PLATFORM = 'nixos';
		expect(getPlatform().prebuiltFirmwareDir()).toBe('/firmware');
		if (original == null) {
			delete process.env.RATOS_FIRMWARE_DIR;
		} else {
			process.env.RATOS_FIRMWARE_DIR = original;
		}
	});

	describe('flash requests', () => {
		const originalConfigPath = process.env.RATOS_CONFIGURATION_PATH;
		let dir: string;
		beforeEach(() => {
			dir = mkdtempSync(path.join(tmpdir(), 'ratos-platform-'));
			mkdirSync(path.join(dir, 'boards', 'some-board'), { recursive: true });
			process.env.RATOS_CONFIGURATION_PATH = dir;
		});
		afterEach(() => {
			rmSync(dir, { recursive: true, force: true });
			process.env.RATOS_CONFIGURATION_PATH = originalConfigPath;
		});

		test('flashing through a path names the firmware after the MCU', () => {
			expect(flashRequest('flash-path.sh', ['/dev/RatOS/btt-ebb42-12-t0'])).toBe(
				'path|btt-ebb42-12-t0|/dev/RatOS/btt-ebb42-12-t0|',
			);
			expect(flashRequest('flash-path.sh', ['/dev/RatOS/some-board', '/dev/serial/by-id/usb-Klipper_x'])).toBe(
				'path|some-board|/dev/RatOS/some-board|/dev/serial/by-id/usb-Klipper_x',
			);
		});

		test('flashing in DFU mode', () => {
			expect(flashRequest('dfu-flash.sh', ['/dev/RatOS/some-board'])).toBe('dfu|some-board|/dev/RatOS/some-board|');
		});

		test('a board script that flashes through its path becomes a path request', () => {
			writeFileSync(
				path.join(dir, 'boards', 'some-board', 'flash.sh'),
				'#!/usr/bin/env bash\nMCU=/dev/some-board\nFLASH_SCRIPT=$(realpath "$SCRIPT_DIR/../../scripts/flash-path.sh")\n$FLASH_SCRIPT $MCU\n',
			);
			expect(flashRequest('board-script.sh', ['some-board/flash.sh'])).toBe('path|some-board|/dev/some-board|');
		});

		test('a board script that flashes another way has no counterpart', () => {
			writeFileSync(
				path.join(dir, 'boards', 'some-board', 'flash.sh'),
				'#!/usr/bin/env bash\nMCU=/dev/some-board\n./scripts/flash-sdcard.sh $MCU generic\n',
			);
			expect(flashRequest('board-script.sh', ['some-board/flash.sh'])).toBeNull();
			expect(flashRequest('board-script.sh', ['missing/flash.sh'])).toBeNull();
		});

		test('other scripts and arguments that could change the request are refused', () => {
			expect(flashRequest('klipper-compile.sh', [])).toBeNull();
			expect(flashRequest('../configuration/scripts/beacon-update.sh', [])).toBeNull();
			expect(flashRequest('flash-path.sh', [])).toBeNull();
			expect(flashRequest('flash-path.sh', ['/dev/RatOS/a|dfu|b'])).toBeNull();
		});
	});

	describe('prebuilt firmware', () => {
		let dir: string;
		beforeEach(() => {
			dir = mkdtempSync(path.join(tmpdir(), 'ratos-firmware-'));
			mkdirSync(path.join(dir, 'firmware', 'some-board'), { recursive: true });
			writeFileSync(path.join(dir, 'firmware', 'some-board', 'config'), 'CONFIG_MCU="stm32f446xx"\n');
			writeFileSync(path.join(dir, 'firmware', 'some-board', 'klipper.bin'), 'bin');
			mkdirSync(path.join(dir, 'firmware', 'pico-board'), { recursive: true });
			writeFileSync(path.join(dir, 'firmware', 'pico-board', 'config'), 'CONFIG_MCU="rp2040"\n');
			writeFileSync(path.join(dir, 'firmware', 'pico-board', 'klipper.bin'), 'bin');
			writeFileSync(path.join(dir, 'firmware', 'pico-board', 'klipper.uf2'), 'uf2');
		});
		afterEach(() => {
			rmSync(dir, { recursive: true, force: true });
		});

		test('gives the config the firmware was built from', () => {
			expect(readPrebuiltFirmwareConfig(path.join(dir, 'firmware'), 'some-board')).toContain('stm32f446xx');
		});

		test('copies the kind of file the board asks for, replacing an older one', async () => {
			const bin = path.join(dir, 'firmware-some-board.bin');
			writeFileSync(bin, 'old');
			await copyPrebuiltFirmware(path.join(dir, 'firmware'), 'some-board', bin);
			expect(readFileSync(bin).toString()).toBe('bin');
			const uf2 = path.join(dir, 'firmware-pico-board.uf2');
			await copyPrebuiltFirmware(path.join(dir, 'firmware'), 'pico-board', uf2);
			expect(readFileSync(uf2).toString()).toBe('uf2');
		});

		test('says so when the system has no firmware for a board', async () => {
			expect(() => readPrebuiltFirmwareConfig(path.join(dir, 'firmware'), 'other-board')).toThrow(
				NoPrebuiltFirmwareError,
			);
			await expect(
				copyPrebuiltFirmware(path.join(dir, 'firmware'), '../some-board', path.join(dir, 'x.bin')),
			).rejects.toThrow(NoPrebuiltFirmwareError);
		});
	});

	describe('nmcli output', () => {
		test('splits fields and unescapes colons and backslashes', () => {
			expect(splitNmcliLine('AA\\:BB\\:CC\\:DD\\:EE\\:FF:My\\:Net:2437 MHz:6:72:WPA2')).toEqual([
				'AA:BB:CC:DD:EE:FF',
				'My:Net',
				'2437 MHz',
				'6',
				'72',
				'WPA2',
			]);
			expect(splitNmcliLine('a\\\\b:c')).toEqual(['a\\b', 'c']);
			expect(splitNmcliLine('a::c')).toEqual(['a', '', 'c']);
		});

		const list = [
			'AA\\:BB\\:CC\\:DD\\:EE\\:01:Weak:2412 MHz:1:30:WPA1',
			'AA\\:BB\\:CC\\:DD\\:EE\\:02:Strong net:5180 MHz:36:90:WPA2 WPA3',
			'AA\\:BB\\:CC\\:DD\\:EE\\:03::2437 MHz:6:60:WPA2',
			'AA\\:BB\\:CC\\:DD\\:EE\\:04:Open:2462 MHz:11:50:',
			'',
		].join('\n');

		test('parses a wifi list into networks, strongest first, without hidden ones', () => {
			const networks = parseNmcliWifiList(list, false);
			expect(networks.map((n) => n.ssid)).toEqual(['Strong net', 'Open', 'Weak']);
			expect(networks[0]).toEqual({
				address: 'aa:bb:cc:dd:ee:02',
				ssid: 'Strong net',
				frequency: 5180,
				channel: 36,
				signal: -55,
				lastSeenMs: 0,
				security: 'wpa2',
			});
			expect(networks[1].security).toBe('open');
			expect(networks[2].security).toBe('wpa');
		});

		test('includes hidden networks when asked', () => {
			const networks = parseNmcliWifiList(list, true);
			expect(networks).toHaveLength(4);
			expect(networks.find((n) => n.address === 'aa:bb:cc:dd:ee:03')?.ssid).toBeUndefined();
		});

		test('passes the network name and passphrase as single arguments', () => {
			const args = nmcliAddWifiArgs('wlan0', {
				ssid: 'My Net; rm -rf /',
				passphrase: 'pass phrase $HOME',
				frequencies: '',
				hidden: true,
			});
			expect(args[args.indexOf('ssid') + 1]).toBe('My Net; rm -rf /');
			expect(args[args.indexOf('wifi-sec.psk') + 1]).toBe('pass phrase $HOME');
			expect(args[args.indexOf('wifi.hidden') + 1]).toBe('yes');
			expect(args[args.indexOf('ifname') + 1]).toBe('wlan0');
		});
	});

	describe('firmware version', () => {
		test('a version from a git checkout is reported as git describes it', () => {
			expect(parseMcuVersion('Version: v2026.12.00-3-gd4ad27ec-dirty-20261201_101112-ratos\n')).toBe(
				'v2026.12.00-3-gd4ad27ec',
			);
		});
		test('a version from firmware built with the system matches the host software version', () => {
			expect(parseMcuVersion('Version: 20261228-gca40231-NixOS-20261231_121423-c903c503a269\n')).toBe(
				'20261228-gca40231-NixOS',
			);
		});
		test('no version in the output', () => {
			expect(parseMcuVersion('Version Check Complete')).toBeUndefined();
		});
	});
});
