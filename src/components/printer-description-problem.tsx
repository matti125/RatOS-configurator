'use client';
import React from 'react';
import { trpc } from '@/helpers/trpc';
import { ErrorMessage } from '@/components/common/error-message';
import { twMerge } from 'tailwind-merge';

export type PrinterDescriptionProblem =
	/** The description file exists, but it can't be used. */
	| { kind: 'invalid'; file: string; problem: string }
	/** The server couldn't be asked about the description. */
	| { kind: 'unavailable'; problem: string };

/**
 * What is wrong with the printer description (ratos-printer.json), or null if it's valid, missing
 * (the printer hasn't been configured yet) or still loading.
 */
export const usePrinterDescriptionProblem = (): PrinterDescriptionProblem | null => {
	const query = trpc.printer.getDescriptionState.useQuery(undefined, { keepPreviousData: true });
	if (query.data?.state === 'invalid') {
		return { kind: 'invalid', file: query.data.file, problem: query.data.problem };
	}
	if (query.isError) {
		return { kind: 'unavailable', problem: query.error.message };
	}
	return null;
};

/**
 * Tells the user that the printer description can't be used, naming the file and the problem.
 * Renders nothing when there's no problem.
 */
export const PrinterDescriptionProblemMessage: React.FC<{ className?: string }> = (props) => {
	const problem = usePrinterDescriptionProblem();
	if (problem == null) {
		return null;
	}
	if (problem.kind === 'unavailable') {
		return (
			<ErrorMessage title="The printer description could not be loaded" className={props.className}>
				<div className="space-y-2">
					<div>{problem.problem}</div>
					<div>
						The settings shown here are defaults, not this printer&apos;s saved settings. Reload the page to retry.
					</div>
				</div>
			</ErrorMessage>
		);
	}
	return (
		<ErrorMessage title="The printer description is invalid" className={twMerge(props.className)}>
			<div className="space-y-2">
				<div>
					<span className="break-all font-mono">{problem.file}</span> {problem.problem}
				</div>
				<div>
					The settings shown here are defaults, not this printer&apos;s saved settings, and the file has not been
					changed. Fix the file (it is in the Machine tab in Mainsail) and reload this page. Saving from here will not
					replace the file unless you explicitly choose to.
				</div>
			</div>
		</ErrorMessage>
	);
};
