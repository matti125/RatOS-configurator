'use client';

import React, { useCallback, useEffect } from 'react';
import { useMoonraker } from '@/moonraker/hooks';
import { ReadItem, RecoilSync } from 'recoil-sync';
import { AtomEffect, DefaultValue } from 'recoil';
import { getLogger } from '@/app/_helpers/logger';
import { trpcClient } from '@/helpers/trpc';
import {
	DescriptionItems,
	DescriptionStateResult,
	isDescriptionKey,
	resolveDescriptionItems,
} from '@/utils/description-atoms';

const moonrakerSyncEventEmitter = new EventTarget();

export const DispatchSaveAtomEvent = (itemKey: string, value: unknown) => {
	moonrakerSyncEventEmitter.dispatchEvent(
		new CustomEvent('saveAtom', {
			detail: {
				itemKey,
				value,
			},
		}) satisfies SaveAtomEvent,
	);
};

export const moonrakerWriteEffect = <T extends any = unknown>(): AtomEffect<T> => {
	return (params) => {
		params.onSet((newValue) => {
			// getLogger().debug(
			// 	{
			// 		key: params.node.key,
			// 		value: newValue,
			// 	},
			// 	`RatOS Atom Sync Effect: new value was saved to moonraker "${params.trigger}"`,
			// );
			DispatchSaveAtomEvent(params.node.key, newValue == null ? 'null' : newValue); // Moonraker doesn't save null values..
		});
	};
};

type SaveAtomEvent = CustomEvent<{ itemKey: string; value: unknown }>;

// How long a fetched description is reused. Atoms initialise in bursts, so this only needs to cover one burst,
// and it has to be short enough that atoms initialised after a save don't see the description from before it.
const DESCRIPTION_MAX_AGE_MS = 2000;
let descriptionItems: { fetchedAt: number; items: Promise<DescriptionItems> } | null = null;

/**
 * The printer description (ratos-printer.json) as recoil-sync items.
 * See `resolveDescriptionItems` for what happens when there's no usable description.
 */
const getDescriptionItems = () => {
	if (descriptionItems == null || Date.now() - descriptionItems.fetchedAt > DESCRIPTION_MAX_AGE_MS) {
		descriptionItems = {
			fetchedAt: Date.now(),
			items: resolveDescriptionItems(
				() => trpcClient.printer.getDescriptionState.query() as Promise<DescriptionStateResult>,
				(e, message) => getLogger().error(e, `RatOS Atom Sync: ${message}`),
			),
		};
	}
	return descriptionItems.items;
};

export const SyncWithMoonraker: React.FC<React.PropsWithChildren> = ({ children }) => {
	const moonraker = useMoonraker();
	const read: ReadItem = useCallback(
		async (itemKey) => {
			if (isDescriptionKey(itemKey)) {
				// The printer description is the source of truth: when it exists it wins over moonraker's database,
				// which only holds the wizard's progress until the first configuration has been saved.
				// Moonraker's database is only consulted when there's no description at all (a printer that hasn't
				// been configured yet). An invalid description must not be papered over with whatever the database
				// happens to hold: the atoms get their defaults and the wizard shows the problem.
				const description = await getDescriptionItems();
				if (description.source !== 'moonraker') {
					const item = description.items[itemKey];
					return item != null ? item : new DefaultValue();
				}
			}
			const value = await moonraker.getItem('RatOS', itemKey as '__recoil');
			return value != null && value != 'null' ? value : new DefaultValue();
		},
		[moonraker],
	);

	const saveAtom = useCallback(
		async (event: Event) => {
			const { itemKey, value } = (event as SaveAtomEvent).detail;
			await moonraker.saveItem('RatOS', itemKey as '__recoil', value);
		},
		[moonraker],
	);

	useEffect(() => {
		moonrakerSyncEventEmitter.addEventListener('saveAtom', saveAtom);
		return () => {
			moonrakerSyncEventEmitter.removeEventListener('saveAtom', saveAtom);
		};
	}, [saveAtom]);
	return <RecoilSync read={read}>{children}</RecoilSync>;
};
