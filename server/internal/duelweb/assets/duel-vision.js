// ============================================================================
// AstroDX Duel Vision, Song Matcher (1,513 [DX]/[ST] Official Charts),
// Live 101% Achievement OCR & Settlement Result Parser (100% Offline WASM)
// ============================================================================

(function (global) {
    'use strict';

    // ------------------------------------------------------------------------
    // Helpers: Rank & Combo Badge Derivation (Exact AstroDX / maimai Rules)
    // ------------------------------------------------------------------------
    function computeRankFromRate(rate) {
        if (rate >= 100.5) return 'SSS+';
        if (rate >= 100.0) return 'SSS';
        if (rate >= 99.5) return 'SS+';
        if (rate >= 99.0) return 'SS';
        if (rate >= 98.0) return 'S+';
        if (rate >= 97.0) return 'S';
        if (rate >= 94.0) return 'AAA';
        if (rate >= 90.0) return 'AA';
        if (rate >= 80.0) return 'A';
        if (rate >= 75.0) return 'BBB';
        if (rate >= 70.0) return 'BB';
        if (rate >= 60.0) return 'B';
        if (rate >= 50.0) return 'C';
        return 'D';
    }

    function computeComboBadge(res) {
        const total = (res.critical || 0) + (res.perfect || 0) + (res.great || 0) + (res.good || 0) + (res.miss || 0);
        if (total <= 0) return (res.achievement >= 80 ? 'CLEAR' : '');
        if (res.miss === 0 && res.good === 0 && res.great === 0 && res.perfect === 0) return 'AP+';
        if (res.miss === 0 && res.good === 0 && res.great === 0) return 'AP';
        if (res.miss === 0 && res.good === 0) return 'FC+';
        if (res.miss === 0) return 'FC';
        return res.achievement >= 80.0 ? 'CLEAR' : '';
    }

    function popcount32(x) {
        x = x - ((x >>> 1) & 0x55555555);
        x = (x & 0x33333333) + ((x >>> 2) & 0x33333333);
        return (((x + (x >>> 4)) & 0x0F0F0F0F) * 0x01010101) >>> 24;
    }

    // ------------------------------------------------------------------------
    // 1. OfficialSongCatalog: 1,513 [DX]/[ST] Jacket Fingerprint & Search
    // ------------------------------------------------------------------------
    class OfficialSongCatalog {
        constructor() {
            this.songs = [];
            this.loaded = false;
        }

        async load(url = '/api/duel/catalog') {
            if (this.loaded) return this.songs.length;
            try {
                const res = await fetch(url);
                if (!res.ok) return 0;
                const data = await res.json();
                const list = Array.isArray(data.songs) ? data.songs : [];
                this.songs = list.map(s => {
                    const dh = (s.dh || '').padStart(16, '0');
                    const hi = parseInt(dh.slice(0, 8), 16) >>> 0;
                    const lo = parseInt(dh.slice(8, 16), 16) >>> 0;
                    const rgbStr = s.rgb || '';
                    const rgbVec = new Uint8Array(48);
                    for (let i = 0; i < 48 && i < rgbStr.length; i++) {
                        rgbVec[i] = parseInt(rgbStr[i], 16) || 0;
                    }
                    return {
                        id: s.id,
                        chartType: s.t || 'DX',
                        title: s.ti || '',
                        artist: s.ar || '',
                        bpm: s.bpm || '',
                        version: s.ver || '',
                        levels: s.lv || {},
                        charters: s.des || {},
                        hasCover: !!s.cov,
                        dhHi: hi,
                        dhLo: lo,
                        hasFp: Boolean(s.dh && s.rgb && s.rgb.length === 48),
                        rgbVec,
                        searchBlob: `${s.ti || ''} ${s.ar || ''} ${Object.values(s.des || {}).join(' ')}`.toLowerCase()
                    };
                });
                this.loaded = true;
                return this.songs.length;
            } catch (_) {
                return 0;
            }
        }

        computeCanvasFingerprint(jacketCanvas) {
            const w = jacketCanvas.width, h = jacketCanvas.height;
            const mx = Math.floor(w * 0.06), my = Math.floor(h * 0.06);
            const iw = Math.max(8, w - mx * 2), ih = Math.max(8, h - my * 2);

            // Intermediate 36x32 smooth pre-downscale to avoid bilinear aliasing vs PIL LANCZOS
            const cMid = document.createElement('canvas');
            cMid.width = 36; cMid.height = 32;
            const gMid = cMid.getContext('2d', { willReadFrequently: true });
            gMid.imageSmoothingEnabled = true;
            gMid.imageSmoothingQuality = 'high';
            gMid.drawImage(jacketCanvas, mx, my, iw, ih, 0, 0, 36, 32);

            // 9x8 grayscale for 64-bit dHash
            const c9 = document.createElement('canvas');
            c9.width = 9; c9.height = 8;
            const g9 = c9.getContext('2d', { willReadFrequently: true });
            g9.imageSmoothingEnabled = true;
            g9.imageSmoothingQuality = 'high';
            g9.drawImage(cMid, 0, 0, 36, 32, 0, 0, 9, 8);
            const d9 = g9.getImageData(0, 0, 9, 8).data;

            const gray = new Float32Array(72);
            for (let i = 0; i < 72; i++) {
                gray[i] = 0.299 * d9[i * 4] + 0.587 * d9[i * 4 + 1] + 0.114 * d9[i * 4 + 2];
            }
            let hi = 0, lo = 0;
            for (let y = 0; y < 8; y++) {
                for (let x = 0; x < 8; x++) {
                    const bit = gray[y * 9 + x] > gray[y * 9 + x + 1] ? 1 : 0;
                    const idx = y * 8 + x;
                    if (idx < 32) hi = ((hi << 1) | bit) >>> 0;
                    else lo = ((lo << 1) | bit) >>> 0;
                }
            }

            // 4x4 RGB quantized nibbles (0..15) via 16x16 -> 4x4
            const c16 = document.createElement('canvas');
            c16.width = 16; c16.height = 16;
            const g16 = c16.getContext('2d', { willReadFrequently: true });
            g16.imageSmoothingEnabled = true;
            g16.imageSmoothingQuality = 'high';
            g16.drawImage(cMid, 0, 0, 36, 32, 0, 0, 16, 16);

            const c4 = document.createElement('canvas');
            c4.width = 4; c4.height = 4;
            const g4 = c4.getContext('2d', { willReadFrequently: true });
            g4.imageSmoothingEnabled = true;
            g4.imageSmoothingQuality = 'high';
            g4.drawImage(c16, 0, 0, 16, 16, 0, 0, 4, 4);
            const d4 = g4.getImageData(0, 0, 4, 4).data;
            const rgbVec = new Uint8Array(48);
            for (let i = 0; i < 16; i++) {
                rgbVec[i * 3] = d4[i * 4] >> 4;
                rgbVec[i * 3 + 1] = d4[i * 4 + 1] >> 4;
                rgbVec[i * 3 + 2] = d4[i * 4 + 2] >> 4;
            }
            return { dhHi: hi, dhLo: lo, rgbVec };
        }

        matchJacketCanvas(jacketCanvas, hintDiff = '', hintLevel = '', hintTitle = '') {
            if (!this.loaded || this.songs.length === 0) return null;
            const fp = this.computeCanvasFingerprint(jacketCanvas);
            const normTitle = (hintTitle || '').toLowerCase().replace(/[^a-z0-9]/g, '');

            let best = null;
            let secondDist = 99;
            let bestDist = 99;

            for (const s of this.songs) {
                if (!s.hasFp) continue;
                const hamming = popcount32(fp.dhHi ^ s.dhHi) + popcount32(fp.dhLo ^ s.dhLo);
                let l1 = 0;
                const sv = s.rgbVec;
                for (let i = 0; i < 48; i++) l1 += Math.abs(fp.rgbVec[i] - sv[i]);
                let dist = (hamming / 64.0) * 0.45 + ((l1 / 48.0) / 15.0) * 0.55;

                // Small bonus when OCR'd difficulty constant or title matches official metadata
                if (hintDiff && hintLevel && s.levels[hintDiff]) {
                    const cleanLv = String(s.levels[hintDiff]).trim();
                    if (cleanLv === hintLevel || cleanLv.startsWith(hintLevel.replace('+', ''))) {
                        dist -= 0.035;
                    }
                }
                if (normTitle.length >= 4) {
                    const sTitle = s.title.toLowerCase().replace(/[^a-z0-9]/g, '');
                    if (sTitle && (sTitle.includes(normTitle) || normTitle.includes(sTitle))) {
                        dist -= 0.04;
                    }
                }

                if (dist < bestDist) {
                    secondDist = bestDist;
                    bestDist = dist;
                    best = s;
                } else if (dist < secondDist) {
                    secondDist = dist;
                }
            }

            if (!best || bestDist > 0.185) return null;
            const diff = hintDiff && best.levels[hintDiff]
                ? hintDiff
                : (best.levels['Master'] ? 'Master' : (best.levels['Re:Master'] ? 'Re:Master' : Object.keys(best.levels)[0] || 'Master'));
            return {
                matched: true,
                distance: Number(bestDist.toFixed(4)),
                margin: Number((secondDist - bestDist).toFixed(4)),
                song: best,
                difficulty: diff,
                level: best.levels[diff] || hintLevel || '',
                charter: best.charters[diff] || '',
                coverUrl: best.hasCover ? `/api/duel/cover/${encodeURIComponent(best.id)}.jpg` : ''
            };
        }

        search(query, limit = 25) {
            const q = (query || '').trim().toLowerCase();
            if (!q) return this.songs.slice(0, limit);
            const out = [];
            for (const s of this.songs) {
                if (s.searchBlob.includes(q)) {
                    out.push(s);
                    if (out.length >= limit) break;
                }
            }
            return out;
        }
    }

    // ------------------------------------------------------------------------
    // 2. Dynamic AstroDX Screen Classifier (RESULT vs INTRO vs PLAYING)
    // ------------------------------------------------------------------------

    /**
     * Detects the AstroDX Settlement Screen left-aligned dark navy card on ANY aspect ratio.
     * Confirms by verifying the unique vertical rainbow judgement labels (Critical/Perfect/Great/Good).
     */
    function detectResultCard(sourceEl) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 80 || srcH < 80) return null;

        const sw = 320;
        const sh = Math.max(120, Math.round(sw * (srcH / srcW)));
        const cv = document.createElement('canvas');
        cv.width = sw; cv.height = sh;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.drawImage(sourceEl, 0, 0, sw, sh);
        const data = ctx.getImageData(0, 0, sw, sh).data;

        const isNavy = (r, g, b) => (r >= 14 && r <= 48 && g >= 18 && g <= 56 && b >= 28 && b <= 78 && b >= r + 4);

        // Scan column coverage of dark navy card pixels (typically left 65% on landscape, center on portrait)
        const colCov = new Float32Array(sw);
        for (let x = 0; x < sw; x++) {
            let cnt = 0;
            for (let y = Math.floor(sh * 0.08); y < Math.ceil(sh * 0.92); y++) {
                const i = (y * sw + x) * 4;
                if (isNavy(data[i], data[i + 1], data[i + 2])) cnt++;
            }
            colCov[x] = cnt / (sh * 0.84);
        }

        // Find longest contiguous horizontal span with >= 42% navy coverage
        let bestX0 = -1, bestX1 = -1, curX0 = -1;
        for (let x = 0; x < sw; x++) {
            if (colCov[x] >= 0.40) {
                if (curX0 < 0) curX0 = x;
            } else {
                if (curX0 >= 0) {
                    if (x - 1 - curX0 > bestX1 - bestX0) { bestX0 = curX0; bestX1 = x - 1; }
                    curX0 = -1;
                }
            }
        }
        if (curX0 >= 0 && sw - 1 - curX0 > bestX1 - bestX0) { bestX0 = curX0; bestX1 = sw - 1; }

        const cardW = bestX1 - bestX0;
        if (cardW < sw * 0.22 || cardW > sw * 0.92) return null;

        // Find vertical extent inside [bestX0..bestX1]
        let cy0 = -1, cy1 = -1;
        for (let y = 0; y < sh; y++) {
            let cnt = 0;
            for (let x = bestX0; x <= bestX1; x++) {
                const i = (y * sw + x) * 4;
                if (isNavy(data[i], data[i + 1], data[i + 2])) cnt++;
            }
            if (cnt / cardW >= 0.35) {
                if (cy0 < 0) cy0 = y;
                cy1 = y;
            }
        }
        const cardH = cy1 - cy0;
        if (cardH < sh * 0.55) return null;

        const aspect = cardW / cardH;
        if (aspect < 0.48 || aspect > 0.86) return null;

        // Signature verification #1: Pure white main score digits at card-relative x:0.06..0.55, y:0.16..0.24
        let whiteScorePx = 0;
        for (let y = cy0 + Math.floor(cardH * 0.16); y <= cy0 + Math.floor(cardH * 0.24); y++) {
            for (let x = bestX0 + Math.floor(cardW * 0.06); x <= bestX0 + Math.floor(cardW * 0.55); x++) {
                const i = (y * sw + x) * 4;
                if (data[i] > 205 && data[i + 1] > 205 && data[i + 2] > 205) whiteScorePx++;
            }
        }
        if (whiteScorePx < 18) return null;

        // Signature verification #2: Colored judgement words (antialiased at 320px width)
        // + bright DX Score ring (x:0.50..0.95, y:0.52..0.80) + colored Rank emblem (x:0.62..0.96, y:0.14..0.30)
        let goldOrOrange = 0, magentaOrGreen = 0;
        for (let y = cy0 + Math.floor(cardH * 0.33); y <= cy0 + Math.floor(cardH * 0.43); y++) {
            for (let x = bestX0 + Math.floor(cardW * 0.04); x <= bestX0 + Math.floor(cardW * 0.30); x++) {
                const i = (y * sw + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                if (r > 95 && g > 75 && (r - b) > 25) goldOrOrange++;
            }
        }
        for (let y = cy0 + Math.floor(cardH * 0.40); y <= cy0 + Math.floor(cardH * 0.50); y++) {
            for (let x = bestX0 + Math.floor(cardW * 0.04); x <= bestX0 + Math.floor(cardW * 0.30); x++) {
                const i = (y * sw + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                if ((r > 75 && b > 90 && (b - g) > 25) || (g > 85 && (g - r) > 20)) magentaOrGreen++;
            }
        }
        let dxRingPx = 0;
        for (let y = cy0 + Math.floor(cardH * 0.52); y <= cy0 + Math.floor(cardH * 0.80); y++) {
            for (let x = bestX0 + Math.floor(cardW * 0.50); x <= bestX0 + Math.floor(cardW * 0.95); x++) {
                const i = (y * sw + x) * 4;
                if (data[i] > 110 || data[i + 1] > 130 || data[i + 2] > 130) dxRingPx++;
            }
        }
        let rankEmblemPx = 0;
        for (let y = cy0 + Math.floor(cardH * 0.14); y <= cy0 + Math.floor(cardH * 0.30); y++) {
            for (let x = bestX0 + Math.floor(cardW * 0.62); x <= bestX0 + Math.floor(cardW * 0.96); x++) {
                const i = (y * sw + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                const mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
                const mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
                if (mx > 110 && (mx - mn) > 35) rankEmblemPx++;
            }
        }
        if (dxRingPx < 50 || rankEmblemPx < 25 || (goldOrOrange < 3 && magentaOrGreen < 2)) return null;

        return {
            x: bestX0 / sw,
            y: cy0 / sh,
            w: cardW / sw,
            h: cardH / sh
        };
    }

    /**
     * Detects the AstroDX Song Intro Loading Card (centered bright square jacket + dark outer margins + difficulty pill above).
     */
    function detectIntroCard(sourceEl) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 80 || srcH < 80) return null;

        const sw = 320;
        const sh = Math.max(120, Math.round(sw * (srcH / srcW)));
        const cv = document.createElement('canvas');
        cv.width = sw; cv.height = sh;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.drawImage(sourceEl, 0, 0, sw, sh);
        const data = ctx.getImageData(0, 0, sw, sh).data;

        const lumAt = (x, y) => {
            const i = (y * sw + x) * 4;
            return 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2];
        };

        // 1. Outer edges must be very dark (signature of the Intro screen backdrop)
        let outerSum = 0, outerCnt = 0;
        const marginX = Math.max(8, Math.floor(sw * 0.12));
        for (let y = Math.floor(sh * 0.15); y < Math.floor(sh * 0.85); y += 2) {
            for (let x = 2; x < marginX; x += 2) { outerSum += lumAt(x, y); outerCnt++; }
            for (let x = sw - marginX; x < sw - 2; x += 2) { outerSum += lumAt(x, y); outerCnt++; }
        }
        const outerMean = outerSum / Math.max(1, outerCnt);
        if (outerMean > 42) return null;

        // 2. Scan horizontal profile in vertical middle band [35%..65%] to find left/right edges of centered square jacket
        const colMean = new Float32Array(sw);
        for (let x = 0; x < sw; x++) {
            let s = 0, c = 0;
            for (let y = Math.floor(sh * 0.34); y < Math.floor(sh * 0.66); y++) {
                s += lumAt(x, y); c++;
            }
            colMean[x] = s / Math.max(1, c);
        }

        const midX = Math.floor(sw / 2);
        let jx0 = midX, jx1 = midX;
        const edgeThresh = Math.max(32, outerMean + 18);
        // Walk outward from center across bright square
        while (jx0 > 4 && (colMean[jx0] > edgeThresh || colMean[Math.max(0, jx0 - 3)] > edgeThresh)) jx0--;
        while (jx1 < sw - 5 && (colMean[jx1] > edgeThresh || colMean[Math.min(sw - 1, jx1 + 3)] > edgeThresh)) jx1++;

        const jw = jx1 - jx0;
        const minDim = Math.min(sw, sh);
        if (jw < minDim * 0.36 || jw > minDim * 0.78) return null;
        // Must be horizontally centered
        const cxNorm = ((jx0 + jx1) / 2) / sw;
        if (Math.abs(cxNorm - 0.50) > 0.09) return null;

        // 3. Jacket is a square of size ≈ jw! Find best vertical start jy0 where square [jy0..jy0+jw] has peak brightness/contrast
        const jh = Math.min(sh - 10, jw);
        const rowMean = new Float32Array(sh);
        for (let y = 0; y < sh; y++) {
            let s = 0, c = 0;
            for (let x = jx0 + 4; x < jx1 - 4; x += 2) { s += lumAt(x, y); c++; }
            rowMean[y] = s / Math.max(1, c);
        }

        let bestJy0 = Math.floor((sh - jh) / 2);
        let bestScore = -1;
        const ySearchLo = Math.max(4, Math.floor(sh * 0.14));
        const ySearchHi = Math.min(sh - jh - 4, Math.floor(sh * 0.36));
        for (let y0 = ySearchLo; y0 <= ySearchHi; y0++) {
            let sum = 0;
            for (let k = 0; k < jh; k += 2) sum += rowMean[y0 + k];
            if (sum > bestScore) { bestScore = sum; bestJy0 = y0; }
        }

        // Verify inside the square is textured artwork (not dark gameplay playfield!)
        let sumL = 0, sumL2 = 0, nPx = 0;
        for (let y = bestJy0 + 6; y < bestJy0 + jh - 6; y += 3) {
            for (let x = jx0 + 6; x < jx1 - 6; x += 3) {
                const l = lumAt(x, y);
                sumL += l; sumL2 += l * l; nPx++;
            }
        }
        const meanL = sumL / Math.max(1, nPx);
        const stdL = Math.sqrt(Math.max(0, sumL2 / Math.max(1, nPx) - meanL * meanL));
        if (meanL < 45 || stdL < 24) return null;

        // Check glowing border color around the top/sides of jacket for difficulty hint
        let purplePx = 0, redPinkPx = 0, goldPx = 0, greenPx = 0, lavPx = 0;
        const borderSample = (x, y) => {
            if (x < 0 || x >= sw || y < 0 || y >= sh) return;
            const i = (y * sw + x) * 4;
            const r = data[i], g = data[i + 1], b = data[i + 2];
            if (r > 130 && b > 170 && g < 120) purplePx++;
            else if (r > 190 && g > 170 && b > 200) lavPx++;
            else if (r > 170 && g < 110 && b > 70 && b < 170) redPinkPx++;
            else if (r > 180 && g > 130 && b < 90) goldPx++;
            else if (g > 150 && r < 120 && b < 120) greenPx++;
        };
        for (let y = bestJy0; y < bestJy0 + jh; y += 2) {
            borderSample(Math.max(0, jx0 - 2), y);
            borderSample(Math.min(sw - 1, jx1 + 2), y);
        }
        let diffColorHint = '';
        const maxC = Math.max(purplePx, redPinkPx, goldPx, greenPx, lavPx);
        if (maxC >= 6) {
            if (maxC === purplePx) diffColorHint = 'Master';
            else if (maxC === redPinkPx) diffColorHint = 'Expert';
            else if (maxC === lavPx) diffColorHint = 'Re:Master';
            else if (maxC === goldPx) diffColorHint = 'Advanced';
            else if (maxC === greenPx) diffColorHint = 'Basic';
        }

        return {
            x: jx0 / sw,
            y: bestJy0 / sh,
            w: jw / sw,
            h: jh / sh,
            diffColorHint
        };
    }

    // ------------------------------------------------------------------------
    // 3. Field Crop & Binarization Utilities
    // ------------------------------------------------------------------------

    /** Clean white-text-on-dark-navy binarizer for AstroDX Result & Intro cards. */
    function cropWhiteTextToCanvas(sourceEl, normBox, opts = {}) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 20 || srcH < 20) return null;

        const sx = Math.max(0, Math.floor(normBox.x * srcW));
        const sy = Math.max(0, Math.floor(normBox.y * srcH));
        const sw = Math.max(10, Math.min(srcW - sx, Math.floor(normBox.w * srcW)));
        const sh = Math.max(8, Math.min(srcH - sy, Math.floor(normBox.h * srcH)));

        const targetH = opts.targetHeight || 72;
        const scale = Math.max(1.5, Math.min(4.5, targetH / sh));
        const dw = Math.max(36, Math.round(sw * scale));
        const dh = Math.max(24, Math.round(sh * scale));
        const pad = 16;

        const cv = document.createElement('canvas');
        cv.width = dw + pad * 2;
        cv.height = dh + pad * 2;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, cv.width, cv.height);
        ctx.imageSmoothingEnabled = true;
        ctx.drawImage(sourceEl, sx, sy, sw, sh, pad, pad, dw, dh);

        const img = ctx.getImageData(pad, pad, dw, dh);
        const d = img.data;
        const thresh = opts.threshold || 132;
        let minX = dw, minY = dh, maxX = -1, maxY = -1, inkCount = 0;
        for (let y = 0; y < dh; y++) {
            for (let x = 0; x < dw; x++) {
                const i = (y * dw + x) * 4;
                const lum = 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2];
                const isInk = lum >= thresh;
                const v = isInk ? 0 : 255; // Black text on white background for Tesseract
                d[i] = v; d[i + 1] = v; d[i + 2] = v; d[i + 3] = 255;
                if (isInk) {
                    inkCount++;
                    if (x < minX) minX = x;
                    if (x > maxX) maxX = x;
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                }
            }
        }
        ctx.putImageData(img, pad, pad);

        // Tight-crop around actual ink so right-aligned single digits (e.g. "3", "4") aren't lost in empty margins!
        if (opts.tightCrop !== false && inkCount >= 6 && maxX >= minX && maxY >= minY) {
            const bw = maxX - minX + 1;
            const bh = maxY - minY + 1;
            const tightPad = 20;
            const outCv = document.createElement('canvas');
            outCv.width = bw + tightPad * 2;
            outCv.height = bh + tightPad * 2;
            const outCtx = outCv.getContext('2d', { willReadFrequently: true });
            outCtx.fillStyle = '#ffffff';
            outCtx.fillRect(0, 0, outCv.width, outCv.height);
            outCtx.drawImage(cv, pad + minX, pad + minY, bw, bh, tightPad, tightPad, bw, bh);
            outCv._hasInk = true;
            outCv._inkAspect = bw / Math.max(1, bh);
            return outCv;
        }
        cv._hasInk = inkCount >= 6;
        cv._inkAspect = 1;
        return cv;
    }

    function parseAchievementText(rawText) {
        if (!rawText) return null;
        const cleaned = String(rawText)
            .replace(/\s+/g, '')
            .replace(/,/g, '.')
            .replace(/[OoQq]/g, '0')
            .replace(/[lI|]/g, '1');
        const std = cleaned.match(/\d{2,3}\.\d{1,4}/g);
        if (std) {
            for (const m of std) {
                const v = parseFloat(m);
                if (!Number.isNaN(v) && v >= 0 && v <= 101.0000) return Number(v.toFixed(4));
            }
        }
        const intM = cleaned.match(/(101|100)%/);
        if (intM) return parseFloat(intM[1]);
        const digits = cleaned.replace(/[^0-9]/g, '');
        if (digits.length === 7 && (digits.startsWith('100') || digits.startsWith('101'))) {
            const v = parseFloat(digits.slice(0, 3) + '.' + digits.slice(3));
            if (v >= 100 && v <= 101) return Number(v.toFixed(4));
        }
        if (digits.length === 6 && Number(digits.slice(0, 2)) >= 50) {
            const v = parseFloat(digits.slice(0, 2) + '.' + digits.slice(2));
            if (v >= 50 && v < 100) return Number(v.toFixed(4));
        }
        return null;
    }

    function parseIntClean(rawText) {
        if (!rawText) return 0;
        const cleaned = String(rawText)
            .replace(/[OoQq]/g, '0')
            .replace(/[lI|]/g, '1')
            .replace(/[^0-9]/g, '');
        if (!cleaned) return 0;
        const n = parseInt(cleaned, 10);
        return Number.isNaN(n) ? 0 : n;
    }

    /** Parses the AstroDX Settlement Screen card into full achievement + judgements + DX Score. */
    async function recognizeResultScreen(sourceEl, cardBox, numWorker) {
        if (!cardBox || !numWorker) return null;
        const subBox = (rx, ry, rw, rh) => ({
            x: cardBox.x + rx * cardBox.w,
            y: cardBox.y + ry * cardBox.h,
            w: rw * cardBox.w,
            h: rh * cardBox.h
        });

        const readField = async (rx, ry, rw, rh, thresh = 135, targetH = 74) => {
            const cv = cropWhiteTextToCanvas(sourceEl, subBox(rx, ry, rw, rh), { threshold: thresh, targetHeight: targetH });
            if (!cv || !cv._hasInk) return '';
            const res = await numWorker.recognize(cv);
            let txt = (res?.data?.text || '').trim();
            // Fallback for lone single digits (e.g. "3", "4") if PSM 7 drops them
            if (!txt && cv._hasInk && cv._inkAspect < 1.35) {
                try {
                    await numWorker.setParameters({ tessedit_pageseg_mode: '10' });
                    const r2 = await numWorker.recognize(cv);
                    txt = (r2?.data?.text || '').trim();
                } finally {
                    await numWorker.setParameters({ tessedit_pageseg_mode: '7' });
                }
            }
            return txt;
        };

        // 1. Main Achievement Rate (e.g. 99.3735%)
        const achRaw = await readField(0.055, 0.162, 0.50, 0.082, 145, 88);
        const achievement = parseAchievementText(achRaw);
        if (achievement === null || achievement < 1 || achievement > 101.0) {
            return null;
        }

        // 2. Five Judgement Rows (Critical, Perfect, Great, Good, Miss)
        const critRaw = await readField(0.24, 0.341, 0.21, 0.035, 128, 64);
        const perfRaw = await readField(0.24, 0.376, 0.21, 0.035, 128, 64);
        const grtRaw  = await readField(0.24, 0.411, 0.21, 0.035, 128, 64);
        const goodRaw = await readField(0.24, 0.447, 0.21, 0.035, 128, 64);
        const missRaw = await readField(0.24, 0.482, 0.21, 0.035, 128, 64);

        // 3. Fluctuation (Early, Late)
        const earlyRaw = await readField(0.70, 0.341, 0.23, 0.035, 128, 64);
        const lateRaw  = await readField(0.70, 0.376, 0.23, 0.035, 128, 64);

        // 4. DX Score inside ring
        const dxRaw = await readField(0.59, 0.596, 0.26, 0.054, 145, 76);

        const parsed = {
            achievement,
            rank: computeRankFromRate(achievement),
            critical: parseIntClean(critRaw),
            perfect: parseIntClean(perfRaw),
            great: parseIntClean(grtRaw),
            good: parseIntClean(goodRaw),
            miss: parseIntClean(missRaw),
            early: parseIntClean(earlyRaw),
            late: parseIntClean(lateRaw),
            dxScore: parseIntClean(dxRaw)
        };
        parsed.comboBadge = computeComboBadge(parsed);
        return parsed;
    }

    /** Parses the AstroDX Song Intro Card (Jacket Fingerprint -> 1,513 Official Catalog + Pill/Text OCR). */
    async function recognizeSongIntro(sourceEl, introBox, textWorker, catalog) {
        if (!introBox) return null;
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 80 || srcH < 80) return null;

        // 1. Crop square jacket
        const jCanvas = document.createElement('canvas');
        jCanvas.width = 220; jCanvas.height = 220;
        const jCtx = jCanvas.getContext('2d', { willReadFrequently: true });
        jCtx.drawImage(
            sourceEl,
            Math.floor(introBox.x * srcW),
            Math.floor(introBox.y * srcH),
            Math.max(20, Math.floor(introBox.w * srcW)),
            Math.max(20, Math.floor(introBox.h * srcH)),
            0, 0, 220, 220
        );

        // 2. OCR the Difficulty + Level Pill right above the jacket (e.g. "Master 14.6", "Re:Master 13.8")
        let hintDiff = introBox.diffColorHint || '';
        let hintLevel = '';
        let hintTitle = '';
        let hintCharter = '';

        if (textWorker) {
            try {
                const pillBox = {
                    x: Math.max(0, introBox.x + introBox.w * 0.10),
                    y: Math.max(0, introBox.y - introBox.h * 0.065),
                    w: Math.min(1, introBox.w * 0.80),
                    h: Math.min(0.14, introBox.h * 0.115)
                };
                const pillCv = cropWhiteTextToCanvas(sourceEl, pillBox, { threshold: 148, targetHeight: 68 });
                if (pillCv) {
                    const pillRes = await textWorker.recognize(pillCv);
                    const pText = (pillRes?.data?.text || '').trim();
                    const dm = pText.match(/(Re[:\s]?Master|Master|Expert|Advanced|Basic)/i);
                    if (dm) {
                        const rawD = dm[1].toLowerCase().replace(/\s+/g, '');
                        if (rawD.startsWith('re')) hintDiff = 'Re:Master';
                        else if (rawD.startsWith('mas')) hintDiff = 'Master';
                        else if (rawD.startsWith('exp')) hintDiff = 'Expert';
                        else if (rawD.startsWith('adv')) hintDiff = 'Advanced';
                        else if (rawD.startsWith('bas')) hintDiff = 'Basic';
                    }
                    const lm = pText.match(/(\d{1,2}(?:\.\d|\+)?)/);
                    if (lm) hintLevel = lm[1];
                }

                // Title line just below jacket
                const titleBox = {
                    x: Math.max(0, introBox.x - introBox.w * 0.10),
                    y: Math.min(0.95, introBox.y + introBox.h + introBox.h * 0.015),
                    w: Math.min(1, introBox.w * 1.20),
                    h: Math.min(0.10, introBox.h * 0.075)
                };
                const titleCv = cropWhiteTextToCanvas(sourceEl, titleBox, { threshold: 145, targetHeight: 64 });
                if (titleCv) {
                    const tRes = await textWorker.recognize(titleCv);
                    hintTitle = (tRes?.data?.text || '').replace(/\s+/g, ' ').trim();
                }

                // Charter line further below
                const charterBox = {
                    x: Math.max(0, introBox.x),
                    y: Math.min(0.95, introBox.y + introBox.h + introBox.h * 0.16),
                    w: Math.min(1, introBox.w),
                    h: Math.min(0.08, introBox.h * 0.065)
                };
                const charterCv = cropWhiteTextToCanvas(sourceEl, charterBox, { threshold: 75, targetHeight: 56 });
                if (charterCv) {
                    const cRes = await textWorker.recognize(charterCv);
                    hintCharter = (cRes?.data?.text || '').replace(/\s+/g, ' ').trim();
                }
            } catch (_) {}
        }

        // 3. Match against 1,513 official [DX]/[ST] catalog!
        const match = catalog ? catalog.matchJacketCanvas(jCanvas, hintDiff, hintLevel, hintTitle) : null;
        if (match && match.matched) {
            return {
                source: 'OFFICIAL_CATALOG',
                distance: match.distance,
                chartId: match.song.id,
                chartType: match.song.chartType,
                title: match.song.title,
                artist: match.song.artist,
                difficulty: match.difficulty,
                level: match.level || hintLevel,
                charter: match.charter || hintCharter,
                bpm: match.song.bpm,
                coverUrl: match.coverUrl || jCanvas.toDataURL('image/jpeg', 0.80)
            };
        }

        // 4. Fallback for custom/fanmade charts not in official library: use live captured jacket + OCR!
        if (!hintTitle && !hintDiff) return null;
        return {
            source: 'LIVE_INTRO_CAPTURE',
            chartId: 'CUSTOM_' + Date.now().toString(36),
            chartType: 'CUSTOM',
            title: hintTitle || '自定义谱面',
            artist: '',
            difficulty: hintDiff || 'Master',
            level: hintLevel || '',
            charter: hintCharter || '',
            bpm: '',
            coverUrl: jCanvas.toDataURL('image/jpeg', 0.82)
        };
    }

    // ------------------------------------------------------------------------
    // 4. Live Gameplay 101.0000%-Decay Achievement OCR (Dominant-Hue Core)
    // ------------------------------------------------------------------------
    function autoLocateAchievementRoi(sourceEl) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 40 || srcH < 40) return { x: 0.34, y: 0.445, w: 0.32, h: 0.11 };

        const sw = 320;
        const sh = Math.max(120, Math.round(sw * (srcH / srcW)));
        const cv = document.createElement('canvas');
        cv.width = sw; cv.height = sh;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.drawImage(sourceEl, 0, 0, sw, sh);
        const data = ctx.getImageData(0, 0, sw, sh).data;

        const xMin = Math.floor(sw * 0.16), xMax = Math.ceil(sw * 0.84);
        const yMin = Math.floor(sh * 0.28), yMax = Math.ceil(sh * 0.74);
        const rowScore = new Float32Array(sh);
        const coloredMask = new Uint8Array(sw * sh);

        for (let y = yMin; y < yMax; y++) {
            let sc = 0;
            const ro = y * sw;
            for (let x = xMin; x < xMax; x++) {
                const i = (ro + x) * 4;
                const r = data[i], g = data[i + 1], b = data[i + 2];
                const maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
                const minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
                if (maxC >= 135 && (maxC - minC) >= 55) {
                    coloredMask[ro + x] = 1;
                    sc += Math.max(0.2, 1.0 - Math.abs((x / sw) - 0.5) * 1.1);
                }
            }
            rowScore[y] = sc;
        }

        const winH = Math.max(10, Math.round(Math.min(sw, sh) * 0.085));
        let bestY = -1, bestSum = 0;
        for (let y = yMin; y <= yMax - winH; y++) {
            let sum = 0;
            for (let k = 0; k < winH; k++) sum += rowScore[y + k];
            const yPrior = 1.0 - Math.min(0.35, Math.abs((y + winH / 2) / sh - 0.50));
            if (sum * yPrior > bestSum) { bestSum = sum * yPrior; bestY = y; }
        }
        if (bestY < 0 || bestSum < winH * 4) {
            const D = Math.min(srcW, srcH);
            const rw = Math.min(0.82, (D * 0.46) / srcW);
            const rh = Math.min(0.18, (D * 0.115) / srcH);
            const cy = srcH > srcW * 1.05 ? 0.52 : 0.50;
            return { x: 0.5 - rw / 2, y: cy - rh / 2, w: rw, h: rh };
        }
        let lx = xMax, rx = xMin;
        for (let y = bestY; y < bestY + winH; y++) {
            const ro = y * sw;
            for (let x = xMin; x < xMax; x++) {
                if (coloredMask[ro + x]) { if (x < lx) lx = x; if (x > rx) rx = x; }
            }
        }
        if (rx - lx < Math.min(sw, sh) * 0.16) {
            const D = Math.min(srcW, srcH);
            const rw = Math.min(0.82, (D * 0.46) / srcW);
            const rh = Math.min(0.18, (D * 0.115) / srcH);
            return { x: 0.5 - rw / 2, y: 0.5 - rh / 2, w: rw, h: rh };
        }
        const padX = Math.max(8, Math.round((rx - lx) * 0.12));
        const padY = Math.max(4, Math.round(winH * 0.24));
        const fx = Math.max(0.02, (lx - padX) / sw);
        const fy = Math.max(0.02, (bestY - padY) / sh);
        return {
            x: fx,
            y: fy,
            w: Math.min(0.96 - fx, (rx - lx + padX * 2) / sw),
            h: Math.min(0.24, (winH + padY * 2) / sh)
        };
    }

    function preprocessGameplayRoi(sourceEl, roi, threshold = 165) {
        const srcW = sourceEl.videoWidth || sourceEl.width || 0;
        const srcH = sourceEl.videoHeight || sourceEl.height || 0;
        if (srcW < 20 || srcH < 20) return null;

        const sx = Math.floor(roi.x * srcW);
        const sy = Math.floor(roi.y * srcH);
        const sw = Math.max(16, Math.floor(roi.w * srcW));
        const sh = Math.max(10, Math.floor(roi.h * srcH));

        const scale = Math.max(1.2, Math.min(3.8, 96 / sh));
        const dw = Math.max(48, Math.round(sw * scale));
        const dh = Math.max(28, Math.round(sh * scale));
        const pad = 18;

        const cv = document.createElement('canvas');
        cv.width = dw + pad * 2; cv.height = dh + pad * 2;
        const ctx = cv.getContext('2d', { willReadFrequently: true });
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, cv.width, cv.height);
        ctx.drawImage(sourceEl, sx, sy, sw, sh, pad, pad, dw, dh);

        const img = ctx.getImageData(pad, pad, dw, dh);
        const data = img.data;
        const count = dw * dh;
        const satMin = Math.max(28, Math.min(115, Math.round(threshold - 110)));
        const valMin = Math.max(95, Math.min(200, Math.round(threshold - 45)));

        const hueHist = new Int32Array(12);
        const pixelHue = new Int8Array(count);
        const pixelLum = new Uint8Array(count);
        let colored = 0;

        for (let p = 0, i = 0; p < count; p++, i += 4) {
            const r = data[i], g = data[i + 1], b = data[i + 2];
            const maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
            const minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
            const sat = maxC - minC;
            pixelLum[p] = Math.round(0.299 * r + 0.587 * g + 0.114 * b);
            if (maxC >= valMin && sat >= satMin) {
                let hueDeg = 0;
                if (sat > 0) {
                    if (maxC === r) hueDeg = 60 * (((g - b) / sat + 6) % 6);
                    else if (maxC === g) hueDeg = 60 * ((b - r) / sat + 2);
                    else hueDeg = 60 * ((r - g) / sat + 4);
                }
                const bucket = Math.floor(((hueDeg % 360) + 360) % 360 / 30) % 12;
                pixelHue[p] = bucket;
                const y = Math.floor(p / dw);
                if (y >= dh * 0.22 && y <= dh * 0.80) hueHist[bucket]++;
                colored++;
            } else {
                pixelHue[p] = -1;
            }
        }

        const mask = new Uint8Array(count);
        if (colored / Math.max(1, count) >= 0.015) {
            let dom = 0, votes = -1;
            for (let b = 0; b < 12; b++) {
                const v = hueHist[b] + Math.round(hueHist[(b + 11) % 12] * 0.4) + Math.round(hueHist[(b + 1) % 12] * 0.4);
                if (v > votes) { votes = v; dom = b; }
            }
            const allowed = new Set([dom, (dom + 11) % 12, (dom + 1) % 12]);
            for (let p = 0; p < count; p++) {
                if (pixelHue[p] >= 0 && allowed.has(pixelHue[p])) mask[p] = 1;
            }
        } else {
            let maxB = 0, sumB = 0;
            for (let p = 0; p < count; p++) { if (pixelLum[p] > maxB) maxB = pixelLum[p]; sumB += pixelLum[p]; }
            const eff = Math.max(100, Math.min(threshold, Math.round(sumB / count + (maxB - sumB / count) * 0.58)));
            for (let p = 0; p < count; p++) { if (pixelLum[p] >= eff) mask[p] = 1; }
        }

        // Remove isolated speckles & disconnected top/bottom artifacts (e.g., ACHIEVEMENT header)
        for (let y = 1; y < dh - 1; y++) {
            const row = y * dw;
            for (let x = 1; x < dw - 1; x++) {
                const idx = row + x;
                if (mask[idx] === 1) {
                    const n = mask[idx - 1] + mask[idx + 1] + mask[idx - dw] + mask[idx + dw] +
                              mask[idx - dw - 1] + mask[idx - dw + 1] + mask[idx + dw - 1] + mask[idx + dw + 1];
                    if (n <= 1) mask[idx] = 0;
                }
            }
        }
        const rowInk = new Int32Array(dh);
        let peakInk = 0;
        for (let y = 0; y < dh; y++) {
            let c = 0; const row = y * dw;
            for (let x = 0; x < dw; x++) c += mask[row + x];
            rowInk[y] = c;
            if (c > peakInk) peakInk = c;
        }
        if (peakInk > 8) {
            let peakY = Math.floor(dh / 2), maxMid = -1;
            for (let y = Math.floor(dh * 0.2); y < Math.ceil(dh * 0.85); y++) {
                if (rowInk[y] > maxMid) { maxMid = rowInk[y]; peakY = y; }
            }
            const minLine = Math.max(2, Math.floor(peakInk * 0.04));
            let top = peakY, bot = peakY;
            while (top > 0 && rowInk[top - 1] >= minLine) top--;
            while (bot < dh - 1 && rowInk[bot + 1] >= minLine) bot++;
            top = Math.max(0, top - 3); bot = Math.min(dh - 1, bot + 3);
            for (let y = 0; y < dh; y++) {
                if (y < top || y > bot) {
                    const row = y * dw;
                    for (let x = 0; x < dw; x++) mask[row + x] = 0;
                }
            }
        }

        for (let p = 0, i = 0; p < count; p++, i += 4) {
            const v = mask[p] ? 0 : 255;
            data[i] = v; data[i + 1] = v; data[i + 2] = v; data[i + 3] = 255;
        }
        ctx.putImageData(img, pad, pad);
        return cv;
    }

    class MonotonicScoreTracker {
        constructor() { this.reset(); }
        reset(initialRate = null) {
            this.currentRate = initialRate;
            this.confidence = 0;
            this.pendingDrop = null;
            this.pendingReset = null;
            this.pendingFirst = null;
            this.updatedAt = initialRate !== null ? Date.now() : 0;
        }
        feed(candidate, confidence) {
            if (candidate === null || candidate === undefined || Number.isNaN(candidate) || candidate < 0 || candidate > 101.0) {
                return { accepted: false, rate: this.currentRate };
            }
            if (this.currentRate === null) {
                if (candidate >= 80 && confidence >= 45) {
                    this.currentRate = candidate; this.confidence = confidence; this.updatedAt = Date.now();
                    return { accepted: true, rate: this.currentRate };
                }
                if (this.pendingFirst && Math.abs(this.pendingFirst - candidate) <= 1.2) {
                    this.currentRate = candidate; this.confidence = confidence; this.updatedAt = Date.now();
                    this.pendingFirst = null;
                    return { accepted: true, rate: this.currentRate };
                }
                this.pendingFirst = candidate;
                return { accepted: false, rate: null };
            }
            const prev = this.currentRate;
            const drop = prev - candidate;
            if (drop >= -0.0001 && drop <= 3.8) {
                this.pendingDrop = null; this.pendingReset = null;
                this.currentRate = Math.min(prev, candidate);
                this.confidence = confidence; this.updatedAt = Date.now();
                return { accepted: true, rate: this.currentRate };
            }
            if (drop > 3.8) {
                if (this.pendingDrop && Math.abs(this.pendingDrop - candidate) <= 1.5) {
                    this.currentRate = candidate; this.confidence = confidence; this.updatedAt = Date.now();
                    this.pendingDrop = null;
                    return { accepted: true, rate: this.currentRate };
                }
                this.pendingDrop = candidate;
                return { accepted: false, rate: this.currentRate };
            }
            if (candidate >= 100.4 && prev < 100.2) {
                if (this.pendingReset && Math.abs(this.pendingReset - candidate) <= 0.6) {
                    this.currentRate = candidate; this.confidence = confidence; this.updatedAt = Date.now();
                    this.pendingReset = null;
                    return { accepted: true, rate: this.currentRate, resetDetected: true };
                }
                this.pendingReset = candidate;
            }
            return { accepted: false, rate: this.currentRate };
        }
    }

    // ------------------------------------------------------------------------
    // 5. DuelVisionEngine: Unified Per-Player Loop (Intro -> Play -> Result)
    // ------------------------------------------------------------------------
    class DuelVisionEngine {
        constructor(options = {}) {
            this.catalog = new OfficialSongCatalog();
            this.getStreams = options.getStreams || (() => []); // returns [{ streamId, playerName, element }]
            this.onSongDetected = options.onSongDetected || (() => {});
            this.onLiveScore = options.onLiveScore || (() => {});
            this.onResultDetected = options.onResultDetected || (() => {});
            this.onScreenState = options.onScreenState || (() => {});
            this.onStatus = options.onStatus || (() => {});

            this.numWorker = null;
            this.textWorker = null;
            this.initPromise = null;
            this.running = false;
            this.busy = false;
            this.timer = null;

            this.trackers = new Map(); // streamId -> MonotonicScoreTracker
            this.states = new Map();   // streamId -> { state, playStartMs, resultLocked, lastIntroTs }
            this.lastSongDetectedTs = 0;
        }

        async ensureReady() {
            await this.catalog.load('/api/duel/catalog');
            if (this.numWorker && this.textWorker) return;
            if (this.initPromise) return this.initPromise;

            this.initPromise = (async () => {
                if (typeof global.Tesseract === 'undefined') {
                    throw new Error('未加载本地 Tesseract.js 引擎');
                }
                this.onStatus('loading', '正在初始化离线视觉识别引擎...');
                const base = `${global.location.origin}/duel/tesseract`;
                const opts = {
                    workerPath: `${base}/worker.min.js`,
                    corePath: base,
                    langPath: base,
                    workerBlobURL: false,
                    gzip: true,
                    logger: () => {}
                };
                const nw = await global.Tesseract.createWorker('eng', 1, opts);
                await nw.setParameters({
                    tessedit_char_whitelist: '0123456789.%',
                    tessedit_pageseg_mode: '7',
                    classify_bln_numeric_mode: '1'
                });
                const tw = await global.Tesseract.createWorker('eng', 1, opts);
                await tw.setParameters({
                    tessedit_pageseg_mode: '7'
                });
                this.numWorker = nw;
                this.textWorker = tw;
                this.onStatus('ready', `AI 识曲/识分/结算就绪（官方库 ${this.catalog.songs.length} 曲）`);
            })().catch(e => {
                this.initPromise = null;
                this.onStatus('error', '视觉引擎初始化失败: ' + e.message);
                throw e;
            });
            return this.initPromise;
        }

        async start() {
            if (this.running) return;
            this.running = true;
            try {
                await this.ensureReady();
            } catch (_) {
                this.running = false;
                return;
            }
            this._schedule();
        }

        stop() {
            this.running = false;
            if (this.timer) { clearTimeout(this.timer); this.timer = null; }
            this.onStatus('stopped', '视觉识别已暂停');
        }

        resetRound() {
            for (const tr of this.trackers.values()) tr.reset(null);
            for (const st of this.states.values()) {
                st.resultLocked = false;
                st.playStartMs = 0;
                st.state = 'IDLE';
            }
        }

        getPlayStartMap() {
            const out = {};
            for (const [sid, st] of this.states.entries()) {
                if (st.playStartMs > 0) out[sid] = st.playStartMs;
            }
            return out;
        }

        /** One-shot diagnostic analyzer for uploaded test screenshots or manual trigger! */
        async analyzeSingleImage(imgEl) {
            await this.ensureReady();
            const t0 = performance.now();

            // 1. Result screen check
            const cardBox = detectResultCard(imgEl);
            if (cardBox) {
                const res = await recognizeResultScreen(imgEl, cardBox, this.numWorker);
                if (res) {
                    return { type: 'RESULT', elapsedMs: Math.round(performance.now() - t0), cardBox, result: res };
                }
            }

            // 2. Song Intro screen check
            const introBox = detectIntroCard(imgEl);
            if (introBox) {
                const song = await recognizeSongIntro(imgEl, introBox, this.textWorker, this.catalog);
                if (song) {
                    return { type: 'INTRO', elapsedMs: Math.round(performance.now() - t0), introBox, song };
                }
            }

            // 3. Gameplay achievement check
            const roi = autoLocateAchievementRoi(imgEl);
            const cv = preprocessGameplayRoi(imgEl, roi, 165);
            if (cv) {
                const o = await this.numWorker.recognize(cv);
                const rawText = (o?.data?.text || '').trim();
                const rate = parseAchievementText(rawText);
                if (rate !== null) {
                    return {
                        type: 'PLAYING',
                        elapsedMs: Math.round(performance.now() - t0),
                        roi,
                        rate,
                        confidence: Math.round(o?.data?.confidence || 0),
                        rawText
                    };
                }
            }
            return { type: 'UNKNOWN', elapsedMs: Math.round(performance.now() - t0) };
        }

        _schedule() {
            if (!this.running) return;
            this.timer = setTimeout(() => this._tick(), 420);
        }

        async _tick() {
            if (!this.running) return;
            if (this.busy) { this._schedule(); return; }
            this.busy = true;
            try {
                const list = (this.getStreams() || []).filter(s => s && s.element && (s.element.videoWidth || s.element.width) > 40);
                const now = Date.now();

                for (const item of list) {
                    if (!this.running) break;
                    const sid = item.streamId;
                    let st = this.states.get(sid);
                    if (!st) {
                        st = { state: 'IDLE', playStartMs: 0, resultLocked: false, lastIntroTs: 0 };
                        this.states.set(sid, st);
                    }
                    let tr = this.trackers.get(sid);
                    if (!tr) {
                        tr = new MonotonicScoreTracker();
                        this.trackers.set(sid, tr);
                    }

                    // Priority 1: Check Settlement Result Screen (once locked, avoid re-OCRing every tick!)
                    const cardBox = detectResultCard(item.element);
                    if (cardBox) {
                        if (st.state !== 'RESULT') {
                            st.state = 'RESULT';
                            this.onScreenState(sid, 'RESULT', st.playStartMs);
                        }
                        if (!st.resultLocked) {
                            const res = await recognizeResultScreen(item.element, cardBox, this.numWorker);
                            if (res && res.achievement > 0) {
                                st.resultLocked = true;
                                this.onResultDetected(sid, item.playerName, res);
                            }
                        }
                        continue;
                    }

                    // Priority 2: Check Song Intro Title Card (brief display when any player enters a song!)
                    const introBox = detectIntroCard(item.element);
                    if (introBox) {
                        st.resultLocked = false;
                        if (st.state !== 'INTRO') {
                            st.state = 'INTRO';
                            st.playStartMs = 0;
                            tr.reset(null);
                            this.onScreenState(sid, 'INTRO', 0);
                        }
                        if (now - st.lastIntroTs > 2500 && now - this.lastSongDetectedTs > 3000) {
                            st.lastIntroTs = now;
                            const song = await recognizeSongIntro(item.element, introBox, this.textWorker, this.catalog);
                            if (song) {
                                this.lastSongDetectedTs = now;
                                this.onSongDetected(song, item.playerName);
                            }
                        }
                        continue;
                    }

                    // Priority 3: Live Gameplay 101.0000%-decay Achievement OCR
                    const roi = autoLocateAchievementRoi(item.element);
                    const cv = preprocessGameplayRoi(item.element, roi, 165);
                    if (cv) {
                        const o = await this.numWorker.recognize(cv);
                        const raw = (o?.data?.text || '').trim();
                        const conf = Math.round(o?.data?.confidence || 0);
                        const parsed = parseAchievementText(raw);
                        const fed = tr.feed(parsed, conf);
                        if (fed.accepted && fed.rate !== null) {
                            if (st.state !== 'PLAYING' || fed.resetDetected) {
                                st.state = 'PLAYING';
                                st.resultLocked = false;
                                if (!st.playStartMs || fed.resetDetected) {
                                    st.playStartMs = now;
                                }
                                this.onScreenState(sid, 'PLAYING', st.playStartMs);
                            }
                            this.onLiveScore(sid, item.playerName, {
                                rate: Number(fed.rate.toFixed(4)),
                                deltaFrom101: Number((fed.rate - 101.0).toFixed(4)),
                                confidence: conf,
                                playStartMs: st.playStartMs
                            });
                        }
                    }
                }
            } catch (_) {
            } finally {
                this.busy = false;
                this._schedule();
            }
        }
    }

    global.AstraDuelVision = {
        computeRankFromRate,
        computeComboBadge,
        OfficialSongCatalog,
        detectResultCard,
        detectIntroCard,
        recognizeResultScreen,
        recognizeSongIntro,
        autoLocateAchievementRoi,
        preprocessGameplayRoi,
        parseAchievementText,
        DuelVisionEngine
    };
})(window);
