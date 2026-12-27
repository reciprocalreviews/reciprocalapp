import { PUBLIC_SUPABASE_URL } from '$app/env/public';

/** The address of a link the `files` edge function returned, which leaves out the server. */
export const fileAddress = (link: string) => PUBLIC_SUPABASE_URL + link;

/** Send a file to an upload link, reporting how much has gone, from 0 to 1. Not `fetch`, which
 * can't say, and a large file on a slow connection takes minutes. */
export function sendFile(
	link: string,
	type: string,
	file: Blob,
	onProgress: (sent: number) => void
): Promise<boolean> {
	return new Promise((resolve) => {
		const request = new XMLHttpRequest();
		request.open('PUT', fileAddress(link));
		request.setRequestHeader('Content-Type', type);
		request.upload.onprogress = (event) => {
			if (event.lengthComputable) onProgress(event.loaded / event.total);
		};
		request.onload = () => resolve(request.status >= 200 && request.status < 300);
		request.onerror = () => resolve(false);
		request.onabort = () => resolve(false);
		request.send(file);
	});
}

/** What is at an address `getFileAddress` gave, to look at here rather than save. */
export async function fetchFile(address: string): Promise<Blob> {
	const response = await fetch(address);
	if (!response.ok) throw new Error(`The file could not be fetched: ${response.status}`);
	return response.blob();
}
