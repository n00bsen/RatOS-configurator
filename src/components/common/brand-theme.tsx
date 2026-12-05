'use client';

import { useEffect } from 'react';
import { useRecoilValue } from 'recoil';
import { PrinterState } from '@/recoil/printer';

/**
 * RatOS keeps its green accent. As soon as a Voron printer is selected, the accent
 * switches to Voron red (CSS variables in styles/globals.css, html[data-brand='voron']).
 */
export function BrandTheme() {
	const printer = useRecoilValue(PrinterState);
	const brand = printer?.manufacturer === 'Voron Design' ? 'voron' : null;
	useEffect(() => {
		if (brand) {
			document.documentElement.dataset.brand = brand;
		} else {
			delete document.documentElement.dataset.brand;
		}
	}, [brand]);
	return null;
}
