import { getWirelessInterface } from '@/server/helpers/iw';
import { getPlatform } from '@/server/platform';

export const isConnectedToWifi = async () => {
	if (process.env.NODE_ENV === 'development') {
		return true;
	}
	const wirelessInterface = await getWirelessInterface();
	return await getPlatform().isConnectedToWifi(wirelessInterface);
};

export const isHostingHotspot = async () => {
	return !(await isConnectedToWifi());
};
