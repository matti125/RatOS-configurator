import { headers } from 'next/headers';

export default function SystemLayout({ children }: { children: React.ReactNode }) {
	// Makes this a dynamic component, as the other pages do.
	headers().get('x-configurator');
	return <main className="py-10">{children}</main>;
}
