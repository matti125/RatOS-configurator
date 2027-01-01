// src/server/router/index.ts
import { TRPCError } from '@trpc/server';
import { getKlipperVersion, getRatOSVersion } from '@/server/helpers/version';
import { getPlatform } from '@/server/platform';
import { statSync } from 'fs';

import { wifiRouter } from '@/server/routers/wifi';
import { mcuRouter } from '@/server/routers/mcu';
import { promisify } from 'util';
import { exec } from 'child_process';
import { getWirelessInterface } from '@/server/helpers/iw';
import { klippyExtensionsRouter } from '@/server/routers/klippy-extensions';
import { moonrakerExtensionsRouter } from '@/server/routers/moonraker-extensions';
import { printerRouter } from '@/server/routers/printer';
import { publicProcedure, router } from '@/server/trpc';
import { ServerCache } from '@/server/helpers/cache';
import { z } from 'zod';
import { getLogger } from '@/server/helpers/logger';
import { PinoLogEvent } from '@/zods/util';
import { analysisRouter } from '@/server/routers/analysis';
import { updateLogsRouter } from '@/server/routers/update-logs';
import { getDebugZipFiles } from '@/pages/api/debug-zip';

const requireSystemUpdate = () => {
	const systemUpdate = getPlatform().systemUpdate;
	if (systemUpdate == null) {
		throw new TRPCError({
			code: 'PRECONDITION_FAILED',
			message: "This system's software is updated part by part through Moonraker's update manager.",
		});
	}
	return {
		apply: async () => await systemUpdate.apply().catch(asServerError),
		rollback: async () => await systemUpdate.rollback().catch(asServerError),
		select: async (number: number) => await systemUpdate.select(number).catch(asServerError),
	};
};

const asServerError = (e: unknown): never => {
	throw new TRPCError({
		code: 'INTERNAL_SERVER_ERROR',
		message: e instanceof Error ? e.message : String(e),
		cause: e,
	});
};

export const appRouter = router({
	clientLog: publicProcedure
		.input(
			z.object({
				level: z.enum(['trace', 'debug', 'info', 'warn', 'error', 'fatal']),
				logEvent: PinoLogEvent,
			}),
		)
		.mutation(async ({ input }) => {
			let frontendLogger = getLogger().child({ source: 'frontend' }, { level: input.level });
			for (const binding of input.logEvent.bindings) {
				frontendLogger = frontendLogger.child(binding);
			}
			frontendLogger[input.logEvent.level.label](
				input.logEvent.messages[0],
				input.logEvent.messages[1],
				...input.logEvent.messages.slice(2),
			);
		}),
	version: publicProcedure.query(async () => {
		return await getRatOSVersion();
	}),
	klipperVersion: publicProcedure.query(async () => {
		return await getKlipperVersion();
	}),
	osVersion: publicProcedure.query(async () => {
		if (process.env.NODE_ENV === 'development') {
			return 'DEV';
		}
		const releaseFile = statSync('/etc/ratos-release').isFile() ? '/etc/ratos-release' : '/etc/RatOS-release';
		return await promisify(exec)(`cat ${releaseFile}`).then(({ stdout }) => stdout.trim().replace('RatOS ', ''));
	}),
	ipAddress: publicProcedure.query(async () => {
		const wirelessInterface = await getWirelessInterface();
		const iface = wirelessInterface == null || wirelessInterface.trim() === '' ? 'eth0' : wirelessInterface.trim();
		try {
			return (
				(await promisify(exec)(`ip address | grep "${iface}"`).then(
					({ stdout }) => stdout.match(/inet\s(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})/)?.[1],
				)) ?? 'Unknown IP'
			);
		} catch (e) {
			return (
				await promisify(exec)(
					'ip address | grep "inet" | grep -v "inet6" | grep -v "127.0.0.1" | awk \'{print $2}\' | cut -d "/" -f 1 | head -n 1',
				)
			).stdout.trim();
		}
	}),
	resetCache: publicProcedure.mutation(async () => {
		ServerCache.flushAll();
		return {
			result: 'success',
		};
	}),
	kill: publicProcedure.query(async () => {
		process.exit();
	}),
	reboot: publicProcedure.mutation(async () => {
		setTimeout(() => {
			getPlatform()
				.reboot()
				.catch((e) => getLogger().error(e, 'Failed to reboot'));
		}, 500);
		return {
			result: 'success',
		};
	}),
	// Updating the system as a whole, on platforms that do that (see server/platform).
	systemUpdateSupported: publicProcedure.query(() => getPlatform().systemUpdate != null),
	systemUpdateStatus: publicProcedure.query(async () => {
		const systemUpdate = getPlatform().systemUpdate;
		if (systemUpdate == null) {
			return { supported: false as const };
		}
		return {
			supported: true as const,
			status: await systemUpdate.status(),
			systems: await systemUpdate.systems(),
			updateAvailable: await systemUpdate.isUpdateAvailable(),
		};
	}),
	systemUpdateApply: publicProcedure.mutation(async () => (await requireSystemUpdate().apply()).stdout),
	systemUpdateRollback: publicProcedure.mutation(async () => (await requireSystemUpdate().rollback()).stdout),
	systemUpdateSelect: publicProcedure
		.input(z.object({ number: z.number().int().positive() }))
		.mutation(async ({ input }) => (await requireSystemUpdate().select(input.number)).stdout),
	debugFileList: publicProcedure.query(async () => {
		return await getDebugZipFiles();
	}),
	mcu: mcuRouter,
	printer: printerRouter,
	wifi: wifiRouter,
	'klippy-extensions': klippyExtensionsRouter,
	'moonraker-extensions': moonrakerExtensionsRouter,
	analysis: analysisRouter,
	'update-logs': updateLogsRouter,
});

// export type definition of API
export type AppRouter = typeof appRouter;
