import { afterEach, describe, expect, test } from 'vitest';
import { getPlatform, PlatformUnsupportedError } from '@/server/platform';
import { nmcliAddWifiArgs, parseNmcliWifiList, splitNmcliLine } from '@/server/platform/nixos';

describe('platform', () => {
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

	test('NixOS refuses the privileged scripts with a message for the user', async () => {
		process.env.RATOS_PLATFORM = 'nixos';
		await expect(getPlatform().runPrivilegedScript('klipper-compile.sh')).rejects.toThrow(PlatformUnsupportedError);
		await expect(getPlatform().runPrivilegedScript('klipper-compile.sh')).rejects.toThrow(
			/not available on this system \(nixos\)/,
		);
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
});
