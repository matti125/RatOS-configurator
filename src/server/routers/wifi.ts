import { getWirelessInterface } from '@/server/helpers/iw';
import { getPlatform } from '@/server/platform';
import { hostnameInput, joinInput } from '@/helpers/validators/wifi';
import { getLogger } from '@/server/helpers/logger';
import { publicProcedure, router } from '@/server/trpc';
import { TRPCError } from '@trpc/server';
import { z } from 'zod';
import { wifiFixture } from '@/data/wifi-fixture';

export const wifiRouter = router({
	hostname: publicProcedure.input(hostnameInput).mutation(async ({ input }) => {
		try {
			await getPlatform().setHostname(input.hostname);
		} catch (e) {
			if (e instanceof Error) {
				getLogger().error(e.message);
			}
			throw new TRPCError({
				message: 'An error occured while attempting to change the hostname',
				code: 'INTERNAL_SERVER_ERROR',
				cause: e,
			});
		}
		return {
			result: 'success',
		};
	}),
	join: publicProcedure.input(joinInput).mutation(async ({ input }) => {
		try {
			await getPlatform().saveWifiNetwork(input);
		} catch (e) {
			if (e instanceof Error) {
				getLogger().error(e.message);
			}
			throw new TRPCError({
				message: 'Invalid wifi credentials',
				code: 'PRECONDITION_FAILED',
				cause: e,
			});
		}
		return {
			result: 'success',
		};
	}),
	scan: publicProcedure.input(z.object({ showHidden: z.boolean().default(false) })).query(async ({ input }) => {
		if (process.env.NODE_ENV === 'development') {
			return wifiFixture(input.showHidden);
		}
		const wirelessInterface = await getWirelessInterface();
		if (wirelessInterface == null || wirelessInterface.trim() === '') {
			throw new TRPCError({
				message: "No wifi interface available on device, if you're connected via ethernet you can skip this step.",
				code: 'INTERNAL_SERVER_ERROR',
			});
		}
		try {
			return await getPlatform().scanWifi(wirelessInterface, { showHidden: input.showHidden });
		} catch (e) {
			if (e instanceof Error) {
				getLogger().error(e.message);
			}
			throw new TRPCError({
				message: 'Failed to scan wifi networks',
				code: 'INTERNAL_SERVER_ERROR',
				cause: e,
			});
		}
	}),
});
