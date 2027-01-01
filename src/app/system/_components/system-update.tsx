'use client';

import React, { useCallback, useState } from 'react';
import { trpc } from '@/utils/trpc';
import { Button } from '@/components/common/button';
import { Spinner } from '@/components/common/spinner';
import { ErrorMessage } from '@/components/common/error-message';
import { InfoMessage } from '@/components/common/info-message';
import { Badge } from '@/components/common/badge';
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';

const formatDate = (date: string | null) =>
	date == null ? '' : new Date(date).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

/**
 * The systems kept on the printer. The whole software of the printer is one system; an update adds
 * a new one and the earlier ones stay, so any of them can be started again.
 */
export const SystemUpdate: React.FC = () => {
	const status = trpc.systemUpdateStatus.useQuery(undefined, { refetchOnWindowFocus: false });
	const update = trpc.systemUpdateApply.useMutation();
	const select = trpc.systemUpdateSelect.useMutation();
	const reboot = trpc.reboot.useMutation();
	const [output, setOutput] = useState<string | null>(null);
	const [error, setError] = useState<string | null>(null);
	const [rebooting, setRebooting] = useState(false);

	const busy = update.isLoading || select.isLoading || rebooting;
	const refetch = status.refetch;

	const act = useCallback(
		async (action: () => Promise<string>) => {
			setOutput(null);
			setError(null);
			try {
				setOutput(await action());
			} catch (e) {
				setError(e instanceof Error ? e.message : String(e));
			}
			await refetch();
		},
		[refetch],
	);

	const onReboot = useCallback(async () => {
		setError(null);
		try {
			await reboot.mutateAsync();
			setRebooting(true);
		} catch (e) {
			setError(e instanceof Error ? e.message : String(e));
		}
	}, [reboot]);

	if (status.isLoading) {
		return (
			<div className="flex justify-center py-10">
				<Spinner />
			</div>
		);
	}
	if (status.error != null) {
		return <ErrorMessage title="Could not read the systems">{status.error.message}</ErrorMessage>;
	}
	if (status.data == null || !status.data.supported) {
		return (
			<InfoMessage title="Not available on this system">
				This system&apos;s software is updated part by part through Mainsail&apos;s update manager.
			</InfoMessage>
		);
	}

	const systems = [...status.data.systems].sort((a, b) => b.number - a.number);
	const running = systems.find((s) => s.running);
	const nextBoot = systems.find((s) => s.nextBoot);
	const needsReboot = nextBoot != null && !nextBoot.running;

	return (
		<div className="mx-auto w-full min-w-0 max-w-5xl space-y-6 px-4 sm:px-6 lg:px-8">
			<div>
				<h1 className="text-2xl font-semibold tracking-tight text-zinc-900 dark:text-zinc-100">System</h1>
				<p className="mt-2 text-sm text-zinc-600 dark:text-zinc-400">
					All software on this printer is one system. An update adds a new system and keeps the earlier ones, so you can
					go back to any system in this list. A change takes effect when the printer restarts.
				</p>
			</div>

			{rebooting && <InfoMessage title="The printer is restarting">Reload this page in a minute or two.</InfoMessage>}
			{!rebooting && needsReboot && (
				<InfoMessage title={`System ${nextBoot.number} starts when the printer restarts`}>
					The printer still runs system {running?.number ?? 'unknown'}.
				</InfoMessage>
			)}
			{error != null && <ErrorMessage title="That did not work">{error}</ErrorMessage>}

			<div className="flex flex-wrap items-center gap-3">
				<Button
					variant="primary"
					disabled={busy || !status.data.updateAvailable}
					onClick={() => act(async () => await update.mutateAsync())}
				>
					{update.isLoading ? 'Updating…' : status.data.updateAvailable ? 'Install update' : 'No update available'}
				</Button>
				<Button variant={needsReboot ? 'warning' : 'indeterminate'} disabled={busy} onClick={onReboot}>
					Restart printer
				</Button>
				<Button variant="outline" disabled={busy || status.isFetching} onClick={() => refetch()}>
					Check again
				</Button>
			</div>

			<Table>
				<TableHeader>
					<TableRow>
						<TableHead>System</TableHead>
						<TableHead>Version</TableHead>
						<TableHead>Version date</TableHead>
						<TableHead>Installed</TableHead>
						<TableHead />
						<TableHead />
					</TableRow>
				</TableHeader>
				<TableBody>
					{systems.map((system) => (
						<TableRow key={system.number}>
							<TableCell className="font-medium">{system.number}</TableCell>
							<TableCell title={system.path}>{system.version}</TableCell>
							<TableCell>{formatDate(system.sourceDate)}</TableCell>
							<TableCell>{formatDate(system.installed)}</TableCell>
							<TableCell>
								<div className="flex flex-wrap gap-2">
									{system.running && <Badge color="green">Running</Badge>}
									{system.nextBoot && !system.running && <Badge color="yellow">Starts on restart</Badge>}
								</div>
							</TableCell>
							<TableCell className="text-right">
								{!system.nextBoot && (
									<Button
										variant="outline"
										size="sm"
										disabled={busy}
										onClick={() => act(async () => await select.mutateAsync({ number: system.number }))}
									>
										{system.running ? 'Keep this system' : 'Go back to this system'}
									</Button>
								)}
							</TableCell>
						</TableRow>
					))}
				</TableBody>
			</Table>

			{output != null && output.trim() !== '' && (
				<pre className="whitespace-pre-wrap break-all rounded-md bg-zinc-100 p-4 text-xs text-zinc-700 dark:bg-zinc-900 dark:text-zinc-300">
					{output}
				</pre>
			)}
			<pre className="whitespace-pre-wrap break-all text-xs text-zinc-500 dark:text-zinc-500">{status.data.status}</pre>
		</div>
	);
};
