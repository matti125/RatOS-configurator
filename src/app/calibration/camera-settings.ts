'use client';
import { useCallback, useEffect, useMemo, useRef } from 'react';
import { useMoonrakerState } from '@/moonraker/hooks';
import { trpc } from '@/utils/trpc';
import { initialCameraSettings, VaocSettings } from '@/app/calibration/vaoc-settings-dialog';
import { getLogger } from '@/app/_helpers/logger';

const sanitize = (settings: Partial<VaocSettings> | null | undefined): VaocSettings => ({
	pixelPrMm: settings?.pixelPrMm ?? initialCameraSettings.pixelPrMm,
	outerNozzleDiameter: settings?.outerNozzleDiameter ?? initialCameraSettings.outerNozzleDiameter,
	flipVertical: settings?.flipVertical ?? initialCameraSettings.flipVertical,
	flipHorizontal: settings?.flipHorizontal ?? initialCameraSettings.flipHorizontal,
});

/**
 * VAOC camera settings, stored in the printer description (ratos-printer.json) so they travel with it.
 *
 * Moonraker's database is where these used to live. It's still read as a fallback (and migrated into the
 * description the first time), and still written so older versions find the current values.
 *
 * Returns the same tuple shape as `useMoonrakerState`.
 */
export const useVaocCameraSettings = () => {
	const [moonrakerSettings, setMoonrakerSettings, moonrakerQuery] = useMoonrakerState(
		'RatOS',
		'camera-settings',
		initialCameraSettings,
	);
	const descriptionQuery = trpc.printer.getVaocCameraSettings.useQuery(undefined, { refetchOnWindowFocus: false });
	const saveToDescription = trpc.printer.saveVaocCameraSettings.useMutation();
	const utils = trpc.useUtils();

	// The description is enough on its own: don't wait for moonraker when the description has the settings.
	const isFetched = descriptionQuery.isFetched && (descriptionQuery.data != null || moonrakerQuery.isFetched);
	const source = descriptionQuery.data ?? moonrakerSettings;
	const settings = useMemo(() => sanitize(source), [source]);
	const settingsRef = useRef(settings);
	settingsRef.current = settings;

	const save = useCallback(
		async (newSettings: VaocSettings) => {
			try {
				if (await saveToDescription.mutateAsync(newSettings)) {
					utils.printer.getVaocCameraSettings.setData(undefined, newSettings);
				}
			} catch (e) {
				getLogger().error(e, 'Failed to save the VAOC camera settings to the printer description');
			}
		},
		[saveToDescription, utils],
	);

	const setSettings = useCallback(
		async (value: VaocSettings | ((prev: VaocSettings) => VaocSettings)) => {
			const newSettings = sanitize(typeof value === 'function' ? value(settingsRef.current) : value);
			settingsRef.current = newSettings;
			await save(newSettings);
			// Not awaited: moonraker's copy is a courtesy to older versions and must not hold up the UI.
			setMoonrakerSettings(newSettings).catch((e) => {
				getLogger().warn(e, 'Failed to save the VAOC camera settings to moonraker');
			});
		},
		[save, setMoonrakerSettings],
	);

	// One time migration: the description has no camera settings yet, but moonraker's database does.
	const hasMigrated = useRef(false);
	useEffect(() => {
		if (
			!hasMigrated.current &&
			descriptionQuery.isSuccess &&
			descriptionQuery.data == null &&
			moonrakerQuery.isFetched &&
			moonrakerQuery.data != null
		) {
			hasMigrated.current = true;
			save(sanitize(moonrakerQuery.data));
		}
	}, [descriptionQuery.isSuccess, descriptionQuery.data, moonrakerQuery.isFetched, moonrakerQuery.data, save]);

	return [settings, setSettings, { isFetched }] as const;
};
